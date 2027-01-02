// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import Observation
import SIGINTCore
import SIGINTDisplay
import SIGINTScan

/// How the receiver is set when a scan starts or ends.
package struct ScanConditions: Sendable, Equatable {
    package var centerHz: Double?
    /// Width of one spectrum bin.
    package var resolutionHz: Double
    package var measurement: ScanMeasurementContext
    package var receiverModel: String?
    package var antennaName: String?
    package var gain: String?

    package init(centerHz: Double?, resolutionHz: Double, measurement: ScanMeasurementContext = ScanMeasurementContext(),
                 receiverModel: String? = nil, antennaName: String? = nil, gain: String? = nil) {
        self.centerHz = centerHz
        self.resolutionHz = resolutionHz
        self.measurement = measurement
        self.receiverModel = receiverModel
        self.antennaName = antennaName
        self.gain = gain
    }
}

/// What a scan asks of the station it runs on. In the app the station
/// controller answers; in tests a stand-in does.
@MainActor
package protocol ScanStation: AnyObject {
    /// A receiver is open. (A recording can't be retuned.)
    var canScan: Bool { get }
    /// Width of each tuning that is good to measure, Hz.
    var usableWidth: Double { get }
    /// What the receiver tunes, from its lowest to its highest frequency.
    var scanTunableRange: ClosedRange<Double>? { get }
    var scanConditions: ScanConditions { get }
    /// Ends other work that has the receiver to itself, such as a self-test.
    func prepareForScan()
    /// Moves the receiver to a step, and nothing else.
    func tuneScanStep(to frequency: Double)
    func tune(to frequency: Double)

    /// Carriers are followed and their modulation measured.
    var measuresCarriers: Bool { get }
    /// The bands of the carriers on now whose modulation is measured.
    var measuredCarriers: [ClosedRange<Double>] { get }
    /// Logs the carriers on now as ended.
    func endCarriers()

    /// What to add to dBFS for a calibrated level, or nil.
    func scanLevelOffset(atHz frequency: Double) -> Double?
    var calibratedLevelUnit: String { get }
    /// The receiver's noise figure, dB, if known.
    func scanNoiseFigure(atHz frequency: Double) -> Double?

    func log(_ text: String)
}

/// Runs automatic scans: steps the receiver through the plan, feeds each
/// spectrum line to the scheduler, and keeps and saves the results. It needs
/// no window: what it wants done, it asks of a `ScanStation`.
@MainActor
@Observable
public final class ScanRunner {
    /// What the scan is doing (idle when none is running).
    public private(set) var status = ScanStatus()
    /// The running (or last) scan's stitched results, for the scan window.
    public private(set) var display: ScanDisplay?
    /// The scan plan and saved scan results.
    @ObservationIgnored public let store: ScanStore

    @ObservationIgnored package weak var station: (any ScanStation)?
    /// True while the scan itself moves the receiver, so that a retune by
    /// hand can be told from its own.
    @ObservationIgnored package private(set) var isTuning = false
    /// Where the scan is, for the carrier log; nil while it settles.
    @ObservationIgnored package private(set) var recordTag: CarrierScanContext?
    @ObservationIgnored package private(set) var survey: ScanSurvey?
    @ObservationIgnored private var scheduler: ScanScheduler?
    @ObservationIgnored private var returnFrequency: Double?
    @ObservationIgnored private var lineTick = 0

    /// The time. Tests set their own, so that a scan takes no waiting.
    @ObservationIgnored package var now: () -> Date = { Date() }

    package init(store: ScanStore) { self.store = store }

    /// Spectrum lines during settling are skipped by detection and the inventory.
    package var isSettling: Bool { scheduler?.phase == .settling }

    /// The steps the plan makes with the receiver as set now.
    public func plannedSteps(_ plan: ScanPlan? = nil) -> [ScanStep] {
        guard let station else { return [] }
        return ScanStepPlanner.steps(for: plan ?? store.plan, usableWidth: station.usableWidth, tunable: station.scanTunableRange)
    }

    /// Why a scan cannot start now, or nil.
    public var unavailableReason: String? {
        if station?.canScan != true { return "A scan needs a receiver: a recording cannot be retuned." }
        if store.plan.mergedRanges.isEmpty { return "Add a range to scan first." }
        if plannedSteps().isEmpty { return "The scan ranges are outside the receiver's tuning range." }
        return nil
    }

    // MARK: Control

    /// Starts scanning the plan.
    public func start() {
        guard let station else { return }
        station.prepareForScan()
        if status.isRunning { stop(reason: nil, returnToStart: false) }
        if let reason = unavailableReason {
            status.message = reason
            return
        }
        let plan = store.plan
        let steps = plannedSteps(plan)
        let conditions = station.scanConditions
        var scheduler = ScanScheduler(plan: plan, steps: steps, context: conditions.measurement)
        scheduler.requireCharacterization = plan.waitForCharacterization && station.measuresCarriers
        let now = now()
        let name = "Scan " + Self.nameFormatter.string(from: now)
        survey = ScanSurvey(name: name, plan: plan, steps: steps, started: now.timeIntervalSinceReferenceDate,
                            resolutionHz: conditions.resolutionHz)
        returnFrequency = conditions.centerHz
        var status = ScanStatus()
        status.started = now
        status.stepCount = steps.count
        status.plannedPassSeconds = ScanStepPlanner.passSeconds(steps: steps.count, plan: plan)
        self.status = status
        display = nil
        station.log(String(format: "Scan started: %d steps over %@, about %.0f s a pass", steps.count,
                           Self.describeRanges(plan.mergedRanges), status.plannedPassSeconds))
        let actions = scheduler.start(at: now.timeIntervalSinceReferenceDate)
        self.scheduler = scheduler
        handle(actions)
    }

    /// Holds the scan on the current step (the receiver stays there, and
    /// everything else works as usual) until resumed.
    public func pause() {
        guard status.isRunning, !status.isPaused else { return }
        if scheduler?.phase == .dwelling { recordTag?.endedByRetune = false }
        scheduler?.pause()
        status.phase = .paused
        station?.log("Scan paused")
    }

    public func resume() {
        guard status.isPaused, var scheduler else { return }
        let actions = scheduler.resume(at: now().timeIntervalSinceReferenceDate)
        self.scheduler = scheduler
        station?.log("Scan resumed")
        handle(actions)
    }

    public func togglePause() {
        if status.isPaused { resume() } else { pause() }
    }

    public func toggle() {
        if status.isRunning { stop() } else { start() }
    }

    /// Stops the scan and saves its results.
    public func stop(reason: String? = "Stopped.", returnToStart: Bool? = nil) {
        guard var scheduler else { return }
        if let partial = scheduler.stop() { survey?.add(partial) }
        self.scheduler = nil
        finish(message: reason, returnToStart: returnToStart ?? store.plan.returnWhenDone)
    }

    private func finish(message: String?, returnToStart: Bool) {
        recordTag = nil
        status.phase = .finished
        status.message = message
        if let survey {
            refreshDisplay()
            let conditions = station?.scanConditions
            let record = ScanSurveyRecord(survey: survey, ended: now(), bands: display?.bands ?? [], unit: display?.unit ?? "dBFS",
                                          unitOffsetDB: display?.unitOffsetDB ?? 0, receiverModel: conditions?.receiverModel,
                                          antennaName: conditions?.antennaName, gain: conditions?.gain)
            if survey.visits > 0 { store.save(record) }
            station?.log("Scan ended after \(survey.visits) visits, \(survey.passesCompleted) passes, \(survey.hits.count) carriers"
                + (message.map { ": " + $0 } ?? ""))
        }
        if returnToStart, let frequency = returnFrequency, let station, station.canScan {
            isTuning = true
            station.tune(to: frequency)
            isTuning = false
        }
        returnFrequency = nil
    }

    // MARK: Lines in

    /// Takes each waterfall line.
    package func receive(_ row: WaterfallRow) {
        guard let station, var scheduler, scheduler.isActive else { return }
        scheduler.requireCharacterization = store.plan.waitForCharacterization && station.measuresCarriers
        if scheduler.phase == .dwelling && scheduler.requireCharacterization {
            let measured = station.measuredCarriers
            if !measured.isEmpty { scheduler.markCharacterized(measured) }
        }
        let wasSettling = scheduler.phase == .settling
        let time = now().timeIntervalSinceReferenceDate
        let actions = scheduler.line(powerDB: row.powerDB, centerHz: row.centerFrequency, sampleRate: row.sampleRate, time: time)
        self.scheduler = scheduler
        if wasSettling && scheduler.phase == .dwelling, let step = scheduler.currentStep, let survey {
            recordTag = CarrierScanContext(scan: survey.id, step: step.index, pass: scheduler.pass, revisit: scheduler.currentIsRevisit)
        }
        lineTick += 1
        if !actions.isEmpty || lineTick % 6 == 0 { updateStatus(scheduler, time: time) }
        handle(actions)
    }

    private func handle(_ actions: [ScanAction]) {
        for action in actions {
            switch action {
            case .tune(let step, _):
                // Carriers in view leave it because the scan moves on: say so in the log.
                if recordTag != nil {
                    recordTag?.endedByRetune = true
                    station?.endCarriers()
                }
                recordTag = nil
                isTuning = true
                station?.tuneScanStep(to: step.centerHz)
                isTuning = false
            case .stepFinished(let result):
                survey?.add(result)
            case .passFinished(let pass):
                let now = now().timeIntervalSinceReferenceDate
                let previous = survey?.grid.passTimes.last ?? status.started?.timeIntervalSinceReferenceDate
                survey?.passFinished(time: now)
                if let previous { status.lastPassSeconds = now - previous }
                station?.log("Scan pass \(pass) done")
                refreshDisplay()
            case .finished:
                scheduler = nil
                finish(message: "Finished the planned passes.", returnToStart: store.plan.returnWhenDone)
            }
        }
        if actions.contains(where: { if case .stepFinished = $0 { return true } else { return false } }) {
            // The stitched view follows every few steps (and every pass).
            if (survey?.visits ?? 0) % 4 == 0 { refreshDisplay() }
        }
        if let scheduler { updateStatus(scheduler, time: now().timeIntervalSinceReferenceDate) }
    }

    private func updateStatus(_ scheduler: ScanScheduler, time: Double) {
        var s = status
        s.phase = scheduler.phase
        s.stepIndex = scheduler.currentIndex ?? 0
        s.pass = scheduler.pass
        s.revisit = scheduler.currentIsRevisit
        if let step = scheduler.currentStep {
            s.centerHz = step.centerHz
            s.usableLowHz = step.usableLowHz
            s.usableHighHz = step.usableHighHz
        }
        if let a = scheduler.accumulator {
            s.dwellSeconds = max(time - a.start, 0)
            s.candidates = a.candidates.count
            s.holding = a.candidates.filter { a.isPresent($0, at: time) && !a.meetsTargets($0) }.count
        } else {
            s.dwellSeconds = 0
            s.candidates = 0
            s.holding = 0
        }
        if let survey {
            s.visits = survey.visits
            s.revisits = survey.revisits
            s.passesCompleted = survey.passesCompleted
            s.hits = survey.hits.count
        }
        s.longestRevisitGap = scheduler.longestRevisitGap(at: time)
        if s != status { status = s }
    }

    /// Recomputes the scan window's arrays from the survey.
    public func refreshDisplay() {
        guard let survey, let station else { return }
        let bands = survey.bandSummaries(calibrationOffset: { station.scanLevelOffset(atHz: $0) },
                                         receiverNoiseFigure: { station.scanNoiseFigure(atHz: $0) })
        let center = (survey.grid.span.lowerBound + survey.grid.span.upperBound) / 2
        let offset = station.scanLevelOffset(atHz: center)
        display = ScanDisplay(survey: survey, bands: bands, unit: offset == nil ? "dBFS" : station.calibratedLevelUnit,
                              unitOffsetDB: offset ?? 0)
    }

    private static let nameFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()

    /// The ranges as text, for the log and the saved scans.
    package static func describeRanges(_ ranges: [ClosedRange<Double>]) -> String {
        ranges.map { FrequencyFormatting.string(hertz: $0.lowerBound) + " to " + FrequencyFormatting.string(hertz: $0.upperBound) }
            .joined(separator: ", ")
    }
}
#endif

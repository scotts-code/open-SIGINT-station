// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import SIGINTCore
import SIGINTDisplay
import SIGINTProfiles
import SIGINTScan

/// What the scan is doing, for the menu, the status line and the scan window.
public struct ScanStatus: Equatable, Sendable {
    public var phase: ScanPhase = .idle
    public var stepIndex = 0
    public var stepCount = 0
    public var pass = 0
    public var passesCompleted = 0
    public var visits = 0
    public var revisits = 0
    public var revisit = false
    public var centerHz: Double = 0
    public var usableLowHz: Double = 0
    public var usableHighHz: Double = 0
    /// Seconds into the current dwell, and candidates still being measured.
    public var dwellSeconds: Double = 0
    public var candidates = 0
    public var holding = 0
    public var hits = 0
    public var started: Date?
    /// Planned time for a pass with no extended dwells, seconds.
    public var plannedPassSeconds: Double = 0
    /// How long the last pass took, seconds.
    public var lastPassSeconds: Double?
    /// Longest gap since a step with signals was visited, seconds.
    public var longestRevisitGap: Double?
    /// Why the last scan stopped, or why one could not start.
    public var message: String?

    public init() {}

    public var isRunning: Bool { phase == .settling || phase == .dwelling || phase == .paused }
    public var isPaused: Bool { phase == .paused }
}

/// Display-ready arrays of a scan, thinned to at most `maximumColumns`.
public struct ScanDisplay: Equatable, Sendable {
    public static let maximumColumns = 1_024

    public var name: String
    public var span: ClosedRange<Double>
    public var frequencies: [Double]
    public var percentile10: [Float]
    public var median: [Float]
    public var percentile90: [Float]
    public var maximum: [Float]
    public var floor: [Float]
    public var occupancy: [Float]
    /// Stitched waterfall: one row per finished pass (newest last), plus
    /// the pass in progress, in stored dBFS levels (no unit offset).
    public var passRows: [[UInt8]]
    public var currentPass: [Float]
    public var bands: [ScanBandSummary]
    public var hits: [ScanHit]
    public var steps: [ScanStep]
    /// "dBFS", or "dBm" when calibrated; added to the levels above.
    public var unit: String
    public var unitOffsetDB: Double
    public var occupancyThresholdDB: Double

    init(survey: ScanSurvey, bands: [ScanBandSummary], unit: String, unitOffsetDB: Double) {
        let grid = survey.grid
        let step = max(1, Int((Double(grid.columnCount) / Double(Self.maximumColumns)).rounded(.up)))
        let picks = Array(stride(from: 0, to: grid.columnCount, by: step))
        let offset = Float(unitOffsetDB)
        // Thinning keeps the strongest column of each group for the maximum
        // and the percentiles, so narrow carriers stay visible.
        func strongest(_ values: [Float], shift: Bool = true) -> [Float] {
            picks.map { p in
                var best: Float = .nan
                for i in p ..< min(p + step, values.count) where values[i].isFinite {
                    best = best.isFinite ? max(best, values[i]) : values[i]
                }
                return shift && best.isFinite ? best + offset : best
            }
        }
        func lowest(_ values: [Float]) -> [Float] {
            picks.map { p in
                var best: Float = .nan
                for i in p ..< min(p + step, values.count) where values[i].isFinite {
                    best = best.isFinite ? min(best, values[i]) : values[i]
                }
                return best.isFinite ? best + offset : best
            }
        }
        name = survey.name
        span = grid.span
        frequencies = picks.map(grid.frequency(ofColumn:))
        percentile10 = strongest(grid.percentile(0.1))
        median = strongest(grid.percentile(0.5))
        percentile90 = strongest(grid.percentile(0.9))
        maximum = strongest(grid.maxHold)
        floor = lowest(grid.floor)
        occupancy = strongest(grid.occupancy, shift: false)
        passRows = grid.passRows.suffix(240).map { row in picks.map { p in row[p ..< min(p + step, row.count)].max() ?? 0 } }
        // Colors only: the waterfall keeps the stored dBFS levels.
        currentPass = strongest(grid.currentPass, shift: false)
        self.bands = bands
        hits = survey.hits
        steps = survey.steps
        self.unit = unit
        self.unitOffsetDB = unitOffsetDB
        occupancyThresholdDB = survey.plan.occupancyThresholdDB
    }
}

#if canImport(Observation)
import Observation

/// The scan plan (kept between launches) and saved scan results, in
/// Application Support (never in the repository).
@MainActor
@Observable
public final class ScanStore {
    public var plan: ScanPlan {
        didSet { if plan != oldValue { savePlan() } }
    }
    public private(set) var records: [ScanSurveyRecord] = []
    @ObservationIgnored let planURL: URL?
    @ObservationIgnored let recordsDirectory: URL?

    public init(directory: URL?) {
        planURL = directory?.appendingPathComponent("scan-plan.json")
        recordsDirectory = directory?.appendingPathComponent("Scans", isDirectory: true)
        var plan = ScanPlan()
        if let planURL, let data = try? Data(contentsOf: planURL), let saved = try? JSONDecoder().decode(ScanPlan.self, from: data) {
            plan = saved
        }
        if plan.ranges.isEmpty, let hf = ScanPreset.all.first { plan.ranges = hf.ranges }
        self.plan = plan
        loadRecords()
    }

    private func savePlan() {
        guard let planURL else { return }
        try? FileManager.default.createDirectory(at: planURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? encoder.encode(plan).write(to: planURL, options: .atomic)
    }

    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        decoder.nonConformingFloatDecodingStrategy = .convertFromString(positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        return decoder
    }

    static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        return encoder
    }

    private func loadRecords() {
        guard let recordsDirectory,
              let files = try? FileManager.default.contentsOfDirectory(at: recordsDirectory, includingPropertiesForKeys: nil) else { return }
        let decoder = Self.decoder()
        records = files.filter { $0.pathExtension == "json" }
            .compactMap { try? decoder.decode(ScanSurveyRecord.self, from: Data(contentsOf: $0)) }
            .sorted { $0.started < $1.started }
    }

    /// Saves a scan's results; returns the file.
    @discardableResult
    public func save(_ record: ScanSurveyRecord) -> URL? {
        records.removeAll { $0.id == record.id }
        records.append(record)
        guard let recordsDirectory else { return nil }
        try? FileManager.default.createDirectory(at: recordsDirectory, withIntermediateDirectories: true)
        let url = recordsDirectory.appendingPathComponent("scan-\(record.id.uuidString).json")
        do {
            try Self.encoder().encode(record).write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }

    public func remove(id: UUID) {
        records.removeAll { $0.id == id }
        guard let recordsDirectory else { return }
        try? FileManager.default.removeItem(at: recordsDirectory.appendingPathComponent("scan-\(id.uuidString).json"))
    }
}

extension StationController {
    /// Spectrum lines during settling are skipped by detection and the inventory.
    var scanIsSettling: Bool { scanScheduler?.phase == .settling }

    /// The steps the plan makes with the receiver as set now.
    public func plannedScanSteps(_ plan: ScanPlan? = nil) -> [ScanStep] {
        let plan = plan ?? scans.plan
        let tunable: ClosedRange<Double>? = activeProfile.flatMap { profile in
            guard let low = profile.frequencyRanges.map(\.lowerHz).min(),
                  let high = profile.frequencyRanges.map(\.upperHz).max(), high > low else { return nil }
            return low ... high
        }
        return ScanStepPlanner.steps(for: plan, usableWidth: usableWidth, tunable: tunable)
    }

    /// Why a scan cannot start now, or nil.
    public var scanUnavailableReason: String? {
        if receiver == nil { return "A scan needs a receiver: a recording cannot be retuned." }
        if scans.plan.mergedRanges.isEmpty { return "Add a range to scan first." }
        if plannedScanSteps().isEmpty { return "The scan ranges are outside the receiver's tuning range." }
        return nil
    }

    // MARK: Control

    /// Starts scanning the plan.
    public func startScan() {
        if scanStatus.isRunning { stopScan(reason: nil, returnToStart: false) }
        if let reason = scanUnavailableReason {
            scanStatus.message = reason
            return
        }
        let plan = scans.plan
        let steps = plannedScanSteps(plan)
        let rate = displayedSettings?.sampleRate ?? captureRate
        let context = ScanMeasurementContext(
            independence: ScanMeasurementContext.independence(averaging: Double(waterfall.averaging)),
            referencePPM: activeProfile?.referenceStandardUncertaintyPPM ?? 0,
            windowENBWBins: waterfall.window.enbwBins(size: waterfall.fftSize))
        var scheduler = ScanScheduler(plan: plan, steps: steps, context: context)
        scheduler.requireCharacterization = plan.waitForCharacterization && historySettings.inventoryEnabled
        let now = Date()
        let name = "Scan " + Self.scanNameFormatter.string(from: now)
        scanSurvey = ScanSurvey(name: name, plan: plan, steps: steps, started: now.timeIntervalSinceReferenceDate,
                                resolutionHz: rate / Double(max(waterfall.fftSize, 1)))
        scanReturnFrequency = displayedSettings?.centerFrequencyHz
        var status = ScanStatus()
        status.started = now
        status.stepCount = steps.count
        status.plannedPassSeconds = ScanStepPlanner.passSeconds(steps: steps.count, plan: plan)
        scanStatus = status
        scanDisplay = nil
        log(String(format: "Scan started: %d steps over %@, about %.0f s a pass", steps.count,
                   Self.describeRanges(plan.mergedRanges), status.plannedPassSeconds))
        let actions = scheduler.start(at: now.timeIntervalSinceReferenceDate)
        scanScheduler = scheduler
        handleScan(actions)
    }

    /// Holds the scan on the current step (the receiver stays there, and
    /// everything else works as usual) until resumed.
    public func pauseScan() {
        guard scanStatus.isRunning, !scanStatus.isPaused else { return }
        if var tag = scanRecordTag, scanScheduler?.phase == .dwelling {
            tag.endedByRetune = false
            scanRecordTag = tag
        }
        scanScheduler?.pause()
        scanStatus.phase = .paused
        log("Scan paused")
    }

    public func resumeScan() {
        guard scanStatus.isPaused, var scheduler = scanScheduler else { return }
        let actions = scheduler.resume(at: Date().timeIntervalSinceReferenceDate)
        scanScheduler = scheduler
        log("Scan resumed")
        handleScan(actions)
    }

    public func toggleScanPause() {
        if scanStatus.isPaused { resumeScan() } else { pauseScan() }
    }

    public func toggleScan() {
        if scanStatus.isRunning { stopScan() } else { startScan() }
    }

    /// Stops the scan and saves its results.
    public func stopScan(reason: String? = "Stopped.", returnToStart: Bool? = nil) {
        guard var scheduler = scanScheduler else { return }
        if let partial = scheduler.stop() { scanSurvey?.add(partial) }
        scanScheduler = nil
        finishScan(message: reason, returnToStart: returnToStart ?? scans.plan.returnWhenDone)
    }

    private func finishScan(message: String?, returnToStart: Bool) {
        scanRecordTag = nil
        scanStatus.phase = .finished
        scanStatus.message = message
        if let survey = scanSurvey {
            refreshScanDisplay()
            let display = scanDisplay
            let record = ScanSurveyRecord(survey: survey, ended: Date(), bands: display?.bands ?? [], unit: display?.unit ?? "dBFS",
                                          unitOffsetDB: display?.unitOffsetDB ?? 0,
                                          receiverModel: receiver?.profile.model ?? receiver?.profile.name,
                                          antennaName: activeAntenna?.name, gain: scanGainDescription)
            if survey.visits > 0 { scans.save(record) }
            log("Scan ended after \(survey.visits) visits, \(survey.passesCompleted) passes, \(survey.hits.count) carriers"
                + (message.map { ": " + $0 } ?? ""))
        }
        if returnToStart, let frequency = scanReturnFrequency, receiver != nil {
            scannerIsTuning = true
            tune(to: frequency)
            scannerIsTuning = false
        }
        scanReturnFrequency = nil
    }

    var scanGainDescription: String? {
        guard let settings = displayedSettings else { return nil }
        switch settings.gain {
        case .agc: return "AGC"
        case .fixed(let dB): return String(format: "fixed %.0f dB", dB)
        }
    }

    /// Stops the scan and tunes to a hit.
    public func tune(toScanHit hit: ScanHit) {
        stopScan(reason: "Stopped to look at a carrier.", returnToStart: false)
        tune(to: hit.centerHz)
        if audio.enabled { setVFO(hit.centerHz) }
    }

    // MARK: Lines in

    func scanReceive(_ row: WaterfallRow) {
        guard var scheduler = scanScheduler, scheduler.isActive else { return }
        scheduler.requireCharacterization = scans.plan.waitForCharacterization && historySettings.inventoryEnabled
        if scheduler.phase == .dwelling && scheduler.requireCharacterization {
            let measured = carriers.filter { carrierInfo[$0.id]?.estimate != nil }.map(\.frequency)
            if !measured.isEmpty { scheduler.markCharacterized(measured) }
        }
        let wasSettling = scheduler.phase == .settling
        let time = Date().timeIntervalSinceReferenceDate
        let actions = scheduler.line(powerDB: row.powerDB, centerHz: row.centerFrequency, sampleRate: row.sampleRate, time: time)
        scanScheduler = scheduler
        if wasSettling && scheduler.phase == .dwelling, let step = scheduler.currentStep, let survey = scanSurvey {
            scanRecordTag = CarrierScanContext(scan: survey.id, step: step.index, pass: scheduler.pass, revisit: scheduler.currentIsRevisit)
        }
        scanLineTick += 1
        if !actions.isEmpty || scanLineTick % 6 == 0 { updateScanStatus(scheduler, time: time) }
        handleScan(actions)
    }

    private func handleScan(_ actions: [ScanAction]) {
        for action in actions {
            switch action {
            case .tune(let step, _):
                // Carriers in view leave it because the scan moves on: say so in the log.
                if var tag = scanRecordTag {
                    tag.endedByRetune = true
                    scanRecordTag = tag
                    endCarriers()
                }
                scanRecordTag = nil
                guard channelSettings.indices.contains(displayedChannel) else { continue }
                scannerIsTuning = true
                channelSettings[displayedChannel].centerFrequencyHz = step.centerHz
                applyReceiverSettings()
                scannerIsTuning = false
            case .stepFinished(let result):
                scanSurvey?.add(result)
            case .passFinished(let pass):
                let now = Date().timeIntervalSinceReferenceDate
                let previous = scanSurvey?.grid.passTimes.last ?? scanStatus.started?.timeIntervalSinceReferenceDate
                scanSurvey?.passFinished(time: now)
                if let previous { scanStatus.lastPassSeconds = now - previous }
                log("Scan pass \(pass) done")
                refreshScanDisplay()
            case .finished:
                scanScheduler = nil
                finishScan(message: "Finished the planned passes.", returnToStart: scans.plan.returnWhenDone)
            }
        }
        if actions.contains(where: { if case .stepFinished = $0 { return true } else { return false } }) {
            // The stitched view follows every few steps (and every pass).
            if (scanSurvey?.visits ?? 0) % 4 == 0 { refreshScanDisplay() }
        }
        if let scheduler = scanScheduler { updateScanStatus(scheduler, time: Date().timeIntervalSinceReferenceDate) }
    }

    private func updateScanStatus(_ scheduler: ScanScheduler, time: Double) {
        var s = scanStatus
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
        if let survey = scanSurvey {
            s.visits = survey.visits
            s.revisits = survey.revisits
            s.passesCompleted = survey.passesCompleted
            s.hits = survey.hits.count
        }
        s.longestRevisitGap = scheduler.longestRevisitGap(at: time)
        if s != scanStatus { scanStatus = s }
    }

    /// dBFS to dBm offset at a frequency, when a level calibration applies
    /// and the gain is fixed: referred to the antenna terminals through the
    /// signal chain when there is a Calibration-menu level calibration,
    /// otherwise the receiver profile's amplitude calibration.
    func scanCalibrationOffset(at frequency: Double) -> Double? {
        guard let profile = receiver?.profile else { return nil }
        if let offset = antennaLevelOffset(atHz: frequency) { return offset }
        return BackgroundSurvey.calibrationOffset(receiver: profile, settings: displayedSettings, at: frequency)
    }

    /// The receiver's noise figure at a frequency (nearest profile point), if known.
    func scanNoiseFigure(at frequency: Double) -> Double? {
        activeProfile?.noiseFigureDB.min { abs($0.frequencyHz - frequency) < abs($1.frequencyHz - frequency) }?.value
    }

    /// Recomputes the scan window's arrays from the survey.
    public func refreshScanDisplay() {
        guard let survey = scanSurvey else { return }
        let bands = survey.bandSummaries(calibrationOffset: { self.scanCalibrationOffset(at: $0) },
                                         receiverNoiseFigure: { self.scanNoiseFigure(at: $0) })
        let center = (survey.grid.span.lowerBound + survey.grid.span.upperBound) / 2
        let offset = scanCalibrationOffset(at: center)
        scanDisplay = ScanDisplay(survey: survey, bands: bands, unit: offset == nil ? "dBFS" : "dBm", unitOffsetDB: offset ?? 0)
    }

    /// Saves the stitched scan as a background survey, so the survey tools
    /// can compare it with other places and times.
    @discardableResult
    public func saveScanAsBackgroundSurvey(name: String) -> BackgroundSurvey? {
        guard let display = scanDisplay, !display.frequencies.isEmpty else { return nil }
        let survey = BackgroundSurvey(name: name, scan: display, receiverModel: receiver?.profile.model ?? receiver?.profile.name,
                                      antennaName: activeAntenna?.name, gain: scanGainDescription,
                                      duration: scanStatus.started.map { Date().timeIntervalSince($0) } ?? 0,
                                      lines: scanSurvey?.visits ?? 0)
        backgroundSurveys.add(survey)
        return survey
    }

    static let scanNameFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()

    static func describeRanges(_ ranges: [ClosedRange<Double>]) -> String {
        ranges.map { FrequencyFormatting.string(hertz: $0.lowerBound) + " to " + FrequencyFormatting.string(hertz: $0.upperBound) }
            .joined(separator: ", ")
    }
}
#endif

extension BackgroundSurvey {
    /// A survey from a scan's stitched statistics (levels already in `scan.unit`).
    public init(name: String, scan: ScanDisplay, receiverModel: String?, antennaName: String?, gain: String?, duration: Double,
                lines: Int, date: Date = Date()) {
        id = UUID()
        self.name = name
        self.date = date
        centerFrequency = (scan.span.lowerBound + scan.span.upperBound) / 2
        spanLow = scan.span.lowerBound
        spanHigh = scan.span.upperBound
        let step = max(1, Int((Double(scan.frequencies.count) / Double(Self.maximumColumns)).rounded(.up)))
        let picks = Array(stride(from: 0, to: scan.frequencies.count, by: step))
        frequencies = picks.map { scan.frequencies[$0] }
        median = picks.map { scan.median[$0] }
        percentile10 = picks.map { scan.percentile10[$0] }
        percentile90 = picks.map { scan.percentile90[$0] }
        occupancy = picks.map { scan.occupancy[$0].isFinite ? scan.occupancy[$0] : 0 }
        let floors = scan.floor.filter(\.isFinite).sorted()
        noiseFloorDB = floors.isEmpty ? .nan : floors[floors.count / 2]
        floorSpreadDB = floors.isEmpty ? 0
            : floors[min(Int(0.9 * Double(floors.count)), floors.count - 1)] - floors[Int(0.1 * Double(floors.count))]
        floorDriftDBPerHour = nil
        occupancyThresholdDB = Float(scan.occupancyThresholdDB)
        self.duration = duration
        lineCount = lines
        unit = scan.unit
        unitOffsetDB = scan.unitOffsetDB
        self.receiverModel = receiverModel
        self.antennaName = antennaName
        self.gain = gain
        amplitude = nil
        notes = "From an automatic scan: levels are medians over visits, the spread is across frequency."
    }
}

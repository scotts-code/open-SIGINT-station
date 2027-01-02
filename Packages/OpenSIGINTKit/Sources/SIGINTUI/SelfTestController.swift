// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import Observation
import SIGINTAnalysis
import SIGINTAudio
import SIGINTCore
import SIGINTDecode
import SIGINTHackRF
import SIGINTProfiles
import SIGINTSDRplay
import SIGINTSources
import SIGINTStation
#if canImport(AppKit)
import AppKit
#endif

/// Runs the self-test: a set of checks of the open receiver and the app
/// (Receiver > Self-Test…). Most need nobody at the controls; the guided
/// steps, in SelfTestGuided.swift, ask for a hand. It works the
/// receiver through the same calls the window's controls use, measures what
/// comes back, and puts every setting back afterwards.
///
/// The bias-T, antenna power and the HackRF's RF amplifier stay off
/// throughout, whatever the user's settings say. Anything else that needs
/// the receiver (a recording, a scan, Stop, a hand on the controls) ends the
/// test.
@MainActor
@Observable
public final class SelfTestController {
    public private(set) var isRunning = false
    public private(set) var results: [SelfTestResult] = []
    /// What is being done now, for the window.
    public internal(set) var activity = ""
    public private(set) var startedAt: Date?
    /// The last finished run of this session.
    public private(set) var report: SelfTestReport?
    /// What moved since the run before it.
    public private(set) var changes: [String] = []
    /// Which checks the next run makes.
    public var part = SelfTestPart.unattended { didSet { showPlan() } }
    /// The checks the user unticked. The 30-minute run starts out as one.
    public private(set) var unticked: Set<SelfTestCheck> = [.endurance]
    /// Results of this session's runs before the last one, by check.
    private var earlier: [SelfTestCheck: SelfTestResult] = [:]
    /// What the test is asking for now, if anything.
    public internal(set) var prompt: SelfTestPrompt?
    @ObservationIgnored var givenAnswer: String?
    /// The receiver is expected to go away and come back (the USB and sleep steps).
    @ObservationIgnored var receiverMayLeave = false
    @ObservationIgnored var sleepStage: SleepStage?

    @ObservationIgnored var limits = SelfTestLimits()
    /// The checks to run; nil for all of them (tests pick some).
    @ObservationIgnored var chosenChecks: [SelfTestCheck]?
    @ObservationIgnored weak var station: StationController?
    @ObservationIgnored private let directory: URL?
    @ObservationIgnored private var task: Task<Void, Never>?
    /// What the run under way leaves out, for its report.
    @ObservationIgnored private var leftOut: [SelfTestCheck] = []
    @ObservationIgnored var saved: Saved?
    @ObservationIgnored var metrics: [SelfTestMetric] = []
    /// The settings the test itself asked for last: any others mean the
    /// user has taken the controls.
    @ObservationIgnored var expected: [ReceiverSettings] = []
    @ObservationIgnored var expectedChannel = 0
    /// Set while the test itself works the receiver.
    @ObservationIgnored private var driving = false
    /// End of the ring when the settings last changed: samples count as new
    /// once it has moved.
    @ObservationIgnored private var ringMark: Int?
    /// Where the buffer ended just before a change that only a stream tag
    /// shows (gain, a filter, the input); nil when there was none.
    @ObservationIgnored private var changeMark: Int?
    /// Measurements of this check made again because samples were missing.
    @ObservationIgnored private var retaken = 0
    @ObservationIgnored private var recordingFolder: URL?
    /// Strong signals already found, by input and band.
    @ObservationIgnored private var foundSignals: [String: FoundSignal] = [:]

    /// What the user had set, to put back.
    struct Saved {
        var device: ReceiverDeviceInfo
        var settings: [ReceiverSettings]
        var channel: Int
        var audio: AudioSettings
        var vfoByTuner: [Int: Double]
        var recentBandIDs: [String]
        /// The part of the capture on show, if zoomed in.
        var visible: ClosedRange<Double>?
    }

    /// The test was stopped, and everything is already put back.
    struct Stopped: Error {}
    /// The receiver is gone: no point in going on.
    struct ReceiverLost: Error { var reason: String }
    /// This check failed.
    struct Failed: Error { var reason: String }
    /// This check could not be made.
    struct NotTested: Error { var reason: String }

    /// - Parameter directory: the session folder; reports are kept in its
    ///   Self-Tests folder. Nil keeps none.
    init(directory: URL?) {
        self.directory = directory?.appendingPathComponent("Self-Tests", isDirectory: true)
        showPlan()
    }

    func attach(_ station: StationController) {
        self.station = station
        showUnfinishedReport()
    }

    /// The checks the next run makes.
    public var plan: [SelfTestCheck] { SelfTestCheck.allCases.filter { part.includes($0) && !unticked.contains($0) } }

    /// The next run makes every check of the chosen kind. The 30-minute run
    /// is an extra, so it does not count.
    public var plansAll: Bool { missing(from: plan).isEmpty }

    /// The checks of the chosen kind that `checks` lacks.
    private func missing(from checks: [SelfTestCheck]) -> [SelfTestCheck] {
        SelfTestCheck.allCases.filter { part.includes($0) && $0 != .endurance && !checks.contains($0) }
    }

    public func setTicked(_ check: SelfTestCheck, _ on: Bool) {
        if on { unticked.remove(check) } else { unticked.insert(check) }
    }

    /// Ticks everything again but the 30-minute run, which stays as it is.
    public func tickAll() { unticked.formIntersection([.endurance]) }

    /// One line of the window's list.
    struct Row: Identifiable, Equatable {
        enum Source { case lastRun, earlierRun, none }

        var result: SelfTestResult
        var source: Source
        var id: String { result.id }
    }

    /// Every check of the chosen kind with its newest result, so running one
    /// again leaves the others' results in view.
    var rows: [Row] {
        let current = isRunning || report != nil ? results : []
        return SelfTestCheck.allCases.filter(part.includes).map { check in
            if let result = current.first(where: { $0.check == check }) { return Row(result: result, source: .lastRun) }
            if let result = earlier[check] { return Row(result: result, source: .earlierRun) }
            return Row(result: SelfTestResult(check, .waiting), source: .none)
        }
    }

    /// Moves the last run's results aside for the next one.
    private func keepEarlierResults(receiver: String?) {
        guard let report else { return }
        // Another receiver's results say nothing about this one.
        if report.receiver != receiver {
            earlier = [:]
            return
        }
        for result in report.results {
            // A check that a stopped run did not get to keeps its older result.
            if report.stopped != nil, result.outcome == .notTested, earlier[result.check] != nil { continue }
            earlier[result.check] = result
        }
    }

    /// Lists the checks to come, unless a run's results are on show.
    private func showPlan() {
        guard !isRunning, report == nil else { return }
        results = SelfTestCheck.allCases.filter { part.includes($0) && $0 != .endurance }.map { SelfTestResult($0, .waiting) }
    }

    // MARK: Starting and stopping

    /// Why the test cannot start now, or nil when it can.
    public var unavailableReason: String? {
        guard let station else { return "The station is not ready." }
        if station.fileSource != nil { return "A recording is open. The self-test needs a receiver." }
        guard station.receiver != nil, station.openDevice != nil else { return "Open a receiver first (the Receiver menu)." }
        if station.isRecording || station.isRecordingAudio { return "Stop the recording first." }
        if station.scanStatus.isRunning { return "Stop the scan first." }
        if let run = station.guidedRun, !run.finished { return "Finish or cancel the guided calibration first." }
        if !station.monitorSessions.isEmpty { return "A scheduled session is running." }
        if station.signalCheck.isHunting { return "Stop the birdie hunt first." }
        if station.signalCheck.isRunning { return "Wait for the signal check to finish." }
        return nil
    }

    /// What the live decoders, the chirp finder, HD Radio and the link to
    /// another program show while the test has the receiver. They stay on
    /// and go on by themselves when it ends, so nothing has to be turned off.
    static let pausedText = "Paused while the self-test runs."

    /// Runs the ticked checks.
    public func start() {
        if let chosenChecks { start(chosenChecks, leftOut: []) } else { start(plan, leftOut: missing(from: plan)) }
    }

    /// Runs one check, whatever is ticked.
    public func start(only check: SelfTestCheck) { start([check], leftOut: missing(from: [check])) }

    private func start(_ checks: [SelfTestCheck], leftOut: [SelfTestCheck]) {
        guard !isRunning, !checks.isEmpty, unavailableReason == nil, let station, let device = station.openDevice else { return }
        keepEarlierResults(receiver: station.receiver?.profile.name)
        self.leftOut = leftOut
        let view = station.viewport
        saved = Saved(device: device, settings: station.channelSettings, channel: station.displayedChannel, audio: station.audio,
                      vfoByTuner: station.vfoByTuner, recentBandIDs: station.recentBandIDs,
                      visible: view.zoomFactor > 1.001 ? view.visible : nil)
        // The user's settings are on disk before anything changes, so even a
        // crash in the middle of the test comes back to them.
        station.saveSession()
        expected = station.channelSettings
        expectedChannel = station.displayedChannel
        metrics = []
        foundSignals = [:]
        report = nil
        changes = []
        results = checks.map { SelfTestResult($0, .waiting) }
        startedAt = Date()
        isRunning = true
        station.updateSleepBlocker()
        station.log("Self-test started")
        task = Task { [weak self] in await self?.run(checks) }
    }

    /// The Stop button.
    public func stop() { stop(reason: "Stop Test was pressed.") }

    /// Ends the test and puts the settings back before returning, so
    /// whatever ended it goes on with the user's own settings.
    /// - Parameter closing: the receiver is about to be closed: hand back
    ///   the settings without sending them to it.
    func stop(reason: String, closing: Bool = false) {
        guard isRunning else { return }
        task?.cancel()
        for i in results.indices where results[i].outcome == .waiting || results[i].outcome == .running {
            results[i].outcome = .notTested
            results[i].summary = "The test was stopped first."
        }
        finish(stopped: reason, closing: closing)
    }

    /// The receiver is about to be retuned or restarted: by the test, or by
    /// the user, which ends it.
    func receiverWillChange() {
        guard isRunning, !driving else { return }
        stop(reason: "the receiver was changed by hand.")
    }

    /// The receiver is about to close: by the test, or by the user. (Without
    /// a receiver this is the stall watchdog opening it again.)
    func receiverWillClose() {
        guard isRunning, !driving, sleepStage == nil, station?.receiver != nil else { return }
        stop(reason: "the receiver was closed.", closing: true)
    }

    func drive(_ body: () -> Void) {
        let before = driving
        driving = true
        body()
        driving = before
    }

    private func finish(stopped: String?, closing: Bool = false) {
        guard isRunning, let station else { return }
        endTestRecording()
        putBack(closing: closing)
        isRunning = false
        activity = ""
        prompt = nil
        receiverMayLeave = false
        sleepStage = nil
        task = nil
        station.updateSleepBlocker()
        station.scheduleSave()
        let made = makeReport(stopped: stopped)
        saved = nil
        changes = made.changes(since: earlierReports(like: made))
        report = made
        save(made)
        station.log("Self-test finished: \(made.headline)" + (stopped.map { " (stopped: \($0))" } ?? ""))
    }

    private func putBack(closing: Bool) {
        guard let station, let saved else { return }
        drive {
            if closing {
                station.channelSettings = saved.settings
            } else if station.receiver == nil {
                // The test had it closed, or lost it: one try to reopen it.
                station.open(saved.device, settings: saved.settings)
            } else if station.channelSettings != saved.settings {
                let restart = Self.needsRestart(from: station.channelSettings, to: saved.settings)
                station.channelSettings = saved.settings
                if restart { station.restartReceiver() } else { station.applyReceiverSettings() }
            }
            station.rememberReceiverSettings(saved.settings, channel: saved.channel)
            if saved.settings.indices.contains(saved.channel), station.displayedChannel != saved.channel {
                station.displayedChannel = saved.channel
            }
            // After the tuner, which moves the VFO with it.
            station.vfoByTuner = saved.vfoByTuner
            if station.audio != saved.audio { station.audio = saved.audio }
            station.recentBandIDs = saved.recentBandIDs
            if let visible = saved.visible, !closing, saved.settings.indices.contains(saved.channel) {
                station.showZoom(visible, whenCenteredAt: saved.settings[saved.channel].centerFrequencyHz)
            }
        }
    }

    // MARK: Reports

    private func makeReport(stopped: String?) -> SelfTestReport {
        SelfTestReport(date: startedAt ?? Date(), build: AppVersion.current.text,
                       system: ProcessInfo.processInfo.operatingSystemVersionString,
                       receiver: station?.receiver?.profile.name ?? saved?.device.name ?? "none",
                       seconds: Date().timeIntervalSince(startedAt ?? Date()), results: results, metrics: metrics, stopped: stopped,
                       leftOut: leftOut.isEmpty ? nil : leftOut)
    }

    /// Keeps the results so far, before a step that could crash the app: a
    /// later launch then shows them.
    func saveProgress() {
        var soFar = makeReport(stopped: "the app quit during the test.")
        soFar.isUnfinished = true
        for i in soFar.results.indices {
            switch soFar.results[i].outcome {
            case .running:
                soFar.results[i].outcome = .failed
                soFar.results[i].summary = "The app quit during this step."
            case .waiting:
                soFar.results[i].outcome = .notTested
                soFar.results[i].summary = "The app quit first."
            default: break
            }
        }
        save(soFar)
    }

    /// Shows the report of a run that the app did not survive, once.
    private func showUnfinishedReport() {
        guard report == nil, let directory,
              let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil),
              let newest = files.filter({ $0.pathExtension == "json" }).max(by: { $0.lastPathComponent < $1.lastPathComponent }),
              let data = try? Data(contentsOf: newest), var old = try? JSONDecoder().decode(SelfTestReport.self, from: data),
              old.isUnfinished == true else { return }
        old.isUnfinished = nil
        save(old)
        report = old
        results = old.results
        // The list shows one kind of check: the kind that ran.
        let guided = old.results.filter(\.check.isGuided).count
        part = guided == 0 ? .unattended : guided == old.results.count ? .guided : .both
    }

    private func save(_ report: SelfTestReport) {
        guard let directory else { return }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let name = "self-test_\(EventLog.fileStamp(report.date)).json"
            try encoder.encode(report).write(to: directory.appendingPathComponent(name), options: .atomic)
        } catch {
            station?.log("The self-test report could not be saved: \(error.localizedDescription)")
        }
    }

    /// The newest reports of runs with this receiver model that were not
    /// stopped, newest first, read as they are needed. Runs of one check are
    /// short, so there can be many of them.
    private func savedReports(receiver: String) -> some Sequence<SelfTestReport> & LazySequenceProtocol {
        let files = directory.flatMap { try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil) } ?? []
        let newest = files.filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent > $1.lastPathComponent }
        return newest.prefix(100).lazy.compactMap { url -> SelfTestReport? in
            guard let data = try? Data(contentsOf: url), let old = try? JSONDecoder().decode(SelfTestReport.self, from: data),
                  old.receiver == receiver, old.stopped == nil else { return nil }
            return old
        }
    }

    /// The saved reports back to where every number of `report` has one to be
    /// compared with.
    private func earlierReports(like report: SelfTestReport) -> [SelfTestReport] {
        var wanted = Set(report.metrics.map(\.name))
        var found: [SelfTestReport] = []
        guard !wanted.isEmpty else { return [] }
        for old in savedReports(receiver: report.receiver) {
            let names = Set(old.metrics.map(\.name))
            guard !wanted.isDisjoint(with: names) else { continue }
            wanted.subtract(names)
            found.append(old)
            if wanted.isEmpty { break }
        }
        return found
    }

    /// What the newest runs with this receiver model measured for one number.
    private func earlierValues(of metric: String, runs: Int = 10) -> [Double] {
        savedReports(receiver: station?.receiver?.profile.name ?? "").lazy
            .compactMap { report in report.metrics.first { $0.name == metric }?.value }
            .prefix(runs).map { $0 }
    }

    // MARK: The run

    private func run(_ checks: [SelfTestCheck]) async {
        for (index, check) in checks.enumerated() {
            guard isRunning, !Task.isCancelled else { return }
            results[index].outcome = .running
            activity = check.title
            retaken = 0
            var result: SelfTestResult
            do {
                try await waitForReceiver()
                result = try await perform(check)
                try stillOurs()
            } catch is Stopped {
                return
            } catch let lost as ReceiverLost {
                results[index] = SelfTestResult(check, .failed, lost.reason)
                for later in (index + 1) ..< max(checks.count, index + 1) {
                    results[later] = SelfTestResult(checks[later], .notTested, "The receiver was lost.")
                }
                finish(stopped: "the receiver was lost.")
                return
            } catch let failure as Failed {
                result = SelfTestResult(check, .failed, failure.reason)
            } catch let reason as NotTested {
                result = SelfTestResult(check, .notTested, reason.reason)
            } catch {
                // Cancelled in a sleep: `stop` has already put things back.
                if Task.isCancelled || !isRunning { return }
                result = SelfTestResult(check, .failed, error.localizedDescription)
            }
            endTestRecording()
            if retaken > 0 {
                result.details.append("Samples went missing during \(retaken) \(retaken == 1 ? "measurement" : "measurements"), made again.")
            }
            results[index] = result
        }
        finish(stopped: nil)
    }

    private func perform(_ check: SelfTestCheck) async throws -> SelfTestResult {
        switch check {
        case .streaming: return try await checkStreaming()
        case .dualTuner: return try await checkDualTuner()
        case .inputs: return try await checkInputs()
        case .gain: return try await checkGain()
        case .notches: return try await checkNotches()
        case .tuning: return try await checkTuning()
        case .restarts: return try await checkRestarts()
        case .recording: return try await checkRecording()
        case .frequency: return try await checkFrequency()
        case .display: return try await checkDisplay()
        case .endurance: return try await checkEndurance()
        case .listening: return try await checkListening()
        case .watching: return try await checkWatching()
        case .antenna: return try await checkAntenna()
        case .usb: return try await checkUSB()
        case .sleep: return try await checkSleep()
        }
    }

    // MARK: Working the receiver

    /// The station and its receiver's profile while the test may go on.
    func stillOurs() throws {
        guard isRunning, !Task.isCancelled, let station else { throw Stopped() }
        if receiverMayLeave { return }
        guard station.openDevice != nil else {
            throw ReceiverLost(reason: station.errorMessage ?? "The receiver closed by itself.")
        }
        if station.channelSettings != expected || station.displayedChannel != expectedChannel {
            stop(reason: "the receiver was changed by hand.")
            throw Stopped()
        }
    }

    /// The stall watchdog may be opening the receiver again after a check
    /// that failed: gives it time.
    private func waitForReceiver() async throws {
        let start = ContinuousClock.now
        while try current().receiver == nil {
            guard Self.seconds(since: start) < 30 else { throw ReceiverLost(reason: "The receiver stopped and did not come back.") }
            try await pause(0.2)
        }
    }

    func current() throws -> StationController {
        try stillOurs()
        guard let station else { throw Stopped() }
        return station
    }

    func profile() throws -> ReceiverProfile {
        guard let profile = try current().receiver?.profile else { throw Failed(reason: "The receiver stopped sending samples.") }
        return profile
    }

    /// Sleeps, then makes sure the test still has the receiver.
    func pause(_ seconds: Double) async throws {
        try await Task.sleep(for: .seconds(seconds))
        try stillOurs()
    }

    static func needsRestart(from old: [ReceiverSettings], to new: [ReceiverSettings]) -> Bool {
        guard old.count == new.count else { return true }
        return zip(old, new).contains { $0.sampleRate != $1.sampleRate || $0.modeName != $1.modeName }
    }

    /// Whether a change can't be told from the samples' frequency and rate.
    static func isOnlyTagged(from old: [ReceiverSettings], to new: [ReceiverSettings], channel: Int) -> Bool {
        guard !needsRestart(from: old, to: new), old.indices.contains(channel), new.indices.contains(channel) else { return false }
        let a = old[channel], b = new[channel]
        return a.gain != b.gain || a.inputName != b.inputName || (a.driverOptions ?? [:]) != (b.driverOptions ?? [:])
    }

    /// Whether samples from after a change of gain, filter or input are in
    /// the buffer. When the computer is busy, samples from before it can
    /// still be arriving. A driver that doesn't tag a change is given
    /// `limits.tagSeconds`.
    private func hasArrived(after mark: Int, in station: StationController) -> Bool {
        guard let ring = station.capture.ring(channel: expectedChannel) else { return false }
        let end = ring.indexRange.upperBound
        // Counting that started over means a new stream.
        guard end >= mark else { return true }
        return ring.tags(in: mark ..< end).contains {
            switch $0.kind {
            case .settingsChanged, .input, .streamStart: return true
            default: return false
            }
        }
    }

    /// Settings for a check: only what is given here, so the bias-T, antenna
    /// power, the RF amplifier and every notch are off.
    static func settings(profile: ReceiverProfile, input: ReceiverInput?, center: Double, rate: Double? = nil) -> ReceiverSettings {
        let mode = profile.operatingModes.first { $0.channels == 1 } ?? profile.operatingModes.first
        return ReceiverSettings(sampleRate: rate ?? rates(profile).first ?? 2e6, centerFrequencyHz: center, inputName: input?.name,
                                modeName: mode?.name, gain: .fixed(dB: workingGain(profile)))
    }

    /// The driver options that put power on an antenna connector or could
    /// harm the front end. The self-test never turns them on.
    static let forbiddenOptions: Set<String> = [SDRplayConfiguration.Option.biasT, HackRFConfiguration.Option.antennaPower,
                                                HackRFConfiguration.Option.amp]

    /// A gain with room to turn it down 20 dB more.
    static func workingGain(_ profile: ReceiverProfile) -> Double {
        guard let range = profile.gainControl.manualGainRangeDB else { return 0 }
        if profile.gainIsReduction { return max(range.maximum - 23, range.minimum) }
        return min(range.minimum + 32, range.maximum)
    }

    /// Sample rates worth trying in the one-tuner mode, lowest first.
    static func rates(_ profile: ReceiverProfile) -> [Double] {
        guard let mode = profile.operatingModes.first(where: { $0.channels == 1 }) ?? profile.operatingModes.first else { return [] }
        if case .discrete(let rates) = mode.sampleRates { return rates.sorted() }
        return [2e6, 6e6, 10e6, 20e6].filter { mode.sampleRates.supports($0) }
    }

    func apply(_ settings: [ReceiverSettings], channel: Int = 0) throws {
        let station = try current()
        precondition(settings.allSatisfy { ($0.driverOptions ?? [:]).keys.allSatisfy { !Self.forbiddenOptions.contains($0) } })
        guard station.receiver != nil else { throw Failed(reason: "The receiver stopped sending samples.") }
        let old = station.channelSettings, before = station.capture.sampleRange(channel: channel)?.upperBound
        drive {
            let restart = Self.needsRestart(from: station.channelSettings, to: settings)
            station.channelSettings = settings
            if station.displayedChannel != channel { station.displayedChannel = channel }
            if restart { station.restartReceiver() } else { station.applyReceiverSettings() }
        }
        noteSettings(station)
        changeMark = Self.isOnlyTagged(from: old, to: settings, channel: channel) ? before : nil
        guard station.channelSettings == settings else {
            throw Failed(reason: "The receiver refused a setting: \(station.errorMessage ?? "no reason given")")
        }
    }

    func noteSettings(_ station: StationController) {
        expected = station.channelSettings
        expectedChannel = station.displayedChannel
        ringMark = station.capture.sampleRange(channel: expectedChannel)?.upperBound
    }

    /// Waits for samples taken with the settings applied last. Returns how
    /// long they took to come.
    @discardableResult
    func settle() async throws -> Double {
        let station = try current()
        let wanted = expected[expectedChannel]
        let start = ContinuousClock.now
        while true {
            try await pause(0.02)
            if let range = station.capture.sampleRange(channel: expectedChannel), range.upperBound != ringMark,
               let newest = station.capture.slice(channel: expectedChannel, range: max(range.lowerBound, range.upperBound - 64) ..< range.upperBound),
               newest.sampleRate == wanted.sampleRate, abs((newest.centerFrequency ?? 0) - wanted.centerFrequencyHz) < 1,
               changeMark.map({ hasArrived(after: $0, in: station) || Self.seconds(since: start) > limits.tagSeconds }) ?? true {
                break
            }
            guard Self.seconds(since: start) < limits.startTimeout else {
                throw Failed(reason: String(format: "No samples within %.0f s of a change.", limits.startTimeout))
            }
        }
        changeMark = nil
        let took = Self.seconds(since: start)
        try await pause(limits.settleSeconds)
        return took
    }

    static func seconds(since start: ContinuousClock.Instant) -> Double {
        (ContinuousClock.now - start) / .seconds(1)
    }

    /// The next `seconds` of samples, without a gap. The buffer fills
    /// samples that were lost with zeros: measured, those would read as
    /// silence far below any real noise.
    private func collect(_ seconds: Double, channel: Int? = nil) async throws -> RollingIQBuffer.Slice {
        for _ in 0 ..< limits.collectTries {
            let slice = try await collectOnce(seconds, channel: channel)
            if slice.missingSamples == 0 { return slice }
            retaken += 1
        }
        throw Failed(reason: "Samples kept going missing, so nothing could be measured.")
    }

    private func collectOnce(_ seconds: Double, channel: Int?) async throws -> RollingIQBuffer.Slice {
        let station = try current()
        let channel = channel ?? expectedChannel
        let capture = station.capture
        let rate = expected[channel].sampleRate
        guard let first = capture.sampleRange(channel: channel)?.upperBound else { throw Failed(reason: "No samples are arriving.") }
        let wanted = first ..< first + max(Int(seconds * rate), 1)
        let start = ContinuousClock.now
        while (capture.sampleRange(channel: channel)?.upperBound ?? 0) < wanted.upperBound {
            guard Self.seconds(since: start) < 4 * seconds + limits.startTimeout else { throw Failed(reason: "Samples stopped arriving.") }
            try await pause(0.02)
        }
        let slice = await Task.detached(priority: .userInitiated) { capture.slice(channel: channel, range: wanted) }.value
        try stillOurs()
        guard let slice, slice.samples.count > 2 else { throw Failed(reason: "The samples could not be read back.") }
        return slice
    }

    func spectrum(channel: Int? = nil) async throws -> SelfTestSpectrum {
        let slice = try await collect(limits.levelSeconds, channel: channel)
        let made = await Task.detached(priority: .userInitiated) { SelfTestSpectrum(slice) }.value
        try stillOurs()
        guard let made else { throw Failed(reason: "Too few samples for a spectrum.") }
        return made
    }

    private var isOverloaded: Bool {
        (station?.receiver as? any OverloadReporting)?.overloadedChannels.contains(expectedChannel) ?? false
    }

    /// Lowers the receiver's sensitivity a step after an overload. Returns
    /// the dB taken away, or nil at the end of the range.
    static func desensitize(_ settings: inout ReceiverSettings, profile: ReceiverProfile) -> Double? {
        if profile.id == ReceiverProfile.rspduo.id {
            let hiZ = settings.inputName?.contains("Hi-Z") == true
            let steps = RSPduoGainSteps.gainReductionDB(atHz: settings.centerFrequencyHz, hiZ: hiZ)
            var state = Int(settings.driverOptions?[SDRplayConfiguration.Option.lnaState] ?? 0)
            let before = steps.indices.contains(state) ? steps[state] : 0
            // Two states at a time (about 12 dB): few tries on a strong band.
            state = min(state + 2, steps.count - 1)
            guard steps[state] > before else { return nil }
            settings.driverOptions = (settings.driverOptions ?? [:]).merging([SDRplayConfiguration.Option.lnaState: Double(state)]) { $1 }
            return steps[state] - before
        }
        guard case .fixed(let gain) = settings.gain, let range = profile.gainControl.manualGainRangeDB else { return nil }
        let next = profile.gainIsReduction ? min(gain + 10, range.maximum) : max(gain - 10, range.minimum)
        guard next != gain else { return nil }
        settings.gain = .fixed(dB: next)
        return abs(next - gain)
    }

    // MARK: Finding something to measure

    /// A strong signal to measure on, and the settings that hear it.
    struct FoundSignal {
        var settings: ReceiverSettings
        var frequency: Double
        var width: Double
        /// The quietest noise met while looking, in the same width.
        var noiseDB: Double
    }

    /// Looks through `low ... high` for the strongest signal `width` wide.
    func findSignal(from low: Double, to high: Double, width: Double, input: ReceiverInput?,
                            profile: ReceiverProfile) async throws -> FoundSignal? {
        let key = "\(input?.name ?? "") \(low) \(high)"
        if let found = foundSignals[key] { return found }
        let rate = Self.rates(profile).first ?? 2e6
        var settings = Self.settings(profile: profile, input: input, center: low)
        let clean = 0.7 * rate
        var centers: [Double] = [(low + high) / 2]
        if high - low > clean { centers = Array(stride(from: low + clean / 2, to: high, by: clean)) }
        // Levels are compared as they would be at the first sensitivity.
        var removed = 0.0
        var noise = Double.infinity
        var best: (center: Double, frequency: Double, levelDB: Double)?
        for center in centers {
            settings.centerFrequencyHz = max(center, rate / 2)
            var spectrum: SelfTestSpectrum
            while true {
                try apply([settings])
                try await settle()
                spectrum = try await self.spectrum()
                guard isOverloaded else { break }
                guard let step = Self.desensitize(&settings, profile: profile) else { return nil }
                removed += step
            }
            noise = min(noise, spectrum.noiseDB(width: width) + removed)
            guard let peak = spectrum.strongest(from: low, to: high, width: width) else { continue }
            if peak.levelDB + removed > (best?.levelDB ?? -.infinity) {
                best = (settings.centerFrequencyHz, peak.frequency, peak.levelDB + removed)
            }
            if peak.levelDB + removed - noise > 50 { break }
        }
        guard let best else { return nil }
        // Measured clear of the receiver's own spike at its center.
        let clear = abs(best.frequency - best.center) > width / 2 + 2 * SelfTestSpectrum.spikeHz
        settings.centerFrequencyHz = clear ? best.center : max(best.frequency + 0.15 * rate, rate / 2)
        let found = FoundSignal(settings: settings, frequency: best.frequency, width: width, noiseDB: noise - removed)
        foundSignals[key] = found
        return found
    }

    func level(of signal: FoundSignal, with settings: ReceiverSettings) async throws -> SelfTestJudge.Level {
        try apply([settings])
        try await settle()
        let spectrum = try await spectrum()
        return SelfTestJudge.Level(levelDB: spectrum.levelDB(at: signal.frequency, width: signal.width),
                                   noiseDB: spectrum.noiseDB(width: signal.width))
    }

    private var isSimulated: Bool { station?.openDevice?.driverName == SimulatedReceiverDriver().name }

    /// Where an input is tried: the FM band if it reaches it, else 10 MHz.
    static func testCenter(_ input: ReceiverInput?) -> Double {
        guard let input else { return 10e6 }
        if input.range.contains(100e6) { return 100e6 }
        if input.range.contains(10e6) { return 10e6 }
        return (input.range.lowerHz + input.range.upperHz) / 2
    }

    // MARK: Streaming

    /// Measures one stream's rate and losses for a few seconds.
    private func measureRate(channels: [Int]) async throws -> [(channel: Int, rate: Double)] {
        let station = try current()
        try await settle()
        station.capture.resetDropCount()
        let start = ContinuousClock.now
        var newest = channels.map { station.capture.sampleRange(channel: $0)?.upperBound ?? 0 }
        var arrivals: [[(seconds: Double, samples: Int)]] = channels.map { _ in [] }
        while true {
            try await pause(0.005)
            let now = Self.seconds(since: start)
            for i in channels.indices {
                let end = station.capture.sampleRange(channel: channels[i])?.upperBound ?? 0
                guard end != newest[i] else { continue }
                newest[i] = end
                arrivals[i].append((now, end))
            }
            // A slow machine gets longer, to see a few batches at least.
            let enough = arrivals.allSatisfy { $0.count >= 4 }
            if now >= limits.streamSeconds, enough || now >= limits.streamSeconds + limits.startTimeout { break }
        }
        return channels.indices.map { (channels[$0], SelfTestJudge.sampleRate(arrivals[$0])) }
    }

    private func checkStreaming() async throws -> SelfTestResult {
        let profile = try profile()
        var rates = Self.rates(profile)
        guard !rates.isEmpty else { throw NotTested(reason: "The receiver's sample rates are not known.") }
        var details: [String] = []
        if isSimulated { rates = [rates[0]] }
        var failures = 0
        for rate in rates {
            activity = String(format: "Streaming at %g MS/s", rate / 1e6)
            let input = profile.inputs.first
            try apply([Self.settings(profile: profile, input: input, center: Self.testCenter(input), rate: rate)])
            guard let measured = try await measureRate(channels: [0]).first else { continue }
            let verdict = SelfTestJudge.rate(measured: measured.rate, wanted: rate, dropped: try current().capture.status().dropped,
                                             limits: limits)
            details.append(verdict.text)
            if !verdict.ok { failures += 1 }
        }
        if isSimulated { details.append("Only the lowest rate is tried on the simulated receiver.") }
        let tried: String = rates.map { String(format: "%g", $0 / 1e6) }.joined(separator: ", ")
        if failures > 0 { return SelfTestResult(.streaming, .failed, "\(failures) of \(rates.count) rates went wrong.", details: details) }
        return SelfTestResult(.streaming, .passed, "Right rate and no samples lost at \(tried) MS/s.", details: details)
    }

    private func checkDualTuner() async throws -> SelfTestResult {
        let profile = try profile()
        guard let mode = profile.operatingModes.first(where: { $0.channels == 2 }), profile.inputs.count >= 2,
              let first = profile.inputs.first, let last = profile.inputs.last else {
            throw NotTested(reason: "This receiver has one tuner.")
        }
        let rate = mode.sampleRates.maximum
        var one = Self.settings(profile: profile, input: first, center: Self.testCenter(first), rate: rate)
        one.modeName = mode.name
        var two = one
        two.inputName = last.name
        two.centerFrequencyHz = last.range.contains(10e6) ? 10e6 : Self.testCenter(last)
        try apply([one, two])
        let measured = try await measureRate(channels: [0, 1])
        let station = try current()
        let dropped = station.capture.status().dropped
        var details: [String] = []
        var ok = true
        for item in measured {
            let verdict = SelfTestJudge.rate(measured: item.rate, wanted: rate, dropped: dropped, limits: limits)
            details.append("Tuner \(item.channel + 1), " + verdict.text)
            ok = ok && verdict.ok
            let slice = try await collect(0.05, channel: item.channel)
            if abs((slice.centerFrequency ?? 0) - expected[item.channel].centerFrequencyHz) > 1 {
                details.append("Tuner \(item.channel + 1) is not on the frequency it was given.")
                ok = false
            }
        }
        return SelfTestResult(.dualTuner, ok ? .passed : .failed,
                              ok ? "Both tuners streamed at once with no samples lost." : "One of the tuners went wrong.", details: details)
    }

    private func checkInputs() async throws -> SelfTestResult {
        let profile = try profile()
        guard !profile.inputs.isEmpty else { throw NotTested(reason: "The receiver's inputs are not known.") }
        var details: [String] = []
        var failures = 0
        for input in profile.inputs {
            activity = "Input \(input.name)"
            try apply([Self.settings(profile: profile, input: input, center: Self.testCenter(input))])
            do {
                try await settle()
                let slice = try await collect(limits.levelSeconds)
                let first = (slice.samples[0], slice.samples[1])
                let flat = stride(from: 0, to: slice.samples.count - 1, by: 2)
                    .allSatisfy { slice.samples[$0] == first.0 && slice.samples[$0 + 1] == first.1 }
                guard !flat, let spectrum = SelfTestSpectrum(slice) else {
                    failures += 1
                    details.append("\(input.name): silent (every sample is the same)")
                    continue
                }
                let noise = spectrum.noiseDB(width: 1_000)
                details.append(String(format: "%@: noise %.0f dBFS in 1 kHz%@", input.name, noise, isOverloaded ? ", overloaded" : ""))
                metrics.append(SelfTestMetric("Noise on \(input.name)", noise, unit: "dB", notable: 10))
            } catch let failure as Failed {
                failures += 1
                details.append("\(input.name): \(failure.reason)")
            }
        }
        let count = profile.inputs.count
        return SelfTestResult(.inputs, failures == 0 ? .passed : .failed,
                              failures == 0 ? "All \(count) inputs gave samples." : "\(failures) of \(count) inputs went wrong.",
                              details: details)
    }

    // MARK: Gain and notches

    private func checkGain() async throws -> SelfTestResult {
        let profile = try profile()
        guard let range = profile.gainControl.manualGainRangeDB, range.maximum - range.minimum >= 25 else {
            throw NotTested(reason: "This receiver has no manual gain to check.")
        }
        activity = "Looking for a steady signal"
        // FM stations send at constant power; a shortwave carrier fades.
        let input = profile.inputs.first { $0.range.contains(108e6) } ?? profile.inputs.first
        let fm = input?.range.contains(108e6) ?? false
        let found = fm ? try await findSignal(from: 88e6, to: 108e6, width: 200e3, input: input, profile: profile)
            : try await findSignal(from: 9.4e6, to: 10.1e6, width: 10e3, input: input, profile: profile)
        guard let signal = found else { throw NotTested(reason: "The band used is too strong at every setting.") }
        guard case .fixed(let start) = signal.settings.gain else { throw NotTested(reason: "The gain is automatic.") }
        activity = "Stepping the gain"
        let first = try await level(of: signal, with: signal.settings)
        guard first.aboveNoiseDB >= limits.gainSignalDB else {
            throw NotTested(reason: String(format: "No signal strong enough: the best was %.0f dB above the noise, and %.0f is needed. "
                + "Is an antenna connected?", max(first.aboveNoiseDB, 0), limits.gainSignalDB))
        }
        var steps: [SelfTestJudge.GainStep] = []
        var details = [String(format: "The signal used was %.0f dB above the noise.", first.aboveNoiseDB)]
        for wanted in [-10.0, -20.0] {
            var settings = signal.settings
            settings.gain = .fixed(dB: profile.gainIsReduction ? start - wanted : start + wanted)
            let now = try await level(of: signal, with: settings)
            if let step = SelfTestJudge.gainStep(wantedDB: wanted, from: first, to: now, limits: limits) {
                steps.append(step)
            } else {
                details.append(String(format: "At %.0f dB the signal was too deep in the noise to measure.", wanted))
            }
        }
        let again = try await level(of: signal, with: signal.settings)
        let verdict = SelfTestJudge.gain(steps, returnErrorDB: again.signalDB - first.signalDB, limits: limits)
        return SelfTestResult(.gain, verdict.outcome, verdict.text, details: details)
    }

    /// The parts of a filter worth checking: the deepest stopband of each
    /// band it covers, leaving out slight dips at its edges.
    static func testBands(of filter: ReceiverFilter) -> [Stopband] {
        var bands: [Stopband] = []
        for band in filter.stopbands.sorted(by: { $0.rejectionDB > $1.rejectionDB }) where band.rejectionDB >= 15 {
            let overlaps = bands.contains { $0.range.lowerHz < band.range.upperHz && $0.range.upperHz > band.range.lowerHz }
            if !overlaps { bands.append(band) }
        }
        return bands
    }

    private func checkNotches() async throws -> SelfTestResult {
        let profile = try profile()
        guard let filters = profile.switchableFilters, !filters.isEmpty else {
            throw NotTested(reason: "This receiver has no notch filters.")
        }
        var details: [String] = []
        var outcomes: [SelfTestOutcome] = []
        for filter in filters {
            let input = profile.inputs.first { filter.applies(toInput: $0.name) }
            for band in Self.testBands(of: filter) {
                let name = "\(band.label ?? filter.name) notch, \(input?.name ?? "input")"
                activity = name
                let width: Double = band.range.lowerHz > 30e6 ? 200e3 : 10e3
                guard let signal = try await findSignal(from: band.range.lowerHz, to: band.range.upperHz, width: width, input: input,
                                                        profile: profile) else {
                    details.append("\(name): the band is too strong at every setting")
                    outcomes.append(.notTested)
                    continue
                }
                var on = signal.settings
                on.driverOptions = (on.driverOptions ?? [:]).merging([filter.driverOption: 1]) { $1 }
                let before = try await level(of: signal, with: signal.settings)
                let with = try await level(of: signal, with: on)
                let after = try await level(of: signal, with: signal.settings)
                let verdict = SelfTestJudge.notch(offDB: before.levelDB, onDB: with.levelDB, againDB: after.levelDB,
                                                  noiseDB: min(signal.noiseDB, before.noiseDB), sunk: with.levelDB <= with.noiseDB + 6,
                                                  rejectionDB: band.rejectionDB, limits: limits)
                details.append("\(name): \(verdict.text)")
                outcomes.append(verdict.outcome)
            }
        }
        let good = outcomes.filter { $0 == .passed }.count, bad = outcomes.filter { $0 == .failed }.count
        let left = outcomes.count - good - bad
        if bad > 0 { return SelfTestResult(.notches, .failed, "\(bad) of \(outcomes.count) notches did too little.", details: details) }
        guard good > 0 else {
            return SelfTestResult(.notches, .notTested, "No signal was strong enough to see a notch work.", details: details)
        }
        let rest = left > 0 ? " \(left) could not be checked." : ""
        return SelfTestResult(.notches, .passed, "\(good) of \(outcomes.count) notches work.\(rest)", details: details)
    }

    // MARK: Tuning

    /// Turns Listen on without a sound: the audio is made but not played.
    func listenSilently(_ station: StationController) {
        drive {
            station.audio.output = .fileOnly
            station.audio.demod.squelchDB = nil
            // A digital mode is silent, and its filter is fixed.
            station.setListenMode(.analog(station.audio.demod.mode))
            station.setAudioEnabled(true)
        }
    }

    /// Bands to jump between: from both ends of the list in turn, so the
    /// jumps are large. Private bands are left alone.
    static func jumpBands(count: Int, input: ReceiverInput?, rate: Double, policy: PrivacyPolicy) -> [BandPreset] {
        let usable = BandPlan.presets.filter { band in
            let center = BandPlan.tuningCenter(for: band, usableWidth: 0.8 * rate, captureWidth: rate)
            let low = center - rate / 2, high = center + rate / 2
            guard input?.range.contains(center) ?? true, input?.range.contains(high) ?? true else { return false }
            return !policy.blockedBands.contains { $0.overlaps(low, high) }
        }
        guard count > 0, !usable.isEmpty else { return [] }
        let picked = (0 ..< min(count, usable.count)).map { usable[$0 * usable.count / min(count, usable.count)] }
        var order: [BandPreset] = []
        var low = 0, high = picked.count - 1
        while low <= high {
            order.append(picked[low])
            if low < high { order.append(picked[high]) }
            low += 1
            high -= 1
        }
        return order
    }

    private func checkTuning() async throws -> SelfTestResult {
        let profile = try profile()
        let station = try current()
        let input = profile.inputs.max { $0.range.upperHz < $1.range.upperHz }
        let home = Self.testCenter(input)
        let base = Self.settings(profile: profile, input: input, center: home)
        try apply([base])
        try await settle()
        listenSilently(station)
        var problems: [String] = []
        var slowest = 0.0
        var moves = 0

        func arrive(_ name: String) async throws {
            moves += 1
            noteSettings(station)
            if let refusal = station.errorMessage {
                problems.append("\(name): \(refusal)")
                return
            }
            let target = expected[expectedChannel].centerFrequencyHz
            let start = ContinuousClock.now
            var heard: Int?
            while true {
                try await pause(0.02)
                let shown = station.captureCenter.map { abs($0 - target) < 1 } ?? false
                if shown && station.linesSinceReset >= 2 {
                    // Sound made after the new tuning reached the screen.
                    let audible = station.audioTotals.audible
                    if let heard, audible >= heard + 480 { break }
                    if heard == nil { heard = audible }
                }
                if Self.seconds(since: start) > limits.startTimeout {
                    problems.append("\(name): " + (heard == nil ? "the waterfall did not follow" : "the sound stopped"))
                    return
                }
            }
            slowest = max(slowest, Self.seconds(since: start))
        }

        for band in Self.jumpBands(count: limits.bandJumps, input: input, rate: base.sampleRate, policy: station.privacyPolicy) {
            activity = "Tuning to \(band.name)"
            drive { station.tune(toBand: band) }
            try await arrive(band.name)
            if problems.count >= 3 { break }
        }
        if problems.isEmpty {
            try apply([base])
            drive { station.setVFO(home) }
            try await settle()
            for step in 0 ..< limits.bandSteps {
                activity = "Stepping one bandwidth at a time"
                drive { station.stepBand(step < (limits.bandSteps + 1) / 2 ? 1 : -1) }
                try await arrive("Step \(step + 1)")
                if problems.count >= 3 { break }
            }
        }
        if problems.isEmpty {
            // A frequency typed in, far outside the old span: nothing here
            // moves the VFO, so Listen has to follow by itself.
            for band in Self.jumpBands(count: limits.plainRetunes, input: input, rate: base.sampleRate, policy: station.privacyPolicy) {
                let center = BandPlan.tuningCenter(for: band, usableWidth: 0.8 * base.sampleRate, captureWidth: base.sampleRate)
                activity = String(format: "Retuning to %.3f MHz", center / 1e6)
                drive { station.tune(to: center) }
                try await arrive(String(format: "Retune to %.3f MHz", center / 1e6))
                if problems.count >= 3 { break }
            }
        }
        drive { station.setAudioEnabled(false) }
        guard problems.isEmpty else {
            return SelfTestResult(.tuning, .failed, "\(problems.count) of \(moves) moves went wrong.", details: problems)
        }
        metrics.append(SelfTestMetric("The slowest retune", slowest, unit: "s", notable: 1))
        return SelfTestResult(.tuning, .passed, String(format: "%d moves, waterfall and sound back within %.1f s each time.", moves, slowest))
    }

    // MARK: Stop and start

    private func checkRestarts() async throws -> SelfTestResult {
        let profile = try profile()
        let station = try current()
        guard let device = station.openDevice, let saved else { throw Stopped() }
        let input = profile.inputs.first
        let settings = [Self.settings(profile: profile, input: input, center: Self.testCenter(input))]
        try apply(settings)
        try await settle()
        var slowest = 0.0
        for round in 0 ..< limits.restarts {
            activity = "Restart \(round + 1) of \(limits.restarts)"
            let start = ContinuousClock.now
            drive {
                if round % 2 == 0 {
                    station.restartReceiver()
                } else {
                    station.close()
                    station.open(device, settings: settings)
                    // Opening forgets the last settings used; the user's must
                    // be there if the app quits now.
                    station.rememberReceiverSettings(saved.settings, channel: saved.channel)
                }
            }
            guard station.receiver != nil else {
                throw ReceiverLost(reason: "The receiver did not open again on try \(round + 1): \(station.errorMessage ?? "no reason given")")
            }
            expected = station.channelSettings
            expectedChannel = station.displayedChannel
            // A closed receiver leaves an empty buffer; a restarted one the
            // samples from before.
            ringMark = station.capture.sampleRange(channel: expectedChannel)?.upperBound
            do {
                try await settle()
            } catch let failure as Failed {
                throw Failed(reason: "Start \(round + 1) of \(limits.restarts): \(failure.reason)")
            }
            slowest = max(slowest, Self.seconds(since: start) - limits.settleSeconds)
        }
        metrics.append(SelfTestMetric("The slowest start", slowest, unit: "s", notable: 1.5))
        return SelfTestResult(.restarts, .passed, String(format: "Started again %d times out of %d, the slowest in %.1f s.",
                                                         limits.restarts, limits.restarts, slowest))
    }

    // MARK: Recording

    /// Stops the test's own recording and deletes it, if there is one.
    private func endTestRecording() {
        guard let folder = recordingFolder else { return }
        recordingFolder = nil
        try? station?.capture.stopRecording()
        try? FileManager.default.removeItem(at: folder)
    }

    /// The input for shortwave: the user's own if it reaches it, first.
    private func shortwaveInputs(_ profile: ReceiverProfile) -> [ReceiverInput] {
        let own = saved.flatMap { saved in saved.settings.indices.contains(saved.channel) ? saved.settings[saved.channel].inputName : nil }
        let reach = profile.inputs.filter { $0.range.contains(10e6) }
        return reach.filter { $0.name == own } + reach.filter { $0.name != own }
    }

    private func checkRecording() async throws -> SelfTestResult {
        let profile = try profile()
        let station = try current()
        let input = shortwaveInputs(profile).first ?? profile.inputs.first
        try apply([Self.settings(profile: profile, input: input, center: input?.range.contains(10e6) ?? true ? 10e6 : Self.testCenter(input))])
        try await settle()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("self-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        recordingFolder = folder
        let base = folder.appendingPathComponent("test")
        let capture = station.capture
        capture.resetDropCount()
        var context = RecordingContext(receiver: profile, settings: expected[0])
        context.policy = station.privacyPolicy
        try capture.startRecording(baseURL: base, context: context, channel: 0, fromBufferSeconds: nil)
        let live = try await collect(limits.recordingSeconds)
        if let problem = capture.status().recorderProblem { throw Failed(reason: problem) }
        try capture.stopRecording()
        let lost = capture.status().dropped
        let outcome = await Task.detached(priority: .userInitiated) { Self.compare(recording: base, with: live) }.value
        try stillOurs()
        if lost > 0 { throw Failed(reason: "\(lost) samples were lost while recording.") }
        return SelfTestResult(.recording, outcome.ok ? .passed : .failed, outcome.text)
    }

    /// Reads a recording back and compares it with the samples received
    /// while it was made.
    nonisolated static func compare(recording base: URL, with live: RollingIQBuffer.Slice) -> (ok: Bool, text: String) {
        do {
            let recording = try SigMFRecording(url: URL(fileURLWithPath: base.path + ".sigmf-meta"))
            let count = live.samples.count / 2
            guard recording.sampleRate == live.sampleRate else { return (false, "The file has the wrong sample rate.") }
            guard recording.sampleCount >= count * 9 / 10 else {
                return (false, "The file holds \(recording.sampleCount) samples of the \(count) received.")
            }
            let raw = try SigMFSampleReader(recording: recording).readRaw(at: 0, count: recording.sampleCount)
            let samples = try SampleConverter.complexFloats(from: raw, datatype: recording.datatype)
            guard let old = SelfTestSpectrum(live),
                  let new = SelfTestSpectrum(samples: samples, centerHz: live.centerFrequency ?? 0, sampleRate: recording.sampleRate) else {
                return (false, "The file is too short to compare.")
            }
            let width = 1_000.0
            let noise = new.noiseDB(width: width) - old.noiseDB(width: width)
            let half = live.sampleRate / 2
            guard let a = old.strongest(from: old.centerHz - half, to: old.centerHz + half, width: width) else {
                return (false, "Nothing to compare.")
            }
            let peak = new.levelDB(at: a.frequency, width: width) - a.levelDB
            let text = String(format: "%.1f s written and read back: noise within %.1f dB, strongest signal within %.1f dB.",
                              Double(recording.sampleCount) / recording.sampleRate, abs(noise), abs(peak))
            // The two cover nearly, not exactly, the same moments: a keyed
            // or fading signal may differ a little.
            return (abs(noise) <= 1 && abs(peak) <= 3, text)
        } catch {
            return (false, "The file could not be read back: \(error.localizedDescription)")
        }
    }

    // MARK: Frequency

    private func checkFrequency() async throws -> SelfTestResult {
        let profile = try profile()
        let station = try current()
        let inputs = shortwaveInputs(profile)
        guard !inputs.isEmpty else { throw NotTested(reason: "This receiver does not reach the standard-frequency stations.") }
        let reference = station.activeProfile?.effectiveFrequencyReference ?? profile.effectiveFrequencyReference
        var carriers: [Double] = []
        for hertz in [10e6, 5e6, 15e6] + KnownReferenceSignal.standards.map(\.frequencyHz) where !carriers.contains(hertz) {
            carriers.append(hertz)
        }
        let caution = "A frequency standard running near the receiver can look the same as the station."
        let earlier = earlierValues(of: Self.frequencyMetric)
        var heard: [SelfTestJudge.Carrier] = []
        var inputName = ""
        func verdict() -> (outcome: SelfTestOutcome, text: String, details: [String]) {
            SelfTestJudge.frequency(heard, correctionPPM: reference.offsetPPM, ratedPPM: reference.ratedAccuracyPPM,
                                    earlierPPM: earlier)
        }
        stations: for input in inputs {
            for carrier in carriers where !heard.contains(where: { $0.hertz == carrier }) {
                activity = String(format: "Looking for a time station at %g MHz", carrier / 1e6)
                // Off to one side, clear of the receiver's own center spike.
                try apply([Self.settings(profile: profile, input: input, center: carrier - 150e3)])
                try await settle()
                let search = max(200, 4e-6 * reference.ratedAccuracyPPM * carrier)
                guard try await carrierOffset(carrier, seconds: min(0.6, limits.carrierSeconds), searchHz: search) != nil else { continue }
                activity = String(format: "Measuring %g MHz", carrier / 1e6)
                guard let found = try await carrierOffset(carrier, seconds: limits.carrierSeconds, searchHz: search) else { continue }
                heard.append(SelfTestJudge.Carrier(hertz: carrier, offsetHz: found.offsetHz, othersHz: found.othersHz))
                inputName = input.name
                if heard.count == 1, verdict().outcome == .passed { break stations }
                // Outside the limit. An error of the clock stays the same
                // wherever the receiver is tuned, and every station has it:
                // measure this one from two other centers, then find a second
                // and do the same.
                for (index, shift) in [170e3, -230e3].enumerated() {
                    activity = String(format: "Measuring %g MHz again, %d of 2", carrier / 1e6, index + 1)
                    try apply([Self.settings(profile: profile, input: input, center: carrier + shift)])
                    try await settle()
                    if let again = try await carrierOffset(carrier, seconds: limits.carrierSeconds, searchHz: search) {
                        let last = heard.count - 1
                        heard[last].retunedOffsetsHz.append(again.offsetHz)
                        let known = heard[last].othersHz
                        heard[last].othersHz += again.othersHz.filter { new in
                            !known.contains { abs($0 - new) <= SelfTestJudge.sameReadingHz(carrier) }
                        }
                    }
                }
                if heard.count > 1 { break stations }
                if verdict().outcome == .passed { break stations }
            }
        }
        guard let first = heard.first else {
            throw NotTested(reason: "No standard-frequency station was strong enough now. Try another time of day.")
        }
        if let agreed = first.agreedOffsetHz {
            metrics.append(SelfTestMetric(Self.frequencyMetric, agreed / first.hertz * 1e6, unit: "ppm", notable: 0.2))
        }
        let final = verdict()
        return SelfTestResult(.frequency, final.outcome, final.text, details: final.details + ["Input: \(inputName)", caution])
    }

    private static let frequencyMetric = "The frequency error"

    /// Where the strongest carrier near `hertz` appears, relative to where
    /// the station belongs.
    struct CarrierReading: Equatable, Sendable {
        var offsetHz: Double
        /// Others within `nearHz` of it and not much weaker, strongest first.
        var othersHz: [Double] = []

        /// Clear of the time code that WWV sends 100 Hz from its carrier.
        static let nearHz = 30.0
        /// Further below the strongest, dB, one can't be mistaken for it.
        static let rangeDB = 20.0
    }

    /// Nil when no carrier stands clear of the noise.
    private func carrierOffset(_ hertz: Double, seconds: Double, searchHz: Double) async throws -> CarrierReading? {
        let station = try current()
        let reach = 0.8 * station.capture.bufferReach(sampleRate: expected[0].sampleRate)
        let slice = try await collect(min(seconds, reach))
        let offset = await Task.detached(priority: .userInitiated) { Self.carrierOffset(hertz, in: slice, searchHz: searchHz) }.value
        try stillOurs()
        return offset
    }

    nonisolated static func carrierOffset(_ hertz: Double, in slice: RollingIQBuffer.Slice, searchHz: Double) -> CarrierReading? {
        let tap = ChannelTap(centerFrequency: hertz, bandwidth: 4 * searchHz, minimumRate: 5 * searchHz)
        let block = IQBlock(samples: slice.samples, sampleRate: slice.sampleRate, centerFrequency: slice.centerFrequency, startIndex: 0)
        guard let narrow = tap.process(block) else { return nil }
        // The filter's start-up is left out.
        let skip = min(narrow.count / 20, 2_000)
        let samples = Array(narrow.samples[(2 * skip)...])
        guard let size = SpectrumAnalyzer.supportedSizes.last(where: { $0 <= samples.count / 2 }),
              let spectrum = SelfTestSpectrum(samples: samples, centerHz: hertz, sampleRate: narrow.sampleRate, size: size) else { return nil }
        let range = spectrum.bins(hertz - searchHz, hertz + searchHz, usable: 1)
        guard let peak = range.max(by: { spectrum.power[$0] < spectrum.power[$1] }), peak > range.lowerBound, peak < range.upperBound - 1 else {
            return nil
        }
        let sorted = spectrum.power[range].sorted()
        let noise = max(sorted[sorted.count / 2], 1e-30)
        guard 10 * log10(spectrum.power[peak] / noise) >= 20 else { return nil }
        // A parabola through the peak and its neighbors, in dB.
        func offset(_ peak: Int) -> Double {
            let a = log10(spectrum.power[peak - 1]), b = log10(spectrum.power[peak]), c = log10(spectrum.power[peak + 1])
            let bend = a - 2 * b + c
            let fraction = bend < 0 ? 0.5 * (a - c) / bend : 0
            return spectrum.frequency(ofBin: peak) + fraction * spectrum.binHz - hertz
        }
        // Another carrier is the highest for a few bins each side, past the
        // foot of the first, which the window makes four bins wide.
        let floor = max(noise * pow(10, 1.5), spectrum.power[peak] * pow(10, -CarrierReading.rangeDB / 10))
        let reach = Int(CarrierReading.nearHz / spectrum.binHz)
        let near = max(range.lowerBound + 3, peak - reach) ..< min(range.upperBound - 3, peak + reach + 1)
        let others = near.filter { bin in
            abs(bin - peak) > 4 && spectrum.power[bin] >= floor && (bin - 3 ... bin + 3).allSatisfy { spectrum.power[$0] <= spectrum.power[bin] }
        }
        return CarrierReading(offsetHz: offset(peak), othersHz: others.sorted { spectrum.power[$0] > spectrum.power[$1] }.map(offset))
    }

    // MARK: Display

    private static func pointer() -> [Double] {
        #if canImport(AppKit)
        let point = NSEvent.mouseLocation
        return [Double(point.x), Double(point.y)]
        #else
        return []
        #endif
    }

    private func checkDisplay() async throws -> SelfTestResult {
        let profile = try profile()
        let station = try current()
        guard station.displayProbe.isOnScreen() else {
            throw NotTested(reason: "The main window was not on the screen. Keep it in view and run the test again.")
        }
        let input = profile.inputs.first
        try apply([Self.settings(profile: profile, input: input, center: Self.testCenter(input))])
        listenSilently(station)
        defer { if isRunning { drive { station.setAudioEnabled(false) } } }
        station.goLive()
        try await settle()
        try await pause(0.5)
        // The point is a display that moves with nobody touching the mouse.
        for attempt in 1 ... 4 {
            activity = attempt == 1 ? "Watching the display. Please leave the mouse still." : "The mouse moved. Watching again."
            let probe = station.displayProbe, timing = station.listenZoom.timing
            let counts = probe.counts, linesIn = station.linesShown, zoom = timing.totals, pointer = Self.pointer()
            _ = (probe.times.take(), probe.blocks.take(), probe.lines.take())
            station.capture.resetDropCount()
            let start = ContinuousClock.now
            var last = start
            var longest = 0.0
            while Self.seconds(since: start) < limits.displaySeconds {
                try await pause(0.01)
                let now = ContinuousClock.now
                longest = max(longest, (now - last) / .seconds(1) - 0.01)
                last = now
            }
            if Self.pointer() != pointer { continue }
            guard probe.isOnScreen() else { throw NotTested(reason: "The main window was covered or closed during the check.") }
            let seconds = Self.seconds(since: start)
            let after = timing.totals
            let zoomShown = station.listenZoom.feed.wanted
            let drawn = probe.counts
            let drawing = DrawingReading(lines: Double(station.linesShown - linesIn) / seconds,
                                         ticks: Double(drawn.ticks - counts.ticks) / seconds,
                                         held: Double(drawn.held - counts.held) / seconds,
                                         noPicture: Double(drawn.noPicture - counts.noPicture) / seconds,
                                         times: probe.times.take(), blocks: probe.blocks.take(), lineGroups: probe.lines.take(),
                                         seconds: seconds)
            let reading = DisplayReading(
                linesWanted: min(station.waterfall.rowsPerSecond, 60), waterfall: Double(drawn.framesWithNewLine - counts.framesWithNewLine) / seconds,
                zoomLines: zoomShown ? Double(after.lines - zoom.lines) / seconds : nil,
                zoomWaterfall: zoomShown ? Double(after.pictures - zoom.pictures) / seconds : nil,
                zoomSpectrum: zoomShown ? Double(after.swiftUIFrames - zoom.swiftUIFrames) / seconds : nil,
                longestPause: longest, dropped: station.capture.status().dropped, drawing: drawing)
            metrics.append(SelfTestMetric("The longest pause", longest * 1_000, unit: "ms", notable: 100))
            return reading.result(limits: limits)
        }
        throw NotTested(reason: "The mouse kept moving, and the display has to be watched with it still.")
    }

    /// How the main waterfall's pictures came about, per second, to show
    /// where any that are missing went.
    struct DrawingReading {
        var lines: Double
        var ticks: Double
        var held: Double
        var noPicture: Double
        var times: FrameTimes.Window
        var blocks = ArrivalTimes.Window()
        var lineGroups = ArrivalTimes.Window()
        var seconds = 1.0

        var details: [String] {
            var text = [String(format: "Lines received: %.0f a second. The screen asked for a picture %.0f times a second", lines, ticks),
                        String(format: "Turns missed: %.0f a second waiting for earlier pictures, %.0f with nothing to draw into", held, noPicture)]
            if blocks.groups > 0 {
                text.append(String(format: "Samples came in %.0f groups a second (longest gap %.0f ms), lines were shown in %.0f groups a second (longest gap %.0f ms)",
                                   Double(blocks.groups) / seconds, blocks.longestGap * 1_000,
                                   Double(lineGroups.groups) / seconds, lineGroups.longestGap * 1_000))
            }
            if times.pictures > 0 {
                let count = Double(times.pictures)
                text.append(String(format: "A picture was finished after %.1f ms (longest %.1f ms), %.1f ms of it drawing. Longest wait to start one: %.1f ms",
                                   times.finishing / count * 1_000, times.longestFinish * 1_000, times.drawing / count * 1_000,
                                   times.longestWait * 1_000))
            }
            return text
        }
    }

    /// What was counted while the display was watched, per second.
    struct DisplayReading {
        var linesWanted: Double
        var waterfall: Double
        /// Listen Zoom lines made; its updates can't be more.
        var zoomLines: Double?
        var zoomWaterfall: Double?
        var zoomSpectrum: Double?
        var longestPause: Double
        var dropped: Int
        var drawing: DrawingReading?

        func result(limits: SelfTestLimits) -> SelfTestResult {
            var problems: [String] = []
            var details = [String(format: "Waterfall: %.0f updates a second", waterfall)]
            details += drawing?.details ?? []
            // Lines that come together share a picture, and the screen sets
            // how many there can be: neither is the drawing's doing.
            var possible = linesWanted
            var lookAt: [String] = []
            if let drawing, drawing.lineGroups.groups > 0 {
                let groups = Double(drawing.lineGroups.groups) / drawing.seconds
                possible = min(possible, groups, drawing.ticks)
                if groups < limits.evenLines * linesWanted {
                    lookAt.append(String(format: "the lines came in only %.0f groups a second, for %.0f lines", groups, linesWanted))
                }
                if drawing.ticks < limits.evenLines * linesWanted {
                    lookAt.append(String(format: "the screen asked for only %.0f pictures a second", drawing.ticks))
                }
            }
            if waterfall < max(0.4 * possible, min(4, 0.4 * linesWanted)) { problems.append("the waterfall hardly moved") }
            if let zoomWaterfall, let zoomSpectrum {
                let lines = zoomLines.map { String(format: ", from %.0f lines a second", $0) } ?? ""
                details.append(String(format: "Listen Zoom: waterfall %.0f and spectrum %.0f updates a second", zoomWaterfall, zoomSpectrum) + lines)
                if zoomWaterfall < 4 { problems.append("the Listen Zoom waterfall hardly moved") }
                if zoomSpectrum < 4 { problems.append("the Listen Zoom spectrum hardly moved") }
            } else {
                details.append("Listen Zoom was folded, so it was not checked.")
            }
            details.append(String(format: "Longest pause: %.0f ms (limit %.0f ms)", longestPause * 1_000, limits.longestPause * 1_000))
            if longestPause > limits.longestPause { problems.append("the app stood still for a moment") }
            if dropped > 0 { problems.append("\(dropped) samples were lost") }
            guard problems.isEmpty else {
                return SelfTestResult(.display, .failed, "Went wrong: " + problems.joined(separator: "; ") + ".", details: details)
            }
            guard lookAt.isEmpty else {
                return SelfTestResult(.display, .attention, "The waterfall can look jerky: " + lookAt.joined(separator: "; ") + ".", details: details)
            }
            return SelfTestResult(.display, .passed, "The display kept moving with the mouse still.", details: details)
        }
    }

    // MARK: Endurance

    private func checkEndurance() async throws -> SelfTestResult {
        let station = try current()
        guard let saved else { throw Stopped() }
        // The user's own setup, less anything that powers an antenna.
        let settings = saved.settings.map { own -> ReceiverSettings in
            var own = own
            own.driverOptions = own.driverOptions?.filter { !Self.forbiddenOptions.contains($0.key) }
            return own
        }
        try apply(settings, channel: saved.channel)
        try await settle()
        station.capture.resetDropCount()
        let start = ContinuousClock.now
        let first = station.capture.sampleRange(channel: expectedChannel)?.upperBound ?? 0
        let memory = Self.memoryMB()
        var gap = 0.0
        while Self.seconds(since: start) < limits.enduranceSeconds {
            let left = max(limits.enduranceSeconds - Self.seconds(since: start), 0)
            activity = left > 90 ? String(format: "Running, %.0f minutes left", left / 60) : "Running, nearly done"
            try await pause(min(1, max(left, 0.05)))
            gap = max(gap, station.capture.secondsSinceLastBlock())
            if station.stallMessage != nil || gap > StationController.stallTimeout {
                throw Failed(reason: String(format: "Samples stopped after %.0f s.", Self.seconds(since: start)))
            }
        }
        let elapsed = Self.seconds(since: start)
        let last = station.capture.sampleRange(channel: expectedChannel)?.upperBound ?? 0
        let verdict = SelfTestJudge.rate(measured: Double(last - first) / elapsed, wanted: expected[expectedChannel].sampleRate,
                                         dropped: station.capture.status().dropped, limits: limits)
        var details = [verdict.text]
        if let memory, let now = Self.memoryMB() { details.append(String(format: "Memory: %.0f MB, was %.0f MB at the start", now, memory)) }
        let time = elapsed >= 90 ? String(format: "%.0f minutes", elapsed / 60) : String(format: "%.0f s", elapsed)
        return SelfTestResult(.endurance, verdict.ok ? .passed : .failed,
                              verdict.ok ? "Ran \(time) with no samples lost." : "Samples went missing in \(time).", details: details)
    }

    /// Memory the app uses, as Activity Monitor counts it.
    static func memoryMB() -> Double? {
        #if canImport(Darwin)
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : nil
        #else
        return nil
        #endif
    }
}
#endif

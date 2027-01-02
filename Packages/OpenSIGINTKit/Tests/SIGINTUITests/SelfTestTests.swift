// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import SIGINTAudio
import SIGINTCore
import SIGINTDecode
import SIGINTOperations
import SIGINTProfiles
import SIGINTSources
@testable import SIGINTUI
import XCTest

/// The self-test's rules, and whole runs of it on the simulated receiver.
@MainActor
final class SelfTestTests: XCTestCase {
    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func makeController(emitters: [SimulatedEmitter] = SimulatedEmitter.defaultScene,
                                driver: (any ReceiverDriver)? = nil) throws -> StationController {
        let controller = StationController(drivers: [driver ?? SimulatedReceiverDriver(emitters: emitters)],
                                           profileDirectory: directory.appendingPathComponent("Profiles"),
                                           recordingsDirectory: directory.appendingPathComponent("Recordings"),
                                           historyRows: 64,
                                           sessionURL: directory.appendingPathComponent("session.json"))
        controller.scanReceivers()
        let device = try XCTUnwrap(controller.catalog.first?.devices.first)
        controller.open(device)
        XCTAssertNil(controller.errorMessage)
        // Short, and forgiving about time: build machines are slow and shared.
        var limits = SelfTestLimits()
        limits.streamSeconds = 0.6
        // The simulated samples are made by this debug build, and a hosted
        // Mac makes two tuners' worth at a third of real time. So here the
        // check only shows that samples flow; `testRateRule` has the limit.
        limits.rateTolerance = 0.95
        limits.settleSeconds = 0.06
        limits.startTimeout = 20
        // The simulated receiver tags every change, so wait for the tag: a
        // slow Mac can be more than the usual 2 s behind, and samples from
        // before the change would be measured.
        limits.tagSeconds = 15
        limits.levelSeconds = 0.05
        limits.bandJumps = 4
        limits.bandSteps = 2
        limits.plainRetunes = 2
        limits.restarts = 4
        limits.recordingSeconds = 0.5
        limits.carrierSeconds = 1
        limits.displaySeconds = 0.5
        limits.longestPause = 5
        limits.enduranceSeconds = 1
        controller.selfTest.limits = limits
        return controller
    }

    /// `what` tells, when it takes longer, what it waited for.
    private func wait(_ timeout: Double = 20, for what: @autoclosure () -> String = "", until condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else { return XCTFail("timed out after \(timeout) s \(what())") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    /// For waits on live decoding. A decoder that gets too little of a busy
    /// Mac falls behind the samples, and then takes many times longer: 1 s on
    /// most builds, over 20 s on one.
    private static let decodingLimit = 120.0
    /// Seconds of streaming check for the tests that wait for a decoder to
    /// pause, then stop the check themselves. A check of its usual length
    /// can end before a decoder on a busy Mac has looked up from its work.
    private static let untilStopped = 3_600.0

    /// A whole run takes about a minute on a hosted Mac, and has taken two
    /// when that Mac was busy.
    private func run(_ controller: StationController, _ checks: [SelfTestCheck]) async throws -> SelfTestReport {
        controller.selfTest.chosenChecks = checks
        XCTAssertNil(controller.selfTest.unavailableReason)
        controller.selfTest.start()
        XCTAssertTrue(controller.selfTest.isRunning)
        try await wait(600) { !controller.selfTest.isRunning }
        return try XCTUnwrap(controller.selfTest.report)
    }

    private func outcomes(_ report: SelfTestReport) -> [SelfTestCheck: SelfTestOutcome] {
        Dictionary(uniqueKeysWithValues: report.results.map { ($0.check, $0.outcome) })
    }

    // MARK: Whole runs

    func testEveryCheckOnTheSimulatedReceiver() async throws {
        let controller = try makeController()
        defer { controller.close() }
        try await wait { controller.captureCenter != nil }
        // Settings of the user's own, a bias-T among them, to find again.
        controller.updateSettings(forChannel: 0) {
            $0.centerFrequencyHz = 7.1e6
            $0.gain = .fixed(dB: 45)
            $0.driverOptions = ["sdrplay.amNotch": 1, "sdrplay.biasT": 1]
        }
        controller.audio.volume = 0.3
        controller.setDemodMode(.lsb)
        let settings = controller.channelSettings, audio = controller.audio
        let logged = controller.detections.recentRecords.count

        let report = try await run(controller, SelfTestCheck.allCases.filter { !$0.isGuided })
        let text = report.text()
        var wanted: [SelfTestCheck: SelfTestOutcome] = [:]
        for check in SelfTestCheck.allCases where !check.isGuided { wanted[check] = .passed }
        wanted[.display] = .notTested  // no window here
        XCTAssertEqual(outcomes(report), wanted, text)
        XCTAssertNil(report.stopped)
        XCTAssertFalse(report.metrics.isEmpty)
        // The filters with a station in their band were seen to work; there
        // is none for the DAB notch.
        let notches = try XCTUnwrap(report.results.first { $0.check == .notches })
        XCTAssertEqual(notches.summary, "3 of 4 notches work. 1 could not be checked.", text)

        XCTAssertEqual(controller.channelSettings, settings)
        XCTAssertEqual(controller.receiver?.channelSettings, settings)
        XCTAssertEqual(controller.audio, audio)
        XCTAssertEqual(controller.displayedChannel, 0)
        XCTAssertTrue(controller.recentBandIDs.isEmpty)
        XCTAssertFalse(controller.isRecording)
        XCTAssertNil(controller.savedRecording)
        XCTAssertEqual(controller.detections.recentRecords.count, logged)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("Recordings").path))
        try await wait { controller.captureCenter == 7.1e6 }

        // The report was kept, and a second run is compared with it.
        let kept = try FileManager.default.contentsOfDirectory(atPath: directory.appendingPathComponent("Self-Tests").path)
        XCTAssertEqual(kept.count, 1)
    }

    func testWithNothingOnTheAirTheSignalChecksAreNotTested() async throws {
        let controller = try makeController(emitters: [])
        defer { controller.close() }
        controller.selfTest.limits.carrierSeconds = 0.3
        let report = try await run(controller, [.gain, .frequency])
        XCTAssertEqual(outcomes(report), [.gain: .notTested, .frequency: .notTested], report.text())
    }

    /// A receiver whose notches and gain do nothing must fail those checks.
    func testADeafGainControlAndDeadNotchesFail() async throws {
        let controller = try makeController(driver: BrokenDriver(kind: .ignoresGainAndNotches))
        defer { controller.close() }
        // This receiver never says that anything changed.
        controller.selfTest.limits.tagSeconds = 0.3
        let report = try await run(controller, [.gain, .notches])
        XCTAssertEqual(outcomes(report), [.gain: .failed, .notches: .failed], report.text())
    }

    /// On a busy computer, samples from before a change keep coming for a
    /// while. They must not be measured as if they came after it.
    func testSamplesFromBeforeAChangeAreNotMeasured() async throws {
        let controller = try makeController(driver: BrokenDriver(kind: .lagsBehind))
        defer { controller.close() }
        let report = try await run(controller, [.notches])
        XCTAssertEqual(outcomes(report), [.notches: .passed], report.text())
    }

    /// Lost samples are zeros in the buffer. Measured, they looked like a
    /// noise floor 200 dB too low, and a band without a station failed.
    func testGapsAreNotMeasuredAsNoise() async throws {
        let controller = try makeController(driver: BrokenDriver(kind: .losesSamples))
        defer { controller.close() }
        // Almost a third of the samples are missing here, far more than a receiver
        // loses. On a busy computer the tries fall at any moment, not one after
        // the other, and then five in a row do hit a gap now and then.
        controller.selfTest.limits.collectTries = 40
        let report = try await run(controller, [.notches])
        XCTAssertEqual(outcomes(report), [.notches: .passed], report.text())
        XCTAssertTrue(report.text().contains("Samples went missing during"), report.text())
        XCTAssertFalse(report.text().contains("nothing could be measured"), report.text())
    }

    func testAReceiverThatDoesNotOpenAgainFailsAndEndsTheRun() async throws {
        let driver = BrokenDriver(kind: .opensOnce)
        let controller = try makeController(driver: driver)
        defer { controller.close() }
        let report = try await run(controller, [.restarts, .recording])
        XCTAssertEqual(outcomes(report), [.restarts: .failed, .recording: .notTested], report.text())
        XCTAssertNotNil(report.stopped)
        XCTAssertNil(controller.receiver)
    }

    /// The bias-T, antenna power and the RF amplifier are never asked for,
    /// not even when the user's own settings have them on.
    func testAntennaPowerStaysOff() async throws {
        let driver = BrokenDriver(kind: .none)
        let controller = try makeController(driver: driver)
        defer { controller.close() }
        controller.updateSettings(forChannel: 0) { $0.driverOptions = ["sdrplay.biasT": 1] }
        controller.selfTest.chosenChecks = [.dualTuner, .inputs, .restarts, .endurance]
        controller.selfTest.start()
        try await wait { controller.selfTest.results.first?.outcome == .running && controller.channelSettings.count == 2 }
        driver.log.clear()
        try await wait(120) { controller.selfTest.results.last?.outcome != .waiting }
        try await wait { controller.channelSettings.first?.centerFrequencyHz == 10e6 && !controller.selfTest.activity.isEmpty }
        for settings in driver.log.settings {
            for name in SelfTestController.forbiddenOptions { XCTAssertNil(settings.driverOptions?[name]) }
        }
        XCTAssertFalse(driver.log.settings.isEmpty)
        try await wait { !controller.selfTest.isRunning }
        XCTAssertEqual(controller.channelSettings.first?.driverOptions, ["sdrplay.biasT": 1])
    }

    // MARK: Ending early

    func testTuningByHandEndsTheTestAndKeepsTheUsersSettings() async throws {
        let controller = try makeController()
        defer { controller.close() }
        let settings = controller.channelSettings
        controller.selfTest.chosenChecks = [.dualTuner, .tuning]
        controller.selfTest.start()
        try await wait { controller.channelSettings.count == 2 }
        controller.tune(to: 14.1e6)
        XCTAssertFalse(controller.selfTest.isRunning)
        XCTAssertEqual(controller.selfTest.report?.stopped, "the receiver was changed by hand.")
        XCTAssertEqual(controller.selfTest.results.map(\.outcome), [.notTested, .notTested])
        XCTAssertEqual(controller.channelSettings, settings)
        // Nothing of the test is left running to change them again.
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(controller.channelSettings, settings)
        XCTAssertFalse(controller.audio.enabled)
    }

    /// With Listen on, a band picked during the test ends it and leaves
    /// listening where the user had it, not at a band that isn't tuned.
    func testPickingABandEndsTheTestAndKeepsListening() async throws {
        let controller = try makeController()
        controller.audio.output = .fileOnly
        controller.setAudioEnabled(true)
        let settings = controller.channelSettings
        let audio = controller.audio
        controller.selfTest.chosenChecks = [.tuning]
        controller.selfTest.start()
        try await wait { controller.selfTest.results.first?.outcome == .running }
        controller.tune(toBand: BandPreset("Test band", group: "Test", lowerMHz: 14.0, upperMHz: 14.35))
        XCTAssertFalse(controller.selfTest.isRunning)
        XCTAssertEqual(controller.channelSettings, settings)
        XCTAssertEqual(controller.audio, audio)
        let center = try XCTUnwrap(controller.displayedSettings)
        XCTAssertLessThan(abs(controller.audio.demod.vfoFrequency - center.centerFrequencyHz), center.sampleRate / 2)
    }

    /// Recording in a private band while the test runs: the test ends, then
    /// the recording is refused for the user's own tuning.
    func testAPrivateBandRefusalEndsTheTestFirst() async throws {
        let controller = try makeController()
        let center = try XCTUnwrap(controller.displayedSettings?.centerFrequencyHz)
        controller.privacyPolicy.blockedBands.append(BlockedBand(name: "test band", lowerHz: center - 1e4, upperHz: center + 1e4, reason: "test"))
        controller.audio.output = .fileOnly
        controller.setAudioEnabled(true)
        for record in [{ controller.startRecording() }, { controller.startAudioRecording() }] {
            controller.selfTest.chosenChecks = [.streaming]
            controller.selfTest.start()
            try await wait { controller.selfTest.results.first?.outcome == .running }
            record()
            XCTAssertFalse(controller.selfTest.isRunning)
            XCTAssertFalse(controller.isRecording)
            XCTAssertFalse(controller.isRecordingAudio)
            XCTAssertTrue(controller.errorMessage?.contains("private band") == true, controller.errorMessage ?? "no message")
        }
    }

    func testStopKeepsTheUsersSettingsForNextTime() async throws {
        let controller = try makeController()
        let settings = controller.channelSettings
        controller.selfTest.chosenChecks = [.restarts, .inputs]
        controller.selfTest.start()
        try await wait { controller.selfTest.results.last?.outcome == .running }
        // While it runs the session file holds the user's settings.
        controller.saveSession()
        XCTAssertEqual(try savedSettings(), settings)
        controller.stop()
        XCTAssertFalse(controller.selfTest.isRunning)
        XCTAssertNil(controller.receiver)
        XCTAssertEqual(try savedSettings(), settings)
    }

    private func savedSettings() throws -> [ReceiverSettings]? {
        let data = try Data(contentsOf: directory.appendingPathComponent("session.json"))
        return try JSONDecoder().decode(SessionState.self, from: data).source?.channelSettings
    }

    func testARecordingEndsTheTestAndIsNotTouchedByIt() async throws {
        let controller = try makeController()
        defer { controller.close() }
        controller.selfTest.limits.recordingSeconds = 5
        controller.selfTest.chosenChecks = [.recording]
        controller.selfTest.start()
        try await wait { controller.capture.status().recordedSeconds > 0 }
        controller.startRecording()
        XCTAssertFalse(controller.selfTest.isRunning)
        XCTAssertTrue(controller.isRecording)
        try await wait { controller.recordingSeconds > 0.3 }
        controller.stopRecording()
        XCTAssertNil(controller.errorMessage)
        let url = try XCTUnwrap(controller.savedRecording)
        XCTAssertTrue(StationController.recordingFiles(url).allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
    }

    func testRefusesToStartWithoutAReceiverOrWhileRecording() async throws {
        let controller = try makeController()
        defer { controller.close() }
        try await wait { controller.captureCenter != nil }
        XCTAssertNil(controller.selfTest.unavailableReason)
        controller.startRecording()
        XCTAssertNotNil(controller.selfTest.unavailableReason)
        controller.selfTest.start()
        XCTAssertFalse(controller.selfTest.isRunning)
        XCTAssertTrue(controller.isRecording)
        controller.close()
        XCTAssertNotNil(controller.selfTest.unavailableReason)
    }

    /// Live decoders need not be turned off first: they pause, and go on.
    func testLiveDecodersPauseAndGoOn() async throws {
        let controller = try makeController()
        defer { controller.close() }
        func state() -> String {
            let decoders = controller.decoders
            return "with decoders \(decoders.jobs.map(\.id)) \(decoders.planNotes), chirps \(controller.chirps.band.map { "\($0)" } ?? "no band") "
                + "\(controller.chirps.problem ?? "no problem"), link \(decoders.link.state)"
        }
        try await wait(Self.decodingLimit) { controller.captureCenter != nil }
        controller.decoders.runner.tick = .milliseconds(20)
        controller.chirps.tick = .milliseconds(20)
        controller.audio.demod.vfoFrequency = try XCTUnwrap(controller.captureCenter) + 100_000
        controller.decoders.settings.cwLive = true
        controller.chirps.settings.live = true
        controller.decoders.link.port = 0
        XCTAssertNil(controller.decoders.link.setOn(true))
        #if os(macOS) || os(Linux)
        controller.decoders.hdRadio.setOn(true)
        #endif
        try await wait(Self.decodingLimit, for: state()) { !controller.decoders.jobs.isEmpty && controller.chirps.band != nil }
        let settings = controller.decoders.settings

        XCTAssertNil(controller.selfTest.unavailableReason)
        controller.selfTest.chosenChecks = [.streaming]
        controller.selfTest.limits.streamSeconds = Self.untilStopped
        controller.selfTest.start()
        XCTAssertTrue(controller.selfTest.isRunning)
        let paused = SelfTestController.pausedText
        try await wait(Self.decodingLimit, for: state()) {
            controller.decoders.jobs.isEmpty && controller.decoders.planNotes == [paused] && controller.chirps.problem == paused
                && controller.decoders.link.state == .waiting(paused)
        }
        #if os(macOS) || os(Linux)
        try await wait(Self.decodingLimit) { controller.decoders.hdRadio.state == .paused(paused) }
        #endif
        XCTAssertTrue(controller.selfTest.isRunning, "they paused before it ended")
        controller.selfTest.stop()

        XCTAssertEqual(controller.decoders.settings, settings)
        try await wait(Self.decodingLimit, for: state()) {
            !controller.decoders.jobs.isEmpty && controller.decoders.planNotes != [paused] && controller.chirps.problem != paused
                && controller.decoders.link.state != .waiting(paused)
        }
        #if os(macOS) || os(Linux)
        XCTAssertTrue(controller.decoders.hdRadio.isOn)
        try await wait(Self.decodingLimit) { controller.decoders.hdRadio.state != .paused(paused) }
        #endif
    }

    /// FreeDV and D-STAR are Listen modes: they pause too, and the mode is
    /// back afterwards, also when the test listened in another one.
    func testDigitalListenModesPauseAndComeBack() async throws {
        let paused = SelfTestController.pausedText
        for mode in [DigitalMode.freedv, .dstar] {
            let controller = try makeController()
            defer { controller.close() }
            try await wait(Self.decodingLimit) { controller.captureCenter != nil }
            controller.decoders.runner.tick = .milliseconds(20)
            controller.setListenMode(.digital(mode))
            controller.setAudioEnabled(true)
            let freeDV = controller.decoders.freeDV
            let isPaused = {
                mode == .freedv ? freeDV.state == .waiting(paused)
                    : controller.decoders.planNotes == [paused] && controller.decoders.dstarListenStatus == paused
            }
            XCTAssertFalse(isPaused())
            controller.selfTest.chosenChecks = [.streaming]
            controller.selfTest.limits.streamSeconds = Self.untilStopped
            controller.selfTest.start()
            try await wait(Self.decodingLimit) { isPaused() }
            XCTAssertTrue(controller.selfTest.isRunning, "it paused before the test ended")
            controller.selfTest.listenSilently(controller)
            XCTAssertNil(controller.audio.digital)
            XCTAssertEqual(freeDV.state, .off)
            controller.selfTest.stop()

            XCTAssertEqual(controller.audio.mode, .digital(mode))
            XCTAssertTrue(controller.audio.enabled)
            if mode == .freedv {
                try await wait(Self.decodingLimit) { freeDV.state != .off && freeDV.state != .waiting("Starting.") && !isPaused() }
            } else {
                XCTAssertTrue(controller.decoders.isDStarLive)
                try await wait(Self.decodingLimit) { !controller.decoders.planNotes.isEmpty && !isPaused() || !controller.decoders.jobs.isEmpty }
            }
        }
    }

    /// Checks can be unticked, and one can be run again on its own while the
    /// others keep their results.
    func testChecksCanBeLeftOutOrRunOneAtATime() async throws {
        let controller = try makeController()
        defer { controller.close() }
        try await wait { controller.captureCenter != nil }
        let test = controller.selfTest
        XCTAssertTrue(test.plansAll)
        XCTAssertFalse(test.plan.contains(.endurance), "the 30-minute run is an extra")
        XCTAssertEqual(test.rows.count, test.plan.count + 1, "but it is in the list, to be ticked")

        for check in test.plan where check != .streaming && check != .recording { test.setTicked(check, false) }
        XCTAssertEqual(test.plan, [.streaming, .recording])
        XCTAssertFalse(test.plansAll)
        test.start()
        try await wait(120) { !test.isRunning }
        var report = try XCTUnwrap(test.report)
        XCTAssertEqual(report.results.map(\.check), [.streaming, .recording])
        XCTAssertEqual(report.partialText, "Partial run: 2 of 10 checks")
        XCTAssertEqual(report.leftOut?.contains(.endurance), false)

        test.start(only: .recording)
        XCTAssertEqual(test.rows.first { $0.result.check == .streaming }?.source, .earlierRun)
        XCTAssertEqual(test.rows.first { $0.result.check == .recording }?.source, .lastRun)
        try await wait(120) { !test.isRunning }
        report = try XCTUnwrap(test.report)
        XCTAssertEqual(report.results.map(\.check), [.recording])
        XCTAssertEqual(report.partialText, "Partial run: 1 of 10 checks")
        let kept = try XCTUnwrap(test.rows.first { $0.result.check == .streaming })
        XCTAssertEqual(kept.source, .earlierRun)
        XCTAssertEqual(kept.result.outcome, .passed)
        XCTAssertEqual(test.rows.first { $0.result.check == .gain }?.source, SelfTestController.Row.Source.none)
        XCTAssertEqual(test.plan, [.streaming, .recording], "the ticks are left alone")

        test.tickAll()
        XCTAssertTrue(test.plansAll)
        test.setTicked(.endurance, true)
        XCTAssertEqual(test.plan.last, .endurance)
        for check in SelfTestCheck.allCases { test.setTicked(check, false) }
        test.start()
        XCTAssertFalse(test.isRunning, "nothing to run")
    }

    // MARK: Rules

    func testRateRule() async {
        func ok(_ measured: Double, dropped: Int = 0) -> Bool {
            SelfTestJudge.rate(measured: measured, wanted: 2e6, dropped: dropped, limits: SelfTestLimits()).ok
        }
        XCTAssertTrue(ok(1.99e6))
        XCTAssertFalse(ok(1.9e6))
        XCTAssertFalse(ok(2.1e6))
        XCTAssertFalse(ok(0))
        XCTAssertFalse(ok(2e6, dropped: 1))
    }

    func testGainRule() async {
        let limits = SelfTestLimits()
        typealias Step = SelfTestJudge.GainStep
        let good = [Step(wantedDB: -10, measuredDB: -9.2), Step(wantedDB: -20, measuredDB: -21)]
        XCTAssertEqual(SelfTestJudge.gain(good, returnErrorDB: 0.5, limits: limits).outcome, .passed)
        XCTAssertEqual(SelfTestJudge.gain([Step(wantedDB: -10, measuredDB: 9)], returnErrorDB: 0, limits: limits).outcome, .failed)
        // The signal itself faded: no verdict.
        XCTAssertEqual(SelfTestJudge.gain(good, returnErrorDB: -8, limits: limits).outcome, .notTested)
        XCTAssertEqual(SelfTestJudge.gain([], returnErrorDB: 0, limits: limits).outcome, .notTested)
    }

    func testGainStepWithAWeakSignal() async throws {
        let limits = SelfTestLimits()
        typealias Level = SelfTestJudge.Level
        /// What is read for a signal and noise of these levels.
        func level(_ signal: Double, noise: Double) -> Level {
            Level(levelDB: 10 * log10(pow(10, signal / 10) + pow(10, noise / 10)), noiseDB: noise)
        }
        // 17 dB up, with a noise floor that does not follow the gain.
        let first = level(-50, noise: -67)
        let step = try XCTUnwrap(SelfTestJudge.gainStep(wantedDB: -10, from: first, to: level(-60, noise: -67), limits: limits))
        XCTAssertEqual(step.measuredDB, -10, accuracy: 0.01)
        // 20 dB down it is below that floor: no verdict from this step.
        XCTAssertNil(SelfTestJudge.gainStep(wantedDB: -20, from: first, to: level(-70, noise: -67), limits: limits))
        // A strong one has no excuse to vanish.
        let strong = level(-30, noise: -67)
        let lost = try XCTUnwrap(SelfTestJudge.gainStep(wantedDB: -10, from: strong, to: level(-90, noise: -67), limits: limits))
        XCTAssertEqual(SelfTestJudge.gain([lost], returnErrorDB: 0, limits: limits).outcome, .failed)
    }

    func testNotchRule() async {
        func judge(off: Double, on: Double, again: Double, sunk: Bool = false) -> SelfTestOutcome {
            SelfTestJudge.notch(offDB: off, onDB: on, againDB: again, noiseDB: -90, sunk: sunk, rejectionDB: 50, limits: SelfTestLimits()).outcome
        }
        XCTAssertEqual(judge(off: -30, on: -78, again: -31), .passed)
        XCTAssertEqual(judge(off: -30, on: -40, again: -30), .failed)
        // Weak: it can only be seen to sink into the noise.
        XCTAssertEqual(judge(off: -65, on: -86, again: -65), .passed)
        XCTAssertEqual(judge(off: -65, on: -83, again: -65, sunk: true), .passed)
        XCTAssertEqual(judge(off: -74, on: -85, again: -74, sunk: true), .passed)
        XCTAssertEqual(judge(off: -74, on: -80, again: -74), .failed)
        XCTAssertEqual(judge(off: -76, on: -90, again: -76), .notTested)
        XCTAssertEqual(judge(off: -30, on: -78, again: -45), .notTested)

        // The report says when the noise hid how deep the notch is.
        func text(off: Double, on: Double) -> String {
            SelfTestJudge.notch(offDB: off, onDB: on, againDB: off, noiseDB: -90, sunk: false, rejectionDB: 50, limits: SelfTestLimits()).text
        }
        XCTAssertTrue(text(off: -55, on: -84).contains("only 35 dB above the noise"))
        XCTAssertFalse(text(off: -20, on: -72).contains("above the noise"))
        XCTAssertTrue(text(off: -80, on: -90).contains("was 10 dB above the noise, and 15 is needed"))
    }

    func testFrequencyRule() async {
        typealias Carrier = SelfTestJudge.Carrier
        func judge(_ carriers: [Carrier], correction: Double = 0, earlier: [Double] = [])
            -> (outcome: SelfTestOutcome, text: String, details: [String]) {
            SelfTestJudge.frequency(carriers, correctionPPM: correction, ratedPPM: 0.5, earlierPPM: earlier)
        }
        XCTAssertEqual(judge([Carrier(hertz: 10e6, offsetHz: 5.5)]).outcome, .passed)
        // A known offset is taken out first.
        XCTAssertEqual(judge([Carrier(hertz: 10e6, offsetHz: 20)], correction: 2).outcome, .passed)

        // A little over, seen on two stations: worth another look, but one
        // run is not enough to correct the frequency.
        let small = judge([Carrier(hertz: 15e6, offsetHz: 10.2, retunedOffsetsHz: [10.4, 10.1]), Carrier(hertz: 5e6, offsetHz: 3.3)])
        XCTAssertEqual(small.outcome, .attention)
        XCTAssertTrue(small.text.hasPrefix("Reads 0.68 ppm too high, and a second station agrees."), small.text)
        XCTAssertTrue(small.text.contains("Don't correct the frequency from one run"), small.text)
        XCTAssertFalse(small.text.contains("Calibration >"), small.text)
        XCTAssertTrue(judge([Carrier(hertz: 10e6, offsetHz: -9)]).text.contains("too low"))

        // Far off, and confirmed.
        XCTAssertEqual(judge([Carrier(hertz: 10e6, offsetHz: 80), Carrier(hertz: 5e6, offsetHz: 40)]).outcome, .failed)
        // Far off, but nothing to confirm it, or a station that disagrees.
        XCTAssertEqual(judge([Carrier(hertz: 10e6, offsetHz: 80)]).outcome, .attention)
        XCTAssertEqual(judge([Carrier(hertz: 10e6, offsetHz: 80), Carrier(hertz: 5e6, offsetHz: 0)]).outcome, .attention)
        // Off at one tuning, right at the two others: the clock is right.
        let oneTuning = judge([Carrier(hertz: 15e6, offsetHz: 10.2, retunedOffsetsHz: [0.5, 0.7])])
        XCTAssertEqual(oneTuning.outcome, .passed)
        XCTAssertTrue(oneTuning.text.hasPrefix("Reads 0.04 ppm too high at 15 MHz, within the limit."), oneTuning.text)
        XCTAssertTrue(oneTuning.text.contains("changed by up to 10 Hz when the receiver was tuned elsewhere"), oneTuning.text)
        XCTAssertTrue(oneTuning.details.contains("15 MHz measured at 3 tunings: off by +10.2, +0.5, +0.7 Hz."), "\(oneTuning.details)")
        // The same far off is worth a look.
        XCTAssertEqual(judge([Carrier(hertz: 15e6, offsetHz: 60, retunedOffsetsHz: [0.5, 0.7])]).outcome, .attention)
        // Different every time, or only two readings that differ: no verdict
        // on the clock, whatever a second station says.
        for retuned in [[0.5, 20], [0.5]] {
            let moving = judge([Carrier(hertz: 15e6, offsetHz: 10.2, retunedOffsetsHz: retuned), Carrier(hertz: 5e6, offsetHz: 3.3)])
            XCTAssertEqual(moving.outcome, .attention)
            XCTAssertTrue(moving.text.contains("clock could not be judged"), moving.text)
            XCTAssertFalse(moving.text.contains("Calibration >"), moving.text)
        }
        // Off by the same at two of three, and a second station agrees.
        let mostly = judge([Carrier(hertz: 15e6, offsetHz: 0.4, retunedOffsetsHz: []), Carrier(hertz: 5e6, offsetHz: 3.3)])
        XCTAssertEqual(mostly.outcome, .passed)
        let off = judge([Carrier(hertz: 15e6, offsetHz: 20, retunedOffsetsHz: [10.2, 10.4]), Carrier(hertz: 5e6, offsetHz: 3.3)])
        XCTAssertTrue(off.text.hasPrefix("Reads 0.69 ppm too high, and a second station agrees."), off.text)
        // At 5 MHz, 2.5 Hz is half a ppm: not the same reading.
        XCTAssertTrue(Carrier(hertz: 5e6, offsetHz: 3.5, retunedOffsetsHz: [1.0]).movesWithTuning)
        XCTAssertFalse(Carrier(hertz: 15e6, offsetHz: 3.5, retunedOffsetsHz: [1.0]).movesWithTuning)
    }

    /// What an RSPduo showed: about 0.0 ppm in one run and 0.7 in the next.
    func testFrequencyIsNotJudgedFromTwoSignalsOrRunsThatDisagree() async {
        typealias Carrier = SelfTestJudge.Carrier
        func judge(_ carriers: [Carrier], earlier: [Double] = []) -> (outcome: SelfTestOutcome, text: String, details: [String]) {
            SelfTestJudge.frequency(carriers, correctionPPM: 0, ratedPPM: 0.5, earlierPPM: earlier)
        }
        let high = [Carrier(hertz: 5e6, offsetHz: 3.6, retunedOffsetsHz: [3.5, 3.6]), Carrier(hertz: 15e6, offsetHz: 10.2)]
        XCTAssertTrue(judge(high, earlier: [0.7, 0.65]).text.contains("a second station agrees"))
        let jumped = judge(high, earlier: [0.65, 0.03])
        XCTAssertEqual(jumped.outcome, .attention)
        XCTAssertTrue(jumped.text.contains("an earlier run read 0.03 ppm too high"), jumped.text)
        XCTAssertTrue(jumped.text.contains("Don't correct the frequency"), jumped.text)

        var crowded = high
        crowded[0].othersHz = [0.1]
        let two = judge(crowded)
        XCTAssertEqual(two.outcome, .attention)
        XCTAssertTrue(two.text.contains("Two signals are close together at 5 MHz"), two.text)
        XCTAssertTrue(two.details.contains("Another signal close to 5 MHz: off by +0.1 Hz."), "\(two.details)")
        // The one measured is where the station belongs: nothing to ask.
        let fine = judge([Carrier(hertz: 15e6, offsetHz: 0.5, othersHz: [10.2])])
        XCTAssertEqual(fine.outcome, .passed)
        XCTAssertTrue(fine.details.contains("Another signal close to 15 MHz: off by +10.2 Hz."), "\(fine.details)")
    }

    /// A second carrier beside both stations, the way a crystal in some
    /// device would put it there.
    func testASecondCarrierBesideTheStationIsFound() async throws {
        let signals = [10e6, 5e6].flatMap { hertz in
            [SimulatedEmitter(name: "Station", frequencyHz: hertz, levelDBFS: -46),
             SimulatedEmitter(name: "Crystal", frequencyHz: hertz * (1 + 1e-6), levelDBFS: -40)]
        }
        let controller = try makeController(emitters: signals)
        defer { controller.close() }
        let report = try await run(controller, [.frequency])
        XCTAssertEqual(outcomes(report), [.frequency: .attention], report.text())
        let result = try XCTUnwrap(report.results.first)
        XCTAssertTrue(result.summary.contains("Two signals are close together at 10 MHz"), report.text())
        XCTAssertTrue(result.details.contains { $0.hasPrefix("10 MHz measured at 3 tunings") }, report.text())
        XCTAssertTrue(result.details.contains { $0.hasPrefix("Input: ") }, report.text())
    }

    /// The whole check on a receiver that reads every station 1 ppm high.
    func testAMissedFrequencyIsCheckedOnASecondStation() async throws {
        let stations = [10e6, 5e6].map { hertz in
            SimulatedEmitter(name: "Station", frequencyHz: hertz * (1 + 1e-6), levelDBFS: -40)
        }
        let controller = try makeController(emitters: stations)
        defer { controller.close() }
        let report = try await run(controller, [.frequency])
        XCTAssertEqual(outcomes(report), [.frequency: .attention], report.text())
        let result = try XCTUnwrap(report.results.first)
        XCTAssertTrue(result.summary.contains("a second station agrees"), report.text())
    }

    /// A tuner that lands 10 Hz off at one center frequency has a good clock.
    func testATunerThatMissesOneCenterIsNotAClockError() async throws {
        let controller = try makeController(driver: BrokenDriver(kind: .missesOneTuning))
        defer { controller.close() }
        let report = try await run(controller, [.frequency])
        XCTAssertEqual(outcomes(report), [.frequency: .passed], report.text())
        let result = try XCTUnwrap(report.results.first)
        XCTAssertTrue(result.summary.contains("changed by up to 10 Hz when the receiver was tuned elsewhere"), report.text())
        let error = try XCTUnwrap(report.metrics.first { $0.name == "The frequency error" })
        XCTAssertEqual(error.value, 0, accuracy: 0.05)
    }

    func testCarrierOffsetIsFoundToATenthOfAHertz() async throws {
        let settings = ReceiverSettings(sampleRate: 2e6, centerFrequencyHz: 9.85e6)
        var generator = SimulatedSignalGenerator(emitters: [SimulatedEmitter(name: "Carrier", frequencyHz: 10e6 + 3.3, levelDBFS: -50)],
                                                 channelSettings: [settings])
        let block = generator.nextBlocks(count: 4_000_000)[0]
        let slice = RollingIQBuffer.Slice(samples: block.samples, sampleRate: 2e6, centerFrequency: 9.85e6, startIndex: 0, channel: 0,
                                          missingSamples: 0, tooOldSamples: 0, retuned: false)
        let offset = try XCTUnwrap(SelfTestController.carrierOffset(10e6, in: slice, searchHz: 200))
        XCTAssertEqual(offset.offsetHz, 3.3, accuracy: 0.1)
        XCTAssertEqual(offset.othersHz, [], "one carrier is one signal")
        // Nothing there: no carrier is made up.
        XCTAssertNil(SelfTestController.carrierOffset(9.9e6, in: slice, searchHz: 200))
    }

    func testDisplayRuleCatchesAFrozenZoom() async {
        typealias Reading = SelfTestController.DisplayReading
        let limits = SelfTestLimits()
        let good = Reading(linesWanted: 30, waterfall: 29, zoomWaterfall: 30, zoomSpectrum: 30, longestPause: 0.05, dropped: 0)
        XCTAssertEqual(good.result(limits: limits).outcome, .passed)
        var counted = good
        counted.zoomLines = 31
        XCTAssertTrue(counted.result(limits: limits).details.contains(
            "Listen Zoom: waterfall 30 and spectrum 30 updates a second, from 31 lines a second"))
        for change in [{ $0.waterfall = 0 }, { $0.zoomSpectrum = 0 }, { $0.zoomWaterfall = 1 }, { $0.longestPause = 0.6 },
                       { $0.dropped = 10 }] as [(inout Reading) -> Void] {
            var bad = good
            change(&bad)
            XCTAssertEqual(bad.result(limits: limits).outcome, .failed)
        }
    }

    /// Lines that come in bunches, or a slow screen, are not the drawing's
    /// fault, but the picture is not smooth either.
    func testDisplayRuleTellsDrawingFromWhatItGets() async {
        func judge(wanted: Double, updates: Double, groups: Int, ticks: Double) -> SelfTestResult {
            let drawing = SelfTestController.DrawingReading(lines: wanted, ticks: ticks, held: 0, noPicture: 0, times: FrameTimes.Window(),
                                                            lineGroups: ArrivalTimes.Window(groups: groups, longestGap: 0.05))
            return SelfTestController.DisplayReading(linesWanted: wanted, waterfall: updates, longestPause: 0.03, dropped: 0, drawing: drawing)
                .result(limits: SelfTestLimits())
        }
        // Measured on an RSPduo at 30 lines a second.
        XCTAssertEqual(judge(wanted: 30, updates: 28, groups: 30, ticks: 46).outcome, .passed)
        let bunched = judge(wanted: 60, updates: 22, groups: 24, ticks: 48)
        XCTAssertEqual(bunched.outcome, .attention)
        XCTAssertTrue(bunched.summary.contains("only 24 groups a second, for 60 lines"), bunched.summary)
        XCTAssertEqual(judge(wanted: 60, updates: 20, groups: 58, ticks: 22).outcome, .attention)
        // Everything was there to draw, and it was not drawn.
        XCTAssertEqual(judge(wanted: 60, updates: 18, groups: 58, ticks: 60).outcome, .failed)
        XCTAssertEqual(judge(wanted: 30, updates: 1, groups: 2, ticks: 60).outcome, .failed, "frozen, whatever came in")
        XCTAssertEqual(judge(wanted: 30, updates: 0, groups: 0, ticks: 60).outcome, .failed)
    }

    func testTheDisplayReportSaysWhereMissingPicturesWent() async {
        let probe = DisplayProbe()
        for i in 0 ..< 6 {
            probe.tick(held: i % 3 == 2)
            if i % 3 != 2 { probe.frame(showsNewLine: i % 3 == 0, drawableWait: 0.002) }
        }
        XCTAssertEqual(probe.counts, DisplayProbe.Counts(ticks: 6, held: 2, noPicture: 0, frames: 4, framesWithNewLine: 2))
        probe.times.finished(after: 0.030, drawing: 0.001)
        probe.times.finished(after: 0.050, drawing: 0.002)
        let times = probe.times.take()
        XCTAssertEqual(probe.times.take(), FrameTimes.Window())
        let drawing = SelfTestController.DrawingReading(lines: 30, ticks: 60, held: 8, noPicture: 0, times: times)
        let reading = SelfTestController.DisplayReading(linesWanted: 30, waterfall: 22, longestPause: 0.03, dropped: 0, drawing: drawing)
        let details = reading.result(limits: SelfTestLimits()).details
        XCTAssertTrue(details.contains("Lines received: 30 a second. The screen asked for a picture 60 times a second"), "\(details)")
        XCTAssertTrue(details.contains("Turns missed: 8 a second waiting for earlier pictures, 0 with nothing to draw into"), "\(details)")
        XCTAssertTrue(details.contains("A picture was finished after 40.0 ms (longest 50.0 ms), 1.5 ms of it drawing. "
                + "Longest wait to start one: 2.0 ms"), "\(details)")
    }

    func testTheDisplayReportTellsGroupsFromAnEvenFlow() async {
        let even = ArrivalTimes(), paired = ArrivalTimes()
        for i in 0 ..< 50 {
            even.arrived(now: 0.020 * Double(i))
            // Two at a time, every 40 ms.
            paired.arrived(now: 0.040 * Double(i / 2) + 0.001 * Double(i % 2))
        }
        let blocks = paired.take(), lines = even.take()
        XCTAssertEqual(blocks.groups, 25)
        XCTAssertEqual(blocks.longestGap, 0.040, accuracy: 1e-9)
        XCTAssertEqual(lines.groups, 50)
        XCTAssertEqual(lines.longestGap, 0.020, accuracy: 1e-9)
        XCTAssertEqual(paired.take(), ArrivalTimes.Window())
        let drawing = SelfTestController.DrawingReading(lines: 30, ticks: 60, held: 0, noPicture: 0, times: FrameTimes.Window(),
                                                        blocks: blocks, lineGroups: lines, seconds: 1)
        XCTAssertTrue(drawing.details.contains("Samples came in 25 groups a second (longest gap 40 ms), "
                + "lines were shown in 50 groups a second (longest gap 20 ms)"), "\(drawing.details)")
    }

    func testJumpsStayOutOfPrivateBands() async {
        let input = ReceiverProfile.rspduo.inputs.first
        let bands = SelfTestController.jumpBands(count: 100, input: input, rate: 2e6, policy: .usDefault)
        XCTAssertGreaterThan(bands.count, 16)
        for band in bands {
            let center = BandPlan.tuningCenter(for: band, usableWidth: 1.6e6, captureWidth: 2e6)
            XCTAssertTrue(PrivacyPolicy.usDefault.checkRecording(lowerHz: center - 1e6, upperHz: center + 1e6).isAllowed, band.name)
        }
    }

    func testNotchBandsLeaveOutTheEdges() async {
        let bands = ReceiverFilter.rspduoNotches.map { SelfTestController.testBands(of: $0).map(\.rejectionDB) }
        XCTAssertEqual(bands, [[50, 40], [30], [30]])
    }

    func testRateIsReadFromUnevenArrivals() async {
        // 2 MS/s in batches that each come up to 60 ms late.
        var arrivals: [(seconds: Double, samples: Int)] = []
        for i in 0 ..< 45 {
            let late = Double((i * 7) % 5) * 0.015
            arrivals.append((Double(i) * 0.066 + late, 1_000_000 + i * 132_000))
        }
        XCTAssertEqual(SelfTestJudge.sampleRate(arrivals), 2e6, accuracy: 0.005 * 2e6)
        XCTAssertEqual(SelfTestJudge.sampleRate([]), 0)
        XCTAssertEqual(SelfTestJudge.sampleRate([(1, 500)]), 0)
    }

    func testReportComparesWithTheLastRunAndNamesNoSerial() async {
        func report(noise: Double, receiver: String = "SDRplay RSPduo") -> SelfTestReport {
            SelfTestReport(date: Date(timeIntervalSince1970: 0), build: "dev", system: "test", receiver: receiver, seconds: 10,
                           results: [SelfTestResult(.streaming, .passed, "Fine."), SelfTestResult(.gain, .notTested, "No signal.")],
                           metrics: [SelfTestMetric("Noise on A", noise, unit: "dB", notable: 6)])
        }
        XCTAssertEqual(report(noise: -80).changes(since: [report(noise: -90)]),
                       ["Noise on A is up 10.0 dB since it was last checked (-80.0, was -90.0)."])
        XCTAssertEqual(report(noise: -80).changes(since: [report(noise: -83)]), [])
        XCTAssertEqual(report(noise: -80).changes(since: [report(noise: -99, receiver: "Other")]), [])
        // Runs without this number in between are passed over.
        var partial = report(noise: 0)
        partial.metrics = []
        partial.leftOut = [.inputs, .display]
        XCTAssertEqual(report(noise: -80).changes(since: [partial, report(noise: -90), report(noise: -80)]),
                       ["Noise on A is up 10.0 dB since it was last checked (-80.0, was -90.0)."])
        XCTAssertTrue(partial.text().contains("Partial run: 2 of 4 checks. Left out: Antenna inputs, Display\n"), partial.text())
        XCTAssertNil(report(noise: 0).partialText)
        XCTAssertTrue(report(noise: 0).text().contains("[Not tested] Gain control: No signal."))
        XCTAssertEqual(report(noise: 0).headline, "1 passed, 1 not tested")
        var small = report(noise: 0)
        small.results.append(SelfTestResult(.frequency, .attention))
        XCTAssertEqual(small.headline, "1 passed, 1 needs a look, 1 not tested")
    }
}

/// A simulated receiver with a fault.
private struct BrokenDriver: ReceiverDriver {
    enum Kind { case none, ignoresGainAndNotches, opensOnce, lagsBehind, missesOneTuning, losesSamples }

    /// Every setting asked for, and how often it was opened.
    final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var asked: [ReceiverSettings] = []
        private var opens = 0
        var settings: [ReceiverSettings] { lock.withLock { asked } }
        func note(_ settings: [ReceiverSettings]) { lock.withLock { asked += settings } }
        func clear() { lock.withLock { asked = [] } }
        func opened() -> Int { lock.withLock { opens += 1; return opens } }
    }

    let name = "Simulated"
    var kind: Kind
    let log = Log()
    var unavailableReason: String? { nil }

    func devices() throws -> [ReceiverDeviceInfo] { try SimulatedReceiverDriver().devices() }

    /// An RSPduo without the DAB notch: the scene has nothing for that one,
    /// and looking through its band is most of the notch check's time. The
    /// run with every check has it.
    static let profile: ReceiverProfile = {
        var profile = ReceiverProfile.rspduo
        profile.switchableFilters?.removeAll { $0.id == "rspduo-dab-notch" }
        return profile
    }()

    func open(_ device: ReceiverDeviceInfo, settings: [ReceiverSettings], profile: ReceiverProfile?) throws -> any ReceiverSource {
        if log.opened() > 1 && kind == .opensOnce { throw ReceiverError.deviceNotFound(device.name) }
        log.note(settings)
        // The band without a station is wanted when samples go missing.
        let used = kind == .losesSamples ? .rspduo : Self.profile
        return try BrokenReceiver(inner: SimulatedReceiver(profile: used, settings: settings), kind: kind, log: log)
    }
}

private final class BrokenReceiver: ReceiverSource, @unchecked Sendable {
    let inner: SimulatedReceiver
    let kind: BrokenDriver.Kind
    let log: BrokenDriver.Log
    private let lock = NSLock()
    private var shown: [ReceiverSettings]
    /// Where the first frequency measurement tunes, and how far off it lands.
    static let missedCenterHz: Double = 9.85e6
    static let missHz: Double = 10.2

    init(inner: SimulatedReceiver, kind: BrokenDriver.Kind, log: BrokenDriver.Log) throws {
        self.inner = inner
        self.kind = kind
        self.log = log
        shown = inner.channelSettings
        try apply(shown)
    }

    var profile: ReceiverProfile { inner.profile }
    var deviceName: String { inner.deviceName }
    var info: SignalSourceInfo { inner.info }
    var state: ReceiverState { inner.state }
    var channelSettings: [ReceiverSettings] { lock.withLock { shown } }

    func apply(_ settings: [ReceiverSettings]) throws {
        log.note(settings)
        var real = settings
        if kind == .ignoresGainAndNotches {
            for i in real.indices {
                real[i].gain = .fixed(dB: 40)
                real[i].driverOptions = nil
            }
        }
        if kind == .missesOneTuning {
            for i in real.indices where real[i].centerFrequencyHz == Self.missedCenterHz { real[i].centerFrequencyHz -= Self.missHz }
        }
        try inner.apply(real)
        lock.withLock { shown = settings }
    }

    func makeBlockStream() -> AsyncStream<IQBlock> { blockStream() }

    func deliver(to outlet: any BlockOutlet) {
        switch kind {
        case .losesSamples:
            // Gaps of 0.12 s, longer than a measurement: some fall wholly
            // inside one.
            var number = 0
            inner.deliver(to: ChangingOutlet(outlet) { block in
                number += 1
                return number % 20 >= 6 ? block : nil
            })
        case .missesOneTuning:
            inner.deliver(to: ChangingOutlet(outlet) { block in
                // The receiver does not know that it missed.
                var block = block
                if block.centerFrequency == Self.missedCenterHz - Self.missHz { block.centerFrequency = Self.missedCenterHz }
                return block
            })
        case .lagsBehind: inner.deliver(to: LateOutlet(outlet, seconds: 0.2))
        default: inner.deliver(to: outlet)
        }
    }

    func stop() { inner.stop() }
    func close() { inner.close() }
}
#endif

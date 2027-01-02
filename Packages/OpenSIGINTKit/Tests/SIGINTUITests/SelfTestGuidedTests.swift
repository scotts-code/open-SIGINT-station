// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import SIGINTAudio
import SIGINTCore
import SIGINTProfiles
import SIGINTSources
@testable import SIGINTUI
import XCTest

/// The self-test's guided steps, on a simulated receiver whose cables can be
/// pulled.
@MainActor
final class SelfTestGuidedTests: XCTestCase {
    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func makeController() throws -> (StationController, Cables) {
        let driver = PluggableDriver()
        let controller = StationController(drivers: [driver],
                                           profileDirectory: directory.appendingPathComponent("Profiles"),
                                           recordingsDirectory: directory.appendingPathComponent("Recordings"),
                                           historyRows: 64,
                                           sessionURL: directory.appendingPathComponent("session.json"))
        controller.scanReceivers()
        controller.open(try XCTUnwrap(controller.catalog.first?.devices.first))
        XCTAssertNil(controller.errorMessage)
        // Short, and forgiving about time: build machines are slow and shared.
        var limits = SelfTestLimits()
        limits.settleSeconds = 0.06
        limits.startTimeout = 20
        limits.levelSeconds = 0.05
        limits.recordingSeconds = 0.5
        limits.noticeSeconds = 15
        limits.antennaWait = 0.5
        limits.lookSeconds = 0.2
        controller.selfTest.limits = limits
        return (controller, driver.cables)
    }

    private func wait(_ timeout: Double = 60, until condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else { return XCTFail("timed out") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    /// Runs `checks`, answering each prompt with its first choice, or as
    /// `answers` says by title, after doing what `doing` has for it.
    private func run(_ controller: StationController, _ checks: [SelfTestCheck], answers: [String: String] = [:],
                     doing: [String: () async throws -> Void] = [:]) async throws -> (report: SelfTestReport, asked: [String]) {
        let test = controller.selfTest
        test.chosenChecks = checks
        test.start()
        var asked: [String] = []
        let deadline = Date().addingTimeInterval(120)
        while test.isRunning {
            guard Date() < deadline else {
                XCTFail("timed out at: \(test.activity)")
                test.stop()
                break
            }
            if let prompt = test.prompt, asked.last != prompt.title {
                asked.append(prompt.title)
                try await doing[prompt.title]?()
                if let answer = answers[prompt.title] ?? prompt.choices.first?.id { test.answer(answer) }
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        return (try XCTUnwrap(test.report), asked)
    }

    /// Puts these signals on the antenna, and waits until the buffer shows
    /// it. Blocks from before can still be queued on a slow computer, while a
    /// person takes a moment to answer.
    private func antenna(_ emitters: [SimulatedEmitter], _ cables: Cables, _ controller: StationController) async throws {
        func power() -> Double? {
            let channel = controller.displayedChannel
            guard let end = controller.capture.sampleRange(channel: channel)?.upperBound,
                  let slice = controller.capture.slice(channel: channel, range: max(0, end - 20_000) ..< end), slice.missingSamples == 0
            else { return nil }
            let sum: Double = slice.samples.reduce(0.0) { $0 + Double($1) * Double($1) }
            return 10 * log10(max(sum / Double(slice.samples.count), 1e-20))
        }
        try await wait { power() != nil }
        let before = try XCTUnwrap(power())
        cables.receiver?.inner.emitters = emitters
        try await wait { power().map { abs($0 - before) > 10 } ?? false }
    }

    private func outcomes(_ report: SelfTestReport) -> [SelfTestCheck: SelfTestOutcome] {
        Dictionary(uniqueKeysWithValues: report.results.map { ($0.check, $0.outcome) })
    }

    // MARK: Whole steps

    func testListeningAndTheAntennaStep() async throws {
        let (controller, cables) = try makeController()
        defer { controller.close() }
        let settings = controller.channelSettings, audio = controller.audio
        var heard: DemodSettings?
        let run = try await run(controller, [.listening, .watching, .antenna], doing: [
            "How does it sound?": { heard = controller.audio.enabled ? controller.audio.demod : nil },
            "Unplug the antenna": { try await self.antenna([], cables, controller) },
            "Plug the antenna back in": { try await self.antenna(SimulatedEmitter.defaultScene, cables, controller) },
        ])
        // The main window is not on a screen here, so there is nothing to watch.
        XCTAssertEqual(outcomes(run.report), [.listening: .passed, .watching: .notTested, .antenna: .passed], run.report.text())
        XCTAssertEqual(run.asked, ["Listen to a station", "How does it sound?", "Unplug the antenna", "Plug the antenna back in"])
        // On the simulated station.
        XCTAssertEqual(heard?.vfoFrequency ?? 0, 98.1e6, accuracy: 1)
        XCTAssertEqual(heard?.mode, .wfm)
        XCTAssertEqual(controller.audio, audio)
        XCTAssertEqual(controller.channelSettings, settings)
        XCTAssertNil(controller.selfTest.prompt)
    }

    /// The button pressed before the plug moves: the step measures on until
    /// the signal goes, and until it is back.
    func testTheAntennaStepWaitsForTheSignalToChange() async throws {
        let (controller, cables) = try makeController()
        defer { controller.close() }
        controller.selfTest.limits.antennaWait = 30
        func later(_ emitters: [SimulatedEmitter]) {
            Task {
                try await Task.sleep(for: .seconds(1))
                cables.receiver?.inner.emitters = emitters
            }
        }
        let run = try await run(controller, [.antenna], doing: [
            "Unplug the antenna": { later([]) },
            "Plug the antenna back in": { later(SimulatedEmitter.defaultScene) },
        ])
        XCTAssertEqual(outcomes(run.report), [.antenna: .passed], run.report.text())
        XCTAssertTrue(run.report.text().contains("and came back"), run.report.text())
    }

    /// The wrong antenna unplugged: nothing changes, and the report says so.
    func testAnAntennaThatMakesNoDifferenceNeedsALook() async throws {
        let (controller, _) = try makeController()
        defer { controller.close() }
        let run = try await run(controller, [.antenna], answers: ["Plug the antenna back in": SelfTestController.skip])
        XCTAssertEqual(outcomes(run.report), [.antenna: .attention], run.report.text())
    }

    func testEveryStepCanBeSkipped() async throws {
        let (controller, _) = try makeController()
        defer { controller.close() }
        let skip = SelfTestController.skip
        let run = try await run(controller, SelfTestCheck.allCases.filter(\.isGuided), answers: [
            "Listen to a station": skip, "Unplug the antenna": skip, "Unplug the USB cable": skip, "Put the Mac to sleep": skip,
        ])
        XCTAssertEqual(run.asked.count, 4)
        XCTAssertEqual(run.report.count(.notTested), 5, run.report.text())
        XCTAssertNil(run.report.stopped)
        XCTAssertNotNil(controller.receiver)
    }

    /// Out long enough for the app to give up on the receiver and close it.
    func testUnpluggingTheUSBCableAndPluggingItBackIn() async throws {
        let (controller, cables) = try makeController()
        defer { controller.close() }
        let settings = controller.channelSettings
        var gaveUp = false
        let run = try await run(controller, [.usb, .recording], doing: [
            "Unplug the USB cable": { cables.usb = false },
            "Plug the USB cable back in": {
                Task { @MainActor in
                    try? await self.wait { controller.openDevice == nil }
                    gaveUp = controller.openDevice == nil
                    cables.usb = true
                }
            },
        ])
        XCTAssertTrue(gaveUp)
        XCTAssertEqual(outcomes(run.report), [.usb: .passed, .recording: .passed], run.report.text())
        XCTAssertEqual(controller.channelSettings, settings)
        XCTAssertNotNil(controller.receiver)
    }

    func testAReceiverThatStaysAwayFailsTheUSBStep() async throws {
        let (controller, cables) = try makeController()
        defer { controller.close() }
        controller.selfTest.limits.plugSeconds = 5
        let run = try await run(controller, [.usb], doing: ["Unplug the USB cable": { cables.usb = false }])
        XCTAssertEqual(outcomes(run.report), [.usb: .failed], run.report.text())
    }

    func testSleepAndWake() async throws {
        let (controller, _) = try makeController()
        defer { controller.close() }
        let settings = controller.channelSettings
        var released = false
        let run = try await run(controller, [.sleep, .recording], doing: ["Put the Mac to sleep": {
            controller.systemWillSleep()
            released = controller.receiver == nil
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(300))
                controller.systemDidWake()
            }
        }])
        XCTAssertTrue(released)
        XCTAssertEqual(outcomes(run.report), [.sleep: .passed, .recording: .passed], run.report.text())
        XCTAssertEqual(controller.channelSettings, settings)
    }

    /// Any other sleep still ends the test, and the user's settings come back.
    func testSleepInAnotherStepEndsTheTest() async throws {
        let (controller, _) = try makeController()
        defer { controller.close() }
        let settings = controller.channelSettings
        controller.selfTest.chosenChecks = [.antenna]
        controller.selfTest.start()
        try await wait { controller.selfTest.prompt != nil }
        controller.systemWillSleep()
        XCTAssertFalse(controller.selfTest.isRunning)
        XCTAssertNil(controller.selfTest.prompt)
        XCTAssertNil(controller.receiver)
        controller.systemDidWake()
        try await wait { controller.receiver != nil }
        XCTAssertEqual(controller.channelSettings, settings)
    }

    /// An app that quit during the USB step shows what it had at the next launch.
    func testAReportSurvivesTheAppQuitting() async throws {
        let (controller, _) = try makeController()
        controller.selfTest.chosenChecks = [.recording, .usb, .sleep]
        controller.selfTest.start()
        try await wait { controller.selfTest.prompt != nil }
        // What a crash would leave behind.
        let folder = directory.appendingPathComponent("Self-Tests")
        let copy = directory.appendingPathComponent("copy")
        try FileManager.default.copyItem(at: folder, to: copy)
        controller.close()
        try FileManager.default.removeItem(at: folder)
        try FileManager.default.moveItem(at: copy, to: folder)

        let (next, _) = try makeController()
        defer { next.close() }
        let report = try XCTUnwrap(next.selfTest.report)
        XCTAssertEqual(outcomes(report), [.recording: .passed, .usb: .failed, .sleep: .notTested], report.text())
        XCTAssertEqual(report.stopped, "the app quit during the test.")
        // Only once.
        let (later, _) = try makeController()
        defer { later.close() }
        XCTAssertNil(later.selfTest.report)
    }

    func testPartsOfTheTest() async {
        let test = SelfTestController(directory: nil)
        XCTAssertFalse(test.results.contains { $0.check.isGuided })
        test.part = .guided
        XCTAssertEqual(test.results.map(\.check), [.listening, .watching, .antenna, .usb, .sleep])
        test.part = .both
        // All but the 30-minute run, which has its own switch. The guided
        // steps come last, so the start needs nobody.
        XCTAssertEqual(test.results.count, SelfTestCheck.allCases.count - 1)
        XCTAssertEqual(test.results.suffix(5).map(\.check.isGuided), [true, true, true, true, true])
    }

    // MARK: Rules

    func testListeningRule() async {
        func judge(_ heard: HeardSound, breaks: Int = 0, made: Bool = true) -> SelfTestOutcome {
            SelfTestJudge.listening(heard, breaks: breaks, seconds: 10, wasMade: made).outcome
        }
        XCTAssertEqual(judge(.clear), .passed)
        XCTAssertEqual(judge(.clear, breaks: 5), .attention)
        XCTAssertEqual(judge(.broken, breaks: 5), .failed)
        XCTAssertEqual(judge(.silent), .failed)
        XCTAssertEqual(judge(.silent, made: false), .failed)
    }

    func testWatchingRule() async {
        func judge(_ seen: SeenMotion, _ rate: Double) -> SelfTestOutcome {
            SelfTestJudge.watching(seen, linesPerSecond: rate, wanted: 30).outcome
        }
        XCTAssertEqual(judge(.smooth, 29), .passed)
        XCTAssertEqual(judge(.smooth, 5), .attention)
        XCTAssertEqual(judge(.jerky, 29), .attention)
        XCTAssertEqual(judge(.jerky, 5), .failed)
        XCTAssertEqual(judge(.still, 0), .failed)
    }

    func testAntennaRule() async {
        func level(_ dB: Double) -> SelfTestJudge.Level { SelfTestJudge.Level(levelDB: dB, noiseDB: -90) }
        func judge(_ before: Double, _ unplugged: Double, _ after: Double?) -> SelfTestOutcome {
            SelfTestJudge.antenna(before: level(before), unplugged: level(unplugged), after: after.map(level), limits: SelfTestLimits()).outcome
        }
        XCTAssertEqual(judge(-50, -88, -51), .passed)
        XCTAssertEqual(judge(-50, -88, nil), .passed)
        XCTAssertEqual(judge(-74, -90, -74), .passed)
        XCTAssertEqual(judge(-50, -52, -50), .attention)
        XCTAssertEqual(judge(-50, -88, -70), .attention)
        XCTAssertEqual(judge(-80, -90, -80), .notTested)
    }
}

/// The simulated receiver's USB cable, and the receiver opened last.
private final class Cables: @unchecked Sendable {
    private let lock = NSLock()
    private var isIn = true
    private weak var last: PluggableReceiver?

    var usb: Bool {
        get { lock.withLock { isIn } }
        set { lock.withLock { isIn = newValue } }
    }
    var receiver: PluggableReceiver? {
        get { lock.withLock { last } }
        set { lock.withLock { last = newValue } }
    }
}

private struct PluggableDriver: ReceiverDriver {
    let name = "Simulated"
    let cables = Cables()
    var unavailableReason: String? { nil }

    func devices() throws -> [ReceiverDeviceInfo] { cables.usb ? try SimulatedReceiverDriver().devices() : [] }

    func open(_ device: ReceiverDeviceInfo, settings: [ReceiverSettings], profile: ReceiverProfile?) throws -> any ReceiverSource {
        guard cables.usb else { throw ReceiverError.deviceNotFound(device.name) }
        let receiver = PluggableReceiver(inner: try SimulatedReceiver(settings: settings), cables: cables)
        cables.receiver = receiver
        return receiver
    }
}

private final class PluggableReceiver: ReceiverSource, @unchecked Sendable {
    let inner: SimulatedReceiver
    let cables: Cables

    init(inner: SimulatedReceiver, cables: Cables) {
        self.inner = inner
        self.cables = cables
    }

    var profile: ReceiverProfile { inner.profile }
    var deviceName: String { inner.deviceName }
    var info: SignalSourceInfo { inner.info }
    var state: ReceiverState { inner.state }
    var channelSettings: [ReceiverSettings] { inner.channelSettings }
    func apply(_ settings: [ReceiverSettings]) throws { try inner.apply(settings) }

    func makeBlockStream() -> AsyncStream<IQBlock> { blockStream() }

    /// Nothing comes while the cable is out, nor later from a stream that
    /// was running when it was pulled.
    func deliver(to outlet: any BlockOutlet) {
        let cables = cables
        var pulled = false
        inner.deliver(to: ChangingOutlet(outlet) { block in
            pulled = pulled || !cables.usb
            return pulled ? nil : block
        })
    }

    func stop() { inner.stop() }
    func close() { inner.close() }
}
#endif

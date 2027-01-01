// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
@testable import SIGINTUI
import SIGINTAnalysis
import SIGINTAudio
import SIGINTSources
import XCTest

@MainActor
final class ListenRangeTests: XCTestCase {
    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func listeningController() throws -> StationController {
        let controller = StationController(drivers: [SimulatedReceiverDriver()],
                                           profileDirectory: directory.appendingPathComponent("Profiles"),
                                           recordingsDirectory: directory.appendingPathComponent("Recordings"),
                                           historyRows: 64,
                                           sessionURL: directory.appendingPathComponent("session.json"))
        controller.scanReceivers()
        let device = try XCTUnwrap(controller.catalog.first?.devices.first)
        controller.open(device)
        controller.audio.output = .fileOnly
        controller.setAudioEnabled(true)
        return controller
    }

    func testRangeIsTheCleanPartOfTheTunedSpan() async throws {
        let controller = try listeningController()
        defer { controller.close() }
        let settings = try XCTUnwrap(controller.displayedSettings)
        let range = try XCTUnwrap(controller.listenRange)
        // The usable bandwidth (1.6 MHz at 2 MS/s), not the whole capture.
        XCTAssertLessThan(controller.usableWidth, settings.sampleRate)
        XCTAssertEqual(range.lowerBound, settings.centerFrequencyHz - controller.usableWidth / 2, accuracy: 1)
        XCTAssertEqual(range.upperBound, settings.centerFrequencyHz + controller.usableWidth / 2, accuracy: 1)
        XCTAssertTrue(controller.canListen(at: settings.centerFrequencyHz + settings.sampleRate / 4))
        XCTAssertFalse(controller.canListen(at: settings.centerFrequencyHz + settings.sampleRate))
        XCTAssertFalse(controller.listeningOutsideReceiver)
        XCTAssertNil(controller.listenAlert)
    }

    func testVFOLeftOutsideIsReportedAndCanComeBack() async throws {
        let controller = try listeningController()
        defer { controller.close() }
        let settings = try XCTUnwrap(controller.displayedSettings)
        controller.setVFO(settings.centerFrequencyHz + 2 * settings.sampleRate)
        XCTAssertTrue(controller.listeningOutsideReceiver)
        XCTAssertNotNil(controller.listenAlert)
        controller.bringVFOIntoReceiverSpan()
        XCTAssertFalse(controller.listeningOutsideReceiver)
        // The simulated receiver has no center spike, so the VFO goes to the center.
        XCTAssertEqual(controller.audio.demod.vfoFrequency, settings.centerFrequencyHz, accuracy: 1)
    }

    func testMoveReceiverThereTunesAndListens() async throws {
        let controller = try listeningController()
        defer { controller.close() }
        let settings = try XCTUnwrap(controller.displayedSettings)
        let wanted = settings.centerFrequencyHz + 3 * settings.sampleRate
        XCTAssertTrue(controller.receiverCanReach(wanted))
        controller.moveReceiver(toListenAt: wanted)
        XCTAssertEqual(controller.audio.demod.vfoFrequency, wanted, accuracy: 1)
        XCTAssertEqual(try XCTUnwrap(controller.displayedSettings?.centerFrequencyHz), wanted, accuracy: 1)
        XCTAssertTrue(controller.canListen(at: wanted))
    }

    func testFrequencyBeyondTheReceiverIsNotOffered() async throws {
        let controller = try listeningController()
        defer { controller.close() }
        let before = try XCTUnwrap(controller.displayedSettings?.centerFrequencyHz)
        XCTAssertFalse(controller.receiverCanReach(50e9))
        controller.moveReceiver(toListenAt: 50e9)
        XCTAssertEqual(try XCTUnwrap(controller.displayedSettings?.centerFrequencyHz), before, accuracy: 1)
    }

    func testRangeText() async {
        XCTAssertEqual(StationController.rangeText(87.5e6 ... 89.5e6), "87.500–89.500 MHz")
    }

    func testSlidingAwayHoldsTheVFOInsideTheCleanSpan() async throws {
        let controller = try listeningController()
        defer { controller.close() }
        let settings = try XCTUnwrap(controller.displayedSettings)
        let center = settings.centerFrequencyHz
        controller.setVFO(center)
        // Slide up by 40% of the clean span: the VFO stays put.
        let clean = controller.usableWidth
        controller.slideTuner(by: 0.4 * clean)
        XCTAssertEqual(controller.audio.demod.vfoFrequency, center, accuracy: 1)
        // Further: the VFO would leave, so it is held inside with its filter.
        controller.slideTuner(by: 0.2 * clean)
        let range = try XCTUnwrap(controller.listenRange)
        let passband = controller.audio.demod.mode.passband(bandwidth: controller.audio.demod.bandwidth)
        XCTAssertGreaterThanOrEqual(controller.audio.demod.vfoFrequency + passband.low, range.lowerBound - 1)
        XCTAssertTrue(controller.canListen(at: controller.audio.demod.vfoFrequency))
    }

    func testBackAndForwardThroughReceiverAndListenFrequencies() async throws {
        let controller = try listeningController()
        defer { controller.close() }
        let start = try XCTUnwrap(controller.displayedSettings?.centerFrequencyHz)
        let vfo = controller.audio.demod.vfoFrequency
        controller.tune(to: start + 5e6)
        controller.slideTuner(by: 1e3) // the same run: one step
        controller.settleTuningHistory()
        XCTAssertEqual(controller.receiverHistory.entries.count, 2)
        controller.stepReceiverHistory(-1)
        XCTAssertEqual(try XCTUnwrap(controller.displayedSettings?.centerFrequencyHz), start, accuracy: 1)
        controller.stepReceiverHistory(1)
        XCTAssertEqual(try XCTUnwrap(controller.displayedSettings?.centerFrequencyHz), start + 5e6 + 1e3, accuracy: 1)
        XCTAssertFalse(controller.receiverHistory.canGoForward)
        // The VFO went along with the receiver; Back listens where it was
        // before, moving the receiver since that is now out of its span.
        controller.settleTuningHistory()
        XCTAssertTrue(controller.listenHistory.canGoBack)
        controller.goToListenHistory(0)
        XCTAssertEqual(controller.audio.demod.vfoFrequency, vfo, accuracy: 1)
        XCTAssertTrue(controller.canListen(at: vfo))
    }

    func testStepsAndDragsStopAtTheCleanEdge() async throws {
        let controller = try listeningController()
        defer { controller.close() }
        let range = try XCTUnwrap(controller.listenRange)
        controller.setVFOInsideCapture(range.upperBound + 150_000)
        XCTAssertEqual(controller.audio.demod.vfoFrequency, range.upperBound, accuracy: 1)
        controller.setVFOInsideCapture(range.lowerBound - 150_000)
        XCTAssertEqual(controller.audio.demod.vfoFrequency, range.lowerBound, accuracy: 1)
    }

    func testReceiverFollowsListen() async throws {
        let controller = try listeningController()
        defer {
            controller.receiverFollowsListen = false
            controller.close()
        }
        controller.receiverFollowsListen = true
        let start = try XCTUnwrap(controller.displayedSettings?.centerFrequencyHz)
        let range = try XCTUnwrap(controller.listenRange)
        // A small move inside the clean span, clear of the center, leaves
        // the receiver alone.
        let near = start + 200_000
        controller.setVFOInsideCapture(near)
        XCTAssertEqual(controller.displayedSettings?.centerFrequencyHz, start)
        XCTAssertEqual(controller.audio.demod.vfoFrequency, near, accuracy: 1)
        // Past the clean edge: the receiver comes along and Listen goes
        // exactly there, clear of the center spike.
        let far = range.upperBound + 300_000
        controller.setVFOInsideCapture(far)
        XCTAssertEqual(controller.audio.demod.vfoFrequency, far, accuracy: 1)
        XCTAssertNotEqual(controller.displayedSettings?.centerFrequencyHz, start)
        XCTAssertTrue(controller.listeningClear)
        // Retuning the receiver carries Listen along by the same shift.
        let center = try XCTUnwrap(controller.displayedSettings?.centerFrequencyHz)
        controller.tune(to: center + 5e6)
        XCTAssertEqual(controller.audio.demod.vfoFrequency, far + 5e6, accuracy: 1)
        XCTAssertTrue(controller.listeningClear)
        // Listening onto the center spike moves the receiver off it.
        let now = try XCTUnwrap(controller.displayedSettings?.centerFrequencyHz)
        controller.setVFO(now)
        if controller.receiverHasCenterSpike {
            XCTAssertNotEqual(controller.displayedSettings?.centerFrequencyHz, now)
            XCTAssertFalse(controller.listeningOnReceiverCenter)
        }
    }

    /// A gain slider drag goes to the receiver off the main thread, newest
    /// first, and ends with the receiver on the last value.
    func testGainDragReachesTheReceiverWithTheLastValue() async throws {
        let controller = try listeningController()
        defer { controller.close() }
        for dB in stride(from: 20.0, through: 50.0, by: 1) {
            controller.updateSettings(forChannel: 0) { $0.gain = .fixed(dB: dB) }
        }
        XCTAssertEqual(controller.channelSettings.first?.gain, .fixed(dB: 50))
        for _ in 0 ..< 100 where controller.receiver?.channelSettings.first?.gain != .fixed(dB: 50) || controller.gainSendRunning {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(controller.receiver?.channelSettings.first?.gain, .fixed(dB: 50))
        XCTAssertFalse(controller.gainSendRunning)
    }

    func testGainDragBackAndForthEndsOnTheLastValue() async throws {
        let controller = try listeningController()
        defer { controller.close() }
        controller.updateSettings(forChannel: 0) { $0.gain = .fixed(dB: 30) }
        for _ in 0 ..< 100 where controller.gainSendRunning { try await Task.sleep(for: .milliseconds(10)) }
        // Out and back to where the receiver already is, while sends run.
        for dB in [31.0, 32, 33, 32, 31, 30, 31, 30] {
            controller.updateSettings(forChannel: 0) { $0.gain = .fixed(dB: dB) }
        }
        XCTAssertNil(controller.errorMessage)
        for _ in 0 ..< 200 where controller.gainSendRunning { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(controller.gainSendRunning)
        XCTAssertEqual(controller.receiver?.channelSettings.first?.gain, .fixed(dB: 30))
    }

    func testZoomStepsThroughTheSpansAndUsualFilterWidthsFitTheMode() async throws {
        let controller = try listeningController()
        defer {
            controller.listenZoom.span = nil
            controller.close()
        }
        controller.listenZoom.span = 50_000
        controller.stepZoomSpan(by: -1)
        XCTAssertEqual(controller.listenZoom.span, 25_000)
        controller.stepZoomSpan(by: 2)
        XCTAssertEqual(controller.listenZoom.span, 100_000)
        controller.stepZoomSpan(by: -20)
        XCTAssertEqual(controller.listenZoom.span, VFOZoomAnalyzer.spans.first)
        for mode in DemodMode.allCases {
            let widths = StationController.usualFilterWidths(for: mode)
            XCTAssertFalse(widths.isEmpty)
            XCTAssertTrue(widths.allSatisfy { mode.bandwidthRange.contains($0) })
        }
        XCTAssertTrue(StationController.usualFilterWidths(for: .usb).contains(2_700))
    }
}
#endif

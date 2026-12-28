// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(Observation)
@testable import SIGINTUI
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

    func testRangeIsTheTunedSpan() async throws {
        let controller = try listeningController()
        defer { controller.close() }
        let settings = try XCTUnwrap(controller.displayedSettings)
        let range = try XCTUnwrap(controller.listenRange)
        XCTAssertEqual(range.lowerBound, settings.centerFrequencyHz - settings.sampleRate / 2, accuracy: 1)
        XCTAssertEqual(range.upperBound, settings.centerFrequencyHz + settings.sampleRate / 2, accuracy: 1)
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
}
#endif

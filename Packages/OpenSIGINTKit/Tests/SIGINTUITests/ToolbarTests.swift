// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import SIGINTSources
@testable import SIGINTUI
import XCTest

/// The toolbar's Start button and frequency fields.
final class ToolbarTests: XCTestCase {
    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    @MainActor
    private func closedController() -> StationController {
        let controller = StationController(drivers: [SimulatedReceiverDriver()],
                                           profileDirectory: directory.appendingPathComponent("Profiles"),
                                           recordingsDirectory: directory.appendingPathComponent("Recordings"),
                                           historyRows: 64,
                                           sessionURL: directory.appendingPathComponent("session.json"))
        controller.scanReceivers()
        controller.audio.output = .fileOnly
        return controller
    }

    @MainActor
    private func controller() throws -> StationController {
        let controller = closedController()
        controller.open(try XCTUnwrap(controller.catalog.first?.devices.first))
        XCTAssertNotNil(controller.receiver)
        return controller
    }

    func testTypedMegahertz() {
        XCTAssertEqual(StationController.hertz(megahertz: " 146.52 "), 146_520_000)
        for bad in ["", "abc", "0", "-7", "nan", "inf"] { XCTAssertNil(StationController.hertz(megahertz: bad), bad) }
        XCTAssertEqual(StationController.megahertzText(7_074_000), "7.074000")
    }

    @MainActor
    func testStartOpensTheReceiverStopped() async throws {
        let controller = try controller()
        let name = controller.sourceName
        let center = try XCTUnwrap(controller.displayedSettings?.centerFrequencyHz) + 250_000
        controller.tune(to: center)
        XCTAssertNil(controller.startableReceiver, "nothing to start while it runs")
        controller.stop()
        XCTAssertEqual(controller.startableReceiver?.name, name)
        controller.startLastReceiver()
        XCTAssertEqual(controller.sourceName, name)
        XCTAssertEqual(controller.displayedSettings?.centerFrequencyHz, center, "with the settings it had")
        controller.close()
    }

    @MainActor
    func testStartHasNothingToOpenAtFirst() async {
        let controller = closedController()
        XCTAssertNil(controller.startableReceiver)
        controller.startLastReceiver()
        XCTAssertNil(controller.sourceName)
    }

    @MainActor
    func testTypedListenFrequencyInsideTheSpan() async throws {
        let controller = try controller()
        defer { controller.close() }
        controller.setAudioEnabled(true)
        let wanted = try XCTUnwrap(controller.listenRange).lowerBound + 100_000
        XCTAssertTrue(controller.enterListenFrequency(StationController.megahertzText(wanted)))
        XCTAssertEqual(controller.audio.demod.vfoFrequency, wanted, accuracy: 1)
        XCTAssertNil(controller.waitingListenEntry)
        XCTAssertFalse(controller.enterListenFrequency("x"))
    }

    @MainActor
    func testTypedListenFrequencyOutsideTheSpanAsks() async throws {
        let controller = try controller()
        defer { controller.close() }
        controller.receiverFollowsListen = false
        controller.setAudioEnabled(true)
        let before = controller.audio.demod.vfoFrequency
        let wanted = try XCTUnwrap(controller.listenRange).upperBound + 3e6
        controller.requestListening(at: wanted)
        XCTAssertEqual(controller.waitingListenEntry, wanted)
        XCTAssertEqual(controller.audio.demod.vfoFrequency, before, "Listen stays until it is answered")
        controller.moveReceiverToWaitingEntry()
        XCTAssertNil(controller.waitingListenEntry)
        XCTAssertEqual(controller.audio.demod.vfoFrequency, wanted, accuracy: 1)
        XCTAssertTrue(controller.canListen(at: wanted))
    }

    @MainActor
    func testAWaitingEntryEndsWhenTheReceiverGetsThere() async throws {
        let controller = try controller()
        defer { controller.close() }
        controller.receiverFollowsListen = false
        controller.setAudioEnabled(true)
        let wanted = try XCTUnwrap(controller.listenRange).upperBound + 3e6
        controller.requestListening(at: wanted)
        controller.enterReceiverFrequency(StationController.megahertzText(wanted))
        XCTAssertNil(controller.waitingListenEntry)
    }
}
#endif

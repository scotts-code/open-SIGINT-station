// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
@testable import SIGINTDisplay
import SIGINTSources
@testable import SIGINTUI
import XCTest

/// The details pane follows the active box.
@MainActor
final class DetailsPaneTests: XCTestCase {
    private let suite = "details-pane-tests"
    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: directory)
    }

    /// A station on the simulated receiver with a second or so of lines.
    private func makeController(lines: Int = 30) async throws -> StationController {
        let controller = StationController(drivers: [SimulatedReceiverDriver()],
                                           profileDirectory: directory.appendingPathComponent("Profiles"),
                                           recordingsDirectory: directory.appendingPathComponent("Recordings"),
                                           historyRows: 64,
                                           sessionURL: directory.appendingPathComponent("session.json"),
                                           layout: WindowLayout(defaults: try XCTUnwrap(UserDefaults(suiteName: suite))))
        controller.scanReceivers()
        let device = try XCTUnwrap(controller.catalog.first?.devices.first)
        controller.open(device)
        try await wait { controller.displayHistory.count >= lines }
        return controller
    }

    private func wait(_ timeout: Double = 30, until condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else { return XCTFail("timed out") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    /// Draws a box over the newest `lines` lines.
    private func draw(_ controller: StationController, lines: Int = 6, around center: Double = 10e6) throws -> WaterfallRegion {
        let newest = try XCTUnwrap(controller.displayHistory.newestNumber)
        controller.selectRegion(fromLine: newest - lines, toLine: newest, frequencies: center - 50e3, center + 50e3)
        return try XCTUnwrap(controller.selection)
    }

    func testShowsAndMeasuresTheActiveBox() async throws {
        let controller = try await makeController()
        defer { controller.close() }
        controller.updateDetails()
        XCTAssertNil(controller.detailsInspector, "nothing selected")
        let region = try draw(controller)
        controller.updateDetails()
        let inspector = try XCTUnwrap(controller.detailsInspector)
        XCTAssertEqual(inspector.selectionID, controller.activeSelectionID)
        XCTAssertTrue(controller.inspectors.isEmpty, "the pane is no inspector window, so an analysis doesn't save it")
        try await wait { inspector.hasMeasured }
        XCTAssertEqual(controller.detailsFacts(of: region).map(\.name), ["Center", "Width", "Time", "Signals"])
        controller.updateDetails()
        XCTAssertTrue(controller.detailsInspector === inspector, "the same box is not cut out again")
        let window = try XCTUnwrap(controller.openDetailsInWindow())
        XCTAssertEqual(controller.inspector(id: window)?.selectionID, controller.activeSelectionID)
    }

    func testFollowsToAnotherBoxAndLetsGo() async throws {
        let controller = try await makeController()
        defer { controller.close() }
        _ = try draw(controller)
        controller.updateDetails()
        let first = try XCTUnwrap(controller.detailsInspector), firstID = try XCTUnwrap(controller.activeSelectionID)
        _ = try draw(controller, around: 10.2e6)
        controller.updateDetails()
        XCTAssertFalse(controller.detailsInspector === first)
        XCTAssertNotEqual(controller.detailsInspector?.selectionID, firstID)
        controller.hideSelection(id: try XCTUnwrap(controller.activeSelectionID))
        controller.updateDetails()
        XCTAssertNil(controller.detailsInspector)
        controller.activateSelection(id: firstID)
        controller.updateDetails()
        XCTAssertEqual(controller.detailsInspector?.selectionID, firstID)
        controller.layout.showsDetails = false
        controller.updateDetails()
        XCTAssertNil(controller.detailsInspector, "a closed pane holds no signal")
    }

    private func carrier(_ id: Int, snr: Float = 20) -> TrackedCarrier {
        TrackedCarrier(id: id, slotID: id, frequency: 9_995_000 ... 10_005_000, firstSeen: 0, lastSeen: 1,
                       peakLevelDB: -60, snrDB: snr, status: .new, isOn: true)
    }

    func testAPickedCarrierIsFollowedUntilABoxIsPicked() async throws {
        let controller = try await makeController()
        defer { controller.close() }
        _ = try draw(controller)
        let box = try XCTUnwrap(controller.activeSelectionID)
        controller.selectCarrier(carrier(7))
        XCTAssertEqual(controller.activeSelectionID, box, "the box stays on the waterfall")
        controller.carriers = [carrier(3), carrier(7, snr: 26)]
        XCTAssertEqual(controller.selectedCarrier?.snrDB, 26)
        controller.carriers = [carrier(3)]
        XCTAssertEqual(controller.selectedCarrier?.id, 7)
        XCTAssertEqual(controller.selectedCarrier?.isOn, false, "gone, and still shown")
        controller.activateSelection(id: box)
        XCTAssertNil(controller.selectedCarrier)
        controller.selectCarrier(carrier(7))
        controller.showSelectedCarrierCloseUp()
        XCTAssertNil(controller.selectedCarrier)
        XCTAssertNotEqual(controller.activeSelectionID, box)
    }

    func testABoxKnowsTheEventItWasMadeFrom() async throws {
        let controller = try await makeController()
        defer { controller.close() }
        let newest = try XCTUnwrap(controller.displayHistory.newestNumber)
        let event = SpectrumEvent(id: 41, kind: .newCarrier, channel: 0, startTime: 0, endTime: 1, firstLine: newest - 8, lastLine: newest - 4,
                                  firstSample: 0, lastSample: 1, sampleRate: 1, frequency: 9.95e6 ... 10.05e6, peakExcessDB: 20,
                                  peakLevelDB: -50, isOpen: false)
        controller.show(event)
        let box = try XCTUnwrap(controller.activeSelectionID)
        XCTAssertEqual(controller.eventBoxes[box], 41)
        controller.removeSelection(id: box)
        XCTAssertNil(controller.activeSelectionID)
        controller.undoDisplayEdit()
        XCTAssertEqual(controller.activeSelectionID, box)
        XCTAssertEqual(controller.eventBoxes[box], 41, "a box that Undo brings back still knows its event")
    }

    func testALargeBoxWaitsForAClick() async throws {
        let controller = try await makeController()
        defer { controller.close() }
        _ = try draw(controller)
        let i = try XCTUnwrap(controller.selections.indices.last)
        let samples = controller.selections[i].region.samples
        controller.selections[i].region.samples = samples.lowerBound ..< samples.lowerBound + StationController.detailsSampleLimit + 1
        controller.updateDetails()
        XCTAssertNil(controller.detailsInspector)
        if controller.hasRawSignal(controller.selections[i].region) {
            XCTAssertTrue(controller.detailsWait)
            controller.updateDetails(asked: true)
            XCTAssertNotNil(controller.detailsInspector)
        }
    }
}
#endif

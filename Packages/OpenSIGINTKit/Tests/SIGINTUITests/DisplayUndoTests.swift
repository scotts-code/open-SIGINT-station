// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import SIGINTCore
@testable import SIGINTDisplay
import SIGINTSources
import SIGINTOperations
@testable import SIGINTUI
import XCTest

/// Edit > Undo and Redo for markers, the analysis band, background zones
/// and boxes, and how long a discarded box keeps its raw signal.
@MainActor
final class DisplayUndoTests: XCTestCase {
    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func makeController() -> StationController {
        StationController(drivers: [SimulatedReceiverDriver()], profileDirectory: directory.appendingPathComponent("Profiles"),
                          recordingsDirectory: directory.appendingPathComponent("Recordings"), historyRows: 64,
                          sessionURL: directory.appendingPathComponent("session.json"))
    }

    /// A station receiving, with enough lines to draw boxes on.
    private func makeReceiving() async throws -> StationController {
        let controller = makeController()
        controller.scanReceivers()
        controller.open(try XCTUnwrap(controller.catalog.first?.devices.first))
        try await wait { controller.displayHistory.count >= 30 }
        return controller
    }

    private func wait(_ timeout: Double = 30, until condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else { return XCTFail("timed out") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    /// Draws a box and waits for the copy of its raw signal.
    @discardableResult
    private func draw(_ controller: StationController, lines: Int = 6) async throws -> Int {
        let newest = try XCTUnwrap(controller.displayHistory.newestNumber)
        controller.selectRegion(fromLine: newest - lines, toLine: newest, frequencies: 9.95e6, 10.05e6)
        await controller.holdTask?.value
        return try XCTUnwrap(controller.activeSelectionID)
    }

    private func names(_ controller: StationController) -> [String] { controller.displayUndo.done.map(\.name) }

    // MARK: Band, zones, markers

    func testStepsComeBackInOrderAndCanBeRedone() {
        let controller = makeController()
        controller.setAnalysisBand(7.0e6, 7.1e6)
        controller.removeAnalysisBand()
        controller.addBackgroundZone(7.2e6 ... 7.3e6)
        controller.addBackgroundZone(7.5e6 ... 7.6e6)
        controller.clearBackgroundZones()
        let a = controller.placeMarker(MeasureMarker(name: "A", frequency: 7e6))
        controller.removeMarker(id: a.id)

        controller.undoDisplayEdit()
        XCTAssertEqual(controller.markers, [a])
        controller.undoDisplayEdit()
        XCTAssertTrue(controller.markers.isEmpty)
        controller.undoDisplayEdit()
        XCTAssertEqual(controller.historySettings.backgroundZones, [7.2e6 ... 7.3e6, 7.5e6 ... 7.6e6])
        controller.undoDisplayEdit()
        controller.undoDisplayEdit()
        XCTAssertEqual(controller.historySettings.backgroundZones, [])
        controller.undoDisplayEdit()
        XCTAssertEqual(controller.manualBand, 7.0e6 ... 7.1e6)
        controller.undoDisplayEdit()
        XCTAssertNil(controller.manualBand)
        XCTAssertFalse(controller.canUndoDisplayEdit)
        controller.undoDisplayEdit()

        for _ in 0 ..< 5 { controller.redoDisplayEdit() }
        XCTAssertNil(controller.manualBand)
        XCTAssertEqual(controller.historySettings.backgroundZones, [])
        controller.redoDisplayEdit()
        XCTAssertEqual(controller.markers, [a])
        // A new change ends redoing.
        controller.setAnalysisBand(6.0e6, 6.1e6)
        XCTAssertFalse(controller.canRedoDisplayEdit)
    }

    func testADragIsOneStepAndTheNextDragAnother() {
        let controller = makeController()
        controller.setAnalysisBand(7.0e6, 7.1e6)
        for end in [7.3e6, 7.5e6] {
            controller.beginDisplayDrag()
            for step in 0 ... 10 { controller.setAnalysisBand(7.0e6, end - Double(10 - step) * 1e3) }
            controller.endDisplayDrag()
        }
        XCTAssertEqual(names(controller), ["Analysis Band", "Analysis Band", "Analysis Band"])
        controller.undoDisplayEdit()
        XCTAssertEqual(controller.manualBand, 7.0e6 ... 7.3e6)
        controller.undoDisplayEdit()
        XCTAssertEqual(controller.manualBand, 7.0e6 ... 7.1e6)
    }

    /// Undo Clear in the marker list skips the order; Undo afterwards must
    /// not take its markers away again.
    func testUndoClearOutOfOrderLeavesTheOtherStepsRight() {
        let controller = makeController()
        let a = controller.placeMarker(MeasureMarker(name: "A", frequency: 7e6))
        controller.clearMarkers()
        let b = controller.placeMarker(MeasureMarker(name: "B", frequency: 8e6))
        controller.restoreClearedMarkers()
        XCTAssertEqual(controller.markers, [a, b])
        XCTAssertFalse(controller.canRedoDisplayEdit)
        controller.undoDisplayEdit()
        XCTAssertEqual(controller.markers, [a])
    }

    func testOnlySoManyStepsAreKeptAndDroppedOnesAreReported() {
        let controller = makeController()
        var registered = 0, forgotten = 0
        controller.displayUndoHooks = DisplayUndoHooks(register: { _, _ in registered += 1 }, forget: { _ in forgotten += 1 })
        for i in 0 ..< DisplayUndo.limit + 3 { controller.placeMarker(MeasureMarker(frequency: 7e6 + Double(i))) }
        XCTAssertEqual(controller.displayUndo.done.count, DisplayUndo.limit)
        XCTAssertEqual(registered, DisplayUndo.limit + 3)
        XCTAssertEqual(forgotten, 3)
        controller.forgetDisplayEdits()
        XCTAssertFalse(controller.canUndoDisplayEdit)
        XCTAssertEqual(forgotten, DisplayUndo.limit + 3)
    }

    // MARK: Events

    func testClearedEventsStayAwayUntilUndo() {
        let controller = makeController()
        func event(_ id: Int, _ kind: SpectrumEventKind = .impulse, open: Bool = false, end: Double = 1) -> SpectrumEvent {
            SpectrumEvent(id: id, kind: kind, channel: 0, startTime: 0, endTime: end, firstLine: 1, lastLine: 5, firstSample: 0, lastSample: 10, sampleRate: 2e6,
                          frequency: 7e6 ... 7.1e6, peakExcessDB: 10, peakLevelDB: -50, isOpen: open)
        }
        controller.historySettings.shownKinds = [.impulse]
        controller.detections.events.apply([event(1), event(2, open: true), event(3, .newCarrier)])
        controller.selectedEventID = 1
        controller.clearEvents()
        XCTAssertTrue(controller.shownEvents.isEmpty)
        XCTAssertNil(controller.selectedEventID)
        XCTAssertEqual(controller.spectrumEvents.events.map(\.id), [3], "a kind not shown stays")
        controller.clearEvents()
        XCTAssertEqual(names(controller), ["Clear Events"])

        // One still going on is followed but stays off the list; a new one shows.
        controller.detections.events.apply([event(2, end: 9), event(4)])
        XCTAssertEqual(controller.shownEvents.map(\.id), [4])
        controller.forgetDisplayEdits()
        controller.undoDisplayEdit()
        XCTAssertEqual(controller.shownEvents.map(\.id), [1, 2, 4])
        XCTAssertEqual(controller.shownEvents[1].endTime, 9)
        controller.redoDisplayEdit()
        XCTAssertEqual(controller.shownEvents.map(\.id), [4])
        // Gone with the history.
        controller.detections.events.prune(before: 6)
        controller.undoDisplayEdit()
        XCTAssertTrue(controller.shownEvents.isEmpty)
    }

    // MARK: Boxes

    func testADiscardedBoxComesBackWithItsRawSignal() async throws {
        let controller = try await makeReceiving()
        defer { controller.close() }
        let id = try await draw(controller)
        let region = try XCTUnwrap(controller.selection)
        let bytes = controller.heldSignalBytes.disk
        XCTAssertGreaterThan(bytes, 0)
        controller.removeSelection(id: id)
        XCTAssertTrue(controller.selections.isEmpty)
        XCTAssertEqual(controller.heldSignalBytes.disk, 0)
        XCTAssertEqual(controller.discardedSignalBytes.disk, bytes)
        XCTAssertNotNil(controller.discardedSignalSummary)
        // Gone from the buffer meanwhile.
        controller.capture.setRollingDuration(0.05)
        try await wait { (controller.capture.sampleRange(channel: region.channel)?.lowerBound ?? 0) > region.samples.upperBound }

        controller.undoDisplayEdit()
        XCTAssertEqual(controller.activeSelectionID, id)
        XCTAssertEqual(controller.coverage(of: region).state, .full)
        XCTAssertEqual(controller.heldSignalBytes.disk, bytes)
        XCTAssertNil(controller.discardedSignalSummary)

        controller.redoDisplayEdit()
        XCTAssertTrue(controller.selections.isEmpty)
        XCTAssertEqual(controller.discardedSignalBytes.disk, bytes)
        // Its time is up: the box alone comes back.
        controller.releaseSignal(of: try XCTUnwrap(controller.discardedBoxes.first))
        controller.undoDisplayEdit()
        XCTAssertEqual(controller.selections.map(\.id), [id])
        XCTAssertEqual(controller.coverage(of: region).state, .displayOnly)
    }

    func testTheRawSignalGoesByItselfWhenTheTimeIsUp() async throws {
        let controller = try await makeReceiving()
        defer { controller.close() }
        controller.discardedSignalTime = .milliseconds(10)
        controller.removeSelection(id: try await draw(controller))
        try await wait { controller.discardedBoxes.isEmpty }
        XCTAssertEqual(controller.discardedSignalBytes.disk, 0)
        XCTAssertTrue(controller.canUndoDisplayEdit)
    }

    func testDiscardAllIsOneStepAndKeepsTheOrder() async throws {
        let controller = try await makeReceiving()
        defer { controller.close() }
        for lines in [5, 7, 9] { try await draw(controller, lines: lines) }
        controller.hideSelection(id: 2)
        controller.removeAllSelections()
        XCTAssertEqual(names(controller).last, "Discard All Selections")
        controller.undoDisplayEdit()
        XCTAssertEqual(controller.selections.map(\.id), [1, 2, 3])
        XCTAssertEqual(controller.activeSelectionID, 3)
        XCTAssertTrue(controller.discardedBoxes.isEmpty)
        controller.undoDisplayEdit()
        XCTAssertEqual(controller.selection(id: 2)?.isHidden, false)
        controller.undoDisplayEdit()
        XCTAssertEqual(controller.selections.map(\.id), [1, 2])
        controller.redoDisplayEdit()
        XCTAssertEqual(controller.selections.map(\.id), [1, 2, 3])
        // Undoing and redoing a hidden box leaves nothing behind for the next step.
        controller.redoDisplayEdit()
        XCTAssertEqual(controller.selection(id: 2)?.isHidden, true)
        controller.setAnalysisBand(9.9e6, 10e6)
        XCTAssertEqual(controller.displayUndo.done.last?.boxes.count, 0)
    }

    /// In memory there is a limit; a new box comes before a discarded one.
    func testANewBoxTakesTheRoomOfADiscardedOne() async throws {
        let controller = try await makeReceiving()
        defer { controller.close() }
        controller.heldSignalDirectory = nil
        let first = try await draw(controller)
        let bytes = controller.heldSignalBytes.memory
        XCTAssertGreaterThan(bytes, 0)
        controller.heldMemoryLimitOverride = bytes * 3 / 2
        controller.removeSelection(id: first)
        XCTAssertEqual(controller.discardedSignalBytes.memory, bytes)
        try await draw(controller)
        XCTAssertEqual(controller.activeSelection?.held?.shortened, false)
        XCTAssertEqual(controller.discardedSignalBytes.memory, 0)
        XCTAssertLessThanOrEqual(controller.heldSignalBytes.memory, bytes * 3 / 2)
    }
}
#endif

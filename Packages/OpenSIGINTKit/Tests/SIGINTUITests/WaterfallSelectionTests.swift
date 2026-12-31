// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import SIGINTCore
import SIGINTDecode
import SIGINTDetect
import SIGINTMeasure
import SIGINTSources
@testable import SIGINTUI
import XCTest

/// Boxes on the waterfall: their numbers, which ones stay, and the copy of
/// the raw signal each keeps for every tool.
@MainActor
final class WaterfallSelectionTests: XCTestCase {
    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    /// A station on the simulated receiver with a second or so of lines.
    private func makeController(lines: Int = 30) async throws -> StationController {
        let controller = StationController(drivers: [SimulatedReceiverDriver()],
                                           profileDirectory: directory.appendingPathComponent("Profiles"),
                                           recordingsDirectory: directory.appendingPathComponent("Recordings"),
                                           historyRows: 64,
                                           sessionURL: directory.appendingPathComponent("session.json"))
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

    /// Shortens the buffer and waits until a region has left it.
    private func ageOut(_ region: WaterfallRegion, _ controller: StationController) async throws {
        controller.capture.setRollingDuration(0.05)
        try await wait { (controller.capture.sampleRange(channel: region.channel)?.lowerBound ?? 0) > region.samples.upperBound }
    }

    func testEveryToolCanUseABoxAfterItLeavesTheBuffer() async throws {
        let controller = try await makeController()
        defer { controller.close() }
        let region = try draw(controller)
        await controller.holdTask?.value
        let before = await controller.rawSignal(of: region)
        try await ageOut(region, controller)

        XCTAssertEqual(controller.coverage(of: region).state, .full)
        let after = await controller.rawSignal(of: region)
        XCTAssertEqual(after?.slice.samples, before?.slice.samples)
        XCTAssertEqual(after?.slice.startIndex, before?.slice.startIndex)
        XCTAssertEqual(after?.startTime, before?.startTime)

        // Inspect, then radar, then save, all on the same box.
        let inspector = try XCTUnwrap(controller.inspector(id: controller.openInspector(for: region)))
        XCTAssertTrue(inspector.title.hasPrefix("Selection 1, Inspector"), inspector.title)
        try await wait { inspector.extract != nil }
        let missing = Parameter.notMeasured(reason: "test")
        let report = SignalReport(id: 1, family: .continuous, familyReason: "test", firstSeen: 0, lastSeen: 1,
                                  centerFrequency: .measured(MeasuredValue(10e6, uncertainty: 1, unit: .hertz)), power: missing, snr: missing)
        inspector.matches = try SignalMatching.matches(for: [report], centerKnown: true)
        await inspector.tryDecoder(.ft8, signalID: 1)
        let trial = try XCTUnwrap(inspector.trials.values.first)
        guard case .tried = trial.outcome else { return XCTFail(trial.headline) }
        await controller.analyzeSelectionAsRadar()
        XCTAssertNotNil(controller.radarWorkspace(id: 1)?.analysis, controller.radar.problem ?? "")
        await controller.saveSelection()
        XCTAssertNil(controller.errorMessage)
        XCTAssertNotNil(controller.lastRecording)

        // The box's lines with other frequencies share the copy.
        let bytes = controller.heldSignalBytes.disk
        XCTAssertGreaterThan(bytes, 0)
        XCTAssertEqual(controller.heldSignalBytes.memory, 0)
        controller.selectRegion(fromLine: region.lines.lowerBound, toLine: region.lines.upperBound, frequencies: 9.8e6, 9.9e6)
        let moved = try XCTUnwrap(controller.selection)
        XCTAssertEqual(controller.coverage(of: moved).state, .full)
        XCTAssertEqual(controller.heldSignalBytes.disk, bytes)
    }

    /// Drawing the next box with the last one's tool bar still open, and no
    /// tool used on it, must not lose it.
    func testDrawingAnotherBoxKeepsTheUnusedOne() async throws {
        let controller = try await makeController()
        defer { controller.close() }
        let first = try draw(controller)
        _ = controller.openInspector(for: first)
        await controller.holdTask?.value
        let second = try draw(controller, lines: 8, around: 10.2e6)
        await controller.holdTask?.value
        XCTAssertEqual(controller.activeSelectionID, 2, "its tool bar is open")
        _ = try draw(controller, lines: 10)
        await controller.holdTask?.value
        XCTAssertEqual(controller.selections.map(\.id), [1, 2, 3])
        XCTAssertEqual(controller.selection(id: 2)?.region, second)
        XCTAssertGreaterThan(try XCTUnwrap(controller.selection(id: 2)).heldBytes, 0)
        XCTAssertEqual(controller.activeSelectionID, 3)
    }

    func testDeletingBoxesNeverReusesTheirNumbers() async throws {
        let controller = try await makeController()
        defer { controller.close() }
        _ = try draw(controller)
        _ = try draw(controller, lines: 8)
        await controller.holdTask?.value
        controller.removeSelection(id: 2)
        XCTAssertEqual(controller.selections.map(\.id), [1])
        XCTAssertNil(controller.selection, "deleting one box does not pick another")
        _ = try draw(controller)
        XCTAssertEqual(controller.selections.map(\.id), [1, 3])
        controller.removeAllSelections()
        XCTAssertEqual(controller.heldSignalBytes.disk, 0)
        XCTAssertTrue(controller.selections.isEmpty)
        _ = try draw(controller)
        XCTAssertEqual(controller.activeSelectionID, 4)
    }

    func testAHiddenBoxKeepsItsSignal() async throws {
        let controller = try await makeController()
        defer { controller.close() }
        let region = try draw(controller)
        await controller.holdTask?.value
        let bytes = controller.heldSignalBytes.disk
        controller.hideSelection(id: 1)
        XCTAssertNil(controller.activeSelection)
        XCTAssertEqual(controller.selection(id: 1)?.isHidden, true)
        _ = try draw(controller, lines: 12, around: 10.2e6)
        await controller.holdTask?.value
        XCTAssertEqual(controller.selections.map(\.id), [1, 2])
        XCTAssertGreaterThan(controller.heldSignalBytes.disk, bytes)
        XCTAssertTrue(controller.signalSummary(of: try XCTUnwrap(controller.activeSelection)).contains("for all selections"))
        try await ageOut(region, controller)
        XCTAssertEqual(controller.coverage(of: region).state, .full)
        controller.activateSelection(id: 1)
        XCTAssertEqual(controller.activeSelection?.isHidden, false)
        XCTAssertEqual(controller.selection, region)
    }

    func testSelectionsAreSavedWhenQuitting() async throws {
        let controller = try await makeController()
        defer { controller.close() }
        XCTAssertTrue(controller.selectionsWorthSaving.isEmpty)
        let region = try draw(controller)
        await controller.holdTask?.value
        controller.hideSelection(id: 1)
        try await ageOut(region, controller)
        let box = try XCTUnwrap(controller.selectionsWorthSaving.first)
        let problem = await controller.saveForQuit(box)
        XCTAssertNil(problem)
        let saved = try XCTUnwrap(controller.lastRecording)
        XCTAssertTrue(saved.lastPathComponent.hasPrefix("selection-1_"), saved.lastPathComponent)
        XCTAssertGreaterThan(try FileManager.default.contentsOfDirectory(atPath: saved.deletingLastPathComponent().path).count, 1)

        // Never in a band where recording is blocked.
        controller.privacyPolicy.blockedBands = [BlockedBand(name: "test", lowerHz: 9.9e6, upperHz: 10e6, reason: "test")]
        XCTAssertNotNil(controller.savingBlocked(box))
        let refused = await controller.saveForQuit(box)
        XCTAssertNotNil(refused)
        XCTAssertEqual(controller.lastRecording, saved)

        // Nor just beside one, when the file, which is wider than the box,
        // would reach into it.
        let edge = box.region.frequency.upperBound
        controller.privacyPolicy.blockedBands = [BlockedBand(name: "test", lowerHz: edge + 1e3, upperHz: edge + 2e3, reason: "test")]
        XCTAssertNotNil(controller.savingBlocked(box))
        controller.savedSignals = SavedSignals()  // saved above: it wouldn't be written again
        let extracted = await controller.extract(box.region)
        XCTAssertNil(controller.save(try XCTUnwrap(extracted)), "the policy in force now counts, not the one when the box was drawn")
        // The switch that lifts the recording block lifts this too.
        controller.privacyPolicy.blocksRecording = false
        XCTAssertNil(controller.savingBlocked(box))
    }

    func testTheSameSignalIsSavedOnce() async throws {
        let controller = try await makeController()
        defer { controller.close() }
        let region = try draw(controller)
        await controller.holdTask?.value
        let inspector = try XCTUnwrap(controller.inspector(id: controller.openInspector(for: region)))
        try await wait { inspector.extract != nil && !inspector.isWorking }

        // A part of the box, saved from the inspector: the box itself isn't.
        XCTAssertTrue(inspector.refine(to: try XCTUnwrap(BoxPart(x0: 0.2, y0: 0, x1: 0.8, y1: 1))))
        await inspector.save()
        let part = try XCTUnwrap(controller.lastRecording)
        XCTAssertEqual(controller.savedFile(of: try XCTUnwrap(inspector.extract?.region)), part)
        XCTAssertNil(controller.savedFile(of: region))
        XCTAssertEqual(controller.selectionsWorthSaving.map(\.id), [1], "still offered when quitting")

        // The whole box, saved from the tool bar, counts in the inspector too.
        await controller.saveSelection()
        let file = try XCTUnwrap(controller.savedFile(of: region))
        XCTAssertNotEqual(file, part)
        XCTAssertTrue(controller.selectionsWorthSaving.isEmpty)
        inspector.showWholeBox()
        try await wait { !inspector.isWorking && !inspector.isRefined }
        await inspector.save()
        XCTAssertEqual(controller.lastRecording, file, "no second file")

        // Another box is another signal.
        let other = try draw(controller, around: 10.2e6)
        XCTAssertNil(controller.savedFile(of: other))
        controller.removeSelection(id: 2)

        // A file that is gone, in whole or in part, no longer counts.
        try FileManager.default.removeItem(at: StationController.recordingFiles(file)[1])
        controller.checkSavedSignals()
        XCTAssertNil(controller.savedFile(of: region))
        XCTAssertEqual(controller.selectionsWorthSaving.map(\.id), [1])
    }

    func testAFileCutShortDoesNotCountOnceMoreIsAtHand() throws {
        let region = WaterfallRegion(channel: 0, frequency: 1e6 ... 1.1e6, lines: 0 ... 9, time: 0 ... 2, samples: 0 ..< 200_000, sampleRate: 1e5)
        let short = ExtractedRegion(region: region, samples: [Float](repeating: 0, count: 200_000), sampleRate: 1e5, centerFrequency: 1.05e6,
                                    centerKnown: true, bandwidth: 1e5)
        var saved = SavedSignals()
        let file = URL(fileURLWithPath: "/tmp/a"), moved = URL(fileURLWithPath: "/tmp/b")
        saved.note(short, in: file)
        XCTAssertEqual(saved.file(for: region, atLeast: 1), file)
        XCTAssertNil(saved.file(for: region, atLeast: 2))
        saved.moved(file, to: moved)
        XCTAssertEqual(saved.file(for: region, atLeast: 0), moved)
    }

    func testEachBoxHasItsOwnRadarResults() async throws {
        let controller = try await makeController()
        defer { controller.close() }
        _ = try draw(controller)
        await controller.holdTask?.value
        await controller.analyzeSelectionAsRadar()
        let first = try XCTUnwrap(controller.radarWorkspace(id: 1))
        let firstDescription = first.sourceDescription
        XCTAssertTrue(firstDescription.hasPrefix("Selection 1:"), firstDescription)
        _ = try draw(controller, around: 10.2e6)
        await controller.holdTask?.value
        await controller.analyzeSelectionAsRadar()
        let second = try XCTUnwrap(controller.radarWorkspace(id: 2))
        XCTAssertEqual(second.windowTitle, "Radar Analysis: Selection 2")
        XCTAssertTrue(controller.radar === second)
        XCTAssertEqual(first.sourceDescription, firstDescription)
        XCTAssertNil(controller.recentRadar.analysis)

        // An open window keeps its results when the box is cleared; closing it frees them.
        first.windowOpened()
        controller.removeSelection(id: 1)
        XCTAssertNotNil(controller.radarWorkspace(id: 1)?.analysis)
        controller.radarWindowClosed(id: 1)
        XCTAssertNil(controller.radarWorkspace(id: 1))
    }

    func testBoxesInMemoryShareALimit() async throws {
        let controller = try await makeController()
        defer { controller.close() }
        controller.heldSignalDirectory = nil
        let probe = try draw(controller)
        await controller.holdTask?.value
        let whole = controller.heldSignalBytes.memory
        XCTAssertGreaterThan(whole, 0)
        controller.removeAllSelections()

        // Room for half of it: the newest half stays.
        controller.heldMemoryLimitOverride = whole / 2
        controller.selectRegion(fromLine: probe.lines.lowerBound, toLine: probe.lines.upperBound, frequencies: 9.95e6, 10.05e6)
        await controller.holdTask?.value
        let half = try XCTUnwrap(controller.activeSelection)
        XCTAssertLessThanOrEqual(half.heldBytes, whole / 2)
        XCTAssertEqual(half.held?.shortened, true)
        XCTAssertEqual(half.held?.ring.indexRange.upperBound, probe.samples.upperBound)
        XCTAssertTrue(controller.signalSummary(of: half).contains("Only its newest"), controller.signalSummary(of: half))

        // None left for the next one, which says so.
        _ = try draw(controller, lines: 3)
        await controller.holdTask?.value
        let next = try XCTUnwrap(controller.activeSelection)
        XCTAssertNil(next.held)
        XCTAssertTrue(controller.signalSummary(of: next).contains("Discard a selection"), controller.signalSummary(of: next))
    }

    func testASpanInABlockedBandStaysOffTheDisk() async throws {
        let controller = try await makeController()
        defer { controller.close() }
        // Outside the box, but inside the captured span, which is what is copied.
        controller.privacyPolicy.blockedBands = [BlockedBand(name: "test", lowerHz: 10.7e6, upperHz: 10.8e6, reason: "test")]
        let region = try draw(controller)
        await controller.holdTask?.value
        XCTAssertEqual(controller.heldSignalBytes.disk, 0)
        XCTAssertGreaterThan(controller.heldSignalBytes.memory, 0)
        XCTAssertEqual(controller.coverage(of: region).state, .full)
        XCTAssertTrue(controller.heldSignalSummary.contains("in memory"), controller.heldSignalSummary)
    }

    func testTheTimeShownWhileDrawingIsTheTimeTheBoxGets() async throws {
        let controller = try await makeController()
        defer { controller.close() }
        // Drawing a box pauses the view, and half a second later the app keeps
        // a paused view's signal. A slow Mac got that far before the box had
        // aged out of the buffer; here only the buffer counts.
        controller.historySettings.pausedLimitGB = 0
        let newest = try XCTUnwrap(controller.displayHistory.newestNumber)
        let short = try XCTUnwrap(controller.region(fromLine: newest - 5, toLine: newest, frequencies: 9.9e6, 10.1e6))
        let long = try XCTUnwrap(controller.region(fromLine: newest, toLine: newest - 20, frequencies: 9.9e6, 10.1e6))
        XCTAssertGreaterThan(long.duration, short.duration)
        XCTAssertNil(controller.selection, "measuring a box doesn't make a selection")
        let bytes = controller.bytesToHold(short)
        XCTAssertGreaterThan(bytes, 0)
        XCTAssertEqual(controller.drawingSummary(of: short),
                       StationController.edgesText(9.9e6 ... 10.1e6, visibleWidth: controller.viewport.visibleWidth)
                           + "\n\(short.durationText), 200.0 kHz wide, \(StationController.megabytes(bytes))")

        controller.selectRegion(fromLine: newest - 20, toLine: newest, frequencies: 9.9e6, 10.1e6)
        XCTAssertEqual(controller.selection, long)

        controller.selectRegion(fromLine: newest - 5, toLine: newest, frequencies: 9.9e6, 10.1e6)
        await controller.holdTask?.value
        XCTAssertEqual(controller.activeSelection?.heldBytes, bytes, "the size shown is the size saved")

        // Drawing the box paused the view, and half a second later a paused view
        // keeps its raw signal. On a slow computer that came before the end.
        controller.goLive()
        try await ageOut(short, controller)
        XCTAssertEqual(controller.bytesToHold(short), 0)
        XCTAssertTrue(controller.drawingSummary(of: short).hasSuffix("no raw signal"))
    }

    func testTheEdgesShowAsFinelyAsThePointerSetsThem() {
        func text(_ low: Double, _ high: Double, _ width: Double) -> String { StationController.edgesText(low ... high, visibleWidth: width) }
        XCTAssertEqual(text(99.35e6, 101.3e6, 2e6), "99.350 to 101.300 MHz")
        XCTAssertEqual(text(14.0701e6, 14.07315e6, 50_000), "14.07010 to 14.07315 MHz")
        XCTAssertEqual(text(1_089e6, 1_091e6, 8e6), "1089.000 to 1091.000 MHz")
        XCTAssertEqual(text(472_000, 475_500, 10_000), "472.00 to 475.50 kHz")
        // A recording that doesn't say its frequency counts from its middle.
        XCTAssertEqual(text(-50_000, 20_000, 2e6), "-50 to 20 kHz")
        XCTAssertEqual(text(14.07e6, 14.0701e6, 0), "14.070000 to 14.070100 MHz")
    }

    func testDiscardingABoxGivesItsSpaceBackAndHidingDoesNot() async throws {
        let controller = try await makeController()
        defer { controller.close() }
        _ = try draw(controller)
        await controller.holdTask?.value
        let box = try XCTUnwrap(controller.activeSelection)
        XCTAssertGreaterThan(box.heldBytes, 0)
        XCTAssertEqual(controller.discardTitle(of: box), "Discard Selection 1 (\(StationController.megabytes(box.heldBytes)))")
        controller.hideSelection(id: box.id)
        XCTAssertEqual(controller.heldSignalBytes.disk + controller.heldSignalBytes.memory, box.heldBytes)
        controller.removeSelection(id: box.id)
        XCTAssertEqual(controller.heldSignalBytes.disk + controller.heldSignalBytes.memory, 0)
        XCTAssertTrue(controller.selections.isEmpty)
    }

    func testRadarAndInspectButtonsGoToTheBoxsOwnWindows() async throws {
        let controller = try await makeController()
        defer { controller.close() }
        XCTAssertFalse(controller.canShowRadar(forSelection: 1))
        XCTAssertNil(controller.showInspector(forSelection: 1))
        _ = try draw(controller)
        XCTAssertTrue(controller.canShowRadar(forSelection: 1))
        XCTAssertTrue(controller.canShowInspector(forSelection: 1))

        XCTAssertEqual(controller.showRadar(forSelection: 1), 1)
        let radar = try XCTUnwrap(controller.radarWorkspace(id: 1))
        try await wait { radar.analysis != nil && !radar.isWorking }
        XCTAssertEqual(controller.showRadar(forSelection: 1), 1)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertFalse(radar.isWorking, "results already there are shown, not made again")

        let first = try XCTUnwrap(controller.showInspector(forSelection: 1))
        XCTAssertEqual(controller.showInspector(forSelection: 1), first, "the open window comes forward")
        XCTAssertEqual(controller.inspector(id: first)?.selectionID, 1)
    }

    func testDurationText() async {
        XCTAssertEqual(WaterfallRegion.durationText(0.85), "850 ms")
        XCTAssertEqual(WaterfallRegion.durationText(0.9998), "1.0 s")
        XCTAssertEqual(WaterfallRegion.durationText(12.44), "12.4 s")
        XCTAssertEqual(WaterfallRegion.durationText(59.97), "1 min 0.0 s")
        XCTAssertEqual(WaterfallRegion.durationText(65), "1 min 5.0 s")
    }

    func testAFolderThatCannotBeWrittenFallsBackToMemory() async throws {
        let controller = try await makeController()
        defer { controller.close() }
        controller.heldSignalDirectory = directory.appendingPathComponent("missing")
        _ = try draw(controller)
        await controller.holdTask?.value
        XCTAssertGreaterThan(controller.heldSignalBytes.memory, 0)
    }

    func testABoxOutlivesItsSource() async throws {
        let controller = try await makeController()
        controller.heldSignalDirectory = directory
        let region = try draw(controller)
        let copying = controller.holdTask
        controller.close()
        await copying?.value
        XCTAssertEqual(controller.coverage(of: region).state, .full)
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: directory.path).contains { $0.hasPrefix("selection-") },
                       "the file has no name, so nothing is left behind")
        let inspector = try XCTUnwrap(controller.inspector(id: controller.openInspector(for: region)))
        try await wait { inspector.extract != nil }
        await inspector.measure()
        XCTAssertNotNil(inspector.extract?.reception?.profile)
        await controller.analyzeSelectionAsRadar()
        let radar = try XCTUnwrap(controller.radarWorkspace(id: 1))
        XCTAssertNotNil(radar.analysis, radar.problem ?? "")
        XCTAssertNotNil(radar.exportContext?.receiver)
    }
}
#endif

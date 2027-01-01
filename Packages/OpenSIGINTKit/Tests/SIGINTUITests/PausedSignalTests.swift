// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import SIGINTCore
import SIGINTSources
@testable import SIGINTUI
import XCTest

/// The raw signal kept while the waterfall is paused, and its limits.
@MainActor
final class PausedSignalTests: XCTestCase {
    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func makeController() async throws -> StationController {
        let controller = StationController(drivers: [SimulatedReceiverDriver()],
                                           profileDirectory: directory.appendingPathComponent("Profiles"),
                                           recordingsDirectory: directory.appendingPathComponent("Recordings"),
                                           historyRows: 64,
                                           sessionURL: directory.appendingPathComponent("session.json"))
        controller.scanReceivers()
        let device = try XCTUnwrap(controller.catalog.first?.devices.first)
        controller.open(device)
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

    /// Pauses the view and waits until its signal has been dealt with.
    /// Returns the newest line on it.
    private func pause(_ controller: StationController) async throws -> Int {
        controller.holdViewForSelection()
        let top = try XCTUnwrap(controller.historyAnchor)
        try await wait { controller.pausedAnchor?.settled == true && controller.pausedTask == nil }
        return top
    }

    /// Shortens the buffer and waits until a line has left it.
    private func ageOut(_ line: Int, _ controller: StationController) async throws {
        controller.capture.setRollingDuration(0.05)
        let end = try XCTUnwrap(controller.displayHistory.line(number: line)).sampleIndex
        try await wait { (controller.capture.sampleRange(channel: controller.displayedChannel)?.lowerBound ?? 0) > end }
    }

    private func draw(_ controller: StationController, from top: Int, lines: Int = 6) throws -> WaterfallRegion {
        controller.selectRegion(fromLine: top - lines, toLine: top, frequencies: 9.95e6, 10.05e6)
        return try XCTUnwrap(controller.selection)
    }

    func testABoxDrawnLateOnAPausedViewHasItsSignal() async throws {
        let controller = try await makeController()
        defer { controller.close() }
        let top = try await pause(controller)
        XCTAssertEqual(controller.pausedSignals.count, 1)
        XCTAssertTrue(controller.pausedSignals[0].ring.isInFile)
        XCTAssertNil(controller.pausedShortfall)
        XCTAssertNotNil(controller.pausedSignalText)
        try await ageOut(top, controller)

        XCTAssertNotEqual(controller.firstLineWithoutIQ(), top, "the limit line is below what was kept")
        let measured = try XCTUnwrap(controller.region(fromLine: top - 6, toLine: top, frequencies: 9.95e6, 10.05e6))
        XCTAssertGreaterThan(controller.bytesToHold(measured), 0)
        let region = try draw(controller, from: top)
        await controller.holdTask?.value
        XCTAssertEqual(controller.coverage(of: region).state, .full)
        let signal = await controller.rawSignal(of: region)
        XCTAssertEqual(signal?.slice.startIndex, region.samples.lowerBound)
        XCTAssertNotNil(signal?.reception)
        // Decode Selection finds it as well.
        await controller.decoders.decodeSelection(decoderID: "ft8")
        XCTAssertFalse(controller.decoders.lastResult?.contains("no longer in memory") ?? true)

        // So does trying a decoder from the inspector, and with the signal
        // around the box, which the box's own copy doesn't have.
        let around = try XCTUnwrap(controller.rawSignalRing(of: measured))
        XCTAssertEqual(around.slice(channel: measured.channel, range: measured.samples)?.samples.isEmpty, false)
        XCTAssertGreaterThan(around.indexRange.count, measured.samples.count)

        // Going live frees it; the box keeps its own copy.
        controller.goLive()
        XCTAssertTrue(controller.pausedSignals.isEmpty)
        XCTAssertNil(controller.pausedSignalText)
        XCTAssertEqual(controller.coverage(of: region).state, .full)
        let kept = await controller.rawSignal(of: region)
        XCTAssertEqual(kept?.slice.samples, signal?.slice.samples)
    }

    func testTheLimitAlwaysHoldsAndSaysSo() async throws {
        let controller = try await makeController()
        defer { controller.close() }
        // Room for a few lines only.
        controller.historySettings.pausedLimitGB = 0.001
        let top = try await pause(controller)
        XCTAssertLessThanOrEqual(controller.pausedSignalBytes, 1_000_000)
        XCTAssertEqual(controller.pausedShortfall, .limit)
        XCTAssertNotNil(controller.pausedShortfallText)
        try await ageOut(top, controller)
        let box = try draw(controller, from: top - 20)
        XCTAssertEqual(controller.coverage(of: box).state, .displayOnly)
        let summary = controller.signalSummary(of: try XCTUnwrap(controller.activeSelection))
        XCTAssertTrue(summary.contains("limit for a paused view"), summary)
        await controller.decoders.decodeSelection(decoderID: "ft8")
        XCTAssertTrue(controller.decoders.lastResult?.contains("limit for a paused view") ?? false)

        controller.goLive()
        XCTAssertNil(controller.pausedShortfall)
        // Off keeps nothing.
        controller.historySettings.pausedLimitGB = 0
        controller.holdViewForSelection()
        try await Task.sleep(for: .seconds(1))
        XCTAssertTrue(controller.pausedSignals.isEmpty)
    }

    func testADriveThatIsNearlyFullIsLeftAlone() async throws {
        let controller = try await makeController()
        defer { controller.close() }
        controller.spareRoom = 0
        _ = try await pause(controller)
        XCTAssertFalse(controller.pausedSignals.contains { $0.ring.isInFile })
    }

    func testABlockedBandStaysOffTheDisk() async throws {
        let controller = try await makeController()
        defer { controller.close() }
        controller.privacyPolicy.blockedBands = [BlockedBand(name: "test", lowerHz: 10.7e6, upperHz: 10.8e6, reason: "test")]
        _ = try await pause(controller)
        XCTAssertEqual(controller.pausedSignals.count, 1)
        XCTAssertFalse(controller.pausedSignals[0].ring.isInFile)
    }

    func testWhatIsKeptFirst() async {
        let whole = 1_000 ..< 2_000
        func plan(_ visible: Range<Int>, limit: Int, disk: Int?, memory: Int = 400) -> PausedSignalPlan {
            PausedSignalPlan(whole: whole, visible: visible, bytesPerSample: 4, limit: limit, disk: disk, memory: memory)
        }
        let all = plan(1_500 ..< 1_800, limit: 10_000, disk: 10_000)
        XCTAssertEqual(all.range, whole)
        XCTAssertNil(all.shortfall)
        XCTAssertTrue(all.onDisk)
        // What is on screen, then what is older, then what is newer.
        XCTAssertEqual(plan(1_500 ..< 1_800, limit: 1_600, disk: 10_000).range, 1_400 ..< 1_800)
        XCTAssertEqual(plan(1_500 ..< 1_800, limit: 3_600, disk: 10_000).range, 1_000 ..< 1_900)
        XCTAssertEqual(plan(1_500 ..< 1_800, limit: 400, disk: 10_000).range, 1_700 ..< 1_800)
        XCTAssertEqual(plan(1_500 ..< 1_800, limit: 1_600, disk: 10_000).shortfall, .limit)
        // The drive counts whatever the limit is, and memory is the way out.
        let nearlyFull = plan(1_500 ..< 1_800, limit: 10_000, disk: 800)
        XCTAssertEqual(nearlyFull.range.count, 200)
        XCTAssertEqual(nearlyFull.shortfall, .drive)
        let full = plan(1_500 ..< 1_800, limit: 10_000, disk: 0)
        XCTAssertFalse(full.onDisk)
        XCTAssertEqual(full.range.count, 100)
        XCTAssertEqual(full.shortfall, .drive)
        let blocked = plan(1_500 ..< 1_800, limit: 10_000, disk: nil)
        XCTAssertFalse(blocked.onDisk)
        XCTAssertEqual(blocked.shortfall, .memory)
        XCTAssertTrue(plan(1_500 ..< 1_800, limit: -5, disk: 10_000).range.isEmpty)
    }

    func testThereIsNoWayToHaveNoLimit() async throws {
        var settings = HistorySettings()
        XCTAssertEqual(settings.pausedLimitGB, 4)
        settings.pausedLimitGB = 1e9
        XCTAssertEqual(settings.pausedLimitGB, 32)
        settings.pausedLimitGB = .infinity
        XCTAssertEqual(settings.pausedLimitGB, 4)
        let read = try JSONDecoder().decode(HistorySettings.self, from: Data(#"{"pausedLimitGB": 100000}"#.utf8))
        XCTAssertEqual(read.pausedLimitGB, 32)
        let old = try JSONDecoder().decode(HistorySettings.self, from: Data("{}".utf8))
        XCTAssertEqual(old.pausedLimitGB, 4)
        XCTAssertTrue(HistorySettings.pausedChoices.allSatisfy { $0 <= 32 })
    }
}
#endif

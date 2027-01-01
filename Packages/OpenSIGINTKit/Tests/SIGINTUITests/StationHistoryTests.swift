// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import SIGINTCore
import SIGINTDisplay
import SIGINTSources
@testable import SIGINTUI
import XCTest

/// Scroll-back history, region selection and inspectors, driven with the
/// simulated receiver and no UI.
@MainActor
final class StationHistoryTests: XCTestCase {
    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func makeController() throws -> StationController {
        let controller = StationController(drivers: [SimulatedReceiverDriver()],
                                           profileDirectory: directory.appendingPathComponent("Profiles"),
                                           recordingsDirectory: directory.appendingPathComponent("Recordings"),
                                           historyRows: 64,
                                           sessionURL: directory.appendingPathComponent("session.json"))
        controller.scanReceivers()
        let device = try XCTUnwrap(controller.catalog.first?.devices.first)
        controller.open(device)
        return controller
    }

    private func wait(_ timeout: Double = 8, until condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else { return XCTFail("timed out") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    /// The length of the buffer changes while the receiver runs: no sample
    /// is lost, and the lines go on in order.
    func testTheBufferLengthChangesWhileReceiving() async throws {
        let controller = try makeController()
        defer { controller.close() }
        try await wait(60) { controller.displayHistory.count >= 5 }
        let channel = controller.displayedChannel
        let end = try XCTUnwrap(controller.capture.sampleRange(channel: channel)).upperBound
        controller.capture.setRollingDuration(3)
        try await wait(60) { (controller.capture.sampleRange(channel: channel)?.upperBound ?? 0) > end + 1_000_000 }
        XCTAssertEqual(controller.capture.status().dropped, 0)
        let history = controller.displayHistory
        let newest = try XCTUnwrap(history.newestNumber)
        let lines = ((newest - history.count + 1) ... newest).compactMap { history.line(number: $0) }
        XCTAssertGreaterThan(lines.count, 5)
        for (line, next) in zip(lines, lines.dropFirst()) {
            XCTAssertLessThan(line.sampleIndex, next.sampleIndex)
            XCTAssertLessThanOrEqual(line.time, next.time)
        }
    }

    func testScrollsBackAndSelectsARegionWithItsRawSignal() async throws {
        let controller = try makeController()
        defer { controller.close() }
        try await wait { controller.displayHistory.count >= 20 }
        XCTAssertTrue(controller.isFollowingLive)
        XCTAssertEqual(controller.displayHistory.newest?.levels.count, 4_096)

        // Scroll back 10 lines; new lines arriving do not move the view.
        controller.scrollHistory(byLines: 10)
        let anchor = try XCTUnwrap(controller.historyAnchor)
        try await wait { (controller.displayHistory.newestNumber ?? 0) >= anchor + 15 }
        XCTAssertEqual(controller.historyAnchor, anchor)
        XCTAssertEqual(controller.lineNumber(atFraction: 0), anchor)
        controller.scrollHistory(byLines: -1_000)
        XCTAssertTrue(controller.isFollowingLive)

        // A box over the newest few lines: all of it is still in the IQ buffer.
        let newest = try XCTUnwrap(controller.displayHistory.newestNumber)
        controller.selectRegion(fromLine: newest - 6, toLine: newest, frequencies: 9.9e6, 10.1e6)
        let region = try XCTUnwrap(controller.selection)
        XCTAssertEqual(region.frequency, 9.9e6 ... 10.1e6)
        XCTAssertEqual(controller.analysisBand.mode, .auto, "a box doesn't set the analysis band")
        XCTAssertEqual(controller.coverage(of: region).state, .full)

        let extracted = try await XCTUnwrapAsync(await controller.extract(region))
        XCTAssertEqual(extracted.centerFrequency, 10e6)
        XCTAssertLessThanOrEqual(extracted.sampleRate, 2e6 / 4)
        // The extract covers the box's samples. Wall-clock line times (region.duration)
        // drift from the sample count on a slow CI runner, so compare samples.
        let boxSeconds = Double(region.samples.count) / region.sampleRate
        XCTAssertEqual(extracted.duration, boxSeconds, accuracy: 0.01)

        await controller.saveSelection()
        let url = try XCTUnwrap(controller.lastRecording)
        let recording = try SigMFRecording(url: url.appendingPathExtension("sigmf-meta"))
        XCTAssertEqual(recording.sampleRate, extracted.sampleRate)
        XCTAssertGreaterThan(recording.sampleCount, 1_000)
    }

    func testOlderRegionsHaveDisplayDataOnly() async throws {
        let controller = try makeController()
        defer { controller.close() }
        controller.historySettings.iqSeconds = 10
        try await wait { controller.displayHistory.count >= 5 }
        let line = try XCTUnwrap(controller.displayHistory.newest)
        // A region from before the buffer: sample indices it no longer holds.
        let region = WaterfallRegion(channel: 0, frequency: 9.9e6 ... 10e6, lines: 0 ... 1,
                                     time: (line.time - 100) ... (line.time - 99), samples: -4_000_000 ..< -2_000_000,
                                     sampleRate: 2e6)
        XCTAssertEqual(IQCoverage(region: region, buffered: controller.bufferedSamples).state, .displayOnly)
        XCTAssertTrue(IQCoverage(region: region, buffered: nil).summary.contains("only the display data"))
    }

    func testLiveInspectorFillsFromTheBand() async throws {
        let controller = try makeController()
        defer { controller.close() }
        controller.analysisBand.mode = .manual(lower: 9.95e6, upper: 10.05e6)
        let id = controller.openLiveInspector()
        let inspector = try XCTUnwrap(controller.inspector(id: id))
        XCTAssertEqual(inspector.band, 9.95e6 ... 10.05e6)
        try await wait { inspector.lines.count >= 3 }
        XCTAssertGreaterThan(inspector.channelRate, 0)
        XCTAssertLessThan(inspector.channelRate, 2e6)
        // Lines keep only the bins inside the band, not the filter skirts.
        let kept = try XCTUnwrap(inspector.lines.first?.count)
        let expected = 100e3 / inspector.channelRate * Double(inspector.fftSize)
        XCTAssertLessThan(kept, inspector.fftSize)
        XCTAssertEqual(Double(kept), expected, accuracy: 2)

        await inspector.snapshot(seconds: 0.5)
        XCTAssertEqual(inspector.source, .region)
        XCTAssertNotNil(inspector.extract)
        XCTAssertFalse(inspector.envelope.isEmpty)
        controller.closeInspector(id: id)
        XCTAssertNil(controller.inspector(id: id))
    }

    func testHistorySettingsAreSaved() throws {
        let first = try makeController()
        first.historySettings.depth = .oneHour
        first.historySettings.traceSide = .left
        first.saveSession()
        first.close()
        let second = StationController(drivers: [SimulatedReceiverDriver()],
                                       profileDirectory: directory.appendingPathComponent("Profiles"),
                                       recordingsDirectory: directory.appendingPathComponent("Recordings"),
                                       sessionURL: directory.appendingPathComponent("session.json"))
        XCTAssertEqual(second.historySettings.depth, .oneHour)
        XCTAssertEqual(second.historySettings.traceSide, .left)
        // Old or partial settings still load.
        let partial = try JSONDecoder().decode(HistorySettings.self, from: Data(#"{"iqSeconds": 120}"#.utf8))
        XCTAssertEqual(partial.iqSeconds, 120)
        XCTAssertEqual(partial.depth, HistorySettings().depth)
    }
}

/// XCTUnwrap for a value produced by an async call.
func XCTUnwrapAsync<T>(_ value: T?, file: StaticString = #filePath, line: UInt = #line) async throws -> T {
    try XCTUnwrap(value, file: file, line: line)
}
#endif

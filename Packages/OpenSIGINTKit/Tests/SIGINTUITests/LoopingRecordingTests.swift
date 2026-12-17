// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(Observation)
import Foundation
import SIGINTCore
import SIGINTDisplay
import SIGINTSources
@testable import SIGINTUI
import XCTest

/// A box drawn across the point where a looping recording starts over:
/// sample indices go back there, and the box must not span the jump.
@MainActor
final class LoopingRecordingTests: XCTestCase {
    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    /// History lines `spacing` samples apart, starting over at `restartAt`.
    private func history(lines: Int, spacing: Int, restartAt: Int, sessions: Bool) -> DisplayHistory {
        var history = DisplayHistory(capacity: 1_000)
        for number in 0 ..< lines {
            let afterRestart = number >= restartAt
            let index = afterRestart ? (number - restartAt + 1) * spacing : (number + 1) * spacing
            history.append(HistoryLine(time: Double(number) / 30, sampleIndex: index, samplesPerLine: 1_024,
                                       session: sessions && afterRestart ? 2 : 1, centerFrequency: 10e6,
                                       sampleRate: 500_000, levels: [0, 0], floorDB: -120, ceilingDB: 0))
        }
        return history
    }

    func testBoxAcrossARestartInOneSessionKeepsTheNewestRun() async throws {
        // As in the crash: the source's indices went back without a new
        // session, so the newest line's index is below the oldest's.
        let history = history(lines: 30, spacing: 16_666, restartAt: 13, sessions: false)
        let region = try XCTUnwrap(WaterfallRegion.between(29, 2, frequencies: 9.9e6, 10.1e6, in: history,
                                                           linesPerSecond: 30))
        XCTAssertTrue(region.restarted)
        XCTAssertEqual(region.lines, 2 ... 29)
        XCTAssertEqual(region.samples.upperBound, 17 * 16_666)
        XCTAssertEqual(region.samples.lowerBound, 0)
        XCTAssertLessThan(region.time.lowerBound, region.time.upperBound)
    }

    func testBoxAcrossSessionsKeepsTheNewestSession() async throws {
        let history = history(lines: 30, spacing: 16_666, restartAt: 13, sessions: true)
        let region = try XCTUnwrap(WaterfallRegion.between(2, 29, frequencies: 9.9e6, 10.1e6, in: history,
                                                           linesPerSecond: 30))
        XCTAssertTrue(region.restarted)
        XCTAssertEqual(region.samples, 0 ..< 17 * 16_666)
    }

    func testBoxWithinOneRunIsUnchanged() async throws {
        let history = history(lines: 30, spacing: 16_666, restartAt: 13, sessions: false)
        let region = try XCTUnwrap(WaterfallRegion.between(20, 29, frequencies: 9.9e6, 10.1e6, in: history,
                                                           linesPerSecond: 30))
        XCTAssertFalse(region.restarted)
        XCTAssertEqual(region.samples, (8 * 16_666 - 16_666) ..< 17 * 16_666)
    }

    func testBoxOnTheFirstLineAfterARestartIsNotEmptyOrNegative() async throws {
        let history = history(lines: 30, spacing: 16_666, restartAt: 13, sessions: false)
        let region = try XCTUnwrap(WaterfallRegion.between(12, 13, frequencies: 9.9e6, 10.1e6, in: history,
                                                           linesPerSecond: 30))
        XCTAssertTrue(region.restarted)
        XCTAssertEqual(region.samples, 0 ..< 16_666)
    }

    func testLoopingRecordingStartsANewRunAndBoxesAcrossItWork() async throws {
        // A 0.2 s recording loops about five times a second.
        var metadata = SigMFMetadata()
        metadata.version = SigMFMetadata.specVersion
        metadata.datatypeString = "cf32_le"
        metadata.sampleRate = 48_000
        metadata.captures = [["core:sample_start": .int(0), "core:frequency": .double(10e6)]]
        let base = directory.appendingPathComponent("loop")
        try metadata.encoded().write(to: base.appendingPathExtension("sigmf-meta"))
        var samples = [Float](repeating: 0, count: 2 * 9_600)
        for i in 0 ..< 9_600 {
            let phase = 2 * Float.pi * 3_000 * Float(i) / 48_000
            samples[2 * i] = 0.5 * cos(phase)
            samples[2 * i + 1] = 0.5 * sin(phase)
        }
        try samples.withUnsafeBytes { try Data($0).write(to: base.appendingPathExtension("sigmf-data")) }

        let controller = StationController(drivers: [SimulatedReceiverDriver()],
                                           profileDirectory: directory.appendingPathComponent("Profiles"),
                                           recordingsDirectory: directory.appendingPathComponent("Recordings"),
                                           historyRows: 64,
                                           sessionURL: directory.appendingPathComponent("session.json"))
        defer { controller.close() }
        controller.openRecording(url: base.appendingPathExtension("sigmf-meta"))
        XCTAssertNil(controller.errorMessage)
        controller.fileSource?.loops = true
        let firstSession = controller.streamSession

        // Wait for the recording to start over at least once.
        let deadline = Date().addingTimeInterval(10)
        while controller.streamSession == firstSession || (controller.displayHistory.count) < 4 {
            guard Date() < deadline else { return XCTFail("the recording did not loop") }
            try await Task.sleep(for: .milliseconds(20))
        }
        let oldest = try XCTUnwrap(controller.displayHistory.oldestNumber)
        let newest = try XCTUnwrap(controller.displayHistory.newestNumber)
        // Within one session, indices never go back.
        var previous: HistoryLine?
        for number in oldest ... newest {
            let line = try XCTUnwrap(controller.displayHistory.line(number: number))
            if let previous, previous.session == line.session {
                XCTAssertGreaterThanOrEqual(line.sampleIndex, previous.sampleIndex)
            }
            previous = line
        }

        // A box over every line, across the restart, as Shift-drag makes.
        controller.selectRegion(fromLine: newest, toLine: oldest, frequencies: 9.99e6, 10.01e6)
        let region = try XCTUnwrap(controller.selection)
        XCTAssertTrue(region.restarted)
        XCTAssertGreaterThanOrEqual(region.samples.lowerBound, 0)
        XCTAssertLessThanOrEqual(region.samples.upperBound, 9_600)
        _ = controller.coverage(of: region)
    }
}
#endif

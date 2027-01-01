// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import SIGINTCore
import SIGINTDisplay
import SIGINTSources
@testable import SIGINTUI
import XCTest

/// A box drawn across the point where a recording is moved back (sample
/// indices go back there, and the box must not span the jump), and across
/// the point where it loops (they carry on, and the box is whole).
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

    /// A recording opened while Tuner 2 was shown stayed blank.
    func testRecordingOpenedWhileTuner2WasShownPlays() async throws {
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
        controller.scanReceivers()
        let device = try XCTUnwrap(controller.catalog.first?.devices.first)
        controller.open(device)
        controller.setDualTuner(true)
        controller.showInMain(1)
        XCTAssertEqual(controller.displayedChannel, 1)
        controller.saveSession()

        controller.openRecording(url: base.appendingPathExtension("sigmf-meta"))
        XCTAssertNil(controller.errorMessage)
        XCTAssertEqual(controller.displayedChannel, 0)
        controller.fileSource?.loops = true
        let deadline = Date().addingTimeInterval(10)
        while controller.displayHistory.newest?.sampleRate != 48_000 {
            guard Date() < deadline else { return XCTFail("nothing of the recording was drawn") }
            try await Task.sleep(for: .milliseconds(20))
        }

        // The receiver still opens on the tuner that was shown.
        controller.open(device)
        XCTAssertEqual(controller.displayedChannel, 1)
    }

    func testLoopingRecordingCarriesOnAndBoxesAcrossItKeepTheirSignal() async throws {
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

        // Wait for the recording to go round at least twice.
        let deadline = Date().addingTimeInterval(10)
        while (controller.displayHistory.newest?.sampleIndex ?? 0) < 2 * 9_600 + 4_800 {
            guard Date() < deadline else { return XCTFail("the recording did not loop") }
            try await Task.sleep(for: .milliseconds(20))
        }
        let oldest = try XCTUnwrap(controller.displayHistory.oldestNumber)
        let newest = try XCTUnwrap(controller.displayHistory.newestNumber)
        XCTAssertEqual(controller.streamSession, firstSession, "looping is not a new run")
        var previous: HistoryLine?
        for number in oldest ... newest {
            let line = try XCTUnwrap(controller.displayHistory.line(number: number))
            if let previous { XCTAssertGreaterThanOrEqual(line.sampleIndex, previous.sampleIndex) }
            previous = line
        }

        // A box over every line, across the loops, as Shift-drag makes.
        controller.selectRegion(fromLine: newest, toLine: oldest, frequencies: 9.99e6, 10.01e6)
        let region = try XCTUnwrap(controller.selection)
        XCTAssertFalse(region.restarted)
        XCTAssertGreaterThan(region.samples.upperBound, 2 * 9_600)
        let coverage = controller.coverage(of: region)
        XCTAssertEqual(coverage.state, .full, "\(coverage), \(region.samples), \(controller.bufferedSamples ?? 0 ..< 0)")
        let extracted = await controller.extract(region)
        XCTAssertNotNil(extracted, "its raw signal is still there")
    }
}
#endif

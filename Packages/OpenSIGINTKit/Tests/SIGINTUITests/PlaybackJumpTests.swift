// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import SIGINTCore
import SIGINTDisplay
@testable import SIGINTSources
@testable import SIGINTUI
import XCTest

/// Moving the playback slider of an open recording.
@MainActor
final class PlaybackJumpTests: XCTestCase {
    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    /// Opens a noisy recording with a pulsed tone and two annotations.
    private func open(seconds: Double, rate: Double = 48_000, dated: Bool = true) throws -> StationController {
        var metadata = SigMFMetadata()
        metadata.version = SigMFMetadata.specVersion
        metadata.datatypeString = "cf32_le"
        metadata.sampleRate = rate
        metadata.captures = [["core:sample_start": .int(0), "core:frequency": .double(10e6), "core:datetime": "2026-06-01T12:00:00Z"]]
        if !dated { metadata.captures[0]["core:datetime"] = nil }
        let count = Int(seconds * rate)
        metadata.annotations = [["core:sample_start": .int(Int64(count / 10)), "core:sample_count": .int(Int64(count / 5))],
                                ["core:sample_start": .int(Int64(count / 2)), "core:sample_count": .int(Int64(count / 3))]]
        var random = SystemRandomNumberGenerator()
        var samples = [Float](repeating: 0, count: 2 * count)
        for n in 0 ..< count {
            let on: Float = n / max(Int(rate / 4), 1) % 2 == 0 ? 0.3 : 0
            let phase = Float(n % 8) * .pi / 4
            samples[2 * n] = on * cos(phase) + Float.random(in: -0.01 ... 0.01, using: &random)
            samples[2 * n + 1] = on * sin(phase) + Float.random(in: -0.01 ... 0.01, using: &random)
        }
        let base = directory.appendingPathComponent("jump")
        try metadata.encoded().write(to: base.appendingPathExtension("sigmf-meta"))
        try samples.withUnsafeBytes { try Data($0).write(to: base.appendingPathExtension("sigmf-data")) }
        let controller = StationController(drivers: [], profileDirectory: directory.appendingPathComponent("Profiles"),
                                           recordingsDirectory: directory.appendingPathComponent("Recordings"), historyRows: 64,
                                           sessionURL: directory.appendingPathComponent("session.json"))
        controller.openRecording(url: base.appendingPathExtension("sigmf-meta"))
        XCTAssertNil(controller.errorMessage)
        return controller
    }

    /// Jumps of every size, many a second, with everything that reads the
    /// signal running, and the ends of the recording often.
    func testJumpingAboutNeverBreaksAnything() async throws {
        let controller = try open(seconds: 3, rate: [48_000, 250_000, 71_429].randomElement() ?? 48_000)
        defer { controller.close() }
        controller.audio.enabled = true
        controller.audio.demod.vfoFrequency = 10.006e6
        controller.historySettings.autoSave = true
        controller.historySettings.autoSaveKinds = [.impulse, .newCarrier]
        let seconds = Double(ProcessInfo.processInfo.environment["JUMP_SECONDS"] ?? "") ?? 3
        let end = Date().addingTimeInterval(seconds)
        var turn = 0
        while Date() < end {
            turn += 1
            let place: Double = switch turn % 5 {
            case 0: 1 - Double.random(in: 0 ... 0.0005)
            case 1: Double.random(in: 0 ... 0.0005)
            case 2: 1
            default: Double.random(in: 0 ... 1)
            }
            controller.seekFile(toFraction: place)
            if turn % 40 == 0 { controller.toggleFilePlayback(); controller.toggleFilePlayback() }
            if turn % 60 == 0 { controller.zoomIn(at: 10.006e6) }
            if turn % 200 == 0 { controller.zoomToFullSpan() }
            _ = controller.annotationBoxes()
            _ = controller.timeTicks(height: 400)
            _ = controller.oldestLineWithIQ()
            if let newest = controller.displayHistory.newestNumber, let oldest = controller.displayHistory.oldestNumber, turn % 7 == 0 {
                controller.selectRegion(fromLine: Int.random(in: oldest ... newest), toLine: newest, frequencies: 9.99e6, 10.01e6)
                if let box = controller.activeSelection { _ = controller.signalSummary(of: box) }
                if let carrier = controller.carriers.first { controller.saveCarrierData(carrier) }
            }
            try await Task.sleep(for: .milliseconds(turn % 6 == 0 ? 400 : Int.random(in: 1 ... 60)))
        }
        XCTAssertGreaterThan(controller.displayHistory.count, 0)
        XCTAssertEqual(controller.droppedSamples, 0, "a jump loses nothing")
        XCTAssertFalse(controller.playbackJumpLines.isEmpty)
    }

    private func waitForMark(_ controller: StationController, after count: Int) async throws -> Int {
        let deadline = Date().addingTimeInterval(20)
        while controller.playbackJumpLines.count <= count {
            guard Date() < deadline else {
                XCTFail("no mark")
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(5))
        }
        return try XCTUnwrap(controller.playbackJumpLines.max())
    }

    /// A move either way leaves one mark, on the first line after it, that
    /// says which way and where to.
    func testAMoveIsMarkedOnTheWaterfall() async throws {
        let controller = try open(seconds: 40)
        defer { controller.close() }
        controller.seekFile(toFraction: 0.75)
        XCTAssertEqual(controller.fileProgress, 0.75, "the slider stays where it was put")
        let ahead = try await waitForMark(controller, after: 0)
        XCTAssertTrue(controller.settingsChangeNotes[ahead]?.hasPrefix("ahead ") ?? false, "\(controller.settingsChangeNotes)")
        let first = try XCTUnwrap(controller.displayHistory.line(number: ahead))
        XCTAssertGreaterThan(first.sampleIndex, 30 * 48_000)
        XCTAssertLessThan(first.sampleIndex, 32 * 48_000)
        if let before = controller.displayHistory.line(number: ahead - 1) {
            XCTAssertLessThan(before.sampleIndex, 30 * 48_000)
            XCTAssertNotEqual(before.session, first.session, "no box spans the jump")
        }
        // Two moves while paused are one.
        controller.toggleFilePlayback()
        controller.seekFile(toFraction: 0.5)
        controller.seekFile(toFraction: 0.25)
        controller.toggleFilePlayback()
        let back = try await waitForMark(controller, after: 1)
        XCTAssertTrue(controller.settingsChangeNotes[back]?.hasPrefix("back 2") ?? false, "\(controller.settingsChangeNotes)")
        let second = try XCTUnwrap(controller.displayHistory.line(number: back))
        XCTAssertGreaterThan(second.sampleIndex, 10 * 48_000)
        XCTAssertLessThan(second.sampleIndex, 12 * 48_000)
        XCTAssertEqual(controller.playbackJumpLines.count, 2)
        XCTAssertEqual(controller.settingsChanges.sorted(), [ahead, back])
        XCTAssertEqual(controller.droppedSamples, 0)
    }

    /// Waits until a line past `index` of the stream has come.
    private func waitForLine(_ controller: StationController, past index: Int) async throws {
        let deadline = Date().addingTimeInterval(30)
        while (controller.displayHistory.newest?.sampleIndex ?? 0) <= index {
            guard Date() < deadline else {
                XCTFail("the recording did not play")
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    /// The waterfall's times are the recording's own, also the second time
    /// round, and the place where it starts over is marked.
    func testTheWaterfallShowsWhenTheSignalWasReceived() async throws {
        let controller = try open(seconds: 3)
        defer { controller.close() }
        let began = Date(timeIntervalSince1970: 1_780_315_200).timeIntervalSinceReferenceDate
        let length = 3 * 48_000
        try await waitForLine(controller, past: length + 48_000)
        let newest = try XCTUnwrap(controller.displayHistory.newestNumber)
        var before = -Double.infinity
        for number in 0 ... newest {
            let line = try XCTUnwrap(controller.displayHistory.line(number: number))
            let recorded = try XCTUnwrap(line.recorded)
            XCTAssertTrue(recorded.isClock)
            XCTAssertEqual(recorded.seconds, began + Double((line.sampleIndex - 1) % length) / 48_000, accuracy: 0.001)
            XCTAssertGreaterThanOrEqual(line.time, before, "the order of lines stays")
            before = line.time
        }
        XCTAssertEqual(controller.recordingStartLines.count, 1)
        let start = try XCTUnwrap(controller.recordingStartLines.first)
        XCTAssertGreaterThan(try XCTUnwrap(controller.displayHistory.line(number: start)).sampleIndex, length)
        XCTAssertLessThanOrEqual(try XCTUnwrap(controller.displayHistory.line(number: start - 1)).sampleIndex, length)
        XCTAssertEqual(controller.settingsChangeNotes[start], "recording starts over, at " + PlaybackClock.clock(began))

        // A label shows the time of the line it sits on.
        let ticks = controller.timeTicks(height: 700, minimumSpacing: 1)
        XCTAssertFalse(ticks.isEmpty)
        for tick in ticks {
            let recorded = try XCTUnwrap(controller.displayHistory.line(number: tick.line)?.recorded)
            XCTAssertEqual(recorded.seconds, tick.time, accuracy: 0.2)
        }
        // The box's tag agrees with the inspector.
        let low = try XCTUnwrap((0 ... newest).first { (controller.displayHistory.line(number: $0)?.sampleIndex ?? 0) > length + 20_000 })
        controller.selectRegion(fromLine: low, toLine: newest, frequencies: 9.99e6, 10.01e6)
        let region = try XCTUnwrap(controller.selection)
        XCTAssertEqual(controller.clockText(startOf: region), PlaybackClock.clock(controller.timeOfSample(region.samples.lowerBound)))
    }

    func testARecordingWithoutAStartTimeShowsTimeElapsed() async throws {
        let controller = try open(seconds: 30, dated: false)
        defer { controller.close() }
        controller.seekFile(toFraction: 0.5)
        try await waitForLine(controller, past: 16 * 48_000)
        let newest = try XCTUnwrap(controller.displayHistory.newestNumber)
        XCTAssertEqual(controller.displayHistory.line(number: newest)?.recorded?.isClock, false)
        XCTAssertEqual(controller.clockText(ofLine: newest), "0:16")
        XCTAssertEqual(controller.settingsChangeNotes[try XCTUnwrap(controller.playbackJumpLines.max())]?.hasSuffix(" to 0:15.0"), true)
    }

    /// Times that stop carrying on are never joined, so no label lands on
    /// the jump itself.
    func testTimesAreSplitWhereTheyStopCarryingOn() {
        func line(_ time: Double, _ recorded: Double?, session: Int = 0) -> HistoryLine {
            HistoryLine(time: time, sampleIndex: 0, samplesPerLine: 1, session: session, centerFrequency: nil, sampleRate: 1, levels: [],
                        floorDB: 0, ceilingDB: 1, recorded: recorded.map { RecordedTime(seconds: $0, isClock: true) })
        }
        // Newest first: a receiver, a move ahead, a second time round.
        let lines = [line(7, nil), line(6, nil, session: 3), line(5, 90, session: 2), line(4, 11, session: 1), line(3, 10, session: 1), line(2, 30, session: 1)]
        let runs = StationController.clockRuns(lines.enumerated().map { (6 - $0.offset, $0.element) })
        XCTAssertEqual(runs.map { $0.map(\.time) }, [[7, 6], [90], [11, 10], [30]])
    }

    func testTheClockBesideTheSlider() {
        let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        func clock(_ seconds: Double) -> String { formatter.string(from: start.addingTimeInterval(seconds)) }
        let short = PlaybackClock(start: start, duration: 10)
        XCTAssertEqual(short.text(at: 0.32, now: start), clock(3.2) + " · 0:03.2 of 0:10.0")
        XCTAssertEqual(short.moveText(from: 0.8, to: 0.3), "Back 5 s to " + clock(3))
        XCTAssertEqual(short.moveText(from: 0.1, to: 0.52), "Ahead 4.2 s to " + clock(5.2))
        XCTAssertEqual(short.moveText(from: 0.3, to: 0.3), "At " + clock(3))
        let long = PlaybackClock(start: nil, duration: 7_200)
        XCTAssertEqual(long.text(at: 0.5), "1:00:00 of 2:00:00")
        XCTAssertEqual(long.moveText(from: 0.5, to: 0), "Back 1 h to 0:00:00")
        for clock in [short, long] {
            for place in stride(from: 0.0, through: 1, by: 0.01) {
                XCTAssertLessThanOrEqual(clock.text(at: place).count, clock.widestText.count)
                XCTAssertLessThanOrEqual(clock.moveText(from: 0, to: place).count, clock.widestText.count)
            }
        }
    }
}
#endif

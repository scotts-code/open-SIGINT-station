// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import SIGINTCore
import SIGINTSources
@testable import SIGINTUI
import XCTest

/// Boxes on a recording that is played back carry the time the signal was
/// received, not the time it was played.
@MainActor
final class PlaybackTimeTests: XCTestCase {
    private var directory: URL!
    private let rate = 48_000.0, center = 7_387_500.0
    /// 2026-12-29 21:52:27 UTC.
    private let started = Date(timeIntervalSince1970: 1_798_581_147)

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testABoxOnAPlayedRecordingKeepsTheRecordingsTimeAndFrequency() async throws {
        let writer = try SigMFWriter(baseURL: directory.appendingPathComponent("played"), sampleRate: rate, centerFrequency: center, startDate: started)
        try writer.append((0 ..< Int(2 * rate)).flatMap { i -> [Float] in
            let t = Double(i) / 48_000
            return [Float(0.1 * cos(2 * .pi * 3_000 * t)), Float(0.1 * sin(2 * .pi * 3_000 * t))]
        })
        _ = try writer.finish()
        let controller = StationController(drivers: [], profileDirectory: directory.appendingPathComponent("Profiles"),
                                           recordingsDirectory: directory.appendingPathComponent("Recordings"), historyRows: 512,
                                           sessionURL: directory.appendingPathComponent("session.json"))
        defer { controller.close() }
        controller.openRecording(url: directory.appendingPathComponent("played.sigmf-meta"))
        controller.fileSource?.loops = false
        let deadline = Date().addingTimeInterval(30)
        while (controller.displayHistory.newest?.sampleIndex ?? 0) < Int(1.5 * rate) {
            guard Date() < deadline else { return XCTFail("the recording did not play") }
            try await Task.sleep(for: .milliseconds(20))
        }
        let newest = try XCTUnwrap(controller.displayHistory.newestNumber)
        let line = try XCTUnwrap((0 ... newest).last { (controller.displayHistory.line(number: $0)?.sampleIndex ?? .max) < Int(0.7 * rate) })
        controller.selectRegion(fromLine: line, toLine: newest, frequencies: center - 10_000, center + 10_000)
        let region = try XCTUnwrap(controller.selection)
        let cut = await controller.extract(region)
        let extracted = try XCTUnwrap(cut)

        let expected = started.addingTimeInterval(Double(extracted.startIndex) / rate)
        XCTAssertEqual(extracted.startDate.timeIntervalSince(expected), 0, accuracy: 0.001)
        XCTAssertEqual(controller.timeOfSample(extracted.startIndex), extracted.startTime, accuracy: 0.001)

        // The file: its name and its metadata.
        let url = try XCTUnwrap(controller.save(extracted))
        XCTAssertEqual(url.lastPathComponent, "region_20261229T2152\(expected.timeIntervalSince(started) < 1 ? "27" : "28")Z_7388kHz")
        let saved = try SigMFRecording(url: StationController.recordingFiles(url)[0])
        XCTAssertEqual(saved.metadata.startDate?.timeIntervalSince(expected) ?? 99, 0, accuracy: 0.001)

        // A smaller part is not what the file holds.
        XCTAssertNotNil(controller.savedFile(of: extracted.region))
        let part = try XCTUnwrap(extracted.part(try XCTUnwrap(BoxPart(x0: 0.4, y0: 0.1, x1: 0.8, y1: 0.6))))
        XCTAssertNil(controller.savedFile(of: part.region))
        XCTAssertGreaterThan(part.startTime, extracted.startTime)
    }

    func testOnlyARecordingThatSaysWhenItWasMadeSetsTheTime() async {
        let receiver = TimeAnchor(sampleIndex: 0, time: 1_800_000_000, sampleRate: 1_000, uncertainty: 0.01, source: .hostClock)
        XCTAssertNil(StationController.recordedTime(ofSample: 10, anchor: receiver, length: nil))
        XCTAssertNil(StationController.recordedTime(ofSample: 10, anchor: nil, length: 5_000))
        // Only the note of a later time round is left: round 2 starts at 5,000.
        let later = TimeAnchor(sampleIndex: 5_000, time: 1_800_000_000, sampleRate: 1_000, uncertainty: 1, source: .recording)
        XCTAssertEqual(StationController.recordedTime(ofSample: 4_000, anchor: later, length: 5_000) ?? 0,
                       1_800_000_004 - Date.timeIntervalBetween1970AndReferenceDate, accuracy: 1e-6)
    }

    func testTheHeadingGivesTheDateOfAnotherDay() async throws {
        let region = WaterfallRegion(channel: 0, frequency: 0 ... 1, lines: 0 ... 1, time: 0 ... 1, samples: 0 ..< 1, sampleRate: 1)
        let box = ExtractedRegion(region: region, samples: [0, 0], sampleRate: 1, centerFrequency: 0, centerKnown: false, bandwidth: 1,
                                  startTime: started.timeIntervalSinceReferenceDate)
        let zone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        XCTAssertEqual(box.startText(now: started.addingTimeInterval(3_600), timeZone: zone), "16:52:27")
        XCTAssertEqual(box.startText(now: started.addingTimeInterval(2 * 86_400), timeZone: zone), "Dec 29, 2026, 16:52:27")
        XCTAssertNil(box.knownCenter)
    }
}
#endif

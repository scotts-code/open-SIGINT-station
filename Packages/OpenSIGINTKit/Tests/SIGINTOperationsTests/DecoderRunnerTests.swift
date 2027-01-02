// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import SIGINTCore
@testable import SIGINTDecode
import SIGINTOperations
import SIGINTStation
import XCTest

/// The live decoders with a stand-in station: no receiver, no window.
@MainActor
final class DecoderRunnerTests: XCTestCase {
    private final class Station: DecoderStation {
        var decoderStream: DecoderStream?
        var decodingPause: String?
        var listensToDStar = false
        var notes: [String] = []
        var heard: [HeardFrame] = []
        func aircraftHeard(_ frames: [HeardFrame]) { heard += frames }
        func log(_ text: String) { notes.append(text) }
    }

    private let rate = 48_000.0, dial = 7.074e6, slot = 1_800_000_000.0
    private var center: Double { dial + 5_000 }

    /// One FT8 message that starts 1.5 s into 16 s of faint noise. The time
    /// slot starts at 1 s.
    private func signal(_ text: String) throws -> [Float] {
        let tones = FT8Codec.tones(for: try FT8Message.pack(text))
        var iq = FT8Modulator.waveform(tones: tones, baseHz: dial + 1_500 - center, sampleRate: rate, amplitude: 1, startTime: 1.5,
                                       duration: 16, phase: 1.3)
        var state: UInt64 = 7
        for i in iq.indices {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            iq[i] += Float(Double(state >> 11) / Double(1 << 53)) * 0.2 - 0.1
        }
        return iq
    }

    private func fill(_ capture: SourceEngine, tuner: Int, with iq: [Float]) {
        let block = 4_800
        for at in stride(from: 0, to: iq.count / 2, by: block) {
            capture.ingest(IQBlock(samples: Array(iq[(2 * at) ..< (2 * (at + block))]), sampleRate: rate, centerFrequency: center,
                                   startIndex: at, channel: tuner))
        }
    }

    private func stream(_ capture: SourceEngine, tuner: Int = 0, isRecording: Bool = false) -> DecoderStream {
        DecoderStream(capture: capture, tuner: tuner, isRecording: isRecording, usableHalfWidth: rate / 2, listenHz: center)
    }

    private func runner(_ station: Station) -> DecoderRunner {
        var settings = DecoderSettings()
        settings.ft8Live = true
        let runner = DecoderRunner(settings: settings), slot = slot
        // The signal ends 15 s after the slot began.
        runner.now = { Date(timeIntervalSince1970: slot + 15) }
        // The test takes the steps itself.
        runner.tick = .seconds(3_600)
        runner.attach(station, policy: .usDefault)
        return runner
    }

    func testAMessageIsListedAndAPauseStandsStill() async throws {
        let station = Station(), capture = SourceEngine(rollingSeconds: 30)
        fill(capture, tuner: 0, with: try signal("CQ K1ABC FN42"))
        let runner = runner(station)
        await runner.step()
        XCTAssertTrue(runner.jobs.isEmpty, "nothing to read yet")

        station.decoderStream = stream(capture)
        await runner.step()
        XCTAssertEqual(runner.jobs.map(\.label), ["FT8 7.074 MHz"])
        XCTAssertEqual(runner.entries.map(\.text), ["CQ K1ABC FN42"])
        XCTAssertEqual(runner.entries.first?.time.timeIntervalSince1970 ?? 0, slot + 0.5, accuracy: 0.2)
        XCTAssertTrue(station.notes.contains("Live decoding: FT8 7.074 MHz"), "\(station.notes)")

        station.decodingPause = "Paused for a test."
        await runner.step()
        XCTAssertTrue(runner.jobs.isEmpty)
        XCTAssertEqual(runner.planNotes, ["Paused for a test."])
        station.decodingPause = nil
        await runner.step()
        XCTAssertEqual(runner.jobs.map(\.label), ["FT8 7.074 MHz"])
        XCTAssertEqual(runner.entries.count, 1, "the same message again is not listed twice")
    }

    /// Each runner reads the tuner its station names, whichever is on screen.
    func testTwoRunnersReadTwoTunersSideBySide() async throws {
        let capture = SourceEngine(rollingSeconds: 30)
        fill(capture, tuner: 0, with: try signal("CQ K1ABC FN42"))
        fill(capture, tuner: 1, with: try signal("CQ W9XYZ EN37"))
        let first = Station(), second = Station()
        first.decoderStream = stream(capture, tuner: 0)
        second.decoderStream = stream(capture, tuner: 1)
        let a = runner(first), b = runner(second)
        async let one: Void = a.step()
        async let two: Void = b.step()
        _ = await (one, two)
        XCTAssertEqual(a.entries.map(\.text), ["CQ K1ABC FN42"])
        XCTAssertEqual(b.entries.map(\.text), ["CQ W9XYZ EN37"])
    }

    /// A recording plays at its own times, so FT8 waits. D-STAR runs while it
    /// is the Listen mode, without its switch.
    func testARecordingAndTheListenMode() async throws {
        let station = Station(), capture = SourceEngine(rollingSeconds: 30)
        fill(capture, tuner: 0, with: try signal("CQ K1ABC FN42"))
        station.decoderStream = stream(capture, isRecording: true)
        let runner = runner(station)
        await runner.step()
        XCTAssertTrue(runner.jobs.isEmpty)
        XCTAssertTrue(runner.entries.isEmpty)
        XCTAssertFalse(runner.liveSettings.dstarLive)

        station.listensToDStar = true
        runner.listenModeChanged()
        XCTAssertTrue(runner.liveSettings.dstarLive)
        XCTAssertFalse(runner.settings.dstarLive)
    }
}
#endif

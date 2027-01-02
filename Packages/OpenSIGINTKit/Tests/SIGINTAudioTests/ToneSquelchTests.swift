// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import XCTest
@testable import SIGINTAudio

final class ToneSquelchTests: XCTestCase {
    let rate = 48_000.0
    private var seed: UInt64 = 1

    /// FM audio: an access tone, "voice" from 350 Hz up, and noise.
    private func audio(seconds: Double, tone: Double?, toneLevel: Double = 0.1, voice: Double = 0.4, noise: Double = 0.005) -> [Float] {
        let voices = [350.0, 620.0, 900.0, 1_400.0, 2_300.0]
        return (0 ..< Int(seconds * rate)).map { n in
            let t = Double(n) / rate
            var x = tone.map { toneLevel * sin(2 * .pi * $0 * t + 0.7) } ?? 0
            x += voice * sin(2 * .pi * voices[Int(t / 0.2) % voices.count] * t)
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            x += noise * (Double(seed >> 33) / Double(1 << 30) - 1)
            return Float(x)
        }
    }

    /// Seconds until the first sound, or nil.
    private func opening(_ sound: [Float]) -> Double? { sound.firstIndex { $0 != 0 }.map { Double($0) / rate } }

    func testOpensOnItsToneUnderVoiceInAboutHalfASecond() throws {
        for tone in [67.0, 100.0, 254.1] {
            let gate = ToneSquelch(tone: tone, inputRate: rate)
            let input = audio(seconds: 1.5, tone: tone)
            let sound = gate.process(input)
            XCTAssertLessThan(try XCTUnwrap(opening(sound), "\(tone)"), 0.65, "\(tone)")
            XCTAssertEqual(Array(sound.suffix(4_800)), Array(input.suffix(4_800)), "open, the sound is untouched")
        }
    }

    func testStaysClosedForOtherTonesVoiceAndNoise() {
        // The tones next door, from 2.3 Hz away, and further ones.
        for (wanted, heard) in [(67.0, 69.3), (69.3, 67.0), (88.5, 85.4), (100.0, 103.5), (100.0, 107.2), (156.7, 159.8), (199.5, 196.6), (165.5, 167.9), (100.0, 250.3)] {
            XCTAssertNil(opening(ToneSquelch(tone: wanted, inputRate: rate).process(audio(seconds: 4, tone: heard))), "\(wanted) opened on \(heard)")
        }
        XCTAssertNil(opening(ToneSquelch(tone: 100, inputRate: rate).process(audio(seconds: 10, tone: nil))))
        // An empty channel in FM is loud noise.
        XCTAssertNil(opening(ToneSquelch(tone: 100, inputRate: rate).process(audio(seconds: 60, tone: nil, voice: 0, noise: 0.5))))
    }

    /// Transmitters are a little off; a measured one was 0.2 Hz low.
    func testAToneSlightlyOffStillOpensIt() {
        XCTAssertNotNil(opening(ToneSquelch(tone: 107.2, inputRate: rate).process(audio(seconds: 1, tone: 106.7))))
    }

    func testClosesSoonAfterTheToneEndsAndStaysClosedAfterAReset() {
        let gate = ToneSquelch(tone: 100, inputRate: rate)
        _ = gate.process(audio(seconds: 1, tone: 100))
        XCTAssertTrue(gate.isOpen)
        let after = gate.process(audio(seconds: 2, tone: nil))
        XCTAssertFalse(gate.isOpen)
        XCTAssertEqual(after.suffix(48_000).filter { $0 != 0 }.count, 0)
        _ = gate.process(audio(seconds: 1, tone: 100))
        gate.reset()
        XCTAssertFalse(gate.isOpen)
        XCTAssertEqual(gate.process([0.5]).first ?? 1, 0)
    }

    /// Blocks of any size give the same sound.
    func testBlockSizesDoNotMatter() {
        let input = audio(seconds: 1.5, tone: 123)
        let whole = ToneSquelch(tone: 123, inputRate: rate).process(input)
        let gate = ToneSquelch(tone: 123, inputRate: rate)
        var pieces: [Float] = []
        for start in stride(from: 0, to: input.count, by: 777) { pieces += gate.process(Array(input[start ..< min(start + 777, input.count)])) }
        XCTAssertEqual(pieces, whole)
    }
}

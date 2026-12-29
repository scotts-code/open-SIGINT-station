// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore
import XCTest
@testable import SIGINTAudio

final class CTCSSReaderTests: XCTestCase {
    let audioRate = 48_000.0

    /// Audio: an access tone plus "voice" (a few tones 300 Hz to 2.5 kHz,
    /// switching every 0.2 s) and a little noise.
    func audio(seconds: Double, tone: Double?, toneLevel: Double = 0.1, voiceLevel: Double = 0) -> [Float] {
        var random = SystemRandomNumberGenerator()
        let voices = [350.0, 620.0, 900.0, 1_400.0, 2_300.0]
        return (0 ..< Int(seconds * audioRate)).map { n in
            let t = Double(n) / audioRate
            var x = tone.map { toneLevel * sin(2 * Double.pi * $0 * t) } ?? 0
            if voiceLevel > 0 {
                let pick = Int(t / 0.2) % voices.count
                x += voiceLevel * sin(2 * Double.pi * voices[pick] * t)
                x += voiceLevel * 0.5 * sin(2 * Double.pi * voices[(pick + 2) % voices.count] * t)
            }
            x += Double.random(in: -0.005 ... 0.005, using: &random)
            return Float(x)
        }
    }

    func testReadsATone() {
        let reader = CTCSSReader(inputRate: audioRate)
        XCTAssertEqual(reader.process(audio(seconds: 2, tone: 107.2)), 107.2)
    }

    /// The tone measured in a real repeater's tail was about 107.0 Hz.
    func testATonePulledSlightlyReadsAsTheNearestStandardOne() {
        let reader = CTCSSReader(inputRate: audioRate)
        XCTAssertEqual(reader.process(audio(seconds: 2, tone: 107.0)), 107.2)
    }

    func testNeighbouringTonesAreToldApart() {
        for tone in [67.0, 69.3, 103.5, 110.9, 250.3, 254.1] {
            let reader = CTCSSReader(inputRate: audioRate)
            XCTAssertEqual(reader.process(audio(seconds: 2, tone: tone)), tone)
        }
    }

    func testReadsTheToneUnderVoice() {
        let reader = CTCSSReader(inputRate: audioRate)
        XCTAssertEqual(reader.process(audio(seconds: 3, tone: 131.8, toneLevel: 0.08, voiceLevel: 0.5)), 131.8)
    }

    func testNothingWithoutATone() {
        let reader = CTCSSReader(inputRate: audioRate)
        XCTAssertNil(reader.process(audio(seconds: 3, tone: nil, voiceLevel: 0.5)))
        XCTAssertNil(CTCSSReader(inputRate: audioRate).process(audio(seconds: 3, tone: nil)))
    }

    func testTheReadingIsHeldBrieflyThenDropped() {
        let reader = CTCSSReader(inputRate: audioRate)
        reader.process(audio(seconds: 2, tone: 88.5))
        XCTAssertEqual(reader.process(audio(seconds: 1, tone: nil)), 88.5)
        XCTAssertNil(reader.process(audio(seconds: 3, tone: nil)))
    }

    /// End to end: a narrowband FM carrier with a 107.2 Hz tone at 800 Hz
    /// deviation, through the app's demodulator.
    func testReadsTheToneThroughTheFMDemodulator() {
        let rate = 250_000.0, deviation = 800.0, tone = 107.2
        let count = Int(2.5 * rate)
        var samples = [Float](repeating: 0, count: 2 * count)
        for n in 0 ..< count {
            let t = Double(n) / rate
            let phase = 2 * Double.pi * 3_000 * t + deviation / tone * sin(2 * Double.pi * tone * t)
            samples[2 * n] = Float(0.1 * cos(phase))
            samples[2 * n + 1] = Float(0.1 * sin(phase))
        }
        let demod = AudioDemodulator(settings: DemodSettings(mode: .nfm, vfoFrequency: 100_003_000), audioRate: audioRate)
        let reader = CTCSSReader(inputRate: audioRate)
        var start = 0
        while start < count {
            let end = min(start + 8_192, count)
            let block = IQBlock(samples: Array(samples[2 * start ..< 2 * end]), sampleRate: rate,
                                centerFrequency: 100_000_000, startIndex: start)
            reader.process(demod.process(block))
            start = end
        }
        XCTAssertEqual(reader.tone, tone)
    }

    /// A captured clip (as an inspector's box holds) demodulates in one go,
    /// and its tone is read, also from the tail after the voice.
    func testCapturedClipPlaysAndReadsItsTone() {
        let rate = 50_000.0, tone = 107.2
        let count = Int(4 * rate)
        var samples = [Float](repeating: 0, count: 2 * count)
        for n in 0 ..< count {
            let t = Double(n) / rate
            let phase = -2 * Double.pi * 800 * t + 800 / tone * sin(2 * Double.pi * tone * t)
            samples[2 * n] = Float(0.1 * cos(phase))
            samples[2 * n + 1] = Float(0.1 * sin(phase))
        }
        let center = 146_625_992.0
        let clip = CapturedAudio.demodulate(samples: samples, sampleRate: rate, centerFrequency: center,
                                            settings: DemodSettings(mode: .nfm, vfoFrequency: center - 800))
        XCTAssertEqual(clip.seconds, 4, accuracy: 0.05)
        XCTAssertEqual(clip.tone, tone)
        XCTAssertFalse(clip.blocked)
    }
}

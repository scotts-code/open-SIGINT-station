// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTDetect
import XCTest

/// Two weak tones far apart, as of teletype on shortwave.
final class EncodingPairTests: XCTestCase {
    private let rate = 8_000.0
    private var state: UInt64 = 0x9E37_79B9_7F4A_7C15

    private func next() -> Double {
        (state ^= state << 13, state ^= state >> 7, state ^= state << 17)
        return Double(state >> 11) / Double(1 << 53)
    }

    /// `gains`: the level of each tone at a time; noise of 0.5 a part, so a
    /// tone of 0.17 is about 13 dB over it in one 75 baud symbol.
    private func signal(seconds: Double, shift: Double, gains: (Double) -> (Double, Double)) -> [Float] {
        let n = Int(seconds * rate)
        var iq = [Float](repeating: 0, count: 2 * n), phases = (0.0, 0.0)
        for i in 0 ..< n {
            let t = Double(i) / rate, g = gains(t)
            phases.0 += 2 * .pi * (200 - shift / 2) / rate
            phases.1 += 2 * .pi * (200 + shift / 2) / rate
            let radius = 0.5 * (-2 * log(max(next(), 1e-12))).squareRoot(), turn = 2 * .pi * next()
            iq[2 * i] = Float(g.0 * cos(phases.0) + g.1 * cos(phases.1) + radius * cos(turn))
            iq[2 * i + 1] = Float(g.0 * sin(phases.0) + g.1 * sin(phases.1) + radius * sin(turn))
        }
        return iq
    }

    func testWeakTonesThatFadeSeparatelyAreOneSignal() throws {
        for baud in [75.0, 50] {
            let bits = (0 ..< 1_500).map { _ in next() < 0.5 }
            let iq = signal(seconds: 14, shift: 850) { t in
                let high = bits[Int(t * baud)]
                return (high ? 0 : 0.17 * (1 + 0.5 * sin(0.9 * t)), high ? 0.17 * (1 + 0.5 * cos(1.3 * t)) : 0)
            }
            let found = EncodingAnalyzer().analyze(samples: iq, sampleRate: rate, band: -2_500 ... 2_500)
            XCTAssertEqual(found.family, .frequencyShift, "\(baud): \(found.summary)")
            XCTAssertEqual(found.orders, [2])
            XCTAssertEqual(try XCTUnwrap(found.spacing).value, 850, accuracy: 15)
            XCTAssertEqual(try XCTUnwrap(found.symbolRate).value, baud, accuracy: 0.5)
        }
    }

    func testTwoStationsAreNotOneSignal() {
        // Morse of their own, at once; then answering each other in turn.
        let keys = (0 ..< 2).map { _ in (0 ..< 400).map { _ in next() < 0.5 } }
        for turns in [false, true] {
            let iq = signal(seconds: 14, shift: 850) { t in
                let first = Int(t / 2) % 2 == 0, k = Int(t * 20)
                return (keys[0][k] && (!turns || first) ? 0.17 : 0, keys[1][k] && (!turns || !first) ? 0.17 : 0)
            }
            let found = EncodingAnalyzer().analyze(samples: iq, sampleRate: rate, band: -2_500 ... 2_500)
            XCTAssertNotEqual(found.family, .frequencyShift, "\(turns): \(found.summary)")
        }
    }
}

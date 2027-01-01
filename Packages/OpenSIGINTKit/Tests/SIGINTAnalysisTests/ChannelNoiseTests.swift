// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
@testable import SIGINTAnalysis
import SIGINTCore
import XCTest

final class ChannelNoiseTests: XCTestCase {
    private let center = 100e6, rate = 1e6

    private struct Random: RandomNumberGenerator {
        var state: UInt64 = 7
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    /// White noise of `power` dBFS over the whole rate, with carriers.
    private func run(_ noise: ChannelNoise, low: Double, high: Double, power: Double = -50,
                     carriers: [(offset: Double, dB: Double)] = [], seconds: Double = 2, gaps: Bool = false) -> Double? {
        var random = Random(), result: Double?, index = 0
        let sigma = pow(10, power / 20) / 2.squareRoot(), count = 10_000
        for _ in 0 ..< Int(seconds * rate) / count {
            var samples = [Float](repeating: 0, count: 2 * count)
            for n in 0 ..< count {
                let r = sigma * (-2 * log(Double.random(in: 1e-12 ..< 1, using: &random))).squareRoot()
                let a = 2 * Double.pi * Double.random(in: 0 ..< 1, using: &random)
                var i = r * cos(a), q = r * sin(a)
                for carrier in carriers {
                    let phase = 2 * Double.pi * (carrier.offset / rate * Double(index + n)).truncatingRemainder(dividingBy: 1)
                    i += pow(10, carrier.dB / 20) * cos(phase)
                    q += pow(10, carrier.dB / 20) * sin(phase)
                }
                samples[2 * n] = Float(i)
                samples[2 * n + 1] = Float(q)
            }
            result = noise.process(IQBlock(samples: samples, sampleRate: rate, centerFrequency: center, startIndex: index), low: low, high: high)
            index += count * (gaps ? 2 : 1)
        }
        return result
    }

    func testReadsTheNoiseInTheFilter() throws {
        for width in [3_000.0, 12_000, 200_000] {
            let low = center + 50_000, expected = -50 + 10 * log10(width / rate)
            XCTAssertEqual(try XCTUnwrap(run(ChannelNoise(), low: low, high: low + width)), expected, accuracy: 1, "\(width)")
        }
    }

    func testStationsInsideAndBesideTheFilterDoNotCount() throws {
        let low = center + 50_000, high = low + 12_000
        let carriers = [(offset: 56_000.0, dB: -20.0), (offset: 80_000, dB: -25), (offset: 30_000, dB: -30)]
        XCTAssertEqual(try XCTUnwrap(run(ChannelNoise(), low: low, high: high, carriers: carriers)),
                       -50 + 10 * log10(12_000 / rate), accuracy: 1.5)
    }

    func testGapsInTheStreamDoNotStopIt() throws {
        XCTAssertEqual(try XCTUnwrap(run(ChannelNoise(), low: center, high: center + 12_000, gaps: true)),
                       -50 + 10 * log10(12_000 / rate), accuracy: 1)
    }

    func testSaysNothingWhereItCannotTell() {
        XCTAssertNil(run(ChannelNoise(), low: center + 600_000, high: center + 612_000, seconds: 0.2), "outside the capture")
        XCTAssertNil(run(ChannelNoise(), low: center - 450_000, high: center + 450_000, seconds: 0.2), "no room beside the filter")
    }
}

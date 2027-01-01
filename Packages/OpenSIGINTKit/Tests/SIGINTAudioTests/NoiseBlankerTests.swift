// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

@testable import SIGINTAudio
import SIGINTCore
import XCTest

final class NoiseBlankerTests: XCTestCase {
    static let rate = 1_000_000.0

    struct Generator {
        var state: UInt64
        mutating func uniform() -> Double {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(state >> 11) / 9_007_199_254_740_992
        }
        mutating func pair() -> (Double, Double) {
            let r = (-log(max(uniform(), 1e-300))).squareRoot(), a = 2 * Double.pi * uniform()
            return (r * cos(a), r * sin(a))
        }
    }

    private func noise(_ count: Int, amplitude: Double = 0.01) -> [Float] {
        var g = Generator(state: 3)
        var out: [Float] = []
        for _ in 0 ..< count {
            let p = g.pair()
            out.append(Float(amplitude * p.0))
            out.append(Float(amplitude * p.1))
        }
        return out
    }

    private func block(_ samples: [Float], start: Int = 0, center: Double = 7e6) -> IQBlock {
        IQBlock(samples: samples, sampleRate: Self.rate, centerFrequency: center, startIndex: start)
    }

    private func power(_ x: ArraySlice<Float>) -> Double {
        var sum = 0.0
        for v in x { sum += Double(v) * Double(v) }
        return sum / Double(x.count / 2)
    }

    func testClicksGoAndTheRestIsUntouched() {
        var x = noise(200_000)
        let clean = x
        // A 5 microsecond click 40 dB above the noise, a hundred times a second.
        for at in stride(from: 5_000, to: 195_000, by: 10_000) {
            for i in at ..< at + 5 { x[2 * i] += 1; x[2 * i + 1] -= 0.5 }
        }
        let blanker = NoiseBlanker()
        let y = blanker.process(block(x)).samples
        XCTAssertEqual(y.count, x.count)
        XCTAssertGreaterThan(power(x[...]), 5 * power(clean[...]))
        XCTAssertEqual(power(y[...]), power(clean[...]), accuracy: 0.02 * power(clean[...]))
        XCTAssertLessThan(y.map(abs).max()!, 0.05)
        XCTAssertLessThan(blanker.blankedShare, 0.01)
        XCTAssertGreaterThan(blanker.blankedShare, 0)
        // Away from clicks: the same samples, 10 later.
        XCTAssertEqual(Array(y[2 * 7_010 ..< 2 * 8_010]), Array(x[2 * 7_000 ..< 2 * 8_000]))
    }

    func testBlocksJoinUp() {
        var x = noise(20_000)
        for i in 9_998 ..< 10_003 { x[2 * i] += 1 }
        let whole = NoiseBlanker().process(block(x)).samples
        let blanker = NoiseBlanker()
        var parts: [Float] = []
        for (from, to) in [(0, 10_000), (10_000, 10_007), (10_007, 20_000)] {
            parts += blanker.process(block(Array(x[2 * from ..< 2 * to]), start: from)).samples
        }
        XCTAssertEqual(parts, whole)
    }

    func testASignalComingOnIsLetThrough() {
        var x = noise(400_000)
        for i in 200_000 ..< 400_000 {
            let a = 2 * Double.pi * 0.05 * Double(i)
            x[2 * i] += Float(0.3 * cos(a))
            x[2 * i + 1] += Float(0.3 * sin(a))
        }
        let y = NoiseBlanker().process(block(x)).samples
        // Two milliseconds later it is there in full.
        XCTAssertEqual(power(y[2 * 202_000 ..< 2 * 399_000]), 0.09, accuracy: 0.002)
    }

    func testAGapOrARetuneStartsOver() {
        let blanker = NoiseBlanker()
        _ = blanker.process(block(noise(20_000, amplitude: 0.001)))
        // 40 dB stronger after the retune, but not a click.
        let y = blanker.process(block(noise(20_000, amplitude: 0.1), start: 20_000, center: 8e6))
        XCTAssertLessThan(blanker.blankedShare, 0.002)
        XCTAssertEqual(power(y.samples[...]), 0.01, accuracy: 0.0005)
    }

    func testThresholdStaysInRange() {
        let blanker = NoiseBlanker(threshold: 2)
        XCTAssertEqual(blanker.threshold, 8)
        blanker.threshold = 99
        XCTAssertEqual(blanker.threshold, 30)
        XCTAssertEqual(blanker.process(block([])).samples, [])
    }
}

// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
@testable import SIGINTDetect
import XCTest

/// Synthetic bursts in white noise. Levels are signal to noise in the
/// signal's own width.
final class RepeatFinderTests: XCTestCase {
    static let rate = 36_000.0

    struct Generator {
        var state: UInt64
        mutating func uniform() -> Double {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return Double((z ^ (z >> 31)) >> 11) / 9_007_199_254_740_992
        }
        mutating func pair() -> (Double, Double) {
            let r = (-log(max(uniform(), 1e-300))).squareRoot(), a = 2 * Double.pi * uniform()
            return (r * cos(a), r * sin(a))
        }
    }

    static func noise(seconds: Double, seed: UInt64) -> [Float] {
        var g = Generator(state: seed)
        var out: [Float] = []
        out.reserveCapacity(Int(2 * seconds * rate))
        for _ in 0 ..< Int(seconds * rate) {
            let p = g.pair()
            out.append(Float(p.0))
            out.append(Float(p.1))
        }
        return out
    }

    /// Adds sweeps of `width` centred on `offset`; `paths` are (delay s, amplitude).
    static func addSweeps(to samples: inout [Float], period: Double, count: Int, width: Double, offset: Double, start: Double, snrDB: Double,
                          falling: Bool = false, paths: [(Double, Double)] = [(0, 1)], doppler: Double = 0) {
        let total = paths.map { $0.1 * $0.1 }.reduce(0, +)
        let amplitude = (pow(10, snrDB / 10) * width / rate / total).squareRoot()
        let slope = width / period
        for (index, path) in paths.enumerated() {
            let from = start + path.0, to = from + Double(count) * period
            for i in Int((from * rate).rounded(.up)) ..< min(Int(to * rate), samples.count / 2) {
                let t = Double(i) / rate
                let u = (t - from).truncatingRemainder(dividingBy: period)
                var phase = -width / 2 * u + slope / 2 * u * u
                if falling { phase = -phase }
                let angle = 2 * Double.pi * (phase + (offset + doppler) * t) + Double(index) * 2
                samples[2 * i] += Float(amplitude * path.1 * cos(angle))
                samples[2 * i + 1] += Float(amplitude * path.1 * sin(angle))
            }
        }
    }

    private func find(_ samples: [Float], low: Double = -14_000, high: Double = 14_000) -> RepeatFinding? {
        RepeatFinder().find(samples: samples, sampleRate: Self.rate, lowerHz: low, upperHz: high)
    }

    func testMeasuresFaintSweepsArrivingByThreePaths() throws {
        var x = Self.noise(seconds: 6, seed: 1)
        Self.addSweeps(to: &x, period: 0.052, count: 32, width: 8_320, offset: 2_150, start: 2, snrDB: -3.5,
                       paths: [(0, 1), (0.0031, 0.75), (0.013, 1)], doppler: 1.2)
        let r = try XCTUnwrap(find(x))
        XCTAssertEqual(r.period.value, 0.052, accuracy: 0.00002)
        XCTAssertTrue(r.period.agrees(with: 0.052, k: 4), "\(r.period)")
        XCTAssertEqual(r.width, 8_320, accuracy: 500)
        XCTAssertEqual((r.lowerHz + r.upperHz) / 2, 2_150, accuracy: 300)
        XCTAssertEqual(r.start, 2, accuracy: 0.002)
        XCTAssertEqual(r.count, 32, accuracy: 0.05)
        XCTAssertFalse(r.startIsLimit || r.endIsLimit)
        XCTAssertEqual(r.snrDB, -3.5, accuracy: 1)
        XCTAssertGreaterThan(r.combinedSNRDB, 8)
        XCTAssertGreaterThan(r.similarity, 0.85)
        let sweep = try XCTUnwrap(r.sweep)
        XCTAssertEqual(sweep.rate.value, 160_000, accuracy: 5_000)
        XCTAssertGreaterThan(sweep.duty, 0.9)
        XCTAssertEqual(sweep.arrivals.count, 3)
        XCTAssertEqual(sweep.arrivals.last ?? 0, 0.013, accuracy: 0.0003)
    }

    func testBlocksWithAShortPauseAreSeparateFinds() throws {
        // As recorded off the air: the pause is far shorter than a block,
        // and the sweep length changes across it.
        var x = Self.noise(seconds: 8, seed: 7)
        var at = 0.5
        for period in [0.0568, 0.048, 0.048] {
            Self.addSweeps(to: &x, period: period, count: 32, width: 8_320, offset: 3_000, start: at, snrDB: -3.5)
            at += 32 * period + 0.234
        }
        let found = RepeatFinder().findAll(samples: x, sampleRate: Self.rate, lowerHz: -14_000, upperHz: 14_000)
        XCTAssertEqual(found.map { ($0.period.value * 10_000).rounded() }, [568, 480, 480])
        XCTAssertEqual(found.map { $0.count.rounded() }, [32, 32, 32])
        for (a, b) in zip(found, found.dropFirst()) { XCTAssertEqual(b.start - a.end, 0.234, accuracy: 0.003) }
    }

    func testAStrongCarrierBesideTheSweepsIsNotTakenForThem() throws {
        var x = Self.noise(seconds: 4, seed: 8)
        Self.addSweeps(to: &x, period: 0.052, count: 32, width: 8_320, offset: 5_000, start: 1, snrDB: -3.5)
        for i in 0 ..< x.count / 2 {
            let t = Double(i) / Self.rate
            // Wavering by a few hertz, like a switching supply's.
            let a = 2 * Double.pi * -9_000 * t + 12 * sin(2 * .pi * 0.7 * t)
            x[2 * i] += Float(2 * cos(a))
            x[2 * i + 1] += Float(2 * sin(a))
        }
        let r = try XCTUnwrap(find(x))
        XCTAssertEqual((r.lowerHz + r.upperHz) / 2, 5_000, accuracy: 400)
        XCTAssertEqual(r.width, 8_320, accuracy: 700)
    }

    func testFindsSweepsFarBelowTheNoise() throws {
        for (seed, period) in [(2, 0.048), (3, 0.0568), (4, 0.024)] as [(UInt64, Double)] {
            var x = Self.noise(seconds: 6, seed: seed)
            Self.addSweeps(to: &x, period: period, count: Int(1.7 / period), width: 8_300, offset: -3_000, start: 1.5, snrDB: -11)
            let r = try XCTUnwrap(find(x), "\(period)")
            XCTAssertEqual(r.period.value, period, accuracy: 0.0001)
        }
    }

    func testTellsFallingFromRising() throws {
        var x = Self.noise(seconds: 4, seed: 5)
        Self.addSweeps(to: &x, period: 0.04, count: 45, width: 8_000, offset: 0, start: 1, snrDB: -4, falling: true)
        let sweep = try XCTUnwrap(find(x)?.sweep)
        XCTAssertEqual(sweep.rate.value, -200_000, accuracy: 8_000)
    }

    func testABurstFillingTheSamplesIsMarkedAsCutOff() throws {
        var x = Self.noise(seconds: 1.2, seed: 6)
        Self.addSweeps(to: &x, period: 0.05, count: 40, width: 8_000, offset: 0, start: 0, snrDB: 0)
        let r = try XCTUnwrap(find(x, low: -5_000, high: 5_000))
        XCTAssertTrue(r.startIsLimit)
        XCTAssertTrue(r.endIsLimit)
    }

    func testNoiseAndCarriersDoNotRepeat() {
        for seed in 10 ..< 14 as Range<UInt64> {
            var x = Self.noise(seconds: 5, seed: seed)
            if seed % 2 == 1 {
                // A strong steady line, one keyed like Morse, and one with
                // mains hum on it.
                for i in 0 ..< x.count / 2 {
                    let t = Double(i) / Self.rate
                    let keyed = Int(t / 0.06) % 7 < 4 || Int(t / 0.06) % 11 < 3 ? 0.4 : 0
                    let hum = 0.4 * (1 + 0.5 * cos(2 * .pi * 120 * t))
                    let a = 2 * Double.pi * -10_000 * t, b = 2 * Double.pi * 4_300 * t, c = 2 * Double.pi * 7_770 * t
                    x[2 * i] += Float(0.5 * cos(a) + keyed * cos(b) + hum * cos(c))
                    x[2 * i + 1] += Float(0.5 * sin(a) + keyed * sin(b) + hum * sin(c))
                }
            }
            XCTAssertNil(find(x), "seed \(seed)")
        }
    }

    func testABurstOfDataDoesNotRepeat() {
        // 6,000 symbols a second of random four-phase data, above the noise.
        var x = Self.noise(seconds: 5, seed: 20)
        var g = Generator(state: 99)
        for symbol in 0 ..< 10_000 {
            let phase = Double(Int(g.uniform() * 4)) * .pi / 2
            for i in (36_000 + 6 * symbol) ..< (36_006 + 6 * symbol) where i < x.count / 2 {
                x[2 * i] += Float(cos(phase))
                x[2 * i + 1] += Float(sin(phase))
            }
        }
        XCTAssertNil(find(x))
    }

    func testDelaysAreCountedFromTheFirstArrival() {
        let delays = RepeatFinder.fromFirst([0.050, 0.003, 0.010], period: 0.052)
        XCTAssertEqual(delays.first, 0.050, accuracy: 1e-9)
        XCTAssertEqual(delays.delays.count, 3)
        for (delay, expected) in zip(delays.delays, [0, 0.005, 0.012]) { XCTAssertEqual(delay, expected, accuracy: 1e-9) }
    }

    func testRejectsUnusableInput() {
        XCTAssertNil(RepeatFinder().find(samples: [], sampleRate: 1_000, lowerHz: -400, upperHz: 400))
        XCTAssertNil(find(Self.noise(seconds: 0.02, seed: 1)))
        XCTAssertNil(find(Self.noise(seconds: 1, seed: 1), low: 100, high: 0))
    }
}

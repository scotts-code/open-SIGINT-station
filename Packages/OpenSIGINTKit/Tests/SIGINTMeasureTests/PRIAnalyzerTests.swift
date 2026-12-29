// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

@testable import SIGINTMeasure
import XCTest

final class PRIAnalyzerTests: XCTestCase {
    let limits = MeasurementLimits(sampleRate: 2e6, referencePPM: 0.5)
    let analyzer = PRIAnalyzer()

    /// TOAs for a repeating list of intervals, with Gaussian timing noise.
    func train(_ pattern: [Double], pulses: Int, noise: Double = 50e-9, seed: UInt64 = 1) -> [Double] {
        var rng = SeededGenerator(seed: seed)
        var t = 0.001
        var toas: [Double] = []
        for i in 0 ..< pulses {
            toas.append(t + noise * rng.nextGaussian())
            t += pattern[i % pattern.count]
        }
        return toas
    }

    func testConstantPRI() throws {
        let toas = train([1e-3], pulses: 200)
        let r = analyzer.analyze(toas: toas, snrDB: 25, riseTime: 1e-6, accuracy: limits)
        XCTAssertEqual(r.pattern, .constant, r.explanation)
        let pri = try XCTUnwrap(r.meanPRI.value)
        XCTAssertTrue(pri.agrees(with: 1e-3), "\(pri)")
        XCTAssertLessThan(pri.standardUncertainty, 1e-8)
        XCTAssertEqual(try XCTUnwrap(r.meanPRF.value).value, 1000, accuracy: 0.01)
    }

    func testConstantPRIWithMissedPulses() throws {
        var toas = train([2e-3], pulses: 100)
        for i in [10, 11, 40, 77].reversed() { toas.remove(at: i) }
        let r = analyzer.analyze(toas: toas, snrDB: 20, riseTime: nil, accuracy: limits)
        XCTAssertEqual(r.pattern, .constant, r.explanation)
        XCTAssertEqual(r.missedPulses, 4)
        XCTAssertTrue(try XCTUnwrap(r.meanPRI.value).agrees(with: 2e-3))
    }

    func testJitter() throws {
        var rng = SeededGenerator(seed: 7)
        var t = 0.0
        var toas: [Double] = []
        for _ in 0 ..< 400 {
            toas.append(t)
            t += 1e-3 * (1 + 0.1 * (2 * rng.nextUniform() - 1))  // +/-10% uniform
        }
        let r = analyzer.analyze(toas: toas, snrDB: 25, riseTime: nil, accuracy: limits)
        XCTAssertEqual(r.pattern, .jitter, r.explanation)
        let j = try XCTUnwrap(r.jitterPercent.value)
        XCTAssertEqual(j.value, 10, accuracy: 1.0)
        XCTAssertTrue(j.agrees(with: 10), "\(j)")
        XCTAssertTrue(try XCTUnwrap(r.meanPRI.value).agrees(with: 1e-3))
    }

    func testThreePositionStagger() throws {
        let levels = [900e-6, 1100e-6, 1000e-6]
        let r = analyzer.analyze(toas: train(levels, pulses: 90), snrDB: 25, riseTime: nil, accuracy: limits)
        XCTAssertEqual(r.pattern, .stagger, r.explanation)
        XCTAssertEqual(r.staggerLevels.count, 3)
        for (m, t) in zip(r.staggerLevels, levels) { XCTAssertTrue(m.agrees(with: t), "\(m) vs \(t)") }
        XCTAssertTrue(try XCTUnwrap(r.framePeriod.value).agrees(with: 3000e-6))
    }

    func testStaggerWithRepeatedLevel() throws {
        // Four positions, two distinct values.
        let levels = [800e-6, 800e-6, 1200e-6, 1000e-6]
        let r = analyzer.analyze(toas: train(levels, pulses: 80), snrDB: 25, riseTime: nil, accuracy: limits)
        XCTAssertEqual(r.pattern, .stagger, r.explanation)
        XCTAssertEqual(r.staggerLevels.count, 4)
    }

    func testDwellAndSwitch() throws {
        var toas: [Double] = []
        var t = 0.0
        for (pri, n) in [(1e-3, 20), (1.3e-3, 20), (0.8e-3, 20)] {
            for _ in 0 ..< n {
                toas.append(t)
                t += pri
            }
        }
        let r = analyzer.analyze(toas: toas, snrDB: 25, riseTime: nil, accuracy: limits)
        XCTAssertEqual(r.pattern, .dwellSwitch, r.explanation)
        XCTAssertEqual(r.dwells.count, 3)
        for (d, t) in zip(r.dwells, [1e-3, 1.3e-3, 0.8e-3]) { XCTAssertTrue(d.pri.agrees(with: t), "\(d)") }
    }

    func testSlidingPRI() throws {
        var toas: [Double] = []
        var t = 0.0
        var pri = 1e-3
        for _ in 0 ..< 60 {
            toas.append(t)
            t += pri
            pri += 5e-6
        }
        let r = analyzer.analyze(toas: toas, snrDB: 25, riseTime: nil, accuracy: limits)
        XCTAssertEqual(r.pattern, .sliding, r.explanation)
        XCTAssertTrue(try XCTUnwrap(r.slideRate.value).agrees(with: 5e-6))
    }

    func testIrregularBursts() {
        var rng = SeededGenerator(seed: 3)
        var t = 0.0
        var toas: [Double] = []
        for _ in 0 ..< 50 {
            toas.append(t)
            t += 0.01 + 0.2 * rng.nextUniform()
        }
        let r = analyzer.analyze(toas: toas, snrDB: 25, riseTime: nil, accuracy: limits)
        XCTAssertEqual(r.pattern, .irregular, r.explanation)
    }

    func testConstantPRIWithManyOddPulsesIsNotAStaggerOrJitter() throws {
        // About one pulse in eleven landed on another radar's: its edge is
        // late.
        var rng = SeededGenerator(seed: 5)
        var toas = train([1e-3], pulses: 160)
        for i in toas.indices where rng.nextUniform() < 0.09 { toas[i] += 6e-6 }
        let r = analyzer.analyze(toas: toas, snrDB: 25, riseTime: nil, accuracy: limits)
        XCTAssertEqual(r.pattern, .constant, r.explanation)
        XCTAssertEqual(try XCTUnwrap(r.meanPRI.value).value, 1e-3, accuracy: 1e-7)
        XCTAssertGreaterThan(r.outliers, 10)
    }

    func testDwellAndSwitchWithManyPulsesMissing() throws {
        var rng = SeededGenerator(seed: 3)
        var toas: [Double] = []
        var t = 0.0
        for round in 0 ..< 10 {
            for _ in 0 ..< 64 {
                if rng.nextUniform() > 0.2 { toas.append(t) }
                t += round % 2 == 0 ? 500e-6 : 650e-6
            }
        }
        let r = analyzer.analyze(toas: toas, snrDB: 25, riseTime: nil, accuracy: limits)
        XCTAssertEqual(r.pattern, .dwellSwitch, r.explanation)
        let levels = Set(r.dwells.map { ($0.pri.value * 1e6).rounded() })
        XCTAssertEqual(levels, [500, 650])
    }

    func testTwoInterleavedTrainsAreNotADwellAndSwitch() {
        let toas = (train([1e-3], pulses: 300) + train([1.37e-3], pulses: 220, seed: 2)).sorted()
        let r = analyzer.analyze(toas: toas, snrDB: 25, riseTime: nil, accuracy: limits)
        XCTAssertNotEqual(r.pattern, .dwellSwitch, r.explanation)
        XCTAssertNotEqual(r.pattern, .constant, r.explanation)
    }

    func testTooFewPulsesGivesReason() {
        let r = analyzer.analyze(toas: [0, 1e-3], snrDB: 25, riseTime: nil, accuracy: limits)
        XCTAssertEqual(r.meanPRI.reason, "PRI analysis needs at least 3 pulses, have 2")
    }

    func testLowSNRGivesReason() {
        let r = analyzer.analyze(toas: train([1e-3], pulses: 10), snrDB: 3, riseTime: nil, accuracy: limits)
        XCTAssertNotNil(r.meanPRI.reason)
    }

    /// The reported 1-sigma uncertainty should cover the truth about 68% of
    /// the time: checks the uncertainty is honest, not just generous.
    func testConstantPRIUncertaintyIsCalibrated() throws {
        var inside = 0
        let trials = 200
        let sampleRate = 2e6
        let snrDB = 20.0
        let rise = 2 / sampleRate
        // Timing noise matching the model for this SNR and rise time.
        let sigma = limits.timeOfArrival(snrDB: snrDB, riseTime: rise).standard!
        for s in 0 ..< trials {
            let toas = train([1e-3], pulses: 50, noise: sigma, seed: UInt64(100 + s))
            let pri = try XCTUnwrap(analyzer.analyze(toas: toas, snrDB: snrDB, riseTime: rise, accuracy: limits).meanPRI.value)
            if abs(pri.value - 1e-3) <= pri.standardUncertainty { inside += 1 }
        }
        let fraction = Double(inside) / Double(trials)
        XCTAssertGreaterThan(fraction, 0.6)
        XCTAssertLessThan(fraction, 0.9)
    }
}

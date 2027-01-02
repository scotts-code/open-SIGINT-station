// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

@testable import SIGINTDetect
import SIGINTMeasure
import XCTest

final class RepeatSweepMeasurementTests: XCTestCase {
    /// 32 rising sweeps of 52 ms, 8.3 kHz wide.
    private func burst(from start: Double, sweeps: Double = 32, period: Double = 0.052, offset: Double = 0, isSweep: Bool = true,
                       startIsLimit: Bool = false, endIsLimit: Bool = false) -> RepeatFinding {
        let sweep = RepeatFinding.Sweep(rate: MeasuredValue(8_300 / period, uncertainty: 500, unit: .hertzPerSecond), duty: 1,
                                        arrivals: [0, 0.0011])
        return RepeatFinding(lowerHz: offset - 4_150, upperHz: offset + 4_150, start: start, end: start + sweeps * period,
                             startIsLimit: startIsLimit, endIsLimit: endIsLimit,
                             period: MeasuredValue(period, uncertainty: 5e-6, unit: .seconds), similarity: 0.95, snrDB: -3,
                             combinedSNRDB: 12, sweep: isSweep ? sweep : nil, score: 20, repeatSamples: [], repeatRate: 1,
                             repeatOffset: 0, repeatBegins: 0)
    }

    func testCarriesWhatTheFindMeasured() throws {
        let m = try XCTUnwrap(burst(from: 1, offset: 200).sweepMeasurement(center: 7_367_000))
        XCTAssertEqual(try XCTUnwrap(m.centerFrequency.value).value, 7_367_200, accuracy: 0.1)
        XCTAssertEqual(try XCTUnwrap(m.span.value).value, 8_300, accuracy: 0.1)
        let rate = try XCTUnwrap(m.repetitionFrequency.value)
        XCTAssertEqual(rate.value, 19.2308, accuracy: 1e-3)
        XCTAssertEqual(rate.standardUncertainty, 5e-6 * 19.2308 * 19.2308, accuracy: 1e-5)
        XCTAssertEqual(m.direction, .up)
        XCTAssertEqual(try XCTUnwrap(m.sweepsInBurst.value).value, 32, accuracy: 0.01)
        XCTAssertEqual(m.repeatsIdentical, true)
        XCTAssertEqual(m.delayedCopies, true)
        XCTAssertNil(m.pause.value)
        XCTAssertNil(burst(from: 1, isSweep: false).sweepMeasurement(center: 7_367_000))
    }

    func testPauseIsToTheNearestBurstOnTheSameFrequencies() throws {
        let first = burst(from: 1), second = burst(from: 1 + 1.664 + 0.234), elsewhere = burst(from: 2.7, sweeps: 2, offset: 40_000)
        let last = burst(from: 9)
        let all = [first, second, elsewhere, last]
        for f in [first, second] {
            let pause = try XCTUnwrap(try XCTUnwrap(f.sweepMeasurement(center: 7e6, among: all)).pause.value)
            XCTAssertEqual(pause.value, 0.234, accuracy: 1e-6)
            XCTAssertLessThanOrEqual(pause.standardUncertainty, 0.005)
        }
        XCTAssertNil(try XCTUnwrap(elsewhere.sweepMeasurement(center: 7e6, among: all)).pause.value)
    }

    func testBurstsInARowGiveTheirAveragePause() throws {
        // Five bursts sent 233.4 ms apart. The fourth seems to begin 9 ms late.
        var all: [RepeatFinding] = []
        var start = 1.0
        for (n, period) in [0.192, 0.1752, 0.1608, 0.1472, 0.1352].enumerated() {
            let late = n == 3 ? 0.009 : 0
            all.append(burst(from: start + late, period: period))
            start += 32 * period + 0.2334
        }
        for f in all {
            let pause = try XCTUnwrap(try XCTUnwrap(f.sweepMeasurement(center: 7e6, among: all)).pause.value)
            XCTAssertEqual(pause.value, 0.2334, accuracy: 0.003)
            XCTAssertGreaterThan(pause.standardUncertainty, 0.0015)
            XCTAssertLessThanOrEqual(pause.standardUncertainty, 0.005)
        }

        // A much longer wait is not part of the row.
        let first = burst(from: 1), second = burst(from: 1 + 1.664 + 0.234), third = burst(from: 1 + 2 * 1.664 + 0.234 + 0.5)
        let near = try XCTUnwrap(try XCTUnwrap(second.sweepMeasurement(center: 7e6, among: [first, second, third])).pause.value)
        XCTAssertEqual(near.value, 0.234, accuracy: 1e-6)
    }

    func testEndsThatAreNotExactGiveNoExactPause() throws {
        // 31.4 sweeps: the burst was not followed to a whole sweep.
        let first = burst(from: 1, sweeps: 31.4), second = burst(from: 1 + 31.4 * 0.052 + 0.234)
        let rough = try XCTUnwrap(try XCTUnwrap(second.sweepMeasurement(center: 7e6, among: [first, second])).pause.value)
        XCTAssertGreaterThan(rough.standardUncertainty, 0.005)

        // Cut off by the box: no pause, and only a least length.
        let cut = burst(from: 0, endIsLimit: true), after = burst(from: 2)
        let m = try XCTUnwrap(cut.sweepMeasurement(center: 7e6, among: [cut, after]))
        XCTAssertNil(m.pause.value)
        XCTAssertEqual(try XCTUnwrap(m.burstDuration.value).bound, .atLeast)
    }
}

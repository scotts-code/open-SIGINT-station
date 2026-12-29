// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

@testable import SIGINTDisplay
import XCTest

/// The intensity trace across a settings change (FFT size, gain...).
final class TraceSegmentTests: XCTestCase {
    /// Newest first: `count` lines, a level step of +6 dB at `stepAt`
    /// (lines before it, older, are in segment 0), a small 0.25 dB ripple.
    private func lines(count: Int, stepAt: Int) -> [HistoryLine] {
        (0 ..< count).map { i in
            let number = count - 1 - i
            let segment = number >= stepAt ? 1 : 0
            let level: Float = (segment == 1 ? -94 : -100) + (number % 7 < 3 ? 0.25 : 0)
            return HistoryLine(time: Double(number) / 30, sampleIndex: number, samplesPerLine: 1, centerFrequency: 10e6,
                               sampleRate: 2e6, levels: DisplayHistory.quantize([Float](repeating: level, count: 256)),
                               floorDB: -120, ceilingDB: -40, segment: segment)
        }
    }

    func testEachSegmentHasItsOwnBaseline() {
        let trace = IntensityTrace(lines: lines(count: 300, stepAt: 200), band: 9e6 ... 11e6, metric: .median)
        XCTAssertEqual(trace.breaks, [100])
        XCTAssertEqual(trace.baseline, 0)
        // The 6 dB step is gone: both sides sit near 0.
        XCTAssertLessThan(trace.highest - trace.lowest, 1.5)
        XCTAssertEqual(trace.firstSegment.count, 100)
    }

    func testAStepIsNotAPeriod() {
        // A trace that is only a step: no repetition.
        var values = [Float](repeating: 0, count: 200)
        for i in 100 ..< 200 { values[i] = 6 }
        XCTAssertNil(PeriodicityEstimate(values: values, interval: 1 / 30.0))
        // A real repetition is still found.
        let wave = (0 ..< 300).map { Float(sin(2 * Double.pi * Double($0) / 15)) }
        let estimate = PeriodicityEstimate(values: wave, interval: 1 / 30.0)
        XCTAssertEqual(estimate?.period ?? 0, 0.5, accuracy: 0.02)
    }

    func testRingKeepsOneValuePerLine() {
        let all = Array(lines(count: 50, stepAt: 1_000).reversed())  // oldest first, one segment
        var ring = TraceRing()
        let key = TraceRing.Key(bands: [9e6 ... 11e6], metric: .median, occupancyThresholdDB: 3)
        ring.rebuild(key: key, lines: all.prefix(40).enumerated().map { ($0.offset, $0.element) }, capacity: 64)
        XCTAssertNil(ring.value(line: 45))
        for (n, line) in all.enumerated().dropFirst(40) { ring.append(line, number: n) }
        XCTAssertEqual(ring.value(line: 45)?.value ?? 0, -100, accuracy: 1)
        XCTAssertEqual(ring.value(line: 0)?.segment, 0)
        // Wrapped out by newer numbers.
        ring.append(all[0], number: 64)
        XCTAssertNil(ring.value(line: 0))
    }

    func testOccupancyRingIgnoresSteadyCarriers() {
        var ring = TraceRing()
        ring.rebuild(key: TraceRing.Key(bands: [9e6 ... 11e6], metric: .occupancy, occupancyThresholdDB: 3), lines: [], capacity: 32)
        var quiet = [Float](repeating: -100, count: 256)
        for c in 10 ..< 20 { quiet[c] = -50 }
        let line = HistoryLine(time: 0, sampleIndex: 0, samplesPerLine: 1, centerFrequency: 10e6, sampleRate: 2e6,
                               levels: DisplayHistory.quantize(quiet), floorDB: -120, ceilingDB: -40)
        for n in 0 ..< 10 { ring.append(line, number: n) }
        XCTAssertEqual(ring.value(line: 9)?.value ?? -1, 0, accuracy: 0.01)
        var burst = quiet
        for c in 100 ..< 228 { burst[c] = -90 }
        var hit = line
        hit.levels = DisplayHistory.quantize(burst)
        ring.append(hit, number: 10)
        XCTAssertEqual(ring.value(line: 10)?.value ?? 0, 50, accuracy: 2)
    }
}

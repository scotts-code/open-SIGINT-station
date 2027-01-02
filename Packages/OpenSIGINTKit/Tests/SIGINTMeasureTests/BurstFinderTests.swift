// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTMeasure
import XCTest

final class BurstFinderTests: XCTestCase {
    private struct Burst { var start, length, low, high, snrDB: Double }

    /// Lines of averaged noise power in dB, as the display makes them (each
    /// line half new, half the one before), with steady and keyed carriers.
    private func grid(_ bursts: [Burst], seconds: Double, seed: UInt64) -> WaterfallGrid {
        var random = SeededGenerator(seed: seed)
        let columns = 400, column = 488.0, line = 0.033, first = 7.3e6
        let rows = Int(seconds / line)
        var levels: [Float] = [], times: [Double] = []
        var held = [Double](repeating: 1, count: columns)
        for r in 0 ..< rows {
            let t = Double(r + 1) * line
            times.append(t)
            for c in 0 ..< columns {
                let f = first + Double(c) * column
                var power = 1.0
                for b in bursts where t > b.start && t <= b.start + b.length && f >= b.low && f <= b.high { power += pow(10, b.snrDB / 10) }
                if c == 90 { power += 1_000 }
                if c == 250, Int(t * 4) % 3 != 0 { power += 300 }
                held[c] = 0.5 * held[c] + 0.5 * power * -log(Double.random(in: 1e-12 ..< 1, using: &random))
                levels.append(Float(10 * log10(held[c]) - 90))
            }
        }
        return WaterfallGrid(levels: levels, columns: columns, times: times, firstFrequency: first, columnWidth: column)
    }

    func testFindsFaintPairsAndMeasuresThem() throws {
        var truth: [Burst] = []
        for (start, length, low) in [(10.0, 3.07, 7.327e6), (16.0, 3.07, 7.327e6), (40.0, 1.82, 7.327e6), (45.0, 1.82, 7.327e6), (70.0, 1.66, 7.441e6)] {
            truth.append(Burst(start: start, length: length, low: low, high: low + 8_300, snrDB: -2))
        }
        let blocks = BurstFinder().blocks(in: grid(truth, seconds: 90, seed: 7))
        XCTAssertEqual(blocks.count, truth.count, "\(blocks)")
        for (b, t) in zip(blocks, truth) {
            XCTAssertEqual(b.start, t.start, accuracy: 0.2)
            XCTAssertEqual(try XCTUnwrap(b.duration.value).value, t.length, accuracy: 0.25)
            XCTAssertEqual(try XCTUnwrap(b.centerFrequency.value).value, (t.low + t.high) / 2, accuracy: 1_000)
            XCTAssertEqual(try XCTUnwrap(b.width.value).value, 8_300, accuracy: 2_000)
        }
        XCTAssertEqual(BurstSchedule(blocks: blocks).pairs.count, 2)
    }

    func testNoiseAndCarriersHoldNoBlocks() {
        for seed in 1 ... 5 { XCTAssertEqual(BurstFinder().blocks(in: grid([], seconds: 90, seed: UInt64(seed))).count, 0, "seed \(seed)") }
    }
}

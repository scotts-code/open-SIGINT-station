// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import SIGINTDisplay
@testable import SIGINTUI
import XCTest

final class SweepTrackingTests: XCTestCase {
    /// 9-11 MHz, 10 lines a second for 20 s: a sweep from 9.3 MHz at
    /// +40 kHz/s 20 dB over the floor, and a steady carrier at 9.5 MHz.
    private func lines() -> [HistoryLine] {
        var state: UInt64 = 12_345
        func noise() -> Float {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Float(state >> 40) / Float(1 << 24) * 2 - 1
        }
        let perColumn = 2e6 / 4_096
        return (0 ..< 200).map { n in
            let t = Double(n) / 10
            var levels = [Float](repeating: 0, count: 4_096)
            for c in levels.indices { levels[c] = -100 + 2 * noise() }
            let carrier = Int((9.5e6 - 9e6) / perColumn)
            levels[carrier] = -70
            let sweep = Int(((9.3e6 + 40e3 * t) - 9e6) / perColumn)
            levels[sweep] = -80
            return HistoryLine(time: 1_000 + t, sampleIndex: n, samplesPerLine: 4_096, centerFrequency: 10e6, sampleRate: 2e6,
                               levels: DisplayHistory.quantize(levels), floorDB: -120, ceilingDB: -40)
        }
    }

    func testRidgeFollowsTheSweepNotTheCarrier() {
        let points = DisplaySweepTrack.ridge(lines: lines(), band: 9.2e6 ... 10.2e6)
        XCTAssertGreaterThan(points.count, 190)
        XCTAssertEqual(points.first?.frequency ?? 0, 9.3e6, accuracy: 1e3)
        XCTAssertGreaterThan(DisplaySweepTrack.linearity(points) ?? 0, 0.999)
    }

    func testRowsReportRateStartAndStop() throws {
        let result = DisplaySweepTrack.rows(lines: lines(), band: 9.2e6 ... 10.2e6, receiver: nil, settings: nil, antenna: nil)
        let names = result.rows.map(\.name)
        XCTAssertTrue(names.contains("Sweep rate"))
        XCTAssertTrue(names.contains("Sweep start"))
        XCTAssertTrue(names.contains("Linearity (R²)"))
        let rate = try XCTUnwrap(result.rows.first { $0.name == "Sweep rate" })
        XCTAssertNotEqual(rate.value, "not measured", rate.note)
        XCTAssertTrue(rate.value.hasSuffix(" kHz/s"))
        XCTAssertEqual(Double(rate.value.dropLast(6)) ?? 0, 40, accuracy: 0.05)
        let summary = SweepTrackResult(region: WaterfallRegion(channel: 0, frequency: 9.2e6 ... 10.2e6, lines: 0 ... 199,
                                                               time: 0 ... 20, samples: 0 ..< 1, sampleRate: 2e6),
                                       rows: result.rows, notes: result.notes).summary
        XCTAssertTrue(summary.hasPrefix("Sweep "), summary)
        XCTAssertTrue(summary.contains("display data"))
    }
}

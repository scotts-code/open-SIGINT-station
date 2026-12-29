// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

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

    /// A voice signal's strongest frequency wanders: that is no sweep.
    func testAWanderingPeakIsNotASweep() {
        var state: UInt64 = 99
        let wandering = lines().enumerated().map { n, line in
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            var levels = [Float](repeating: -100, count: 4_096)
            levels[1_400 + Int(state >> 40) % 60] = -80
            return HistoryLine(time: line.time, sampleIndex: n, samplesPerLine: 4_096, centerFrequency: 10e6, sampleRate: 2e6,
                               levels: DisplayHistory.quantize(levels), floorDB: -120, ceilingDB: -40)
        }
        let result = DisplaySweepTrack.rows(lines: wandering, band: 9.6e6 ... 9.8e6, receiver: nil, settings: nil, antenna: nil)
        XCTAssertTrue(result.rows.isEmpty, "\(result.rows)")
        XCTAssertEqual(result.notes.count, 1)
    }
}

final class SawtoothTrackingTests: XCTestCase {
    /// A sawtooth sweeping 9.4 to 9.9 MHz in 1 s, repeating every 1.5 s
    /// (nothing in the box for the last 0.5 s), 30 lines a second for 4 s,
    /// with a noise spike 8 dB up in every line, jumping between four places
    /// far apart, so the lines between sweeps have something to pick.
    private func lines() -> [HistoryLine] {
        var state: UInt64 = 777
        func random() -> Double {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(state >> 11) / Double(1 << 53)
        }
        let perColumn = 2e6 / 4_096
        return (0 ..< 120).map { n in
            let t = Double(n) / 30
            var levels = [Float](repeating: -100, count: 4_096)
            for c in levels.indices { levels[c] = -100 + Float(random() * 4 - 2) }
            let spikes = [9.25e6, 10.05e6, 9.65e6, 10.0e6]
            levels[Int((spikes[n % 4] - 9e6) / perColumn)] = -92
            let phase = t.truncatingRemainder(dividingBy: 1.5)
            if phase < 1 {
                levels[Int((9.4e6 + 500e3 * phase - 9e6) / perColumn)] = -75
            }
            return HistoryLine(time: 1_000 + t, sampleIndex: n, samplesPerLine: 4_096, centerFrequency: 10e6, sampleRate: 2e6,
                               levels: DisplayHistory.quantize(levels), floorDB: -120, ceilingDB: -40)
        }
    }

    func testNoiseBetweenSweepsIsDropped() {
        let points = DisplaySweepTrack.ridge(lines: lines(), band: 9.2e6 ... 10.1e6)
        // Every kept point is on the sawtooth.
        for p in points {
            let phase = (p.time - 1_000).truncatingRemainder(dividingBy: 1.5)
            XCTAssertEqual(p.frequency, 9.4e6 + 500e3 * phase, accuracy: 2e3)
        }
        XCTAssertGreaterThan(points.count, 70)
    }

    func testLinearityIsPerSweep() throws {
        let points = DisplaySweepTrack.ridge(lines: lines(), band: 9.2e6 ... 10.1e6)
        let fit = try XCTUnwrap(DisplaySweepTrack.sweepLinearity(points))
        XCTAssertEqual(fit.sweeps, 3)
        XCTAssertGreaterThan(fit.r2, 0.999)
        // A single straight line through all of them is poor.
        XCTAssertLessThan(DisplaySweepTrack.linearity(points) ?? 1, 0.9)
    }
}

// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTDisplay
@testable import SIGINTUI
import XCTest

final class InspectorColorTests: XCTestCase {
    /// 400 lines of 3,000 bins of noise at -100 dBFS. Lines 160 to 230 hold
    /// a burst 2.5 dB up in bins 1,300 to 2,150, and bin 450 a carrier 30 dB up.
    private func picture() -> [[Float]] {
        var state: UInt64 = 5
        func uniform() -> Double {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return (Double(state >> 33) + 0.5) / Double(1 << 31)
        }
        return (0 ..< 400).map { row in
            (0 ..< 3_000).map { bin in
                var power = -log(uniform()) * 1e-10
                if (160 ... 230).contains(row), (1_300 ... 2_150).contains(bin) { power *= pow(10, 0.25) }
                if bin == 450 { power += 1e-7 }
                return Float(10 * log10(power))
            }
        }
    }

    /// Mean color position (0 darkest, 1 brightest) of cells inside and
    /// outside the burst, and the spread of the noise.
    private func contrast(_ lines: [[Float]], _ scale: DisplayScale) -> Double {
        var inside: [Double] = [], outside: [Double] = []
        for row in stride(from: 170, to: 220, by: 3) {
            for bin in stride(from: 1_350, to: 2_100, by: 7) { inside.append(Double(scale.level(lines[row][bin]))) }
        }
        for row in stride(from: 20, to: 140, by: 5) {
            for bin in stride(from: 1_350, to: 2_100, by: 7) { outside.append(Double(scale.level(lines[row][bin]))) }
        }
        func mean(_ x: [Double]) -> Double { x.reduce(0, +) / Double(x.count) }
        let m = mean(outside)
        let spread = mean(outside.map { ($0 - m) * ($0 - m) }).squareRoot()
        return (mean(inside) - m) / spread
    }

    func testSmoothingLiftsAFaintBurstOutOfTheNoise() throws {
        let lines = picture()
        let raw = contrast(lines, try XCTUnwrap(InspectorMath.fittedScale(lines)))
        XCTAssertLessThan(raw, 1, "colors alone leave it within the noise's own spread")
        let medium = InspectorMath.smoothed(lines, .medium)
        let scale = try XCTUnwrap(InspectorMath.fittedScale(smoothed: medium))
        XCTAssertGreaterThan(contrast(medium, scale), 5)
        // The burst gets clearly other colors than the noise, in spite of the carrier.
        XCTAssertGreaterThan(scale.level(-97.5) - scale.level(-100), 0.35)
        XCTAssertGreaterThan(contrast(InspectorMath.smoothed(lines, .light), scale), 2)
    }

    func testSmoothingKeepsMeanPowerAndShape() {
        let one: [[Float]] = [[-10, -20, -30], [-40, -10, -20]]
        XCTAssertEqual(InspectorMath.smoothed(one, .off), one)
        let flat = [[Float]](repeating: [Float](repeating: -50, count: 40), count: 12)
        for row in InspectorMath.smoothed(flat, height: 5, width: 7) {
            XCTAssertEqual(row.count, 40)
            for value in row { XCTAssertEqual(value, -50, accuracy: 0.01) }
        }
        // One cell spread over 3 by 3.
        var point = [[Float]](repeating: [Float](repeating: -300, count: 9), count: 9)
        point[4][4] = 0
        let spread = InspectorMath.smoothed(point, height: 3, width: 3)
        XCTAssertEqual(spread[3][5], Float(-10 * log10(9.0)), accuracy: 0.01)
        XCTAssertLessThan(spread[4][6], -200)
        XCTAssertTrue(InspectorMath.smoothed([], .strong).isEmpty)
    }

    /// Short sweeps, 5.7 a second, weaker than the noise in their width, for
    /// 12 s: skipping most of the signal leaves only noise to see.
    func testEverySampleCountsInALongBox() throws {
        let rate = 50_000.0, count = Int(12 * rate)
        var state: UInt64 = 5
        func uniform() -> Double {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(state >> 11) / Double(1 << 53)
        }
        var x = [Float](repeating: 0, count: 2 * count)
        for i in 0 ..< count {
            let r = 0.01 * (-log(max(uniform(), 1e-12))).squareRoot(), a = 2 * .pi * uniform()
            // 8 kHz in 175 ms, over and over.
            let t = (Double(i) / rate).truncatingRemainder(dividingBy: 0.175)
            let phase = 2 * .pi * (-4_000 * t + 0.5 * 8_000 / 0.175 * t * t)
            x[2 * i] = Float(r * cos(a) + 0.004 * cos(phase))
            x[2 * i + 1] = Float(r * sin(a) + 0.004 * sin(phase))
        }
        let lines = InspectorMath.spectrogram(samples: x, sampleRate: rate, fftSize: 512, maximumLines: 400, bandwidth: 20_000)
        XCTAssertEqual(lines.count, 400)
        XCTAssertEqual(lines[0].count, 205)
        XCTAssertEqual(InspectorMath.framesPerLine(count: count, fftSize: 512, maximumLines: 400), 6)
        // The line in the middle of a sweep (its center frequency) against
        // half a sweep later, over all the sweeps.
        var on = 0.0, off = 0.0
        for sweep in 1 ..< 60 {
            func level(_ time: Double) -> Double { Double(lines[min(Int(time / 12 * 400), 399)][100 ... 104].reduce(0, +)) / 5 }
            on += level((Double(sweep) + 0.5) * 0.175) / 59
            off += level(Double(sweep) * 0.175) / 59
        }
        XCTAssertGreaterThan(on - off, 3)
        // The noise has settled: one spectrum alone jumps about by 5.6 dB.
        let cells = lines.flatMap { $0[0 ..< 40] }.map(Double.init), mean = cells.reduce(0, +) / Double(cells.count)
        XCTAssertLessThan((cells.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(cells.count)).squareRoot(), 2.7)
        // Power is kept: 2 x 10^-4 / 2 of noise in 50 kHz, by bin.
        XCTAssertEqual(mean, 10 * log10(1e-4 * 1.5 / 512) - 0.5, accuracy: 0.5)
    }

    func testShortBoxesAndAwkwardLengths() {
        for (count, fft, most) in [(256, 256, 400), (300, 256, 400), (5_000, 256, 400), (51_333, 256, 400), (4_100, 4_096, 1_200), (100_001, 1_024, 3)] {
            let x = [Float](repeating: 0.1, count: 2 * count)
            let lines = InspectorMath.spectrogram(samples: x, sampleRate: 1e5, fftSize: fft, maximumLines: most)
            XCTAssertEqual(lines.count, min(most, count / (fft / 2)), "\(count), \(fft)")
            for line in lines { XCTAssertEqual(line[fft / 2], 10 * log10(0.02), accuracy: 0.01) }
        }
        XCTAssertTrue(InspectorMath.spectrogram(samples: [Float](repeating: 0, count: 100), sampleRate: 1e5, fftSize: 256, maximumLines: 4).isEmpty)
        // The smoothing patch covers the same part of a taller picture.
        XCTAssertEqual(WaterfallSmoothing.medium.height(rows: 400), 7)
        XCTAssertEqual(WaterfallSmoothing.medium.height(rows: 1_200), 21)
    }

    @MainActor
    func testLimitsAndLookBelongToTheInspector() async {
        let station = StationController()
        let region = WaterfallRegion(channel: 0, frequency: 1e6 ... 1.1e6, lines: 0 ... 1, time: 0 ... 1, samples: 0 ..< 100, sampleRate: 1e6)
        let inspector = InspectorController(id: 1, station: station, region: region)
        let main = station.waterfall
        XCTAssertTrue(inspector.autoScale)
        inspector.setColorLimit(\.floorDB, to: -90)
        XCTAssertFalse(inspector.autoScale, "moving a slider takes over")
        XCTAssertEqual(inspector.colorScale.floorDB, -90)
        inspector.setColorLimit(\.ceilingDB, to: -95)
        XCTAssertEqual(inspector.colorScale, DisplayScale(floorDB: -96, ceilingDB: -95))
        inspector.look = WaterfallLook(colorMap: .heat, smoothing: .medium)
        XCTAssertEqual(station.waterfall, main, "the main display keeps its own colors")
        XCTAssertEqual(InspectorController(id: 2, station: station, region: region).look, inspector.look)
    }
}

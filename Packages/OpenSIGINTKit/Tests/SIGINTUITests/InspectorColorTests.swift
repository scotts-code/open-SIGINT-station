// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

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

    @MainActor
    func testLimitsAndLookBelongToTheInspector() {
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

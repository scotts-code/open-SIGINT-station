// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

@testable import SIGINTDisplay
import XCTest

final class WaterfallColorsTests: XCTestCase {
    func testEvenMidtonesLeaveTheColorMapAsItIs() {
        for map in ColorMap.allCases {
            XCTAssertEqual(WaterfallColors(map).rgbaTable(size: 256), map.rgbaTable(size: 256))
        }
    }

    func testMidtonesMoveTheMiddleColorAndKeepTheEnds() {
        for midtones in [0.05, 0.2, 0.7, 0.95] {
            let colors = WaterfallColors(.grayscale, midtones: midtones)
            XCTAssertEqual(colors.position(of: 0), 0)
            XCTAssertEqual(colors.position(of: 1), 1, accuracy: 1e-12)
            XCTAssertEqual(colors.position(of: midtones), 0.5, accuracy: 1e-12)
            let gray = stride(from: 0, to: 4 * 1_024, by: 4).map { Int(colors.rgbaTable()[$0]) }
            for (a, b) in zip(gray, gray.dropFirst()) {
                XCTAssertGreaterThanOrEqual(b, a)
                XCTAssertLessThanOrEqual(b - a, 5, "no visible steps")
            }
        }
    }

    func testMidtonesStayInRange() {
        XCTAssertEqual(WaterfallColors(.heat, midtones: -3).midtones, 0.05)
        XCTAssertEqual(WaterfallColors(.heat, midtones: .nan).midtones, 0.5)
        var colors = WaterfallColors(.heat)
        colors.midtones = 7
        XCTAssertEqual(colors.midtones, 0.95)
    }

    func testMidtonesAsALevel() {
        let scale = DisplayScale(floorDB: -120, ceilingDB: -20)
        XCTAssertEqual(WaterfallColors.level(ofMidtones: 0.25, in: scale), -95)
        XCTAssertEqual(WaterfallColors.midtones(at: -95, in: scale), 0.25)
        XCTAssertEqual(WaterfallColors.midtones(at: -69, in: scale), 0.5, "near the middle is the middle")
        XCTAssertEqual(WaterfallColors.midtones(at: 10, in: scale), 0.95)
    }
}

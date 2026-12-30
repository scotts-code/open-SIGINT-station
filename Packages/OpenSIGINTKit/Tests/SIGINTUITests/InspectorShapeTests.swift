// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTDetect
import SIGINTDisplay
@testable import SIGINTUI
import XCTest

@MainActor
final class InspectorShapeTests: XCTestCase {
    func testThePictureKeepsTheBoxesShape() async {
        // Tall and narrow, as a box 45 points wide and 130 tall.
        let tall = PictureSize.fitting(aspect: 45.0 / 130, width: 800)
        XCTAssertEqual(tall.height, 600)
        XCTAssertEqual(tall.width / tall.height, 45.0 / 130, accuracy: 1e-9)
        XCTAssertNil(tall.note)
        let wide = PictureSize.fitting(aspect: 4, width: 800)
        XCTAssertEqual(wide, PictureSize(width: 800, height: 200))
        XCTAssertEqual(PictureSize.fitting(aspect: nil, width: 800), PictureSize(width: 800, height: 260))
    }

    func testExtremeBoxesStayUsableAndSaySo() async throws {
        let narrow = PictureSize.fitting(aspect: 0.01, width: 800)
        XCTAssertEqual(narrow.width, 200)
        XCTAssertEqual(narrow.height, 600)
        XCTAssertEqual(narrow.widened, 200.0 / 6, accuracy: 1e-9)
        XCTAssertTrue(try XCTUnwrap(narrow.note).contains("33.3 times wider"))
        let short = PictureSize.fitting(aspect: 40, width: 800)
        XCTAssertEqual(short, PictureSize(width: 800, height: 80, widened: 1, heightened: 4))
        XCTAssertTrue(try XCTUnwrap(short.note).contains("4.0 times taller"))
        // A stretched picture never overflows the window.
        XCTAssertLessThanOrEqual(PictureSize.fitting(aspect: 1, width: 300).width, 300)
    }

    func testTheShapeIsTheOneOnTheMainWaterfallAndPartsKeepTheScale() async throws {
        let station = StationController()
        station.viewport = FrequencyViewport(centerFrequency: 7e6, sampleRate: 1e6)
        station.mainDisplaySize = (1_000, 1_000)
        station.spectrumFraction = 0.3
        let lines = station.linesOnScreen / 4
        // The band bars take a little of the 700 points below the spectrum.
        let waterfall = 1_000 - station.barGeometry(height: 1_000).waterfallTop
        XCTAssertLessThan(waterfall, 700)
        // 100 kHz of 1 MHz across 1,000 points, a quarter of that down.
        let region = WaterfallRegion(channel: 0, frequency: 6.95e6 ... 7.05e6, lines: 1 ... lines, time: 0 ... 5, samples: 0 ..< 500_000, sampleRate: 1e5)
        let height = waterfall * Double(lines) / Double(station.linesOnScreen)
        XCTAssertEqual(try XCTUnwrap(station.shapeOnWaterfall(region)), 100 / height, accuracy: 1e-6)
        let inspector = InspectorController(id: 1, station: station, region: region)
        inspector.use(ExtractedRegion(region: region, samples: [Float](repeating: 0.001, count: 1_000_000), sampleRate: 1e5, centerFrequency: 7e6,
                                      centerKnown: true, bandwidth: 1e5))
        XCTAssertEqual(try XCTUnwrap(inspector.pictureAspect), 100 / height, accuracy: 1e-6)
        // With twice the time on screen, a box over the same lines is half as tall.
        station.setTimeScale(step: 1)
        XCTAssertEqual(try XCTUnwrap(station.shapeOnWaterfall(region)), 200 / height, accuracy: 1e-6)
        // Zooming the main display later leaves the open inspector alone.
        station.mainDisplaySize = (2_000, 1_000)
        XCTAssertEqual(try XCTUnwrap(inspector.pictureAspect), 100 / height, accuracy: 1e-6)
        // Half the width and all the time: half as wide.
        XCTAssertTrue(inspector.refine(to: try XCTUnwrap(BoxPart(x0: 0, y0: 0, x1: 0.5, y1: 1))))
        XCTAssertEqual(try XCTUnwrap(inspector.pictureAspect), 50 / height, accuracy: 1e-3)
        inspector.look.shape = .fillWindow
        XCTAssertNil(inspector.pictureAspect)
        XCTAssertNil(StationController().shapeOnWaterfall(region), "no display yet")
    }

    private func marks(start: Double, duration: Double, height: Double) -> [InspectorTimeTick] {
        InspectorMath.timeTicks(start: start, duration: duration, height: height) { "at \(Int($0))" }
    }

    func testTimeScale() async {
        // 5.2 s from 0.8 s past a full second, 480 points tall: whole seconds.
        let ticks = marks(start: 1_000.8, duration: 5.2, height: 480)
        XCTAssertEqual(ticks.count, 6)
        XCTAssertEqual(ticks[0].label, "at 1001")
        XCTAssertEqual(ticks[0].place, 1 - 0.2 / 5.2, accuracy: 1e-9)
        XCTAssertEqual(ticks[5].place, 0, accuracy: 1e-9)
        // Short boxes: time since the box starts.
        let short = marks(start: 1_000.8, duration: 1.65, height: 260)
        XCTAssertEqual(short.map(\.label).prefix(3), ["0.0 s", "0.5 s", "1.0 s"])
        XCTAssertEqual(short[0].place, 1)
        XCTAssertEqual(marks(start: 0, duration: 0.03, height: 260).map(\.label), ["0 ms", "10 ms", "20 ms", "30 ms"])
        XCTAssertEqual(marks(start: 0, duration: 0.0005, height: 260).map(\.label).last, "500 µs")
        // Never crowded.
        for duration in [0.0004, 0.02, 0.9, 1, 3, 4.9, 5, 33, 700, 9_000] {
            for height in [80.0, 260, 480] {
                let places = marks(start: 77.7, duration: duration, height: height).map(\.place)
                for (a, b) in zip(places, places.dropFirst()) { XCTAssertGreaterThan((a - b) * height, 43.9, "\(duration) s, \(height)") }
            }
        }
        XCTAssertTrue(marks(start: 0, duration: 0, height: 100).isEmpty)
    }
}

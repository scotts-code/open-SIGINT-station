// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

@testable import SIGINTDisplay
import XCTest

final class DisplayModelTests: XCTestCase {
    func testColorMapsRunDarkToLight() {
        for map in ColorMap.allCases {
            let table = map.rgbaTable(size: 256)
            XCTAssertEqual(table.count, 1_024, map.name)
            XCTAssertLessThan(map.color(at: 0).luminance, map.color(at: 1).luminance, map.name)
            XCTAssertEqual(table[3], 255)
        }
        // The perceptual and greyscale maps get lighter at every step.
        for map in [ColorMap.perceptual, .grayscale] {
            var last = -1.0
            for i in 0 ... 100 {
                let luminance = map.color(at: Double(i) / 100).luminance
                XCTAssertGreaterThan(luminance, last, "\(map.name) at \(i)")
                last = luminance
            }
        }
        XCTAssertEqual(ColorMap.grayscale.color(at: 0.5), ColorMap.Color(0.5, 0.5, 0.5))
        XCTAssertEqual(ColorMap.classic.color(at: -3), ColorMap.classic.color(at: 0))
    }

    func testScaleFitsNoiseAndPeak() throws {
        var spectrum = [Float](repeating: -100, count: 1_000)
        spectrum[500] = -30
        let scale = try XCTUnwrap(DisplayScale.fitted(to: spectrum))
        XCTAssertEqual(scale.floorDB, -106)
        XCTAssertEqual(scale.ceilingDB, -24)
        XCTAssertEqual(scale.level(-106), 0)
        XCTAssertEqual(scale.level(0), 1)

        // A flat spectrum still gets a usable span.
        let flat = try XCTUnwrap(DisplayScale.fitted(to: [Float](repeating: -90, count: 100)))
        XCTAssertEqual(flat.ceilingDB - flat.floorDB, 30)
        XCTAssertNil(DisplayScale.fitted(to: [-Float.infinity]))

        let eased = DisplayScale(floorDB: -120, ceilingDB: -20).easing(towards: DisplayScale(floorDB: -100, ceilingDB: 0), fraction: 0.5)
        XCTAssertEqual(eased, DisplayScale(floorDB: -110, ceilingDB: -10))
    }

    func testViewportZoomAndPan() {
        var view = FrequencyViewport(centerFrequency: 10e6, sampleRate: 2e6)
        XCTAssertEqual(view.visible, 9e6 ... 11e6)
        XCTAssertEqual(view.binRange(fftSize: 1_000), 0 ... 1_000)

        // Zooming around a point keeps it in place on screen.
        view.zoom(by: 4, around: 10.5e6)
        XCTAssertEqual(view.visibleWidth, 500e3, accuracy: 1e-3)
        XCTAssertEqual(view.fraction(of: 10.5e6), 0.75, accuracy: 1e-9)
        XCTAssertEqual(view.zoomFactor, 4, accuracy: 1e-9)

        // Panning stops at the edge of the span.
        view.pan(by: 10e6)
        XCTAssertEqual(view.visible.upperBound, 11e6, accuracy: 1e-3)
        let bins = view.binRange(fftSize: 1_000)
        XCTAssertEqual(bins.lowerBound, 750, accuracy: 1e-6)
        XCTAssertEqual(bins.upperBound, 1_000, accuracy: 1e-6)

        // Zoom cannot go past the span or below the minimum width.
        view.zoom(by: 1e-3, around: 10e6)
        XCTAssertEqual(view.visible, 9e6 ... 11e6)
        view.zoom(by: 1e9, around: 10e6)
        XCTAssertEqual(view.visibleWidth, 100, accuracy: 1e-6)
    }

    func testViewportFollowsRetune() {
        var view = FrequencyViewport(centerFrequency: 10e6, sampleRate: 2e6)
        view.show(10.1e6 ... 10.3e6)
        view.setCapture(centerFrequency: 14e6, sampleRate: 2e6)
        XCTAssertEqual(view.visible.lowerBound, 14.1e6, accuracy: 1e-3)
        XCTAssertEqual(view.visible.upperBound, 14.3e6, accuracy: 1e-3)
        view.setCapture(centerFrequency: 14e6, sampleRate: 8e6)
        XCTAssertEqual(view.zoomFactor, 10, accuracy: 1e-9)
    }

    func testHistoryRing() {
        var history = WaterfallHistory(capacity: 3)
        for i in 0 ..< 5 {
            history.append(WaterfallRow(powerDB: [Float(i)], centerFrequency: 1, sampleRate: 1, sampleIndex: i))
        }
        XCTAssertEqual(history.count, 3)
        XCTAssertEqual(history.appendedCount, 5)
        XCTAssertEqual(history.newestFirst.map(\.sampleIndex), [4, 3, 2])
        XCTAssertNil(history.row(age: 3))
        history.removeAll()
        XCTAssertTrue(history.isEmpty)
    }

    func testDecimationKeepsNarrowPeaks() {
        var bins = [Float](repeating: -100, count: 4_096)
        bins[1_234] = -20
        let columns = WaterfallHistory.decimate(bins, binRange: 0 ... 4_096, columns: 100)
        XCTAssertEqual(columns.count, 100)
        XCTAssertEqual(columns.max(), -20)
        XCTAssertEqual(columns.firstIndex(of: -20), 1_234 * 100 / 4_096)

        // Zoomed in: fewer bins than columns repeats them.
        let zoomed = WaterfallHistory.decimate([1, 2, 3, 4], binRange: 1 ... 3, columns: 4)
        XCTAssertEqual(zoomed, [2, 2, 3, 3])
    }

    func testPeakHoldDecays() {
        var hold = PeakHold(decayDB: 1)
        hold.update(with: [-50, -60])
        hold.update(with: [-80, -40])
        XCTAssertEqual(hold.levels, [-51, -40])
    }
}

// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import SIGINTCore
import SIGINTDisplay
@testable import SIGINTUI
import XCTest

/// Zooming in on an inspector's waterfall, and its scales.
@MainActor
final class InspectorZoomTests: XCTestCase {
    private let rate = 50_000.0, center = 7_000_000.0

    /// 2 s, 20 kHz wide, in a little noise: two carriers 60 Hz apart around
    /// +5 kHz, and two 2 ms clicks at -5 kHz, 6 ms apart, from 1 s on.
    private func box() -> ExtractedRegion {
        var state: UInt64 = 7
        func noise() -> Double {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return (Double(state >> 40) / Double(1 << 24) - 0.5) * 0.001
        }
        let count = Int(2 * rate)
        var x = [Float](repeating: 0, count: 2 * count)
        for i in 0 ..< count {
            let t = Double(i) / rate
            var re = noise(), im = noise()
            for f in [4_970.0, 5_030.0] {
                re += 0.01 * cos(2 * .pi * f * t)
                im += 0.01 * sin(2 * .pi * f * t)
            }
            if (1 ..< 1.002).contains(t) || (1.006 ..< 1.008).contains(t) {
                re += 0.1 * cos(2 * .pi * 5_000 * t)
                im -= 0.1 * sin(2 * .pi * 5_000 * t)
            }
            (x[2 * i], x[2 * i + 1]) = (Float(re), Float(im))
        }
        let region = WaterfallRegion(channel: 0, frequency: (center - 10_000) ... (center + 10_000), lines: 0 ... 59, time: 500 ... 502,
                                     samples: 0 ..< 2_000_000, sampleRate: 1e6)
        return ExtractedRegion(region: region, samples: x, sampleRate: rate, centerFrequency: center, centerKnown: true, bandwidth: 20_000,
                               startTime: 500)
    }

    private func inspector(_ station: StationController) async -> InspectorController {
        let box = box(), inspector = InspectorController(id: 50, station: station, region: box.region)
        await inspector.load(box)
        return inspector
    }

    func testThePointerTagsReadPlacesAndSlope() async {
        let station = StationController(), inspector = await inspector(station)
        let clock: (Double) -> String = { String(format: "%.0f", $0) }
        inspector.look.scales = .fromOrigin
        // The middle of the box, then 5 kHz up and 0.5 s later.
        XCTAssertEqual(inspector.placeText(x: 0.5, y: 0.5, clock: clock), "1.000 s  +0.0 Hz")
        let line = WaterfallSlice(x0: 0.5, y0: 0.5, x1: 0.75, y1: 0.25)
        XCTAssertEqual(inspector.changeText(line), "Δf +5.000 kHz · Δt +500.0 ms · slope +10.000 kHz/s")
        // Drawn the other way the slope is the same; flat or upright, there is none.
        XCTAssertEqual(inspector.changeText(WaterfallSlice(x0: 0.75, y0: 0.25, x1: 0.5, y1: 0.5)),
                       "Δf −5.000 kHz · Δt −500.0 ms · slope +10.000 kHz/s")
        XCTAssertEqual(PointerText.change(frequency: 0, time: 1.5), "Δf +0.0 Hz · Δt +1.500 s")
        XCTAssertEqual(PointerText.change(frequency: -200, time: 0), "Δf −200.0 Hz · Δt +0.0 µs")
        XCTAssertEqual(PointerText.slope(frequency: -20_500, time: 0.25), "−82.000 kHz/s", "a falling sweep")
        // A zoomed view reads the same place.
        inspector.setZoom(PictureZoom(frequency: 0.5 ... 1, time: 0.5 ... 1))
        XCTAssertEqual(inspector.placeText(x: 0.5, y: 0.5, clock: clock), "1.000 s  +0.0 Hz")

        inspector.look.scales = .actual
        XCTAssertEqual(inspector.placeText(x: 0.5, y: 0.5, clock: clock), "501.000  7.00000 MHz")
        XCTAssertNotNil(inspector.levelText(x: 0.75, y: 0.5))
        XCTAssertEqual(PointerText.time(1.9996, span: 2, start: 57.5, clock: { String(format: "%02.0f", $0) }), "59.500")
        XCTAssertEqual(PointerText.time(2.4996, span: 2, start: 57.5, clock: { String(format: "%02.0f", $0) }), "60.000")
    }

    func testTheTagsStayOffTheLineAndInThePicture() async {
        let bounds = CGRect(x: 0, y: 0, width: 600, height: 300), size = CGSize(width: 150, height: 30)
        // A line from the lower left to the upper right.
        let a = CGPoint(x: 250, y: 200), b = CGPoint(x: 350, y: 80)
        XCTAssertEqual(PointerText.tagPlace(beside: a, size: size, awayFrom: b, bounds: bounds, avoiding: []), CGRect(x: 90, y: 210, width: 150, height: 30))
        XCTAssertEqual(PointerText.tagPlace(beside: b, size: size, awayFrom: a, bounds: bounds, avoiding: []), CGRect(x: 360, y: 40, width: 150, height: 30))
        for x in stride(from: 0.0, through: 600, by: 50) {
            for y in stride(from: 0.0, through: 300, by: 50) {
                let place = PointerText.tagPlace(beside: CGPoint(x: x, y: y), size: size, awayFrom: nil, bounds: bounds, avoiding: [])
                XCTAssertTrue(bounds.contains(place))
            }
        }
    }

    func testThePointUnderThePointerStaysAndTheViewStaysInTheBox() async {
        let near = PictureZoom.whole.zoomed(frequency: 4, time: 2, around: 0.3, 0.8, patches: 1e6)
        XCTAssertEqual(near.frequency.upperBound - near.frequency.lowerBound, 0.25, accuracy: 1e-9)
        XCTAssertEqual(near.time.upperBound - near.time.lowerBound, 0.5, accuracy: 1e-9)
        XCTAssertEqual(near.pictureX(0.3), 0.3, accuracy: 1e-9)
        XCTAssertEqual(near.boxX(near.pictureX(0.3)), 0.3, accuracy: 1e-9)
        XCTAssertEqual(near.boxY(near.pictureY(0.4)), 0.4, accuracy: 1e-9)
        XCTAssertEqual(near.moved(frequency: 9, time: -9), PictureZoom(frequency: 0.75 ... 1, time: 0 ... 0.5))
        XCTAssertTrue(near.zoomed(frequency: 0.1, time: 0.1, around: 0.3, 0.8, patches: 1e6).isWhole)
        // No closer than there is anything to see, and then it stays put.
        var closest = PictureZoom.whole
        for _ in 0 ..< 40 { closest = closest.zoomed(frequency: 2, time: 2, around: 0.5, 0.5, patches: 2_500) }
        XCTAssertEqual((closest.frequency.upperBound - closest.frequency.lowerBound) * (closest.time.upperBound - closest.time.lowerBound), 0.01,
                       accuracy: 1e-6)
        // A part drawn on the picture is that part of the box.
        let part = near.inBox(BoxPart(x0: 0, y0: 0, x1: 0.5, y1: 1)!)
        XCTAssertEqual(part.frequency.upperBound, near.boxX(0.5), accuracy: 1e-9)
        XCTAssertEqual(part.time.upperBound, near.time.upperBound, accuracy: 1e-9)
    }

    func testACloserViewShowsWhatTheWholeBoxBlurs() async throws {
        let station = StationController(), inspector = await inspector(station)
        let whole = inspector.lines, samples = inspector.extract?.count
        XCTAssertFalse(whole.isEmpty)
        func dip(_ values: [Float], _ place: (Double) -> Int, _ a: Double, _ b: Double) -> Float {
            min(values[place(a)], values[place(b)]) - values[place((a + b) / 2)]
        }

        let blurred = inspector.spectrum
        func before(_ offset: Double) -> Int { Int((offset + 10_000) / 20_000 * Double(blurred.count)) }
        XCTAssertLessThan(dip(blurred, before, 4_970, 5_030), 3, "one line in the whole box")

        // Frequency: 400 Hz around the two carriers, over all the time.
        inspector.setZoom(PictureZoom(frequency: 0.74 ... 0.76))
        await inspector.zooming?.value
        XCTAssertEqual(inspector.linesZoom, inspector.zoom)
        XCTAssertEqual(inspector.pictureBand.lowerBound, center + 4_800, accuracy: 0.01)
        XCTAssertGreaterThan(inspector.shownFFTSize, 1_024)
        let spectrum = inspector.spectrum, band = inspector.pictureBand
        func column(_ offset: Double) -> Int { Int((center + offset - band.lowerBound) / (band.upperBound - band.lowerBound) * Double(spectrum.count)) }
        XCTAssertGreaterThan(dip(spectrum, column, 4_970, 5_030), 20, "two carriers, not one")
        XCTAssertEqual(spectrum[column(4_970)], -40, accuracy: 1.5, "the level stays true")

        // Time: 20 ms around the two clicks, over all frequencies.
        inspector.setZoom(PictureZoom(time: 0.497 ... 0.507))
        await inspector.zooming?.value
        XCTAssertLessThan(inspector.shownFFTSize, 1_024)
        let click = InspectorMath.down(inspector.lines, x: 0.25), time = inspector.pictureTime
        func row(_ t: Double) -> Int { Int((t - time.lowerBound) / (time.upperBound - time.lowerBound) * Double(click.count)) }
        XCTAssertGreaterThan(dip(click, row, 1.001, 1.007), 15, "two clicks, not one")

        // The box itself is as it was.
        XCTAssertEqual(inspector.extract?.count, samples)
        XCTAssertFalse(inspector.isRefined)
        inspector.setZoom(.whole)
        XCTAssertEqual(inspector.lines, whole)
        XCTAssertEqual(inspector.shownFFTSize, 1_024)
    }

    func testASliceStaysAtItsPlaceAndNarrowingStartsAnew() async throws {
        let station = StationController(), inspector = await inspector(station)
        let slice = WaterfallSlice(x: 0.75, y: 0.5)
        inspector.setZoom(PictureZoom(frequency: 0.7 ... 0.8, time: 0.4 ... 0.9))
        await inspector.zooming?.value
        let near = inspector.picture(for: slice)
        XCTAssertEqual(near.slice.x0, 0.5, accuracy: 1e-9)
        XCTAssertEqual(near.time.lowerBound, 0.8, accuracy: 1e-9)
        XCTAssertEqual(near.time.upperBound - near.slice.y0 * (near.time.upperBound - near.time.lowerBound), 1, accuracy: 1e-9)
        XCTAssertEqual(near.lines, inspector.lines)
        // Elsewhere in the box it runs through the whole box's levels.
        let far = inspector.picture(for: WaterfallSlice(x: 0.1, y: 0.1))
        XCTAssertEqual(far.band, inspector.shownBand)
        XCTAssertFalse(far.lines.isEmpty)

        XCTAssertTrue(inspector.refine(to: inspector.zoom.inBox(try XCTUnwrap(BoxPart(x0: 0, y0: 0, x1: 1, y1: 1)))))
        XCTAssertTrue(inspector.zoom.isWhole)
        XCTAssertEqual(inspector.bandwidth, 2_000, accuracy: 0.01)
        XCTAssertEqual(inspector.extract?.duration ?? 0, 1, accuracy: 0.01)
    }

    func testTheScalesFollowTheZoomAndCountFromTheChosenOrigin() async {
        let times = InspectorMath.timeTicks(start: 1_000, shown: 1.2 ... 1.4, height: 220, clock: nil)
        XCTAssertEqual(times.map(\.label), ["1.20 s", "1.25 s", "1.30 s", "1.35 s", "1.40 s"])
        XCTAssertEqual(times[1].place, 0.75, accuracy: 1e-6)
        XCTAssertEqual(InspectorMath.timeTicks(start: 1_000, shown: 20 ... 40, height: 100, clock: nil).map(\.label), ["20 s", "30 s", "40 s"])
        let clocks = InspectorMath.timeTicks(start: 1_000, shown: 20 ... 40, height: 100) { String(format: "%.0f", $0) }
        XCTAssertEqual(clocks.map(\.label), ["1020", "1030", "1040"])

        let offsets = InspectorMath.frequencyTicks(band: (center - 1_000) ... (center + 1_000), center: center, maximumLabels: 4)
        XCTAssertEqual(offsets.compactMap(\.label), ["-1.0 kHz", "-0.5 kHz", "0.0 kHz", "+0.5 kHz", "+1.0 kHz"])
        XCTAssertEqual(offsets.first { $0.label == "0.0 kHz" }?.place ?? 0, 0.5, accuracy: 1e-9)
        let actual = InspectorMath.frequencyTicks(band: (center - 1_000) ... (center + 1_000), maximumLabels: 4)
        XCTAssertEqual(actual.compactMap(\.label).first, "6.9990 MHz")

        let station = StationController(), inspector = await inspector(station)
        XCTAssertNil(inspector.scaleCenter)
        inspector.look.scales = .fromOrigin
        XCTAssertEqual(inspector.scaleCenter?.frequency ?? 0, center, accuracy: 0.01)
    }

    func testABurstThatFillsTheCloserViewIsNotTakenForBackground() async {
        // 40 lines, a burst in the last ten at the right half.
        let whole = (0 ..< 40).map { row in (0 ..< 20).map { Float($0 < 10 ? -90 : row >= 30 ? -60 : -80) } }
        let near = [[Float]](repeating: [Float](repeating: -60, count: 50), count: 20)
        let leveled = NoiseLeveling.leveled(near, by: whole, part: 0.6 ... 0.9)
        let background = NoiseLeveling.leveled(whole)[0][15]
        XCTAssertEqual(leveled[5][25] - background, 20, accuracy: 0.01)
    }
}
#endif

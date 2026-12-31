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

    /// Auto range no longer sorts the spectrum; it must read the same levels.
    func testNoiseAndPeakMatchASortedSpectrum() throws {
        var random = SystemRandomNumberGenerator()
        var spectra: [[Float]] = [
            [-50], [-50, -40], [.nan, -70, .infinity, -90, -.infinity], [-90, -90, -90, -30],
            [0, .greatestFiniteMagnitude, -.greatestFiniteMagnitude], [0, .leastNonzeroMagnitude],
        ]
        for count in [3, 100, 4_096, 65_536] {
            // Noise with a few strong lines and some bins without a level.
            spectra.append((0 ..< count).map { i in
                if i % 97 == 5 { return Float.random(in: -80 ... -10, using: &random) }
                if i % 331 == 7 { return -.infinity }
                return Float.random(in: -112 ... -95, using: &random)
            })
        }
        for spectrum in spectra {
            let sorted = spectrum.filter(\.isFinite).sorted()
            for share in [0, 0.2, 0.5, 1] {
                let read = try XCTUnwrap(DisplayScale.percentileAndPeak(of: spectrum, share: share))
                XCTAssertEqual(read.value, sorted[Int(Double(sorted.count - 1) * share)], "\(spectrum.count) bins, \(share)")
                XCTAssertEqual(read.peak, sorted.last)
            }
        }
        XCTAssertNil(DisplayScale.percentileAndPeak(of: [], share: 0.2))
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

    /// A band whose whole level jumps for a second or two, as cellular
    /// traffic does, leaves the scale alone; a signal off scale opens it at
    /// once, and it closes in again slowly.
    func testAutoRangeHoldsThroughBursts() {
        var range = AutoRange()
        let quiet = DisplayScale(floorDB: -106, ceilingDB: -76)
        func run(_ scale: DisplayScale, seconds: Double) -> DisplayScale {
            var last = scale
            for _ in 0 ..< Int(seconds * 30) { last = range.follow(scale, seconds: 1.0 / 30) }
            return last
        }
        XCTAssertEqual(range.follow(quiet, seconds: 1.0 / 30), quiet)
        _ = run(quiet, seconds: 3)
        // Up 8 dB for a second in every four.
        let burst = DisplayScale(floorDB: -98, ceilingDB: -70)
        for _ in 0 ..< 10 {
            let up = run(burst, seconds: 1)
            XCTAssertEqual(up, quiet)
            _ = run(quiet, seconds: 3)
        }
        // 30 dB stronger: on scale within a second.
        let strong = DisplayScale(floorDB: -106, ceilingDB: -46)
        XCTAssertGreaterThan(run(strong, seconds: 1).ceilingDB, -46 - AutoRange.marginDB - 1)
        XCTAssertGreaterThan(run(quiet, seconds: 2).ceilingDB, -60)
        XCTAssertLessThan(run(quiet, seconds: 20).ceilingDB, -70)
        // New levels after a retune are fitted within about two seconds.
        range.restart(jump: false)
        XCTAssertEqual(run(burst, seconds: 2).floorDB, -98, accuracy: 1)
        range.restart(jump: true)
        XCTAssertEqual(range.follow(quiet, seconds: 1.0 / 30), quiet)
    }

    func testCrowdedMarksShareAGroup() {
        let groups = MarkGroup.groups(at: [100, 10, 18, 30, 131, 116], gap: 16)
        XCTAssertEqual(groups.map(\.members), [[1, 2, 3], [0], [5, 4]])
        XCTAssertEqual(groups.map(\.top), [10, 100, 116])
        XCTAssertEqual(groups.map(\.bottom), [30, 100, 131])
        XCTAssertTrue(MarkGroup.groups(at: [], gap: 16).isEmpty)
    }
}

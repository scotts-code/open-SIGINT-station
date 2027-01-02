// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTDetect
import SIGINTSources
@testable import SIGINTUI
import XCTest

@MainActor
final class InspectorRefineTests: XCTestCase {
    private let rate = 100_000.0
    private let center = 7_365_000.0

    /// 4 s, 40 kHz wide: a carrier 10 kHz up from 1 to 2 s, and a stronger
    /// one 12 kHz down all the time.
    private func box() -> ExtractedRegion {
        var state: UInt64 = 11
        func noise() -> Float {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return (Float(state >> 40) / Float(1 << 24) - 0.5) * 0.002
        }
        let count = Int(4 * rate)
        var x = [Float](repeating: 0, count: 2 * count)
        for i in 0 ..< count {
            let t = Double(i) / rate
            var re = 0.1 * cos(-2 * .pi * 12_000 * t), im = 0.1 * sin(-2 * .pi * 12_000 * t)
            if t >= 1, t < 2 {
                re += 0.01 * cos(2 * .pi * 10_000 * t)
                im += 0.01 * sin(2 * .pi * 10_000 * t)
            }
            x[2 * i] = Float(re) + noise()
            x[2 * i + 1] = Float(im) + noise()
        }
        let region = WaterfallRegion(channel: 0, frequency: (center - 20_000) ... (center + 20_000), lines: 1_000 ... 1_119, time: 500 ... 504,
                                     samples: 2_000_000 ..< 2_000_000 + 4 * 2_000_000, sampleRate: 2e6)
        var box = ExtractedRegion(region: region, samples: x, sampleRate: rate, centerFrequency: center, centerKnown: true, bandwidth: 40_000,
                                  startTime: 500, noise: NoiseReference(density: 7e-12, uncertaintyDB: 0.3))
        box.startIndex = 2_000_000
        return box
    }

    private func power(_ r: ExtractedRegion) -> Double {
        10 * log10(r.samples.reduce(0) { $0 + Double($1 * $1) } / Double(r.count))
    }

    func testAPartKeepsItsPlaceInTimeAndFrequency() async throws {
        let box = box()
        // 5 to 15 kHz up, 1.0 to 2.0 s: x 0.625 to 0.875, newest at the top.
        let part = try XCTUnwrap(BoxPart(x0: 0.875, y0: 0.75, x1: 0.625, y1: 0.5))
        XCTAssertEqual(part.time.lowerBound, 0.25, accuracy: 1e-9)
        let small = try XCTUnwrap(box.part(part))
        XCTAssertEqual(small.centerFrequency, center + 10_000, accuracy: 0.01)
        XCTAssertEqual(small.bandwidth, 10_000, accuracy: 0.01)
        XCTAssertEqual(small.region.frequency.lowerBound, center + 5_000, accuracy: 0.01)
        XCTAssertEqual(small.startTime, 501, accuracy: 1e-6)
        XCTAssertEqual(small.duration, 1, accuracy: 0.01)
        // Played back, a box has two times: when it was received, and when
        // its lines were drawn. The part keeps both.
        var played = box
        played.startTime = 100
        let smallPlayed = try XCTUnwrap(played.part(part))
        XCTAssertEqual(smallPlayed.startTime, 101, accuracy: 1e-6)
        XCTAssertEqual(smallPlayed.region.time.lowerBound, 501, accuracy: 1e-6)
        XCTAssertEqual(smallPlayed.region.time.upperBound, 502, accuracy: 1e-6)
        XCTAssertEqual(small.region.samples, 4_000_000 ..< 6_000_000)
        XCTAssertEqual(small.region.lines, 1_030 ... 1_059)
        XCTAssertEqual(small.noise, box.noise)
        // Only the weak carrier is left: -40 dBFS, the strong one is gone.
        XCTAssertEqual(power(small), -40, accuracy: 0.3)
        // The time only, or slips of the hand.
        XCTAssertNil(BoxPart(x0: 0.5, y0: 0.2, x1: 0.505, y1: 0.8))
        XCTAssertNil(box.part(try XCTUnwrap(BoxPart(x0: 0.5, y0: 0.5, x1: 0.515, y1: 0.52))))
    }

    /// A box whose start had left the raw signal buffer, such as 4.1 s
    /// of which 0.6 s was left.
    func testAPartlyHeldBoxIsSaidInTheInspector() async throws {
        let rate = 200_000.0, asked = Int(4.1 * rate), held = Int(0.6 * rate)
        let region = WaterfallRegion(channel: 0, frequency: (center - 15_000) ... (center + 15_000), lines: 0 ... 99, time: 0 ... 4.1,
                                     samples: 0 ..< asked, sampleRate: rate)
        func cut(tooOld: Int) throws -> ExtractedRegion {
            let slice = RollingIQBuffer.Slice(samples: [Float](repeating: 0.01, count: 2 * (asked - tooOld)), sampleRate: rate, centerFrequency: center,
                                              startIndex: tooOld, channel: 0, missingSamples: 0, tooOldSamples: tooOld, retuned: false)
            return try XCTUnwrap(ExtractedRegion(region: region, slice: slice) { Double($0) / rate })
        }
        let station = StationController()
        let partly = try cut(tooOld: asked - held)
        let inspector = InspectorController(id: 1, station: station, region: region)
        await inspector.load(partly)
        let warning = "The raw signal covers the newest 0.6 s of 4.1 s. The older part has display data only."
        XCTAssertEqual(inspector.signalWarning, warning)
        await inspector.measure()
        XCTAssertEqual(inspector.signalWarning, warning, "it stays after measuring")
        // A smaller box inside what is shown is all there.
        XCTAssertTrue(inspector.refine(to: try XCTUnwrap(BoxPart(x0: 0.1, y0: 0.1, x1: 0.9, y1: 0.9))))
        XCTAssertNil(inspector.signalWarning)
        inspector.showWholeBox()
        XCTAssertEqual(inspector.signalWarning, warning)

        XCTAssertNil(try cut(tooOld: 0).coverage)
    }

    func testTheInspectorNarrowsDownAndGoesBack() async throws {
        let station = StationController(), box = box()
        let inspector = InspectorController(id: 1, station: station, region: box.region)
        inspector.use(box)
        inspector.fftSize = 4_096
        await inspector.measure()
        let whole = inspector.measurements
        XCTAssertFalse(inspector.isRefined)
        XCTAssertTrue(inspector.refine(to: try XCTUnwrap(BoxPart(x0: 0.625, y0: 0.5, x1: 0.875, y1: 0.75))))
        await inspector.refining?.value
        XCTAssertTrue(inspector.isRefined)
        XCTAssertEqual(inspector.bandwidth, 10_000, accuracy: 0.01)
        XCTAssertEqual(inspector.extract?.duration ?? 0, 1, accuracy: 0.01)
        XCTAssertEqual(inspector.fftSize, 1_024, "bins stay about as wide")
        XCTAssertFalse(inspector.lines.isEmpty)
        // Measured again, on the part only.
        XCTAssertTrue(inspector.hasMeasured)
        let centers = inspector.signals.map { ($0.frequency.lowerBound + $0.frequency.upperBound) / 2 }
        XCTAssertEqual(centers.count, 1)
        XCTAssertEqual(try XCTUnwrap(centers.first), center + 10_000, accuracy: 100)

        // Narrower again, then all the way back in one step.
        XCTAssertTrue(inspector.refine(to: try XCTUnwrap(BoxPart(x0: 0.25, y0: 0, x1: 0.75, y1: 1))))
        XCTAssertEqual(inspector.bandwidth, 5_000, accuracy: 0.01)
        XCTAssertEqual(inspector.band.lowerBound, center + 7_500, accuracy: 0.01)
        inspector.showWholeBox()
        await inspector.refining?.value
        XCTAssertFalse(inspector.isRefined)
        XCTAssertEqual(inspector.band, box.region.frequency)
        XCTAssertEqual(inspector.fftSize, 4_096)
        XCTAssertEqual(inspector.measurements, whole)
    }

    func testLevelingTakesTheSteadyLineAwayBeforeSmoothing() async throws {
        let station = StationController(), box = box()
        let inspector = InspectorController(id: 1, station: station, region: box.region)
        await inspector.load(box)
        /// The mean level at an offset from the center, over a part of the time (0 newest).
        func level(_ offset: Double, _ time: Range<Double>) -> Double {
            let rows = inspector.shownLines, n = Double(rows.count)
            let column = Int((offset + 20_000) / 40_000 * Double(rows[0].count))
            let part = rows[Int(time.lowerBound * n) ..< Int(time.upperBound * n)]
            return part.reduce(0) { $0 + Double($1[column]) } / Double(part.count)
        }
        XCTAssertGreaterThan(level(-12_000, 0.1 ..< 0.4) - level(0, 0.1 ..< 0.4), 30)
        let kept = inspector.lines
        for smoothing in [WaterfallSmoothing.off, .light] {
            inspector.look = WaterfallLook(smoothing: smoothing, levelsNoise: true)
            await inspector.smoothing?.value
            XCTAssertEqual(level(-12_000, 0.1 ..< 0.4), level(0, 0.1 ..< 0.4), accuracy: 6, "the steady carrier")
            XCTAssertGreaterThan(level(10_000, 0.55 ..< 0.7) - level(0, 0.55 ..< 0.7), 20, "the burst")
        }
        XCTAssertEqual(inspector.lines, kept, "slices and measurements keep the true levels")
        inspector.look = WaterfallLook()
        XCTAssertEqual(inspector.shownLines, kept)
    }

    func testTooSmallAPartChangesNothing() async {
        let station = StationController(), box = box()
        let inspector = InspectorController(id: 1, station: station, region: box.region)
        inspector.use(box)
        XCTAssertFalse(inspector.refine(to: BoxPart(x0: 0.5, y0: 0.5, x1: 0.515, y1: 0.52)!))
        XCTAssertFalse(inspector.isRefined)
        XCTAssertEqual(inspector.band, box.region.frequency)
        XCTAssertEqual(inspector.notes.count, 1)
    }

    func testAPartBecomesASelectionOfItsOwn() async throws {
        let station = StationController(), box = box()
        let inspector = InspectorController(id: 50, station: station, region: box.region)
        inspector.use(box)
        XCTAssertNil(station.makeSelection(fromPartOf: inspector), "nothing to make one from")
        inspector.refine(to: try XCTUnwrap(BoxPart(x0: 0.625, y0: 0.5, x1: 0.875, y1: 0.75)))
        let id = try XCTUnwrap(station.makeSelection(fromPartOf: inspector))
        let selection = try XCTUnwrap(station.activeSelection)
        XCTAssertEqual(selection.region.frequency.lowerBound, center + 5_000, accuracy: 0.01)
        let second = try XCTUnwrap(station.inspector(id: id))
        XCTAssertEqual(second.selectionID, selection.id)
        XCTAssertFalse(second.isRefined)
        XCTAssertFalse(inspector.isRefined, "the first is back to its whole box")
        for _ in 0 ..< 200 where second.lines.isEmpty { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertFalse(second.lines.isEmpty, "it has its signal though no box holds it")
        XCTAssertEqual(second.extract?.region, selection.region)
    }
}

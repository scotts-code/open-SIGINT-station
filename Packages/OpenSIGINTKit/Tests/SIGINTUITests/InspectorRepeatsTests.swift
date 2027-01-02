// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import SIGINTDetect
import SIGINTIdentify
@testable import SIGINTUI
import XCTest

@MainActor
final class InspectorRepeatsTests: XCTestCase {
    private let rate = 40_000.0
    private let center = 7_367_000.0

    /// 6 s, 16 kHz wide: two bursts of rising 8 kHz sweeps, 3 dB under the
    /// noise. Unless told otherwise 24 sweeps of 50 ms, 0.24 s apart.
    private func box(bandwidth: Double = 16_000, sweeps: Bool = true, period: Double = 0.05, count sweepCount: Double = 24, pause: Double = 0.24,
                     centerKnown: Bool = true) -> ExtractedRegion {
        var state: UInt64 = 7
        func uniform() -> Double {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(state >> 11) / 9_007_199_254_740_992
        }
        let count = Int(6 * rate)
        let amplitude = (0.5 * 8_000 / rate).squareRoot()
        var x = [Float](repeating: 0, count: 2 * count)
        for i in 0 ..< count {
            let r = (-log(max(uniform(), 1e-300))).squareRoot(), a = 2 * Double.pi * uniform()
            var re = r * cos(a), im = r * sin(a)
            let t = Double(i) / rate
            for start in [1.0, 1 + sweepCount * period + pause] where sweeps && t >= start && t < start + sweepCount * period {
                let u = (t - start).truncatingRemainder(dividingBy: period)
                let phase = 2 * Double.pi * (-3_000 * u + 4_000 / period * u * u)
                re += amplitude * cos(phase)
                im += amplitude * sin(phase)
            }
            x[2 * i] = Float(re)
            x[2 * i + 1] = Float(im)
        }
        let half = bandwidth / 2
        let region = WaterfallRegion(channel: 0, frequency: (center - half) ... (center + half), lines: 0 ... 100, time: 500 ... 506,
                                     samples: 0 ..< 12_000_000, sampleRate: 2e6)
        return ExtractedRegion(region: region, samples: x, sampleRate: rate, centerFrequency: center, centerKnown: centerKnown, bandwidth: bandwidth,
                               startTime: 500, noise: NoiseReference(density: 1e-5, uncertaintyDB: 0.3))
    }

    private func value(_ name: String, _ burst: RepeatSearch.Burst) -> String { burst.facts.first { $0.name == name }?.value ?? "" }

    func testFindsBothBurstsAndSaysWhatTheyAre() async throws {
        let station = StationController(), box = box()
        let inspector = InspectorController(id: 1, station: station, region: box.region)
        inspector.use(box)
        await inspector.findRepeats()
        let bursts = try XCTUnwrap(inspector.repeats.bursts)
        XCTAssertFalse(inspector.repeats.isSearching)
        XCTAssertEqual(bursts.count, 2)
        let first = try XCTUnwrap(bursts.first), second = try XCTUnwrap(bursts.last)
        XCTAssertEqual(first.title, "Rising sweeps")
        XCTAssertTrue(value("One repeat", first).hasPrefix("50.00") || value("One repeat", first).hasPrefix("49.99"), value("One repeat", first))
        XCTAssertEqual(value("Repeats", first), "24")
        XCTAssertEqual(value("Pause before it", first), "")
        let pause = Double(value("Pause before it", second).split(separator: " ").first ?? "") ?? 0
        XCTAssertEqual(pause, 240, accuracy: 4)
        XCTAssertTrue(value("Strength as received", first).hasSuffix("below the noise"))
        XCTAssertTrue(value("After adding them", first).hasSuffix("above the noise"))

        // The added picture shows the sweep: its brightest column moves up
        // with time, from the bottom line (the last) to the top one.
        let pictures = try XCTUnwrap(first.pictures)
        let lines = pictures.added
        func brightest(_ row: Int) -> Int { lines[row].indices.max { lines[row][$0] < lines[row][$1] }! }
        let side = lines.count
        XCTAssertEqual(Double(brightest(side / 4)) / Double(side), 0.75, accuracy: 0.08)
        XCTAssertEqual(Double(brightest(3 * side / 4)) / Double(side), 0.25, accuracy: 0.08)
        XCTAssertEqual(pictures.one.count, side)
    }

    /// Sweep length, count and pause as measured from real bursts. The pause
    /// is what names the radar, since this sweep length is not a listed one.
    func testRanksTheRadarsThatCouldHaveSentTheBursts() async throws {
        let station = StationController(), box = box(period: 0.052, count: 32, pause: 0.234)
        let inspector = InspectorController(id: 1, station: station, region: box.region)
        inspector.use(box)
        await inspector.findRepeats()
        let bursts = try XCTUnwrap(inspector.repeats.bursts)
        XCTAssertEqual(bursts.count, 2)
        for burst in bursts {
            let ranking = try XCTUnwrap(burst.ranking)
            let best = try XCTUnwrap(ranking.candidates.first)
            let why = best.evidence.map(\.explanation).joined(separator: "\n")
            XCTAssertEqual(best.id, "rothr-oth", why)
            XCTAssertEqual(best.level, .good, why)
            XCTAssertEqual(best.evidence.first { $0.characteristic == "Pause" }?.outcome, .fits, why)
            XCTAssertNotNil(burst.capability)
        }

        // Another pause takes the name away, not the radar.
        inspector.use(self.box(period: 0.052, count: 32, pause: 0.3))
        await inspector.findRepeats()
        let other = try XCTUnwrap(inspector.repeats.bursts?.first?.ranking)
        XCTAssertEqual(other.candidates.first { $0.id == "rothr-oth" }?.level, .partial)
    }

    /// Without the true frequency nothing says that it is on HF.
    func testNoRankingWithoutTheTrueFrequency() async throws {
        let station = StationController(), box = box(centerKnown: false)
        let inspector = InspectorController(id: 1, station: station, region: box.region)
        inspector.use(box)
        await inspector.findRepeats()
        let bursts = try XCTUnwrap(inspector.repeats.bursts)
        XCTAssertEqual(bursts.count, 2)
        XCTAssertTrue(bursts.allSatisfy { $0.ranking == nil })
    }

    func testANewBoxForgetsTheFinds() async throws {
        let station = StationController(), box = box()
        let inspector = InspectorController(id: 1, station: station, region: box.region)
        inspector.use(box)
        await inspector.findRepeats()
        XCTAssertEqual(inspector.repeats.bursts?.count, 2)
        XCTAssertTrue(inspector.refine(to: try XCTUnwrap(BoxPart(x0: 0, y0: 0.5, x1: 1, y1: 1))))
        await inspector.refining?.value
        XCTAssertNil(inspector.repeats.bursts)
        // The older half holds the first burst and the start of the second.
        await inspector.findRepeats()
        XCTAssertEqual(inspector.repeats.bursts?.first.map { value("Repeats", $0) }, "24")
    }

    func testNoiseAndWideBoxes() async throws {
        let station = StationController(), noise = box(sweeps: false)
        let inspector = InspectorController(id: 1, station: station, region: noise.region)
        inspector.use(noise)
        await inspector.findRepeats()
        XCTAssertEqual(inspector.repeats.bursts, [])
        inspector.use(box(bandwidth: 150_000, sweeps: false))
        await inspector.findRepeats()
        XCTAssertNil(inspector.repeats.bursts)
        XCTAssertNotNil(inspector.repeats.note)
    }
}
#endif

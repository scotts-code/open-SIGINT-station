// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
@testable import SIGINTMeasure
import XCTest

/// Builds averaged spectra with exactly known contents.
struct TestSpectrum {
    static let bin = 2e6 / 65_536
    var power: [Double]
    let lowest: Double
    var random: SeededGenerator
    let averages: Int

    init(center: Double, seed: UInt64, floorDB: Double = -100, averages: Int = 64, count: Int = 65_536) {
        lowest = center - Double(count / 2) * Self.bin
        power = [Double](repeating: pow(10, floorDB / 10), count: count)
        random = SeededGenerator(seed: seed)
        self.averages = averages
    }

    /// A steady line `height` dB above the floor, spread over `width` bins (standard deviation).
    mutating func line(_ frequency: Double, levelDB: Double, width: Double = 0.85) {
        let x = (frequency - lowest) / Self.bin
        let reach = Int(5 * width) + 2
        for i in max(Int(x) - reach, 0) ... min(Int(x) + reach, power.count - 1) {
            let d = (Double(i) - x) / width
            power[i] += pow(10, levelDB / 10) * exp(-0.5 * d * d)
        }
    }

    /// A smooth hump, such as an FM station's average.
    mutating func hump(_ frequency: Double, sigmaHz: Double, levelDB: Double) {
        for i in power.indices {
            let d = (lowest + Double(i) * Self.bin - frequency) / sigmaHz
            power[i] += pow(10, levelDB / 10) * exp(-0.5 * d * d)
        }
    }

    /// With the scatter that `averages` frames leave.
    mutating func spectrum() -> AveragedSpectrum {
        let n = Double(averages)
        var levels = [Float](repeating: 0, count: power.count)
        for i in power.indices {
            // Wilson-Hilferty: the mean of n exponential values.
            let g = 1 - 1 / (9 * n) + random.nextGaussian() / (9 * n).squareRoot()
            levels[i] = Float(10 * log10(power[i] * max(g * g * g, 1e-6)))
        }
        return AveragedSpectrum(levelsDB: levels, lowestFrequency: lowest, binWidth: Self.bin, averages: averages)
    }
}

final class CombFinderTests: XCTestCase {
    private func usable(_ center: Double) -> ClosedRange<Double> { (center - 0.85e6) ... (center + 0.85e6) }

    /// The FM broadcast case: lines 8 kHz apart behind two stations, one
    /// unrelated line at 104 MHz, and lines of uneven strength.
    private func fmScene(seed: UInt64, spacing: Double = 8_000, offset: Double = 2_310) -> TestSpectrum {
        var s = TestSpectrum(center: 103.2e6, seed: seed)
        var f = 102.2e6 + offset
        while f < 104.2e6 {
            s.line(f, levelDB: -96 + 4 * s.random.nextGaussian())
            f += spacing
        }
        s.hump(103.5e6, sigmaHz: 35_000, levelDB: -80)
        s.hump(102.7e6, sigmaHz: 35_000, levelDB: -92)
        s.line(104e6, levelDB: -80)
        s.line(103.2e6, levelDB: -78)
        return s
    }

    func testEightKilohertzCombBehindStations() throws {
        var scene = fmScene(seed: 1)
        let result = CombFinder().find(in: scene.spectrum(), range: usable(103.2e6), excluded: [103.1985e6 ... 103.2015e6])
        XCTAssertEqual(result.combs.count, 1)
        let comb = try XCTUnwrap(result.combs.first)
        XCTAssertEqual(comb.spacing.value, 8_000, accuracy: 0.2)
        XCTAssertTrue(comb.spacing.agrees(with: 8_000, k: 4), "\(comb.spacing)")
        XCTAssertGreaterThan(comb.lines.count, 120)
        XCTAssertLessThanOrEqual(comb.lines.count, comb.expectedLines)
        XCTAssertEqual(comb.alignment, .shifted)
        XCTAssertEqual(comb.nearestLine(to: 103.2e6), 103.20231e6, accuracy: 15)
        XCTAssertTrue(result.otherLines.contains { abs($0.frequency - 104e6) < 30 })
        XCTAssertTrue(CombCauses.suggest(for: comb).contains { $0.kind == .usb })
    }

    /// The 40 m case: seven lines, harmonics 25 to 31 of 259.2 kHz.
    func testSwitchingSupplyHarmonics() throws {
        var s = TestSpectrum(center: 7.15e6, seed: 2)
        let rate = 259_213.0
        for k in 24 ... 31 { s.line(Double(k) * rate, levelDB: -85 + 3 * s.random.nextGaussian()) }
        for f in [6.61e6, 7.074e6, 7.33e6, 7.921e6] { s.line(f, levelDB: -90) }
        let result = CombFinder().find(in: s.spectrum(), range: usable(7.15e6), excluded: [7.1485e6 ... 7.1515e6])
        XCTAssertEqual(result.combs.count, 1)
        let comb = try XCTUnwrap(result.combs.first)
        XCTAssertEqual(comb.spacing.value, rate, accuracy: 10)
        XCTAssertEqual(comb.lines.count, 6)
        XCTAssertEqual(comb.alignment, .harmonics)
        XCTAssertEqual(result.otherLines.count, 4)
        let cause = try XCTUnwrap(CombCauses.suggest(for: comb).first)
        XCTAssertEqual(cause.kind, .switchingSupply)
        XCTAssertEqual(cause.confidence, .likely)
    }

    /// A supply without a crystal wanders while it is measured: each line is
    /// smeared over several hundred hertz.
    func testWanderingSupply() throws {
        var s = TestSpectrum(center: 7.15e6, seed: 3)
        for k in 43 ... 54 { s.line(Double(k) * 148_300, levelDB: -92, width: 10) }
        let result = CombFinder().find(in: s.spectrum(), range: usable(7.15e6))
        let comb = try XCTUnwrap(result.combs.first)
        XCTAssertEqual(result.combs.map(\.spacing.value).count, 1, "\(result.combs.map { ($0.spacing.value, $0.anchor, $0.lines.count, $0.expectedLines) })")
        XCTAssertEqual(comb.spacing.value, 148_300, accuracy: 60)
    }

    /// A comb near the noise shows only some of its lines. It must be
    /// reported once at its true spacing, not as many combs at 48, 64 or
    /// 120 kHz made of lucky subsets (seen on the air at 103.2 MHz).
    func testWeakCombIsOneComb() throws {
        for (level, jitter) in [(-99.0, 0.0), (-101, 0), (-103, 0), (-99, 1), (-101, 1), (-101, 2)] {
            for seed in 1 ... 6 as ClosedRange<UInt64> {
                var s = TestSpectrum(center: 103.2e6, seed: seed)
                for f in stride(from: 102.2e6 + 2_310, to: 104.2e6, by: 8_000) {
                    s.line(f + jitter * TestSpectrum.bin * s.random.nextGaussian(), levelDB: level + 4.5 * s.random.nextGaussian())
                }
                s.hump(103.5e6, sigmaHz: 35_000, levelDB: -80)
                s.hump(102.7e6, sigmaHz: 35_000, levelDB: -88)
                s.line(104e6, levelDB: -80)
                let result = CombFinder().find(in: s.spectrum(), range: usable(103.2e6), excluded: [103.1985e6 ... 103.2015e6])
                XCTAssertEqual(result.combs.map { ($0.spacing.value / 100).rounded() / 10 }, [8.0], "level \(level), jitter \(jitter), seed \(seed)")
            }
        }
    }

    /// Seen on the air at 103.2 and 7.15 MHz: several sets of lines at one
    /// spacing, shifted against each other. They are one comb with several
    /// sets, not a row each.
    func testSetsAtOneRateAreOneComb() throws {
        for seed in 1 ... 4 as ClosedRange<UInt64> {
            var s = TestSpectrum(center: 7.15e6, seed: seed)
            for offset in [2_310.0, 2_890, 5_100, 7_300] {
                for f in stride(from: 6.15e6 + offset, to: 8.15e6, by: 8_000) { s.line(f, levelDB: -96 + 4 * s.random.nextGaussian()) }
            }
            for offset in [11_000.0, 30_400, 53_700] {
                for f in stride(from: 6.15e6 + offset, to: 8.15e6, by: 66_660) { s.line(f, levelDB: -85 + 2 * s.random.nextGaussian()) }
            }
            let result = CombFinder().find(in: s.spectrum(), range: usable(7.15e6), excluded: [7.1485e6 ... 7.1515e6])
            XCTAssertEqual(result.combs.map { ($0.spacing.value / 10).rounded() / 100 }.sorted(), [8, 66.66], "seed \(seed)")
            XCTAssertEqual(result.combs.map(\.sets.count).sorted(), [3, 4], "seed \(seed)")
        }
    }

    func testRatesAreComparedClosely() {
        func comb(_ spacing: Double, _ error: Double = 0.1) -> SpectralComb {
            SpectralComb(spacing: MeasuredValue(spacing, uncertainty: error, unit: .hertz), anchor: 7e6, lines: [], expectedLines: 0,
                         log10Chance: -9, alignment: .unknown)
        }
        XCTAssertTrue(comb(8_000).sharesRate(with: comb(8_006)))
        XCTAssertTrue(comb(66_660).sharesRate(with: comb(33_330)))
        XCTAssertFalse(comb(8_000).sharesRate(with: comb(66_660)))
        XCTAssertFalse(comb(8_000).sharesRate(with: comb(8_100)))
        XCTAssertFalse(comb(61_065).sharesRate(with: comb(66_660)))
        let grouped = SpectralComb.grouped([comb(66_660), comb(8_000), comb(33_330), comb(66_661)])
        XCTAssertEqual(grouped.map(\.spacing.value), [33_330, 8_000])
        XCTAssertEqual(grouped.map(\.companions.count), [2, 0])
    }

    /// Seen near 880 and 1,089 MHz: 24.140 with 36.211 kHz, and 193.12 with
    /// 289.68 kHz, all multiples of 12.070 kHz.
    func testPartsOfOneFinerCombAreOne() {
        func comb(_ spacing: Double, from start: Double) -> SpectralComb {
            SpectralComb(spacing: MeasuredValue(spacing, uncertainty: 0.3, unit: .hertz), anchor: start, lines: [], expectedLines: 0,
                         log10Chance: -9, alignment: .unknown)
        }
        let base = 12_070.1, start = 879.2e6
        XCTAssertTrue(comb(2 * base, from: start).sharesRate(with: comb(3 * base, from: start + 7 * base)))
        XCTAssertTrue(comb(24 * base, from: start).sharesRate(with: comb(16 * base, from: start + 40 * base)))
        XCTAssertFalse(comb(2 * base, from: start).sharesRate(with: comb(3 * base, from: start + 7.4 * base)), "off the grid")
        XCTAssertFalse(comb(2 * base, from: start).sharesRate(with: comb(3.002 * base, from: start)), "not quite the ratio")
        XCTAssertEqual(SpectralComb.grouped([comb(2 * base, from: start), comb(3 * base, from: start + 7 * base)]).count, 1)
    }

    func testTwoCombsAreToldApart() throws {
        var scene = fmScene(seed: 4)
        for k in 397 ... 401 { scene.line(Double(k) * 259_213, levelDB: -82) }
        var f = 102.21e6
        while f < 104.2e6 { scene.line(f, levelDB: -88); f += 61_065 }
        let result = CombFinder().find(in: scene.spectrum(), range: usable(103.2e6), excluded: [103.1985e6 ... 103.2015e6])
        let spacings = result.combs.map(\.spacing.value).sorted()
        XCTAssertTrue(spacings.contains { abs($0 - 8_000) < 0.5 }, "\(spacings)")
        XCTAssertTrue(spacings.contains { abs($0 - 61_065) < 5 }, "\(spacings)")
    }

    func testNoCombInNoiseStationsOrRandomLines() {
        for seed in 10 ..< 22 as Range<UInt64> {
            var s = TestSpectrum(center: 103.2e6, seed: seed)
            s.hump(103.5e6, sigmaHz: 35_000, levelDB: -75)
            for _ in 0 ..< Int(seed - 10) * 15 {
                s.line(102.2e6 + 2e6 * s.random.nextUniform(), levelDB: -95 + 15 * s.random.nextUniform())
            }
            let result = CombFinder().find(in: s.spectrum(), range: usable(103.2e6))
            XCTAssertEqual(result.combs.map(\.spacing.value), [], "seed \(seed)")
        }
    }

    /// An LED light measured near 7.15 MHz: lines 16 kHz apart that wander
    /// together by a kilohertz while they are averaged, strong in groups.
    func testWanderingLightWithLinesInGroups() throws {
        for (seed, level) in [(21, -88.0), (22, -92), (23, -96)] as [(UInt64, Double)] {
            var s = TestSpectrum(center: 7.15e6, seed: seed)
            var k = 0
            var f = 6.151e6
            while f < 8.15e6 {
                // Narrow pulses: the strength swings every 5.4 lines.
                let swing = abs(sin(Double.pi * Double(k) / 5.4))
                s.line(f, levelDB: level + 20 * log10(max(swing, 0.01)), width: 20)
                f += 15_996
                k += 1
            }
            for f in [6.33e6, 6.583e6, 6.836e6, 7.09e6, 7.343e6, 7.596e6] { s.line(f, levelDB: -75) }
            let result = CombFinder().find(in: s.spectrum(), range: usable(7.15e6), excluded: [7.1485e6 ... 7.1515e6])
            let light = result.combs.first { abs($0.spacing.value - 15_996) < 16 }
            XCTAssertNotNil(light, "level \(level): \(result.combs.map(\.spacing.value))")
        }
    }

    /// Measured on the air near 1089 MHz.
    func testVideoLineRateIsSuggested() {
        let comb = SpectralComb(spacing: MeasuredValue(33_751, uncertainty: 2, unit: .hertz), anchor: 1_088.976e6, lines: [], expectedLines: 9,
                                log10Chance: -20, alignment: .unknown)
        XCTAssertEqual(CombCauses.suggest(for: comb).first?.kind, .video)
    }

    func testNamedSourceIsKnownByItsSpacingAlone() {
        func comb(_ spacing: Double, error: Double = 0.5, height: Float = 10) -> SpectralComb {
            let lines = (0 ..< 20).map { SpectralLine(frequency: 7e6 + Double($0) * spacing, levelDB: -90, heightDB: height) }
            return SpectralComb(spacing: MeasuredValue(spacing, uncertainty: error, unit: .hertz), anchor: 7e6, lines: lines, expectedLines: 20,
                                log10Chance: -30, alignment: .shifted)
        }
        var light = NamedNoiseSource(name: "LED light", comb: comb(15_996))
        XCTAssertNotNil(light.distance(to: comb(16_000, height: 1)), "weak, and a little off")
        // Half, double and near misses are other sources.
        for other in [8_000.0, 31_992, 15_734, 16_100] { XCTAssertNil(light.distance(to: comb(other)), "\(other)") }
        XCTAssertNil(light.distance(to: comb(16_050, error: 60)), "measured too poorly to say")

        // One that drifted while it was named is known over that range.
        light.add(comb(16_060))
        XCTAssertNotNil(light.distance(to: comb(16_080)))
        light.add(comb(17_000))
        XCTAssertNil(light.distance(to: comb(16_500)), "never so wide that it matches anything")

        let supply = NamedNoiseSource(name: "Supply", comb: comb(16_090))
        XCTAssertEqual(NamedNoiseSource.matches(for: comb(16_088), among: [light, supply]).map(\.name), ["Supply", "LED light"])
        XCTAssertEqual(NamedNoiseSource.matches(for: comb(66_660), among: [light, supply]), [])
    }

    /// Unrelated lines crowded into the quiet gap between two wide signals:
    /// counted over the whole span they would look rare, and any few of them
    /// that happen to be evenly spaced would pass for a comb.
    func testLinesCrowdedIntoAGapAreNoComb() {
        for seed in 1 ... 8 as ClosedRange<UInt64> {
            var s = TestSpectrum(center: 880.7e6, seed: seed)
            for i in s.power.indices {
                let f = s.lowest + Double(i) * TestSpectrum.bin
                if f < 880.2e6 || f > 880.6e6 { s.power[i] *= 300 }
            }
            for _ in 0 ..< 60 { s.line(880.21e6 + 0.38e6 * s.random.nextUniform(), levelDB: -96 + 5 * s.random.nextUniform()) }
            let result = CombFinder().find(in: s.spectrum(), range: usable(880.7e6))
            XCTAssertEqual(result.combs.map(\.spacing.value), [], "seed \(seed)")
        }
    }

    /// Medium-wave stations are evenly spaced too, and must not be called noise.
    func testMediumWaveChannelsAreStations() throws {
        var s = TestSpectrum(center: 1.0e6, seed: 5)
        for channel in stride(from: 540_000.0, through: 1_700_000, by: 10_000) where s.random.nextUniform() < 0.8 {
            s.line(channel, levelDB: -90 + 40 * s.random.nextUniform())
        }
        let result = CombFinder().find(in: s.spectrum(), range: 535_000 ... 1_700_000)
        let comb = try XCTUnwrap(result.combs.first)
        XCTAssertEqual(comb.spacing.value, 10_000, accuracy: 0.5)
        XCTAssertEqual(CombCauses.suggest(for: comb).first?.kind, .broadcastChannels)
    }

    /// The level can be followed below the point where lines are found.
    func testHeightFollowsAFadingComb() throws {
        var loud = fmScene(seed: 6)
        let finder = CombFinder()
        let comb = try XCTUnwrap(finder.find(in: loud.spectrum(), range: usable(103.2e6)).combs.first)
        var weak = TestSpectrum(center: 103.2e6, seed: 7)
        for f in comb.predictedLines(in: usable(103.2e6)) { weak.line(f, levelDB: -106) }
        let weakSpectrum = weak.spectrum()
        XCTAssertEqual(finder.height(of: comb, in: weakSpectrum) ?? 0, 0.97, accuracy: 0.25)
        var gone = TestSpectrum(center: 103.2e6, seed: 8)
        XCTAssertLessThan(finder.height(of: comb, in: gone.spectrum()) ?? 9, 0.2)
        XCTAssertNil(finder.height(of: comb, in: AveragedSpectrum(levelsDB: weakSpectrum.levelsDB, lowestFrequency: 5e6,
                                                                  binWidth: TestSpectrum.bin, averages: 64)))
    }

    /// 92 of 268 lines stood out, and the comb was called gone.
    func testHeightOfACombWithManyWeakLines() throws {
        let finder = CombFinder()
        func scene(seed: UInt64) -> AveragedSpectrum {
            var s = TestSpectrum(center: 7.15e6, seed: seed)
            for k in 395 ..< 497 where k % 3 == 0 || k % 15 == 1 { s.line(Double(k) * 16_010, levelDB: -90) }
            return s.spectrum()
        }
        var comb = try XCTUnwrap(finder.find(in: scene(seed: 30), range: usable(7.15e6)).combs.first)
        // As found at the finer spacing.
        comb.spacing.value = 16_010
        comb.anchor = comb.nearestLine(to: 7.15e6)
        XCTAssertLessThan(comb.lines.count * 2, comb.predictedLines(in: comb.range).count)
        XCTAssertGreaterThan(finder.height(of: comb, in: scene(seed: 31), range: usable(7.15e6)) ?? 0, 5)
        var nothing = TestSpectrum(center: 7.15e6, seed: 32)
        XCTAssertLessThan(finder.height(of: comb, in: nothing.spectrum(), range: usable(7.15e6)) ?? 9, 0.4)
    }

    func testSpeed() {
        var scene = fmScene(seed: 9)
        for _ in 0 ..< 300 { scene.line(102.2e6 + 2e6 * scene.random.nextUniform(), levelDB: -90) }
        let spectrum = scene.spectrum()
        let start = Date()
        _ = CombFinder().find(in: spectrum, range: usable(103.2e6))
        let seconds = Date().timeIntervalSince(start)
        print("comb search of 65,536 bins with about 500 lines: \(seconds) s")
        XCTAssertLessThan(seconds, 20)
    }
}

final class SiteNoiseSurveyTests: XCTestCase {
    private static let center = 103.2e6
    private func measure(_ s: inout TestSpectrum, conditions: String = "gain 46") -> SiteNoiseMeasurement {
        SiteNoiseMeasurement(spectrum: s.spectrum(), range: (Self.center - 0.85e6) ... (Self.center + 0.85e6), centerFrequency: Self.center,
                             sampleRate: 2e6, conditions: conditions, excluded: [(Self.center - 1_500) ... (Self.center + 1_500)])
    }

    private func receiver(seed: UInt64, floor: Double) -> TestSpectrum {
        var s = TestSpectrum(center: Self.center, seed: seed, floorDB: floor)
        s.line(Self.center, levelDB: -90)
        s.line(102.777e6, levelDB: -92)
        return s
    }

    func testSortsReceiverLocalAndAntennaSignals() throws {
        var without = receiver(seed: 1, floor: -115)
        var with = receiver(seed: 2, floor: -98)
        var f = 102.2023e6
        while f < 104.2e6 { with.line(f, levelDB: -90); f += 8_000 }
        with.hump(103.5e6, sigmaHz: 35_000, levelDB: -78)
        with.line(104.0e6, levelDB: -80)
        let report = try SiteNoiseReport(connected: measure(&with), unplugged: measure(&without))
        XCTAssertEqual(report.floorRiseDB, 17, accuracy: 0.6)
        XCTAssertEqual(report.floorVerdict, .externalNoise)
        XCTAssertEqual(report.localCombs.count, 1)
        XCTAssertEqual(report.localCombs.first?.spacing.value ?? 0, 8_000, accuracy: 0.5)
        XCTAssertEqual(report.receiverCombs, [])
        XCTAssertEqual(report.receiverLines.map { ($0.frequency / 1e3).rounded() }, [102_777])
        XCTAssertEqual(report.antennaLines.map { ($0.frequency / 1e3).rounded() }, [104_000])
        XCTAssertEqual(report.wideSignals.count, 1)
        XCTAssertEqual(report.wideSignals.first?.center ?? 0, 103.5e6, accuracy: 10_000)
        XCTAssertFalse(report.nothingChanged)
    }

    func testCombThatStaysIsTheReceivers() throws {
        var without = receiver(seed: 3, floor: -110), with = receiver(seed: 4, floor: -109.8)
        for f in stride(from: 102.2023e6, to: 104.2e6, by: 8_000) {
            with.line(f, levelDB: -100)
            without.line(f, levelDB: -100)
        }
        let report = try SiteNoiseReport(connected: measure(&with), unplugged: measure(&without))
        XCTAssertEqual(report.localCombs, [])
        XCTAssertEqual(report.receiverCombs.count, 1)
        XCTAssertEqual(report.floorVerdict, .receiverLimited)
        XCTAssertTrue(report.nothingChanged, "the antenna was probably still connected")
    }

    func testRefusesHalvesThatCannotBeCompared() {
        var a = receiver(seed: 5, floor: -110), b = receiver(seed: 6, floor: -110)
        let one = measure(&a), two = measure(&b, conditions: "gain 30")
        XCTAssertThrowsError(try SiteNoiseReport(connected: one, unplugged: two)) { XCTAssertEqual($0 as? SiteNoiseReport.Problem, .differentConditions) }
        var moved = two
        moved.conditions = one.conditions
        moved.centerFrequency += 1_000
        XCTAssertThrowsError(try SiteNoiseReport(connected: one, unplugged: moved)) { XCTAssertEqual($0 as? SiteNoiseReport.Problem, .differentTuning) }
    }

    func testReceiverOwnLinesByTuning() throws {
        func line(_ f: Double) -> SpectralLine { SpectralLine(frequency: f, levelDB: -90, heightDB: 10) }
        var own = ReceiverOwnLines()
        own.learn([line(7.0e6), line(7.2e6)], receiver: "duo", tunedTo: 7.15e6, sampleRate: 2e6)
        XCTAssertEqual(own.expected(receiver: "duo", tunedTo: 7.15e6, sampleRate: 2e6), [7.0e6, 7.2e6])
        XCTAssertEqual(own.expected(receiver: "duo", tunedTo: 7.4e6, sampleRate: 2e6), [])
        XCTAssertEqual(own.expected(receiver: "hackrf", tunedTo: 7.15e6, sampleRate: 2e6), [])
        // Seen again at another tuning: this one stays put.
        own.learn([line(7.2e6), line(7.5e6)], receiver: "duo", tunedTo: 7.4e6, sampleRate: 2e6)
        XCTAssertEqual(own.expected(receiver: "duo", tunedTo: 7.3e6, sampleRate: 2e6), [7.2e6])
        let copy = try JSONDecoder().decode(ReceiverOwnLines.self, from: JSONEncoder().encode(own))
        XCTAssertEqual(copy, own)
        own.learn([], receiver: "duo", tunedTo: 7.15e6, sampleRate: 2e6)
        XCTAssertEqual(own.expected(receiver: "duo", tunedTo: 7.15e6, sampleRate: 2e6), [])
    }
}

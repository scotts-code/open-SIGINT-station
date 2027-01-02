// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
@testable import SIGINTMeasure
import XCTest

final class SpectrumStraightenerTests: XCTestCase {
    private struct Scene {
        var center = 7.15e6
        var width = 1.6e6
        var bin = 122.07
        var spacing = 16_004.0
        /// Height of the strongest lines in one frame, dB; nil for no light.
        var height: Double? = 20
        /// Standard deviation of the wander, as a share.
        var wander = 1.6e-4
        var steady: [Double] = []

        var range: ClosedRange<Double> { (center - width / 2) ... (center + width / 2) }

        /// Frames 62 ms apart, as seen from one light measured in 2027: its
        /// rate moves by a few hertz between two of them.
        func frames(seed: UInt64) -> [AveragedSpectrum] {
            var random = SeededGenerator(seed: seed)
            let count = Int((width / bin).rounded()) + 200
            let lowest = center - Double(count / 2) * bin
            return (0 ..< 64).map { _ in
                let rate = spacing * (1 + wander * random.nextGaussian())
                var power = [Double](repeating: 1, count: count)
                func add(_ frequency: Double, _ level: Double) {
                    let x = (frequency - lowest) / bin
                    guard x > 4, x < Double(count - 5) else { return }
                    for i in Int(x) - 3 ... Int(x) + 4 { power[i] += level * exp(-0.5 * pow((Double(i) - x) / 0.9, 2)) }
                }
                if let height {
                    for n in Int(lowest / rate) ... Int((lowest + Double(count) * bin) / rate) + 1 {
                        // Strong in groups: the pulses are narrow.
                        add(Double(n) * rate, pow(10, height / 10) * pow(sin(Double.pi * Double(n) / 5.4), 2))
                    }
                }
                for frequency in steady { add(frequency, 300) }
                let levels = power.map { (mean: Double) -> Float in
                    let scatter: Double = -log(max(random.nextUniform(), 1e-12))
                    return Float(10 * log10(mean * max(scatter, 1e-6)))
                }
                return AveragedSpectrum(levelsDB: levels, lowestFrequency: lowest, binWidth: bin, averages: 1)
            }
        }

        func search(seed: UInt64) throws -> (plain: CombFinder.Result, both: CombFinder.Result, straightened: AveragedSpectrum?) {
            var straightener = try XCTUnwrap(SpectrumStraightener(range: range))
            let frames = frames(seed: seed)
            for frame in frames { straightener.add(frame) }
            let plain = (0 ..< frames[0].levelsDB.count).map { (i: Int) -> Float in
                var sum = 0.0
                for frame in frames { sum += pow(10, Double(frame.levelsDB[i]) / 10) }
                return Float(10 * log10(sum / Double(frames.count)))
            }
            let average = AveragedSpectrum(levelsDB: plain, lowestFrequency: frames[0].lowestFrequency, binWidth: bin, averages: frames.count)
            let straightened = straightener.straightened()
            return (CombFinder().find(in: average, range: range), CombFinder().find(in: average, range: range, straightened: straightened), straightened)
        }

        func light(_ result: CombFinder.Result) -> SpectralComb? { result.combs.first { abs($0.spacing.value - spacing) < 8 } }
    }

    /// The light whose comb came and went in the list while its lines were
    /// on the waterfall all the time.
    func testFindsALightThatWanders() throws {
        for (seed, height) in [(1, 24.0), (2, 20), (3, 17)] as [(UInt64, Double)] {
            let scene = Scene(height: height, steady: [6.583e6, 6.836e6, 7.09e6, 7.45e6])
            let found = try scene.search(seed: seed)
            let light = try XCTUnwrap(scene.light(found.both), "\(height) dB: \(found.both.combs.map { $0.spacing.value })")
            XCTAssertLessThan(light.log10Chance, -20)
            XCTAssertLessThan(light.log10Chance, scene.light(found.plain)?.log10Chance ?? 0)
            XCTAssertEqual(found.both.combs.filter { $0.sharesRate(with: light) }.count, 1, "no blurred copy beside it")
            let straightened = try XCTUnwrap(found.straightened)
            XCTAssertGreaterThan(CombFinder().height(of: light, in: straightened, range: scene.range) ?? 0, 5)
        }
    }

    /// A wide capture takes in hundreds of lines.
    func testFindsALightOverAWideCapture() throws {
        let scene = Scene(width: 4.8e6, bin: 91.55)
        let start = Date()
        let found = try scene.search(seed: 4)
        print("wide capture: \(Date().timeIntervalSince(start)) s")
        XCTAssertLessThan(try XCTUnwrap(scene.light(found.both)).log10Chance, -20)
    }

    func testNothingIsMadeOfNoiseOrSteadyLines() throws {
        for seed in 10 ..< 16 as Range<UInt64> {
            let steady: [Double] = (0 ..< 12).map { (k: Int) -> Double in
                let uneven: Double = sin(Double(k * k) + Double(seed))
                return 6.4e6 + 1.27e5 * Double(k) + 9_000 * uneven
            }
            let found = try Scene(height: nil, steady: seed % 2 == 0 ? steady : []).search(seed: seed)
            XCTAssertEqual(found.both.combs.map { $0.spacing.value }, found.plain.combs.map { $0.spacing.value })
        }
    }

    func testASourceThatKeepsStillNeedsNoStraightening() throws {
        let scene = Scene(wander: 0)
        let found = try scene.search(seed: 20)
        XCTAssertNil(found.straightened)
        XCTAssertNotNil(scene.light(found.plain))
    }

    func testOnlyBelowVHF() {
        XCTAssertNil(SpectrumStraightener(range: 102e6 ... 104e6))
        XCTAssertNotNil(SpectrumStraightener(range: 27e6 ... 29e6))
    }
}

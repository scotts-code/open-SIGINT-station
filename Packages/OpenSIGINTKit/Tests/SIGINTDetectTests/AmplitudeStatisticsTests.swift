// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
@testable import SIGINTDetect
import XCTest

final class AmplitudeStatisticsTests: XCTestCase {
    /// Deterministic complex Gaussian noise (Box-Muller), interleaved I/Q.
    private func gaussian(count: Int, sigma: Float = 0.01, seed: UInt64 = 1) -> [Float] {
        var state = seed &* 0x9E37_79B9_7F4A_7C15
        func uniform() -> Double {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return (Double(state >> 11) + 0.5) / Double(1 << 53)
        }
        var out = [Float](repeating: 0, count: 2 * count)
        for k in 0 ..< count {
            let r = (-2 * log(uniform())).squareRoot(), theta = 2 * Double.pi * uniform()
            out[2 * k] = sigma * Float(r * cos(theta))
            out[2 * k + 1] = sigma * Float(r * sin(theta))
        }
        return out
    }

    func testGaussianNoiseFollowsRayleigh() throws {
        let stats = try XCTUnwrap(AmplitudeStatistics(samples: gaussian(count: 200_000)))
        XCTAssertEqual(stats.kurtosis, 3, accuracy: 0.05)
        XCTAssertEqual(stats.vdDB, AmplitudeStatistics.gaussianVdDB, accuracy: 0.03)
        XCTAssertEqual(AmplitudeStatistics.gaussianVdDB, 1.049, accuracy: 0.001)
        let zero = try XCTUnwrap(stats.levelsDB.firstIndex(of: 0))
        XCTAssertEqual(stats.exceedance[zero], exp(-1), accuracy: 0.01)
        let ten = try XCTUnwrap(stats.levelsDB.firstIndex(of: 8))
        XCTAssertEqual(stats.exceedance[ten], AmplitudeStatistics.rayleighExceedance(8), accuracy: 0.001)
        XCTAssertEqual(stats.verdict, .gaussian)
        XCTAssertEqual(stats.meanPowerDB, 10 * log10(2 * 0.0001), accuracy: 0.1)
        XCTAssertNotNil(stats.level0_01PercentDB)
    }

    func testSparseSpikesAreImpulsive() throws {
        var samples = gaussian(count: 100_000)
        for k in stride(from: 0, to: 100_000, by: 997) { samples[2 * k] += 0.3 }
        let stats = try XCTUnwrap(AmplitudeStatistics(samples: samples))
        XCTAssertGreaterThan(stats.kurtosis, 5)
        XCTAssertEqual(stats.verdict, .impulsive)
        XCTAssertGreaterThan(stats.peakToAverageDB, 20)
    }

    func testSteadyCarrierIsNotGaussian() throws {
        var samples = gaussian(count: 50_000, sigma: 0.001)
        for k in 0 ..< 50_000 {
            let phase = 2 * Double.pi * 0.01 * Double(k)
            samples[2 * k] += Float(0.1 * cos(phase))
            samples[2 * k + 1] += Float(0.1 * sin(phase))
        }
        let stats = try XCTUnwrap(AmplitudeStatistics(samples: samples))
        XCTAssertLessThan(stats.kurtosis, 2)
        XCTAssertEqual(stats.verdict, .notGaussian)
    }

    func testTooFewSamples() {
        XCTAssertNil(AmplitudeStatistics(samples: [1, 0, 0, 1]))
    }

    func testModulationSpectrumWatchesOnlyTheZones() throws {
        // Noise whose level is 60 Hz modulated; the zone's bins alone carry it.
        let rate = 64_000.0
        let count = Int(rate * 6)
        var samples = gaussian(count: count, sigma: 0.01, seed: 7)
        for k in 0 ..< count {
            let gain = Float(1 + 0.5 * sin(2 * Double.pi * 60 * Double(k) / rate))
            samples[2 * k] *= gain
            samples[2 * k + 1] *= gain
        }
        let zoned = try XCTUnwrap(ModulationSpectrum(samples: samples, sampleRate: rate, envelopeRate: 1_000,
                                                     segmentSeconds: 2, zones: [5_000 ... 25_000]))
        XCTAssertGreaterThan(try XCTUnwrap(zoned.excess(near: 60, tolerance: 2)).excessDB, 10)
    }
}

// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
@testable import SIGINTDetect
import XCTest

final class ModulationSpectrumTests: XCTestCase {
    /// Gaussian-ish noise from a fixed generator (sum of uniforms).
    private struct Noise {
        var state: UInt64 = 12_345
        mutating func uniform() -> Float {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Float((state >> 40) & 0xFFFFFF) / Float(0xFFFFFF) - 0.5
        }
        mutating func gaussian() -> Float { (uniform() + uniform() + uniform() + uniform()) * 1.7 }
    }

    private func noise(seconds: Double, rate: Double, modulation: (Double) -> Float) -> [Float] {
        var n = Noise()
        let count = Int(seconds * rate)
        var out = [Float](repeating: 0, count: 2 * count)
        for i in 0 ..< count {
            let gain = modulation(Double(i) / rate) * 0.01
            out[2 * i] = n.gaussian() * gain
            out[2 * i + 1] = n.gaussian() * gain
        }
        return out
    }

    func testFindsMainsModulationOfTheNoiseFloor() throws {
        // The floor pulses 120 times a second, as rectified 60 Hz does, plus
        // a strong steady carrier that the median ignores.
        var samples = noise(seconds: 8, rate: 48_000) { t in 1 + 0.25 * Float(abs(sin(2 * Double.pi * 60 * t))) }
        for i in 0 ..< samples.count / 2 {
            let phase = 2 * Double.pi * 5_000 * Double(i) / 48_000
            samples[2 * i] += 0.5 * Float(cos(phase))
            samples[2 * i + 1] += 0.5 * Float(sin(phase))
        }
        let spectrum = try XCTUnwrap(ModulationSpectrum(samples: samples, sampleRate: 48_000))
        XCTAssertEqual(spectrum.envelopeRate, 2_000)
        XCTAssertEqual(spectrum.resolution, 2_000.0 / 2_048, accuracy: 1e-9)
        XCTAssertGreaterThan(spectrum.segments, 5)
        let peaks = spectrum.peaks()
        let strongest = try XCTUnwrap(peaks.first)
        XCTAssertEqual(strongest.frequency, 120, accuracy: 1)
        XCTAssertEqual(strongest.mains, "60 Hz × 2")
        XCTAssertGreaterThan(strongest.excessDB, 10)
        XCTAssertGreaterThan(spectrum.excess(near: 120)?.excessDB ?? 0, 10)
        XCTAssertLessThan(spectrum.excess(near: 87)?.excessDB ?? 99, 6)
    }

    func testPlainNoiseHasNoPeaks() throws {
        let samples = noise(seconds: 8, rate: 48_000) { _ in 1 }
        let spectrum = try XCTUnwrap(ModulationSpectrum(samples: samples, sampleRate: 48_000, level: .totalPower))
        XCTAssertTrue(spectrum.peaks(threshold: 10).isEmpty, "\(spectrum.peaks(threshold: 10))")
        XCTAssertNil(ModulationSpectrum(samples: Array(samples.prefix(2_000)), sampleRate: 48_000))
    }

    func testMainsLabels() {
        XCTAssertEqual(ModulationSpectrum.mainsLabel(59.8, tolerance: 0.5), "60 Hz")
        XCTAssertEqual(ModulationSpectrum.mainsLabel(150.2, tolerance: 0.5), "50 Hz × 3")
        XCTAssertNil(ModulationSpectrum.mainsLabel(73, tolerance: 0.5))
    }
}

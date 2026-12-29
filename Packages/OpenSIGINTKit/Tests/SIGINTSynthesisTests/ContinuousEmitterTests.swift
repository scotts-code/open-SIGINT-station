// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import XCTest
@testable import SIGINTSynthesis

final class ContinuousEmitterTests: XCTestCase {
    func testCWIsAnExactComplexExponential() throws {
        let rate = 1_000_000.0
        let scene = quietScene(sampleRate: rate, emitters: [.cw(CWSpec(id: "cw", offsetHz: 12_345, level: .dBFS(-20)))])
        let rendered = try SynthRenderer.render(scene)
        XCTAssertEqual(rendered.samples.count, 2 * scene.sampleCount)
        let amplitude = 0.1
        for n in [0, 1, 777, 9_999] {
            let phase = 2 * Double.pi * 12_345 * Double(n) / rate
            let s = sample(rendered.samples, n)
            XCTAssertEqual(s.re, amplitude * cos(phase), accuracy: 1e-6)
            XCTAssertEqual(s.im, amplitude * sin(phase), accuracy: 1e-6)
        }
        let truth = try XCTUnwrap(rendered.truth.emitter(id: "cw"))
        XCTAssertEqual(truth.family, .continuous)
        XCTAssertEqual(truth.powerDBFS, -20)
        XCTAssertNil(truth.snrDB)
        XCTAssertEqual(meanPower(rendered.samples, 0..<scene.sampleCount), 0.01, accuracy: 1e-6)
    }

    func testKeyedCWIsSilentOutsideItsOnTime() throws {
        let scene = quietScene(emitters: [.cw(CWSpec(id: "k", offsetHz: 1_000, level: .dBFS(0), startTime: 0.002, endTime: 0.004))])
        let rendered = try SynthRenderer.render(scene)
        XCTAssertEqual(magnitude(rendered.samples, 1_999), 0)
        XCTAssertEqual(magnitude(rendered.samples, 2_000), 1, accuracy: 1e-6)
        XCTAssertEqual(magnitude(rendered.samples, 3_999), 1, accuracy: 1e-6)
        XCTAssertEqual(magnitude(rendered.samples, 4_000), 0)
        XCTAssertEqual(rendered.truth.emitters[0].startTime, 0.002)
        XCTAssertEqual(rendered.truth.emitters[0].endTime, 0.004)
    }

    func testAMEnvelopeAndBandwidth() throws {
        let scene = quietScene(emitters: [.am(AMSpec(id: "am", offsetHz: 50_000, level: .dBFS(-6.0206), modulationIndex: 0.5, modulatingHz: 1_000))])
        let rendered = try SynthRenderer.render(scene)
        // Carrier amplitude 0.5; envelope 0.5 (1 + 0.5 cos) spans 0.25 to 0.75.
        let envelope = (0..<scene.sampleCount).map { magnitude(rendered.samples, $0) }
        XCTAssertEqual(envelope.max()!, 0.75, accuracy: 1e-4)
        XCTAssertEqual(envelope.min()!, 0.25, accuracy: 1e-4)
        XCTAssertEqual(envelope[0], 0.75, accuracy: 1e-4)
        XCTAssertEqual(envelope[500], 0.25, accuracy: 1e-4)
        XCTAssertEqual(rendered.truth.emitters[0].bandwidthHz, 2_000)
        XCTAssertEqual(rendered.truth.emitters[0].modulationIndex, 0.5)
    }

    func testFMHasConstantEnvelopeAndPeakDeviation() throws {
        let rate = 1_000_000.0
        let scene = quietScene(sampleRate: rate, emitters: [.fm(FMSpec(id: "fm", offsetHz: 100_000, level: .dBFS(0), deviationHz: 5_000, modulatingHz: 1_000))])
        let rendered = try SynthRenderer.render(scene)
        var lowest = Double.infinity, highest = -Double.infinity
        for n in 0..<(scene.sampleCount - 1) {
            XCTAssertEqual(magnitude(rendered.samples, n), 1, accuracy: 1e-5)
            let f = instantaneousFrequency(rendered.samples, n, sampleRate: rate)
            lowest = min(lowest, f)
            highest = max(highest, f)
        }
        XCTAssertEqual(highest, 105_000, accuracy: 5)
        XCTAssertEqual(lowest, 95_000, accuracy: 5)
        XCTAssertEqual(rendered.truth.emitters[0].bandwidthHz, 12_000, "Carson's rule: 2 (5 kHz + 1 kHz)")
    }

    func testLevelFromSNRAndMeasuredNoisePower() throws {
        let scene = SynthScene(
            sampleRate: 100_000, centerFrequencyHz: 1e6, duration: 1, seed: 5, noisePowerDBFS: -40,
            emitters: [.cw(CWSpec(id: "cw", offsetHz: 10_000, level: .snr(20)))]
        )
        let truth = try SynthRenderer.truth(for: scene).emitters[0]
        XCTAssertEqual(truth.powerDBFS, -20, accuracy: 1e-12)
        XCTAssertEqual(truth.snrDB ?? .nan, 20, accuracy: 1e-12)
        XCTAssertEqual(truth.carrierHz, 1_010_000)

        // Noise alone: total power should be -40 dBFS within a few hundredths of a dB.
        let noiseOnly = SynthScene(sampleRate: 100_000, centerFrequencyHz: 0, duration: 1, seed: 5, noisePowerDBFS: -40, emitters: [])
        let samples = try SynthRenderer.render(noiseOnly).samples
        let power = meanPower(samples, 0..<noiseOnly.sampleCount)
        XCTAssertEqual(10 * log10(power), -40, accuracy: 0.05)
    }
}

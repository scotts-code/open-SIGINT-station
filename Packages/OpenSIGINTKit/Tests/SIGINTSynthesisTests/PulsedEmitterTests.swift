// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import SIGINTSynthesis

final class PulsedEmitterTests: XCTestCase {
    private func pulsed(_ pri: PRIPattern, pw: Double = 10e-6, rise: Double? = nil, fall: Double? = nil, first: Double? = 100e-6,
                        intrapulse: IntrapulseModulation? = nil, scan: ScanSpec? = nil, level: SignalLevel = .dBFS(0)) -> EmitterSpec {
        .pulsed(PulsedSpec(id: "p", offsetHz: 0, level: level, pulseWidth: pw, riseTime: rise, fallTime: fall, pri: pri,
                           firstPulseTime: first, intrapulse: intrapulse, scan: scan))
    }

    func testConstantPRITruthAndRectangularEnvelope() throws {
        let scene = quietScene(duration: 0.01, emitters: [pulsed(.constant(pri: 1e-3))])
        let rendered = try SynthRenderer.render(scene)
        let truth = try XCTUnwrap(rendered.truth.emitter(id: "p"))
        XCTAssertEqual(truth.family, .pulsed)
        // TOAs 0.1 ms, 1.1 ms, ... 9.1 ms: ten pulses fit in 10 ms.
        XCTAssertEqual(truth.pulses.count, 10)
        XCTAssertEqual(truth.pulses[3].toa, 3.1e-3, accuracy: 1e-12)
        XCTAssertEqual(truth.pulses[3].toaSample, 3_100, accuracy: 1e-6)
        XCTAssertNil(truth.pulses[0].priBefore)
        XCTAssertEqual(truth.pulses[1].priBefore ?? 0, 1e-3, accuracy: 1e-12)
        XCTAssertEqual(truth.pulseWidth, 10e-6)
        XCTAssertEqual(truth.bandwidthHz, 2 / 10e-6)
        // Rectangular: on for samples 100..109 (TOA <= t < TOA + PW).
        XCTAssertEqual(magnitude(rendered.samples, 99), 0)
        XCTAssertEqual(magnitude(rendered.samples, 100), 1, accuracy: 1e-9)
        XCTAssertEqual(magnitude(rendered.samples, 109), 1, accuracy: 1e-9)
        XCTAssertEqual(magnitude(rendered.samples, 110), 0)
    }

    func testFiniteEdgesPutHalfAmplitudeAtTheTOA() throws {
        // 10-90% rise of 4 us -> linear edge of 5 us centered on the TOA.
        let scene = quietScene(duration: 0.002, emitters: [pulsed(.constant(pri: 1e-3), pw: 20e-6, rise: 4e-6, fall: 4e-6)])
        let rendered = try SynthRenderer.render(scene)
        XCTAssertEqual(magnitude(rendered.samples, 100), 0.5, accuracy: 1e-6, "50% at the TOA")
        XCTAssertEqual(magnitude(rendered.samples, 120), 0.5, accuracy: 1e-6, "50% at TOA + PW")
        XCTAssertEqual(magnitude(rendered.samples, 102), 0.9, accuracy: 1e-6)
        XCTAssertEqual(magnitude(rendered.samples, 98), 0.1, accuracy: 1e-6)
        XCTAssertEqual(magnitude(rendered.samples, 110), 1, accuracy: 1e-9)
        XCTAssertEqual(magnitude(rendered.samples, 97), 0, accuracy: 1e-9)
    }

    func testStaggerCyclesThroughItsLevels() throws {
        let levels = [800e-6, 1_000e-6, 1_150e-6]
        let truth = try SynthRenderer.truth(for: quietScene(duration: 0.05, emitters: [pulsed(.stagger(levels: levels))])).emitters[0]
        let intervals = truth.pulses.compactMap(\.priBefore)
        XCTAssertGreaterThan(intervals.count, 30)
        for (i, interval) in intervals.enumerated() {
            XCTAssertEqual(interval, levels[i % 3], accuracy: 1e-12)
        }
        XCTAssertEqual(PRIPattern.stagger(levels: levels).meanPRI, 2_950e-6 / 3, accuracy: 1e-15)
    }

    func testJitterStaysInBoundsAndIsDeterministic() throws {
        let scene = quietScene(duration: 0.5, emitters: [pulsed(.jitter(meanPRI: 1e-3, fraction: 0.1))])
        let truth = try SynthRenderer.truth(for: scene).emitters[0]
        let intervals = truth.pulses.compactMap(\.priBefore)
        XCTAssertGreaterThan(intervals.count, 400)
        XCTAssertTrue(intervals.allSatisfy { $0 >= 0.9e-3 - 1e-12 && $0 <= 1.1e-3 + 1e-12 })
        let mean = intervals.reduce(0, +) / Double(intervals.count)
        // Uniform +/-10%: standard deviation 0.0577 ms, so the mean of ~500
        // intervals is within about 0.003 ms of 1 ms.
        XCTAssertEqual(mean, 1e-3, accuracy: 1e-5)
        XCTAssertGreaterThan(Set(intervals.map { ($0 * 1e9).rounded() }).count, 300, "intervals really vary")
        XCTAssertEqual(try SynthRenderer.truth(for: scene).emitters[0], truth, "same seed, same jitter")
        var other = scene
        other.seed = 8
        XCTAssertNotEqual(try SynthRenderer.truth(for: other).emitters[0].pulses, truth.pulses)
    }

    func testDwellSwitchSequence() throws {
        let pattern = PRIPattern.dwellSwitch(dwells: [PRIDwell(pri: 500e-6, pulseCount: 4), PRIDwell(pri: 700e-6, pulseCount: 2)])
        let truth = try SynthRenderer.truth(for: quietScene(duration: 0.01, emitters: [pulsed(pattern)])).emitters[0]
        let intervals = truth.pulses.compactMap(\.priBefore)
        let expected = [500e-6, 500e-6, 500e-6, 500e-6, 700e-6, 700e-6, 500e-6, 500e-6, 500e-6, 500e-6, 700e-6, 700e-6]
        for (got, want) in zip(intervals, expected) { XCTAssertEqual(got, want, accuracy: 1e-12) }
        XCTAssertEqual(pattern.meanPRI, (4 * 500e-6 + 2 * 700e-6) / 6, accuracy: 1e-15)
    }

    func testSlidingPRI() throws {
        let truth = try SynthRenderer.truth(for: quietScene(duration: 0.01, emitters: [pulsed(.sliding(startPRI: 400e-6, endPRI: 600e-6, pulsesPerCycle: 5))])).emitters[0]
        let intervals = truth.pulses.compactMap(\.priBefore)
        let expected = [400e-6, 450e-6, 500e-6, 550e-6, 600e-6, 400e-6, 450e-6]
        for (got, want) in zip(intervals, expected) { XCTAssertEqual(got, want, accuracy: 1e-12) }
    }

    func testCircularScanShapesPulseAmplitudes() throws {
        let scan = ScanSpec.circular(period: 0.1, illuminationTime: 0.01, sidelobeLevelDB: -20, firstPeakTime: 0.0501)
        let scene = quietScene(duration: 0.2, emitters: [pulsed(.constant(pri: 1e-3), scan: scan, level: .dBFS(-10))])
        let truth = try SynthRenderer.truth(for: scene).emitters[0]
        // Pulse TOAs are 0.1 ms + k ms, so pulse 50 is at the beam peak.
        XCTAssertEqual(truth.pulses[50].toa, 0.0501, accuracy: 1e-12)
        XCTAssertEqual(truth.pulses[50].amplitudeDBFS, -10, accuracy: 1e-9)
        XCTAssertEqual(truth.pulses[55].amplitudeDBFS, -13, accuracy: 1e-9, "3 dB down half an illumination time from the peak")
        XCTAssertEqual(truth.pulses[45].amplitudeDBFS, -13, accuracy: 1e-9)
        XCTAssertEqual(truth.pulses[0].amplitudeDBFS, -30, accuracy: 1e-9, "sidelobe floor")
        XCTAssertEqual(truth.pulses[150].amplitudeDBFS, -10, accuracy: 1e-9, "next revolution")
        XCTAssertEqual(truth.scan?.period, 0.1)
        XCTAssertEqual(truth.scan?.illuminationTime, 0.01)
        XCTAssertEqual(truth.scan?.peakTimes.count, 2)
        // The rendered pulse has the scanned amplitude.
        let rendered = try SynthRenderer.render(scene)
        XCTAssertEqual(20 * log10(magnitude(rendered.samples, Int(truth.pulses[55].toaSample) + 5)), -13, accuracy: 1e-4)
    }

    func testConicalScan() {
        let scan = ScanSpec.conical(period: 0.04, depthDB: 6, firstPeakTime: 0)
        XCTAssertEqual(scan.gainDB(at: 0), 0, accuracy: 1e-12)
        XCTAssertEqual(scan.gainDB(at: 0.02), -6, accuracy: 1e-12)
        XCTAssertEqual(scan.gainDB(at: 0.01), -3, accuracy: 1e-12)
    }

    func testLinearFMChirpSweepsAcrossItsBandwidth() throws {
        let rate = 10_000_000.0
        let scene = quietScene(sampleRate: rate, duration: 0.0005, emitters: [
            .pulsed(PulsedSpec(id: "p", offsetHz: 1_000_000, level: .dBFS(0), pulseWidth: 100e-6, pri: .constant(pri: 300e-6),
                               firstPulseTime: 100e-6, intrapulse: .linearFM(bandwidthHz: 2_000_000))),
        ])
        let rendered = try SynthRenderer.render(scene)
        // TOA at sample 1000; 1000 samples long; 0 to 2 MHz.
        XCTAssertEqual(instantaneousFrequency(rendered.samples, 1_001, sampleRate: rate), 0, accuracy: 5_000)
        XCTAssertEqual(instantaneousFrequency(rendered.samples, 1_500, sampleRate: rate), 1_000_000, accuracy: 5_000)
        XCTAssertEqual(instantaneousFrequency(rendered.samples, 1_997, sampleRate: rate), 2_000_000, accuracy: 10_000)
        XCTAssertEqual(rendered.truth.emitters[0].bandwidthHz, 2_000_000)
    }

    func testBarkerCodeFlipsPhaseAtChipBoundaries() throws {
        // 13 us pulse at 1 MS/s: one sample per chip, carrier at 0 Hz.
        let scene = quietScene(duration: 0.001, emitters: [
            .pulsed(PulsedSpec(id: "b", offsetHz: 0, level: .dBFS(0), pulseWidth: 13e-6, pri: .constant(pri: 500e-6), firstPulseTime: 100e-6, intrapulse: .barker13)),
        ])
        let rendered = try SynthRenderer.render(scene)
        let signs = (100..<113).map { sample(rendered.samples, $0).re > 0 ? 1.0 : -1.0 }
        XCTAssertEqual(signs, IntrapulseModulation.barker13Chips)
    }

    func testOverlappingPulsesAreRejected() {
        let scene = quietScene(emitters: [pulsed(.constant(pri: 5e-6), pw: 10e-6)])
        XCTAssertThrowsError(try SynthRenderer.truth(for: scene))
    }
}

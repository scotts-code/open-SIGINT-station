// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import CDSPCore
@testable import SIGINTDetect
import SIGINTMeasure
import XCTest

/// Tests of the C++ detection core through its Swift wrappers.
final class DSPDetectTests: XCTestCase {
    func power(_ samples: [Float]) -> Double {
        var s = 0.0
        for k in stride(from: 0, to: samples.count, by: 2) { s += Double(samples[k] * samples[k] + samples[k + 1] * samples[k + 1]) }
        return s / Double(samples.count / 2)
    }

    // MARK: Channelizer

    func testChannelKeepsInBandToneAndRejectsOthers() throws {
        var scene = IQFixture(sampleRate: 1e6, duration: 0.05, noiseDBFS: nil)
        scene.addTone(frequency: 200e3, powerDBFS: -20)
        let ch = try XCTUnwrap(Channel(from: scene.samples, sampleRate: 1e6, offset: 200e3, bandwidth: 20e3))
        XCTAssertEqual(ch.decimation, 20)
        XCTAssertEqual(ch.sampleRate, 50e3)
        // Skip the filter's start-up at the edges.
        let middle = Array(ch.samples[400 ..< (ch.samples.count - 400)])
        XCTAssertEqual(10 * log10(power(middle)), -20, accuracy: 0.05)
        XCTAssertEqual(ch.meanFrequency().frequency, 0, accuracy: 0.5)

        var other = IQFixture(sampleRate: 1e6, duration: 0.05, noiseDBFS: nil)
        other.addTone(frequency: -300e3, powerDBFS: -20)
        let rejected = try XCTUnwrap(Channel(from: other.samples, sampleRate: 1e6, offset: 200e3, bandwidth: 20e3))
        XCTAssertLessThan(10 * log10(power(rejected.samples) + 1e-30), -20 - 60)  // Blackman stopband
    }

    func testChannelNoiseBandwidthMatchesMeasuredNoise() throws {
        let scene = IQFixture(sampleRate: 1e6, duration: 0.5, noiseDBFS: -40, seed: 5)
        let ch = try XCTUnwrap(Channel(from: scene.samples, sampleRate: 1e6, offset: 100e3, bandwidth: 50e3))
        let expected = 1e-4 / 1e6 * ch.noiseBandwidth
        XCTAssertEqual(power(ch.samples) / expected, 1, accuracy: 0.05)
        XCTAssertEqual(ch.noiseBandwidth, 50e3, accuracy: 15e3)
    }

    func testChannelKeepsPulseTiming() throws {
        var scene = IQFixture(sampleRate: 2e6, duration: 0.01, noiseDBFS: -70)
        scene.addPulse(toa: 0.004, width: 200e-6, frequency: 300e3, powerDBFS: -20, rise: 5e-6)
        let ch = try XCTUnwrap(Channel(from: scene.samples, sampleRate: 2e6, offset: 300e3, bandwidth: 100e3, decimation: 4))
        let r = PulseExtractor().extract(from: ch, noisePower: 1e-7 / 2e6 * ch.noiseBandwidth, frequencyOffset: 300e3, timeOffset: 0)
        XCTAssertEqual(r.pulses.count, 1)
        XCTAssertEqual(r.pulses[0].timeOfArrival, 0.004, accuracy: 1e-6)
        XCTAssertEqual(r.pulses[0].pulseWidth, 200e-6, accuracy: 1e-6)
        XCTAssertEqual(r.pulses[0].frequency, 300e3, accuracy: 100)
    }

    // MARK: Spectrogram and detection

    func testSpectrogramScaling() throws {
        var scene = IQFixture(sampleRate: 1.024e6, duration: 0.01, noiseDBFS: nil)
        scene.addTone(frequency: 100 * 1000, powerDBFS: -10)  // exactly bin +100 at 1 kHz bins
        let s = try XCTUnwrap(Spectrogram(samples: scene.samples, sampleRate: 1.024e6, fftSize: 1024, hop: 512))
        XCTAssertEqual(10 * log10(Double(s[0, 512 + 100])), -10, accuracy: 0.01)
        XCTAssertEqual(s.frequency(ofBin: 612), 100e3, accuracy: 1e-6)
    }

    func testNoiseFloorEstimateAndNoFalseAlarms() throws {
        let scene = IQFixture(sampleRate: 1e6, duration: 0.5, noiseDBFS: -50, seed: 9)
        let s = try XCTUnwrap(Spectrogram(samples: scene.samples, sampleRate: 1e6, fftSize: 1024, hop: 512))
        let result = EmissionDetector().detect(s)
        // White noise of power s2 reads s2 * ENBW / N per bin.
        let expected = 1e-5 * 1.5 / 1024
        XCTAssertEqual(Statistics.median(result.noise) / expected, 1, accuracy: 0.1)
        XCTAssertEqual(result.emissions.count, 0, "\(s.frames * s.fftSize) cells of pure noise")
    }

    func testDetectsToneAndPulsesAsBoxes() throws {
        var scene = IQFixture(sampleRate: 1e6, duration: 0.2, noiseDBFS: -50, seed: 2)
        scene.addTone(frequency: 100e3, powerDBFS: -40)
        for k in 0 ..< 20 { scene.addPulse(toa: 0.005 + Double(k) * 0.01, width: 1e-3, frequency: -250e3, powerDBFS: -35, rise: 10e-6) }
        let s = try XCTUnwrap(Spectrogram(samples: scene.samples, sampleRate: 1e6, fftSize: 1024, hop: 512))
        let result = EmissionDetector().detect(s)
        let tone = result.emissions.filter { $0.frequency.contains(100e3) }
        XCTAssertEqual(tone.count, 1)
        XCTAssertGreaterThan(tone[0].frameSpan, s.frames - 2)
        let pulses = result.emissions.filter { $0.frequency.contains(-250e3) }
        XCTAssertEqual(pulses.count, 20)
        XCTAssertEqual(result.emissions.count, 21, result.emissions.map { "\($0.frequency) \($0.frames) \($0.cells)" }.joined(separator: "\n"))
    }

    // MARK: Pulse extraction against truth

    func testPDWsMatchTruthWithinModelUncertainty() throws {
        let fs = 2e6, noise = -60.0, power = -35.0, rise = 3e-6
        var scene = IQFixture(sampleRate: fs, duration: 0.05, noiseDBFS: noise, seed: 3)
        // Arrival times off the sample grid, to exercise the interpolation.
        let toas: [Double] = (0 ..< 40).map { (k: Int) -> Double in
            let base: Double = 0.001 + Double(k) * 1.2e-3
            return base + 1e-7 * Double(k % 7)
        }
        for t in toas { scene.addPulse(toa: t, width: 50e-6, frequency: 0, powerDBFS: power, rise: rise) }
        let ch = try XCTUnwrap(Channel(from: scene.samples, sampleRate: fs, offset: 0, bandwidth: fs, decimation: 1))
        let r = PulseExtractor().extract(from: ch, noisePower: pow(10, noise / 10), frequencyOffset: 0, timeOffset: 0)
        XCTAssertEqual(r.pulses.count, 40)
        let limits = MeasurementLimits(sampleRate: fs)
        let sigma = try XCTUnwrap(limits.timeOfArrival(snrDB: power - noise, riseTime: rise).standard)
        var squared = 0.0
        for (p, t) in zip(r.pulses, toas) {
            XCTAssertEqual(p.timeOfArrival, t, accuracy: 4 * sigma + 1e-9)
            XCTAssertEqual(p.pulseWidth, 50e-6, accuracy: 6 * sigma)
            XCTAssertEqual(p.snrDB, power - noise, accuracy: 1)
            XCTAssertEqual(try XCTUnwrap(p.riseTime), rise, accuracy: 1e-6)
            squared += (p.timeOfArrival - t) * (p.timeOfArrival - t)
        }
        // The rms TOA error should be close to the model's sigma.
        let rms = (squared / 40).squareRoot()
        XCTAssertGreaterThan(rms / sigma, 0.4)
        XCTAssertLessThan(rms / sigma, 2.0)
    }

    func testIntrapulseChirpIsMeasured() throws {
        var scene = IQFixture(sampleRate: 2e6, duration: 0.005, noiseDBFS: -60)
        // 100 us pulse sweeping 200 kHz: 2e9 Hz/s.
        scene.addPulse(toa: 0.001, width: 100e-6, frequency: 50e3, powerDBFS: -20, rise: 2e-6, chirp: 2e9)
        let ch = try XCTUnwrap(Channel(from: scene.samples, sampleRate: 2e6, offset: 0, bandwidth: 2e6, decimation: 1))
        let r = PulseExtractor().extract(from: ch, noisePower: 1e-6, frequencyOffset: 0, timeOffset: 0)
        XCTAssertEqual(r.pulses.count, 1)
        XCTAssertEqual(r.pulses[0].chirpRate / 2e9, 1, accuracy: 0.03)
        XCTAssertEqual(r.pulses[0].frequency, 50e3, accuracy: 2e3)
    }

    func testTruncatedPulsesAreFlagged() throws {
        var scene = IQFixture(sampleRate: 1e6, duration: 0.002, noiseDBFS: -60)
        scene.addPulse(toa: -0.0001, width: 0.0003, frequency: 0, powerDBFS: -20, rise: 2e-6)
        let ch = try XCTUnwrap(Channel(from: scene.samples, sampleRate: 1e6, offset: 0, bandwidth: 1e6, decimation: 1))
        let r = PulseExtractor().extract(from: ch, noisePower: 1e-6, frequencyOffset: 0, timeOffset: 0)
        XCTAssertEqual(r.pulses.count, 1)
        XCTAssertTrue(r.pulses[0].truncated)
    }
}

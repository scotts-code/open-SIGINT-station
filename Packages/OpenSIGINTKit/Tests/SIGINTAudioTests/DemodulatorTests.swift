// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore
import XCTest
@testable import SIGINTAudio

/// Demodulates synthetic signals and checks the audio tone that comes out.
final class DemodulatorTests: XCTestCase {
    let rate = 2_000_000.0
    let center = 10_000_000.0

    /// Complex baseband at `rate`: phase(t) given per sample, amplitude per sample.
    func signal(seconds: Double, phase: (Double) -> Double, amplitude: (Double) -> Double = { _ in 0.1 },
                noise: Float = 0) -> [Float] {
        let count = Int(seconds * rate)
        var samples = [Float](repeating: 0, count: 2 * count)
        var random = SystemRandomNumberGenerator()
        for n in 0 ..< count {
            let t = Double(n) / rate
            let a = amplitude(t)
            let p = phase(t)
            var i = Float(a * cos(p))
            var q = Float(a * sin(p))
            if noise > 0 {
                i += Float.random(in: -noise ... noise, using: &random)
                q += Float.random(in: -noise ... noise, using: &random)
            }
            samples[2 * n] = i
            samples[2 * n + 1] = q
        }
        return samples
    }

    func demodulate(_ samples: [Float], settings: DemodSettings) -> (audio: [Float], demod: AudioDemodulator) {
        let demod = AudioDemodulator(settings: settings)
        var audio: [Float] = []
        let block = 16_384
        var start = 0
        while start < samples.count / 2 {
            let end = min(start + block, samples.count / 2)
            let iq = IQBlock(samples: Array(samples[2 * start ..< 2 * end]), sampleRate: rate, centerFrequency: center,
                             startIndex: start)
            audio += demod.process(iq)
            start = end
        }
        return (audio, demod)
    }

    /// Share of the audio power (after the first 0.15 s) at `frequency`.
    func toneShare(_ audio: [Float], frequency: Double, rate: Double = 48_000) -> Double {
        let settled = Array(audio.dropFirst(Int(0.15 * rate)))
        guard settled.count > 1_000 else { return 0 }
        let mean = settled.reduce(0, +) / Float(settled.count)
        var total = 0.0
        var re = 0.0
        var im = 0.0
        for (n, value) in settled.enumerated() {
            let x = Double(value - mean)
            total += x * x
            let w = 2 * Double.pi * frequency * Double(n) / rate
            re += x * cos(w)
            im += x * sin(w)
        }
        let tone = 2 * (re * re + im * im) / Double(settled.count)
        return total > 0 ? tone / total : 0
    }

    func rms(_ audio: [Float]) -> Double {
        let settled = audio.dropFirst(Int(0.15 * 48_000))
        guard !settled.isEmpty else { return 0 }
        return sqrt(settled.reduce(0.0) { (sum: Double, x: Float) -> Double in sum + Double(x) * Double(x) } / Double(settled.count))
    }

    func testOutputRateIs48kHz() {
        let samples = signal(seconds: 0.5, phase: { _ in 0 })
        let (audio, _) = demodulate(samples, settings: DemodSettings(mode: .am, vfoFrequency: center))
        XCTAssertEqual(Double(audio.count), 24_000, accuracy: 600)
    }

    func testUSBPassesUpperAndRejectsLowerSideband() {
        let vfo = center + 150_000
        let upper = signal(seconds: 0.5, phase: { t in 2 * .pi * 151_000 * t })
        let lower = signal(seconds: 0.5, phase: { t in 2 * .pi * 149_000 * t })
        let settings = DemodSettings(mode: .usb, vfoFrequency: vfo, agc: .off, manualGainDB: 20)
        let (heard, _) = demodulate(upper, settings: settings)
        let (rejected, _) = demodulate(lower, settings: settings)
        XCTAssertGreaterThan(toneShare(heard, frequency: 1_000), 0.9)
        XCTAssertGreaterThan(rms(heard), 100 * rms(rejected), "opposite sideband not rejected by 40 dB")
    }

    func testLSBMirrorsUSB() {
        let vfo = center - 300_000
        let lower = signal(seconds: 0.5, phase: { t in 2 * .pi * (-301_500) * t })
        let (audio, _) = demodulate(lower, settings: DemodSettings(mode: .lsb, vfoFrequency: vfo))
        XCTAssertGreaterThan(toneShare(audio, frequency: 1_500), 0.9)
    }

    func testAMRecoversModulation() {
        let vfo = center + 50_000
        let samples = signal(seconds: 0.5, phase: { t in 2 * .pi * 50_000 * t },
                             amplitude: { t in 0.1 * (1 + 0.5 * sin(2 * .pi * 800 * t)) })
        let (audio, _) = demodulate(samples, settings: DemodSettings(mode: .am, vfoFrequency: vfo))
        XCTAssertGreaterThan(toneShare(audio, frequency: 800), 0.9)
    }

    func testCWPlaysThePitch() {
        let vfo = center - 20_000
        let samples = signal(seconds: 0.5, phase: { t in 2 * .pi * (-20_000) * t })
        let (audio, _) = demodulate(samples, settings: DemodSettings(mode: .cw, vfoFrequency: vfo, cwPitch: 700))
        XCTAssertGreaterThan(toneShare(audio, frequency: 700), 0.9)
    }

    func testNFMRecoversTone() {
        let vfo = center + 400_000
        let deviation = 3_000.0, tone = 1_000.0
        let samples = signal(seconds: 0.5, phase: { t in
            2 * .pi * 400_000 * t + deviation / tone * sin(2 * .pi * tone * t)
        })
        let (audio, _) = demodulate(samples, settings: DemodSettings(mode: .nfm, vfoFrequency: vfo))
        XCTAssertGreaterThan(toneShare(audio, frequency: tone), 0.9)
    }

    func testWFMRecoversTone() {
        let vfo = center - 500_000
        let deviation = 50_000.0, tone = 2_000.0
        let samples = signal(seconds: 0.5, phase: { t in
            2 * .pi * (-500_000) * t + deviation / tone * sin(2 * .pi * tone * t)
        })
        let (audio, _) = demodulate(samples, settings: DemodSettings(mode: .wfm, vfoFrequency: vfo, deemphasisMicroseconds: 0))
        XCTAssertGreaterThan(toneShare(audio, frequency: tone), 0.9)
    }

    func testSquelchMutesNoiseAndOpensForSignal() {
        let quiet = signal(seconds: 0.4, phase: { _ in 0 }, amplitude: { _ in 0 }, noise: 0.001)
        var settings = DemodSettings(mode: .nfm, vfoFrequency: center + 10_000, squelchDB: -50)
        let (muted, closed) = demodulate(quiet, settings: settings)
        XCTAssertFalse(closed.squelchOpen)
        XCTAssertLessThan(rms(muted), 1e-4)

        let loud = signal(seconds: 0.4, phase: { t in 2 * .pi * 10_000 * t + 3 * sin(2 * .pi * 1_000 * t) })
        let (_, open) = demodulate(loud, settings: settings)
        XCTAssertTrue(open.squelchOpen)
        XCTAssertGreaterThan(open.levelDB, -30)
        settings.squelchDB = nil
        let (unmuted, _) = demodulate(quiet, settings: settings)
        XCTAssertGreaterThan(rms(unmuted), 1e-3)
    }

    func testRetuneOfVFOChangesWhatIsHeard() {
        // Two carriers 30 kHz apart; USB on each gives its own tone.
        let samples = signal(seconds: 0.5, phase: { t in 2 * .pi * 1_000 * t }, amplitude: { _ in 0.05 })
        var other = signal(seconds: 0.5, phase: { t in 2 * .pi * 31_800 * t }, amplitude: { _ in 0.05 })
        for n in other.indices { other[n] += samples[n] }
        let (first, _) = demodulate(other, settings: DemodSettings(mode: .usb, vfoFrequency: center))
        let (second, _) = demodulate(other, settings: DemodSettings(mode: .usb, vfoFrequency: center + 30_000))
        XCTAssertGreaterThan(toneShare(first, frequency: 1_000), 0.9)
        XCTAssertGreaterThan(toneShare(second, frequency: 1_800), 0.9)
    }

    func testPassbandPlacement() {
        let usb = DemodMode.usb.passband(bandwidth: 2_700)
        XCTAssertEqual(usb.low, 200)
        XCTAssertEqual(usb.high, 2_900)
        let lsb = DemodMode.lsb.passband(bandwidth: 2_700)
        XCTAssertEqual(lsb.low, -2_900)
        let am = DemodMode.am.passband(bandwidth: 100_000)
        XCTAssertEqual(am.high, 10_000, "clamped to the mode's widest filter")
    }

    // MARK: Private bands

    private func quietBlock(_ index: Int, center: Double) -> IQBlock {
        var samples = [Float](repeating: 0, count: 2 * 20_000)
        for n in 0 ..< 20_000 { samples[2 * n] = n % 200 < 100 ? 0.5 : 0.1 }
        return IQBlock(samples: samples, sampleRate: 2e6, centerFrequency: center, startIndex: index * 20_000)
    }

    func testPrivateBandIsSilentButTheRestOfTheCaptureIsHeard() {
        // A 2 MHz capture around 868.5 MHz with a private band from 869 up.
        let blocked = AudioDemodulator(settings: DemodSettings(mode: .nfm, vfoFrequency: 869.1e6))
        var count = 0
        for i in 0 ..< 10 {
            let audio = blocked.process(quietBlock(i, center: 868.5e6))
            count += audio.count
            XCTAssertTrue(audio.allSatisfy { $0 == 0 })
        }
        XCTAssertEqual(Double(count), 4_800, accuracy: 1, "silence keeps its length")
        XCTAssertTrue(blocked.isBlocked)
        XCTAssertFalse(blocked.squelchOpen)

        // Moved below the band edge, the same demodulator makes sound again.
        blocked.update(DemodSettings(mode: .am, vfoFrequency: 868.5e6))
        XCTAssertFalse(blocked.isBlocked)
        var loudest: Float = 0
        for i in 10 ..< 30 { loudest = max(loudest, blocked.process(quietBlock(i, center: 868.5e6)).map(abs).max() ?? 0) }
        XCTAssertGreaterThan(loudest, 0)
    }

    func testOnlyThePassbandCounts() {
        let policy = PrivacyPolicy.usDefault
        // The filter's edge decides, not the VFO.
        XCTAssertNotNil(DemodSettings(mode: .nfm, vfoFrequency: 868.995e6).privacyBlock(policy))
        XCTAssertNil(DemodSettings(mode: .nfm, vfoFrequency: 868.99e6).privacyBlock(policy))
        XCTAssertNotNil(DemodSettings(mode: .usb, vfoFrequency: 868.999e6).privacyBlock(policy))
        XCTAssertNil(DemodSettings(mode: .lsb, vfoFrequency: 869e6).privacyBlock(policy))
        var lifted = policy
        lifted.blocksListening = false
        XCTAssertNil(DemodSettings(mode: .nfm, vfoFrequency: 881e6).privacyBlock(lifted))
    }
}

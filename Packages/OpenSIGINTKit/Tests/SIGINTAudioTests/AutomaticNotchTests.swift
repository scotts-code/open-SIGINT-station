// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

@testable import SIGINTAudio
import XCTest

final class AutomaticNotchTests: XCTestCase {
    static let rate = 48_000.0

    private func tone(_ frequency: Double, _ amplitude: Double, seconds: Double) -> [Float] {
        (0 ..< Int(seconds * Self.rate)).map { i -> Float in Float(amplitude * sin(2 * Double.pi * frequency * Double(i) / Self.rate)) }
    }

    /// Something like speech: a buzz of gliding pitch, a few syllables a second.
    private func speech(seconds: Double) -> [Float] {
        var phase = 0.0
        return (0 ..< Int(seconds * Self.rate)).map { i -> Float in
            let t = Double(i) / Self.rate
            let slow: Double = 25 * sin(2 * Double.pi * 0.9 * t), fast: Double = 8 * sin(2 * Double.pi * 3.1 * t)
            let pitch: Double = 130 + slow + fast
            phase += 2 * Double.pi * pitch / Self.rate
            var sum = 0.0
            for k in 1 ... 20 { sum += sin(Double(k) * phase) / Double(k) }
            let syllable = max(sin(2 * Double.pi * 2.3 * t), 0)
            return Float(0.1 * sum * syllable)
        }
    }

    private func level(_ x: [Float], at frequency: Double) -> Double {
        var re = 0.0, im = 0.0
        for (i, v) in x.enumerated() {
            let a = 2 * Double.pi * frequency * Double(i) / Self.rate
            re += Double(v) * cos(a)
            im += Double(v) * sin(a)
        }
        return 2 * (re * re + im * im).squareRoot() / Double(x.count)
    }

    private func run(_ notch: AutomaticNotch, _ x: [Float], block: Int = 1_000) -> [Float] {
        var out: [Float] = []
        for from in stride(from: 0, to: x.count, by: block) { out += notch.process(Array(x[from ..< min(from + block, x.count)])) }
        return out
    }

    func testTwoWhistlesGoAndSpeechStays() {
        let voice = speech(seconds: 4)
        let a = tone(1_237.4, 0.1, seconds: 4), b = tone(2_410, 0.05, seconds: 4)
        let x = voice.indices.map { (i: Int) -> Float in voice[i] + a[i] + b[i] }
        let notch = AutomaticNotch()
        let y = run(notch, x)
        XCTAssertEqual(y.count, x.count)
        XCTAssertEqual(notch.frequencies.count, 2, "\(notch.frequencies)")
        XCTAssertEqual(notch.frequencies.first ?? 0, 1_237.4, accuracy: 1)
        XCTAssertEqual(notch.frequencies.last ?? 0, 2_410, accuracy: 1)
        let end = Array(y.suffix(48_000)), before = Array(voice.suffix(48_000))
        XCTAssertLessThan(level(end, at: 1_237.4), 0.1 / 20)
        XCTAssertLessThan(level(end, at: 2_410), 0.05 / 15)
        // What is left differs from the speech by little.
        var error = 0.0, whole = 0.0
        for (left, wanted) in zip(end, before) {
            let off = Double(left - wanted), full = Double(wanted)
            error += off * off
            whole += full * full
        }
        XCTAssertLessThan(error, 0.1 * whole)
    }

    func testSpeechAloneIsNotTouched() {
        let voice = speech(seconds: 6), notch = AutomaticNotch()
        XCTAssertEqual(run(notch, voice), voice)
        XCTAssertEqual(notch.frequencies, [])
    }

    func testAccessTonesAreLeftAlone() {
        let x = tone(107.2, 0.1, seconds: 2), notch = AutomaticNotch()
        XCTAssertEqual(run(notch, x), x)
    }

    /// How long, in seconds, more than a quarter of a 0.1 tone is heard
    /// after the first second.
    private func heard(_ y: [Float], at frequency: Double) -> Double {
        let piece = Int(0.05 * Self.rate)
        var seconds = 0.0
        for from in stride(from: Int(Self.rate), to: y.count - piece, by: piece) where level(Array(y[from ..< from + piece]), at: frequency) > 0.025 {
            seconds += 0.05
        }
        return seconds
    }

    private func mixed(_ x: [Float], _ gain: (Double) -> Double, _ voice: [Float]) -> [Float] {
        x.indices.map { (i: Int) -> Float in x[i] * Float(gain(Double(i) / Self.rate)) + voice[i] }
    }

    /// The three whistles WWV makes in LSB at 5.001 MHz, each fading into
    /// the noise for 1.5 s at a time and coming back at the same pitch.
    func testFadingWhistlesStayAway() {
        var state: UInt64 = 9
        var x = (0 ..< Int(24 * Self.rate)).map { (_: Int) -> Float in
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return 0.01 * (Float(state >> 40) / 16_777_216 - 0.5)
        }
        let pitches = [310.0, 910.0, 1_520.0]
        for (k, pitch) in pitches.enumerated() {
            x = mixed(tone(pitch, 0.1, seconds: 24), { (t: Double) -> Double in (t + 0.7 * Double(k)).truncatingRemainder(dividingBy: 4) < 2.5 ? 1 : 0 }, x)
        }
        let y = Array(run(AutomaticNotch(), x)[Int(4 * Self.rate)...])
        for pitch in pitches { XCTAssertLessThan(heard(y, at: pitch), 0.05, "\(pitch) Hz") }
    }

    /// WWV sends 500 and 600 Hz in turn, with pauses for speech.
    func testWhistlesThatTakeTurnsAreRemembered() {
        let quiet = [Float](repeating: 0, count: Int(90 * Self.rate))
        // 15 s of one, 15 s of pause, 15 s of the other, and again.
        let low = mixed(tone(500, 0.1, seconds: 90), { (t: Double) -> Double in t.truncatingRemainder(dividingBy: 60) < 15 ? 1 : 0 }, quiet)
        let x = mixed(tone(600, 0.1, seconds: 90), { (t: Double) -> Double in (30 ..< 45).contains(t.truncatingRemainder(dividingBy: 60)) ? 1 : 0 }, low)
        let y = run(AutomaticNotch(), x)
        let second = Array(y[Int(59 * Self.rate)...])
        XCTAssertLessThan(heard(second, at: 500), 0.35)
    }

    /// WWV on USB, tuned 1 kHz low: its carrier is a steady whistle, and its
    /// time code is a 100 Hz tone keyed once a second, heard at 900 and
    /// 1,100 Hz. Noise and slow fading on all of it.
    func testWWVsCarrierAndTimeCode() {
        let count = Int(40 * Self.rate)
        var state: UInt64 = 5
        var x = [Float](repeating: 0, count: count)
        let pulses = [0.17, 0.47, 0.17, 0.17, 0.47, 0.47, 0.17, 0.17, 0.47, 0.77]
        for i in 0 ..< count {
            let t = Double(i) / Self.rate, inSecond = t.truncatingRemainder(dividingBy: 1)
            let length = 0.03 + pulses[Int(t) % 10]
            let code: Double = inSecond < 0.03 ? 0 : (inSecond < length ? 0.03 : 0.006)
            let carrier: Double = 0.1 * sin(2 * Double.pi * 1_000 * t)
            let low: Double = code * sin(2 * Double.pi * 900 * t), high: Double = code * sin(2 * Double.pi * 1_100 * t)
            let fade: Double = 0.55 + 0.45 * cos(2 * Double.pi * 0.11 * t)
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            let noise: Double = 0.01 * (Double(state >> 11) / 9_007_199_254_740_992 - 0.5)
            x[i] = Float(fade * (carrier + low + high) + noise)
        }
        let y = run(AutomaticNotch(), x)
        var changes = 0, before = 0
        let again = AutomaticNotch()
        for from in stride(from: 0, to: count, by: 4_800) {
            _ = again.process(Array(x[from ..< from + 4_800]))
            if again.frequencies.count != before, from > 12 * 48_000 { changes += 1 }
            before = again.frequencies.count
        }
        XCTAssertLessThan(heard(y, at: 1_000), 0.05)
        XCTAssertEqual(changes, 0)
    }

    /// Speech louder than the whistle, and a tick every second.
    func testSpeechAndTicksDoNotLetTheWhistleBack() {
        var voice = speech(seconds: 20).map { (v: Float) -> Float in 4 * v }
        for s in 0 ..< 20 { for i in 0 ..< 240 { voice[s * 48_000 + i] += 0.5 * Float(sin(2 * Double.pi * 1_000 * Double(i) / Self.rate)) } }
        let whistle = tone(1_237.4, 0.1, seconds: 20)
        let y = run(AutomaticNotch(), mixed(whistle, { _ in 1 }, voice))
        let left = Array(zip(y, voice).map { (pair: (Float, Float)) -> Float in pair.0 - pair.1 })
        XCTAssertLessThan(heard(Array(left[Int(Self.rate)...]), at: 1_237.4), 0.15)
    }

    /// The voice while a notch waits for its whistle, and with the pitch
    /// remembered: a notch takes out little of it.
    func testSpeechIsHardlyChangedByAWaitingNotch() {
        let notch = AutomaticNotch()
        _ = run(notch, tone(1_000, 0.1, seconds: 1.5))
        let voice = speech(seconds: 30), y = run(notch, voice)
        var error = 0.0, whole = 0.0
        for i in voice.indices {
            let off = Double(y[i] - voice[i]), full = Double(voice[i])
            error += off * off
            whole += full * full
        }
        XCTAssertLessThan(error, 0.05 * whole)
    }

    func testANotchIsLiftedWhenTheToneStops() {
        let notch = AutomaticNotch()
        _ = run(notch, tone(1_000, 0.1, seconds: 1.5))
        XCTAssertEqual(notch.frequencies.count, 1)
        let quiet = [Float](repeating: 0, count: Int(9 * Self.rate))
        _ = run(notch, quiet)
        XCTAssertEqual(notch.frequencies.count, 1, "held through a pause")
        let voice = speech(seconds: 6), y = run(notch, voice)
        XCTAssertEqual(notch.frequencies, [])
        XCTAssertTrue(y.suffix(24_000) == voice.suffix(24_000), "the voice is untouched")
    }

    func testModes() {
        XCTAssertFalse(AutomaticNotch.isUseful(in: .cw))
        XCTAssertTrue(AutomaticNotch.isUseful(in: .usb))
    }
}

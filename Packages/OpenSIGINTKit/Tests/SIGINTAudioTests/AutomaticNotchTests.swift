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

    func testANotchIsLiftedWhenTheToneStops() {
        let notch = AutomaticNotch()
        _ = run(notch, tone(1_000, 0.1, seconds: 1.5))
        XCTAssertEqual(notch.frequencies.count, 1)
        let voice = speech(seconds: 3)
        let y = run(notch, voice)
        XCTAssertEqual(notch.frequencies, [])
        XCTAssertEqual(Array(y.suffix(24_000)), Array(voice.suffix(24_000)))
    }

    func testModes() {
        XCTAssertFalse(AutomaticNotch.isUseful(in: .cw))
        XCTAssertTrue(AutomaticNotch.isUseful(in: .usb))
    }
}

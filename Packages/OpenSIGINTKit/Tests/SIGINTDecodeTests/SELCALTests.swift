// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore
@testable import SIGINTDecode
import XCTest

/// Selective calls to aircraft, all made here with invented codes.
final class SELCALTests: XCTestCase {
    private struct Random {
        var state: UInt64
        mutating func next() -> Double {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(state >> 11) / Double(1 << 53)
        }
        mutating func gaussian() -> Double { (-2 * log(1 - next())).squareRoot() * cos(2 * .pi * next()) }
    }

    /// White noise of power 1 in each I and Q sample pair.
    private func noise(_ seconds: Double, rate: Double, seed: UInt64 = 1) -> [Float] {
        var random = Random(state: seed)
        return (0 ..< 2 * Int(seconds * rate)).map { _ in Float(random.gaussian() * 0.5.squareRoot()) }
    }

    /// Amplitude of a line this far over the noise in 2500 Hz.
    private func amplitude(_ snrDB: Double, rate: Double) -> Double { (pow(10, snrDB / 10) * 2_500 / rate).squareRoot() }

    private func decode(_ iq: [Float], rate: Double, center: Double = 8.9e6) -> [DecodedMessage] {
        let input = DecoderInput(block: IQBlock(samples: iq, sampleRate: rate, centerFrequency: center, startIndex: 0),
                                 lowerHz: center - 0.45 * rate, upperHz: center + 0.45 * rate, startTime: 0)
        guard case let .decoded(messages) = DecoderRegistry(decoders: [SELCALDecoder()]).run(SELCALDecoder.id, on: input) else { return [] }
        return messages
    }

    func testTheToneTable() {
        XCTAssertEqual(SELCALCode.tones.count, 32)
        for (i, tone) in SELCALCode.tones.enumerated() { XCTAssertEqual(SELCALCode.tone(at: tone.hertz), i) }
        XCTAssertNil(SELCALCode.tone(at: 320.5), "between A and T")
        XCTAssertEqual(SELCALCode.text((3, 2), (0, 1)), "CD-AB", "a pair is written in the order of the table")
        XCTAssertNil(SELCALCode.text((0, 1), (1, 2)), "no letter comes twice")
        XCTAssertNil(SELCALCode.hertz("AB-CI"))
    }

    func testEveryToneIsRead() throws {
        // All 32 tones, in eight codes.
        let codes = ["AB-CD", "EF-GH", "JK-LM", "PQ-RS", "TU-VW", "XY-Z1", "23-45", "67-89"]
        let rate = 8_000.0
        for (i, code) in codes.enumerated() {
            var iq = noise(5, rate: rate, seed: UInt64(i + 1))
            let level = amplitude(6, rate: rate), carrier = -700.0 + 37.3 * Double(i)
            SELCALModulator.add(code, to: &iq, sampleRate: rate, carrierHz: carrier, startTime: 1.2, tone: level, carrier: level)
            let call = try XCTUnwrap(decode(iq, rate: rate).first, code)
            XCTAssertEqual(call.text, code)
            XCTAssertEqual(call.frequencyHz, 8.9e6 + carrier, accuracy: 1)
            XCTAssertEqual(call.timeOffset, 1.2, accuracy: 0.15)
            XCTAssertEqual(try XCTUnwrap(call.fields["length"].flatMap(Double.init)), 2.2, accuracy: 0.25)
            XCTAssertEqual(try XCTUnwrap(call.snrDB), 6, accuracy: 3)
        }
    }

    /// The shortest and longest calls the rules allow, a sender a little off
    /// pitch, and amplitude modulation as on VHF.
    func testTimingPitchAndAM() {
        let rate = 8_000.0, level = amplitude(6, rate: rate)
        for (i, timing) in [SELCALModulator.Timing(pair: 0.75, gap: 0.1), .init(pair: 1.25, gap: 0.3), .init(pair: 1, gap: 0.2)].enumerated() {
            for error in [-0.0015, 0.0015] {
                var iq = noise(6, rate: rate, seed: UInt64(20 + i))
                SELCALModulator.add("BF-LR", to: &iq, sampleRate: rate, carrierHz: 90, startTime: 1.5, tone: level, carrier: 2 * level,
                                    bothSidebands: i == 2, error: error, timing: timing)
                XCTAssertEqual(decode(iq, rate: rate).map(\.text), ["BF-LR"], "\(timing) \(error)")
            }
        }
    }

    func testWeakCalls() {
        let rate = 8_000.0, level = amplitude(-14, rate: rate)
        let read = (0 ..< 10).filter { i in
            var iq = noise(5, rate: rate, seed: UInt64(40 + i))
            SELCALModulator.add("CH-JP", to: &iq, sampleRate: rate, carrierHz: -300, startTime: 1, tone: level, carrier: level)
            return decode(iq, rate: rate).map(\.text) == ["CH-JP"]
        }
        XCTAssertGreaterThanOrEqual(read.count, 9)
    }

    /// Several channels of a wide band at once, one of them calling two aircraft in a row.
    func testAWholeBandAtOnce() {
        let rate = 100_000.0, level = amplitude(8, rate: rate)
        var iq = noise(8, rate: rate, seed: 60)
        for (code, hz, time) in [("AK-DM", -31_000.0, 1.0), ("EL-BQ", 2_000, 1.4), ("FG-HS", 2_000, 4.2), ("37-TX", 35_000, 2.0)] {
            SELCALModulator.add(code, to: &iq, sampleRate: rate, carrierHz: hz, startTime: time, tone: level, carrier: level)
        }
        let calls = decode(iq, rate: rate)
        XCTAssertEqual(calls.map(\.text), ["AK-DM", "EL-BQ", "37-TX", "FG-HS"])
        XCTAssertEqual(calls.map { (($0.frequencyHz - 8.9e6) / 100).rounded() * 100 }, [-31_000, 2_000, 35_000, 2_000])
    }

    func testNothingElseIsACall() {
        let rate = 8_000.0, level = amplitude(15, rate: rate)
        XCTAssertTrue(decode(noise(30, rate: rate, seed: 70), rate: rate).isEmpty, "noise")

        func add(_ iq: inout [Float], _ hz: Double, _ amplitude: Double, _ from: Double, _ to: Double) {
            var phase = 0.3
            for n in Int(from * rate) ..< min(iq.count / 2, Int(to * rate)) {
                iq[2 * n] += Float(amplitude * cos(phase))
                iq[2 * n + 1] += Float(amplitude * sin(phase))
                phase += 2 * .pi * hz / rate
            }
        }
        // Steady lines with the spacing of a pair.
        var steady = noise(10, rate: rate, seed: 71)
        for hz in [0, 312.6, 582.1] { add(&steady, hz, level, 0, 10) }
        XCTAssertTrue(decode(steady, rate: rate).isEmpty, "steady lines")
        // One pair alone, and one tone after another.
        var one = noise(6, rate: rate, seed: 72)
        add(&one, 0, level, 1, 4)
        for hz in [426.6, 977.2] { add(&one, hz, level, 1.5, 2.5) }
        XCTAssertTrue(decode(one, rate: rate).isEmpty, "one pair")
        var single = noise(6, rate: rate, seed: 73)
        add(&single, 0, level, 1, 4)
        add(&single, 426.6, level, 1.2, 2.2)
        add(&single, 977.2, level, 2.4, 3.4)
        XCTAssertTrue(decode(single, rate: rate).isEmpty, "single tones")
        // Voice-like: a gliding pitch with many harmonics, in syllables, beside a carrier.
        var random = Random(state: 74)
        var voice = noise(30, rate: rate, seed: 75)
        var phase = 0.0, pitch = 120.0
        for n in 0 ..< voice.count / 2 {
            if n % 1_600 == 0 { pitch = 95 + 90 * random.next() }
            phase += 2 * .pi * pitch / rate
            let t = Double(n) / rate, loud = max(0, sin(2 * .pi * 2.3 * t)) * level
            var i = level * 0.5, q = 0.0
            for h in 3 ... 18 {
                i += loud / Double(h).squareRoot() * cos(Double(h) * phase)
                q += loud / Double(h).squareRoot() * sin(Double(h) * phase)
            }
            voice[2 * n] += Float(i)
            voice[2 * n + 1] += Float(q)
        }
        XCTAssertTrue(decode(voice, rate: rate).isEmpty, "voice")
        // Music: two-note chords of half a second to two seconds, with overtones.
        var music = noise(30, rate: rate, seed: 76)
        add(&music, 0, level, 0, 30)
        var t = 0.0
        while t < 29 {
            let length = 0.5 + 1.5 * random.next()
            for _ in 0 ..< 2 {
                let note = 220 * pow(2, (random.next() * 24).rounded(.down) / 12)
                for h in 1 ... 4 { add(&music, note * Double(h), level / Double(h), t, min(30, t + length)) }
            }
            t += length
        }
        XCTAssertTrue(decode(music, rate: rate).isEmpty, "music")
    }
}

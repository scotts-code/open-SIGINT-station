// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore
@testable import SIGINTDecode
import XCTest

/// PSK31 and MFSK16.
final class KeyboardTextTests: XCTestCase {
    private static let center = 14_070_000.0, rate = 4_000.0
    private static let text = "CQ CQ de K1ABC K1ABC. The quick brown fox jumps over the lazy dog, 599!"

    /// Noise of power 1 in 2500 Hz.
    private static func noise(_ seconds: Double, seed: UInt64) -> [Float] {
        var rng = LCG(seed: seed)
        let sigma = (rate / 2_500 / 2).squareRoot()
        return (0 ..< 2 * Int(seconds * rate)).map { _ in Float(sigma * rng.gaussian()) }
    }

    private static func amplitude(_ snr: Double) -> Double { pow(10, snr / 20) }

    private static func decode(_ decoder: any SignalDecoder, _ iq: [Float], rate: Double = rate) -> [DecodedMessage] {
        let block = IQBlock(samples: iq, sampleRate: rate, centerFrequency: center, startIndex: 0)
        return DecoderRegistry(decoders: [decoder])
            .run(decoder.descriptor.id, on: DecoderInput(block: block, lowerHz: center - 1_000, upperHz: center + 1_000)).messages
    }

    // MARK: Codes

    func testCodesAreWellFormed() {
        XCTAssertEqual(Varicode.psk31.codes.count, 128)
        XCTAssertEqual(Varicode.mfsk.codes.count, 256)
        for code in Varicode.psk31.codes {
            XCTAssertTrue(code.hasPrefix("1") && code.hasSuffix("1") && !code.contains("00"), code)
        }
        for code in Varicode.mfsk.codes {
            XCTAssertTrue(code.hasPrefix("1") && code.hasSuffix("00") && !code.contains("001"), code)
        }
        XCTAssertEqual(Set(Varicode.psk31.codes).count, 128)
        XCTAssertEqual(Set(Varicode.mfsk.codes).count, 256)
        XCTAssertEqual(Varicode.psk31.codes[Int(UInt8(ascii: "e"))], "11")
        XCTAssertEqual(Varicode.mfsk.codes[Int(UInt8(ascii: "e"))], "1000")
    }

    func testEveryCharacterThereAndBack() {
        for (code, count) in [(Varicode.psk31, 128), (Varicode.mfsk, 256)] {
            let numbers = Array(0 ..< count)
            let gap = count == 128 ? "00" : ""
            let bits = ("00" + numbers.map { code.codes[$0] + gap }.joined() + "1").map { $0 == "1" }
            XCTAssertEqual(code.read(bits).map(\.number), numbers)
        }
    }

    func testErrorCorrectionAndSpreading() {
        var rng = LCG(seed: 5)
        let bits = (0 ..< 300).map { _ in rng.gaussian() > 0 }
        let sent = MFSKCode.symbols(bits)
        var soft = sent.flatMap { (s: Int) -> [Double] in (0 ..< 4).map { (b: Int) -> Double in (s >> (3 - b)) & 1 == 1 ? 1 : -1 } }
        // A crash of static takes 6 symbols whole.
        for i in 4 * 60 ..< 4 * 66 { soft[i] = rng.gaussian() }
        let (read, _, total) = MFSKCode.correct(MFSKCode.gather(soft))
        let from = 2 * MFSKCode.early
        XCTAssertEqual(Array(read[from ..< from + 300]), bits)
        XCTAssertGreaterThan(total, 0.95)
    }

    // MARK: PSK31

    func testPSK31() throws {
        for snr in [20.0, -8.0] {
            var iq = Self.noise(24, seed: 3)
            PSK31Modulator.add(Self.text, to: &iq, sampleRate: Self.rate, offsetHz: -433.7, startTime: 2) { _ in Self.amplitude(snr) }
            let found = Self.decode(PSK31Decoder(), iq)
            XCTAssertEqual(found.map(\.text), [Self.text], "\(snr) dB")
            let first = try XCTUnwrap(found.first)
            XCTAssertEqual(first.frequencyHz, Self.center - 433.7, accuracy: 1)
            XCTAssertEqual(first.timeOffset, 2 + 32 / 31.25, accuracy: 0.05)
            // The amplitude dips at every turn of the phase.
            XCTAssertEqual(try XCTUnwrap(first.snrDB), snr - 2, accuracy: 1.5)
        }
    }

    func testPSK31SeveralSignalsAndLines() {
        var iq = Self.noise(24, seed: 4)
        let sent = [(-600.0, "first line here\nsecond line"), (-500, "de K1ABC K1ABC pse k"), (300, "Name is Tesst\u{8}\u{8}t 73")]
        for (i, s) in sent.enumerated() {
            PSK31Modulator.add(s.1, to: &iq, sampleRate: Self.rate, offsetHz: s.0, startTime: 1) { _ in Self.amplitude(5 - 3 * Double(i)) }
        }
        XCTAssertEqual(Set(Self.decode(PSK31Decoder(), iq).map(\.text)), ["first line here", "second line", "de K1ABC K1ABC pse k", "Name is Test 73"])
        // Live, only the strongest.
        let live = Self.decode(PSK31Decoder(byCharacter: true), iq)
        XCTAssertEqual(live.map(\.text).joined(), "first line here\r\nsecond line")
        XCTAssertNotNil(live.first?.fields["end"])
    }

    /// A long signal from a transmitter whose clock is off by 200 parts in a million, and that drifts.
    func testLongSignalsWithAClockThatIsOff() {
        let long = (1 ... 9).map { "Line \($0): \(Self.text)" }.joined(separator: " ")
        let made = Self.rate * 1.0002
        var iq = Self.noise(200, seed: 5), other = iq
        PSK31Modulator.add(long, to: &iq, sampleRate: made, offsetHz: 200, startTime: 1) { _ in Self.amplitude(3) }
        MFSK16Modulator.add(long, to: &other, sampleRate: made, lowestToneHz: 200, startTime: 1) { _ in Self.amplitude(3) }
        XCTAssertEqual(Self.decode(PSK31Decoder(), iq).map(\.text), [long])
        XCTAssertEqual(Self.decode(MFSK16Decoder(), other).map(\.text), [long])
    }

    // MARK: MFSK16

    func testMFSK16() throws {
        for (snr, reversed) in [(20.0, false), (-10, false), (0, true)] {
            var iq = Self.noise(38, seed: 6)
            MFSK16Modulator.add(Self.text, to: &iq, sampleRate: Self.rate, lowestToneHz: -640.3, startTime: 2, reversed: reversed) { _ in Self.amplitude(snr) }
            let found = Self.decode(MFSK16Decoder(), iq)
            XCTAssertEqual(found.map(\.text), [Self.text], "\(snr) dB")
            let first = try XCTUnwrap(found.first)
            XCTAssertEqual(first.frequencyHz, Self.center - 640.3, accuracy: 3)
            XCTAssertEqual(first.timeOffset, 2 + 8 / 15.625, accuracy: 0.05)
        }
    }

    /// Short deep fades are what the spreading is for.
    func testMFSK16ThroughShortFades() {
        var iq = Self.noise(38, seed: 7)
        MFSK16Modulator.add(Self.text, to: &iq, sampleRate: Self.rate, lowestToneHz: 100, startTime: 2) { t in
            Self.amplitude(t.truncatingRemainder(dividingBy: 4) < 0.4 ? -40 : 3)
        }
        XCTAssertEqual(Self.decode(MFSK16Decoder(), iq).map(\.text), [Self.text])
    }

    // MARK: Refusing

    func testNothingFromNoiseAndOtherSignals() {
        let quiet = Self.noise(24, seed: 8)
        func with(_ add: (inout [Float]) -> Void) -> [Float] {
            var iq = quiet
            add(&iq)
            return iq
        }
        let gain = { (_: Double) in Self.amplitude(10) }
        let psk = with { PSK31Modulator.add(Self.text, to: &$0, sampleRate: Self.rate, offsetHz: 100, startTime: 1, gain: gain) }
        let mfsk = with { MFSK16Modulator.add(Self.text, to: &$0, sampleRate: Self.rate, lowestToneHz: 100, startTime: 1, gain: gain) }
        let rtty = with { iq in
            RTTYModulator.add(RTTYModulator.elements(BaudotCode.american.codes(Self.text), format: RTTYFormat()), to: &iq, sampleRate: Self.rate,
                              markOffsetHz: 100, format: RTTYFormat(), startTime: 1) { _, _ in Self.amplitude(10) }
        }
        let carrier = with { iq in
            for k in 0 ..< iq.count / 2 { iq[2 * k] += Float(3 * cos(0.3 * Double(k))); iq[2 * k + 1] += Float(3 * sin(0.3 * Double(k))) }
        }
        var rng = LCG(seed: 9)
        let bits = (0 ..< 1_500).map { _ in rng.gaussian() > 0 }
        // Twice the speed of PSK31.
        let faster = with { iq in
            var phase = 1.0, last = 0
            for k in 0 ..< iq.count / 2 {
                let i = min(bits.count - 1, Int(Double(k) / Self.rate * 62.5))
                if i != last { (phase, last) = (bits[i] ? phase : -phase, i) }
                iq[2 * k] += Float(3 * phase)
            }
        }
        for (name, iq) in [("noise", quiet), ("MFSK16", mfsk), ("RTTY", rtty), ("carrier", carrier), ("63 baud", faster)] {
            XCTAssertEqual(Self.decode(PSK31Decoder(), iq).map(\.text), [], "PSK31 decoder on \(name)")
        }
        for (name, iq) in [("noise", quiet), ("PSK31", psk), ("RTTY", rtty), ("carrier", carrier), ("63 baud", faster)] {
            XCTAssertEqual(Self.decode(MFSK16Decoder(), iq).map(\.text), [], "MFSK16 decoder on \(name)")
        }
    }
    /// RTTY whose two tones fade apart fits MFSK16's code for a few
    /// characters now and then, but it never uses more than two tones.
    func testNoMFSK16TextFromFadingRTTY() {
        for seed in [6, 7, 9] as [UInt64] {
            var iq = Self.noise(60, seed: seed), rng = LCG(seed: seed)
            let paths = (0 ..< 2).map { _ in (0 ..< 16).map { _ in (hz: 0.15 * rng.gaussian(), phase: 10 * rng.gaussian()) } }
            let text = String(repeating: "THE QUICK BROWN FOX JUMPS OVER THE LAZY DOG 599 ", count: 7)
            RTTYModulator.add(RTTYModulator.elements(BaudotCode.american.codes(text), format: RTTYFormat()), to: &iq, sampleRate: Self.rate,
                              markOffsetHz: 100, format: RTTYFormat(), startTime: 1) { mark, t in
                var x = 0.0, y = 0.0
                for path in paths[mark ? 0 : 1] {
                    x += cos(2 * Double.pi * path.hz * t + path.phase)
                    y += sin(2 * Double.pi * path.hz * t + path.phase)
                }
                return Self.amplitude(-1) * ((x * x + y * y) / 16).squareRoot()
            }
            // As live decoding reads it.
            for start in stride(from: 0.0, to: 48, by: 1.5) {
                let window = Array(iq[2 * Int(start * Self.rate) ..< 2 * Int((start + 12) * Self.rate)])
                XCTAssertEqual(Self.decode(MFSK16Decoder(byCharacter: true), window).map(\.text).joined(), "", "seed \(seed), second \(start)")
            }
        }
    }
    /// Noise between the marks of a Morse signal turns the phase over at
    /// random, and may give characters. In PSK31 the signal is there at every turn.
    func testNoPSK31TextFromTurnsInGaps() {
        let bits = [Bool](repeating: false, count: 32) + Varicode.psk31.bits(Self.text)
        func read(gaps: Double) -> String {
            var iq = Self.noise(24, seed: 3)
            PSK31Modulator.add(Self.text, to: &iq, sampleRate: Self.rate, offsetHz: -433.7, startTime: 2) { t in
                // Symbol k lies between bits k - 1 and k.
                let k = Int(((t - 2) * PSK31Decoder.baud).rounded())
                let turns = [k - 1, k].contains { bits.indices.contains($0) && !bits[$0] }
                return Self.amplitude(3) * (turns ? gaps : 1)
            }
            return Self.decode(PSK31Decoder(), iq).map(\.text).joined()
        }
        XCTAssertEqual(read(gaps: 1), Self.text)
        XCTAssertEqual(read(gaps: 0.4), "")
    }
}

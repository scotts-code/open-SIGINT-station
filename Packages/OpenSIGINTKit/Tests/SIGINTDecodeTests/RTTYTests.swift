// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore
@testable import SIGINTDecode
import XCTest

final class RTTYDecoderTests: XCTestCase {
    static let center = 14_080_000.0
    static let message = "RYRYRY CQ CQ DE K1ABC K1ABC UR 599 001 TU QRZ?"

    struct Signal {
        var text = message
        var format = RTTYFormat()
        var markOffsetHz = 90.0
        /// Power over the noise in 2500 Hz.
        var snr = 15.0
        var start = 1.0
        /// Steady mark before each character, seconds.
        var idle: (Int) -> Double = { _ in 0 }
        var gain: (Bool, Double) -> Double = { _, _ in 1 }
        /// Sent instead of the text.
        var codes: [Int]?
    }

    static func capture(_ signals: [Signal], rate: Double = 4_000, seconds: Double? = nil, noise: Bool = true, seed: UInt64 = 1) -> IQBlock {
        var rng = LCG(seed: seed)
        let all = signals.map { s in RTTYModulator.elements(s.codes ?? s.format.code.codes(s.text), format: s.format, idle: s.idle) }
        let end = zip(signals, all).map { s, e in s.start + e.reduce(0) { $0 + $1.length } }.max() ?? 0
        let n = Int((seconds ?? end + 1) * rate), sigma = noise ? (rate / 2_500 / 2).squareRoot() : 0
        var iq = (0 ..< 2 * n).map { _ in Float(sigma * rng.gaussian()) }
        for (s, e) in zip(signals, all) {
            let a = pow(10, s.snr / 20)
            RTTYModulator.add(e, to: &iq, sampleRate: rate, markOffsetHz: s.markOffsetHz, format: s.format, startTime: s.start) { a * s.gain($0, $1) }
        }
        return IQBlock(samples: iq, sampleRate: rate, centerFrequency: center, startIndex: 0)
    }

    static func decode(_ b: IQBlock, halfWidth: Double = 700, byCharacter: Bool = false, choice: RTTYChoice = .init()) -> [DecodedMessage] {
        let r = DecoderRegistry(decoders: [RTTYDecoder(byCharacter: byCharacter, choice: choice)])
        return r.run(byCharacter ? RTTYDecoder.liveID : RTTYDecoder.id,
                     on: DecoderInput(block: b, lowerHz: center - halfWidth, upperHz: center + halfWidth, startTime: 0)).messages
    }

    /// Does the slow part of a test's cases at the same time, results in order.
    static func together<T: Sendable>(_ count: Int, _ work: @Sendable (Int) -> T) -> [T] {
        let lock = NSLock()
        nonisolated(unsafe) var out = [T?](repeating: nil, count: count)
        DispatchQueue.concurrentPerform(iterations: count) { i in
            let result = work(i)
            lock.withLock { out[i] = result }
        }
        return out.map { $0! }
    }

    /// Characters wrong in a few captures, whose lines are read as one text.
    static func wrong(_ make: (UInt64) -> Signal, seeds: ClosedRange<UInt64> = 1 ... 4) -> (wrong: Int, sent: Int) {
        let signals = seeds.map { (make($0).text, capture([make($0)], seed: $0)) }
        let wrong = together(signals.count) { i in
            CWDecoderTests.edits(decode(signals[i].1).map(\.text).joined(separator: " "), signals[i].0)
        }
        return (wrong.reduce(0, +), signals.reduce(0) { $0 + $1.0.count })
    }

    func testCodesAreThePublishedOnes() {
        // Codes as sent, first bit first (ITU-T S.1): A 11000, E 10000, T 00001, R 01010, Y 10101.
        for (c, code) in [("A", 0b00011), ("E", 1), ("T", 0b10000), ("R", 0b01010), ("Y", 0b10101)] {
            XCTAssertEqual(BaudotCode.international.codes(c), [31, code])
        }
        for table in [BaudotCode.letters, BaudotCode.americanFigures, BaudotCode.internationalFigures] { XCTAssertEqual(table.count, 32) }
        // The top row of the keyboard: QWERTYUIOP is 1234567890.
        for code in BaudotCode.allCases {
            let codes = code.codes("QWERTYUIOP").dropFirst()
            XCTAssertEqual(String(codes.map { code.character($0, figures: true) }), "1234567890")
        }
    }

    func testReadsEveryCharacter() {
        let american = "THE QUICK BROWN FOX JUMPS OVER THE LAZY DOG 0123456789 -$',!:(\")#?&./;"
        XCTAssertEqual(Self.decode(Self.capture([Signal(text: american)])).map(\.text), [american])
        let international = "THE QUICK BROWN FOX 0123456789 -',!:(+)£?&./="
        XCTAssertEqual(Self.decode(Self.capture([Signal(text: international, format: .init(baud: 50, shiftHz: 450))])).map(\.text), [international])
    }

    func testFindsSpeedShiftAndSense() throws {
        var list: [(baud: Double, shift: Double)] = []
        for baud in RTTYChoice.bauds { for shift in [170.0, 450, 850] { list.append((baud, shift)) } }
        let cases = list
        @Sendable func signal(_ i: Int) -> (reversed: Bool, format: RTTYFormat, mark: Double) {
            let (baud, shift) = cases[i], reversed = shift == 450
            return (reversed, RTTYFormat(baud: baud, shiftHz: shift, reversed: reversed), reversed ? -shift / 2 : shift / 2)
        }
        let read = Self.together(cases.count) { i in
            let s = signal(i)
            return Self.decode(Self.capture([Signal(text: "CQ TEST 10384 41598 72105", format: s.format, markOffsetHz: s.mark)]))
        }
        for (i, m) in read.enumerated() {
            let (baud, shift) = cases[i], (reversed, _, mark) = signal(i)
            XCTAssertEqual(m.map(\.text), ["CQ TEST 10384 41598 72105"], "\(baud) baud, \(shift) Hz")
            let first = try XCTUnwrap(m.first)
            XCTAssertEqual(first.fields["baud"], baud == 45.45 ? "45.45" : String(Int(baud)))
            XCTAssertEqual(first.fields["shift"].flatMap(Double.init) ?? 0, shift, accuracy: 8)
            XCTAssertEqual(first.fields["tones"], reversed ? "reversed" : "normal")
            XCTAssertEqual(first.frequencyHz, Self.center + mark, accuracy: 6)
        }
    }

    func testChosenSettings() {
        let narrow = Self.capture([Signal(text: "CQ TEST DE K1ABC", format: .init(shiftHz: 85))])
        XCTAssertEqual(Self.decode(narrow, choice: .init(baud: 45.45, shiftHz: 85, reversed: false)).map(\.text), ["CQ TEST DE K1ABC"])
        XCTAssertEqual(Self.decode(Self.capture([Signal()]), choice: .init(shiftHz: 450)).map(\.text), [], "another shift was chosen")
    }

    func testLevelAndTime() throws {
        let m = try XCTUnwrap(Self.decode(Self.capture([Signal(text: "ETAOIN SHRDLU CMFWYP", snr: 10)])).first)
        XCTAssertEqual(try XCTUnwrap(m.snrDB), 10, accuracy: 2)
        // After the letters shift.
        XCTAssertEqual(m.timeOffset, 1 + 7.5 / 45.45, accuracy: 0.02)
    }

    func testNoNoise() {
        XCTAssertEqual(Self.decode(Self.capture([Signal()], noise: false)).map(\.text), [Self.message])
    }

    func testOtherStopLengths() {
        for stop in [1, 2.0] {
            XCTAssertEqual(Self.decode(Self.capture([Signal(format: .init(stopBits: stop), snr: 5)])).map(\.text), [Self.message], "\(stop) stop bits")
        }
    }

    func testWeakSignal() {
        let r = Self.wrong { _ in Signal(snr: -5) }
        print("RTTY at -5 dB: \(r.wrong) of \(r.sent)")
        XCTAssertLessThanOrEqual(r.wrong, r.sent / 25)
    }

    func testTypedByHand() {
        // Mark between characters for as long as the typist takes.
        let r = Self.wrong { seed in Signal(snr: 5, idle: { [0.0, 0.31, 0.12, 0.9][($0 * 7 + Int(seed)) % 4] }) }
        XCTAssertLessThanOrEqual(r.wrong, 2)
    }

    /// Fading that takes one tone and then the other, 26 dB down every 4 s.
    func testSelectiveFading() {
        let r = Self.wrong({ _ in
            Signal(text: Self.message + " " + Self.message, gain: { mark, t in 0.05 + 0.95 * (0.5 + 0.5 * cos(2 * Double.pi * t / 4 + (mark ? 0 : 2))) })
        }, seeds: 1 ... 2)
        print("RTTY, selective fading: \(r.wrong) of \(r.sent)")
        XCTAssertLessThanOrEqual(r.wrong, r.sent / 20)
    }

    func testSeveralSignalsAtOnce() {
        let texts = ["TEST DE K1ABC K1ABC TEST", "W9XYZ DE K1ABC 599 014 014", "CQ TEST W9XYZ W9XYZ CQ"]
        let signals = zip(texts, [(-250.0, 25.0), (190, 8), (520, 15)]).map { Signal(text: $0, markOffsetHz: $1.0, snr: $1.1) }
        XCTAssertEqual(Set(Self.decode(Self.capture(signals)).map(\.text)), Set(texts))
    }

    func testLinesAndPauses() {
        let m = Self.decode(Self.capture([Signal(text: "FIRST LINE\nSECOND LINE 599"), Signal(text: "LATER ON", start: 11)]))
        XCTAssertEqual(m.map(\.text), ["FIRST LINE", "SECOND LINE 599", "LATER ON"])
    }

    /// Amateur programs count on a space to bring letters back; weather
    /// stations send groups of figures with one shift.
    func testSpaceAndTheShift() {
        let shift = BaudotCode.toFigures
        let codes = [31, 14, 23, 4, shift, 16, 16, 16, 4, 16, 7, 4, 31, 31]
        XCTAssertEqual(Self.decode(Self.capture([Signal(codes: codes)])).map(\.text), ["CQ 555 TU"])
        XCTAssertEqual(Self.decode(Self.capture([Signal(format: .init(baud: 50, shiftHz: 450), codes: codes)])).map(\.text), ["CQ 555 57"])
    }

    func testCharactersCarryTheirTimes() {
        let m = Self.decode(Self.capture([Signal()]), byCharacter: true)
        XCTAssertGreaterThan(m.count, Self.message.count)
        XCTAssertEqual(m.map(\.timeOffset), m.map(\.timeOffset).sorted())
        XCTAssertTrue(m.allSatisfy { $0.fields["code"] != nil && $0.fields["end"] != nil })
    }

    static func shift(_ iq: [Float]) -> Double? {
        let block = IQBlock(samples: iq, sampleRate: 4_000, centerFrequency: center, startIndex: 0)
        return RTTYDecoder.twoToneShift(DecoderInput(block: block, lowerHz: center - 700, upperHz: center + 700))
    }

    func testOtherTwoToneSignalsGiveNothing() {
        // Bits with no start and stop, as other data modes send.
        var list: [(baud: Double, level: Double)] = []
        for baud in [31.25, 45.45, 62.5, 100] { for level in [5.0, 0.6] { list.append((baud, level)) } }
        let cases = list
        let results = Self.together(cases.count) { i -> ([String], Double?) in
            let (baud, level) = cases[i]
            var rng = LCG(seed: UInt64(baud))
            let bits = (0 ..< Int(12 * baud)).map { _ in (mark: rng.next() < 0.5, length: 1 / baud) }
            var iq = Self.capture([], seconds: 13).samples
            RTTYModulator.add(bits, to: &iq, sampleRate: 4_000, markOffsetHz: 85, format: .init(), startTime: 0.5) { _, _ in level }
            let m = Self.decode(IQBlock(samples: iq, sampleRate: 4_000, centerFrequency: Self.center, startIndex: 0))
            return (m.map(\.text), Self.shift(iq))
        }
        for ((baud, level), (texts, shift)) in zip(cases, results) {
            XCTAssertEqual(texts, [], "\(baud) baud, level \(level)")
            XCTAssertEqual(shift ?? 0, 170, accuracy: 12, "\(baud) baud, level \(level)")
        }
    }

    func testOtherSignalsGiveNothing() {
        let rate = 4_000.0, n = Int(14 * rate)
        for seed in 1 ... 2 as ClosedRange<UInt64> {
            var rng = LCG(seed: seed)
            let noise = (0 ..< 2 * n).map { _ in Float(0.9 * rng.gaussian()) }
            func adding(_ tone: (Double) -> Double, _ level: (Double) -> Double = { _ in 10 }) -> [Float] {
                var iq = noise, phase = 0.0
                for k in 0 ..< n {
                    let t = Double(k) / rate
                    phase += 2 * Double.pi * tone(t) / rate
                    iq[2 * k] += Float(level(t) * cos(phase))
                    iq[2 * k + 1] += Float(level(t) * sin(phase))
                }
                return iq
            }
            let slow = (0 ..< 4_000).map { _ in Int(rng.next() * 8) }
            var voice = 0.0
            let syllables = (0 ..< 200).map { _ in abs(rng.gaussian()) }
            var morse = noise
            for (hz, text, wpm) in [(85.0, "CQ CQ DE K1ABC K1ABC PSE K", 22.0), (-85, "TEST W9XYZ W9XYZ TEST", 27)] {
                CWModulator.add(CWModulator.marks(text, keying: .init(wordsPerMinute: wpm)), to: &morse, sampleRate: rate, offsetHz: hz, amplitude: 10, startTime: 0.5)
            }
            let cases: [(String, [Float])] = [
                ("noise", noise), ("steady carrier", adding { _ in 100 }), ("two Morse signals", morse),
                ("8 tones, 6.25 Hz", adding { t in 50 + 6.25 * Double(slow[Int(t / 0.16)]) }),
                ("8 tones, 50 Hz apart", adding { t in 50 + 50 * Double(slow[Int(t / 0.02)]) }),
                ("voice-like", adding({ t in voice += 0.001 * rng.gaussian(); return 150 + 60 * sin(9 * t) + 40 * voice },
                                      { t in 8 * syllables[Int(t / 0.12)] })),
            ]
            let results = Self.together(cases.count) { i in
                (Self.decode(IQBlock(samples: cases[i].1, sampleRate: rate, centerFrequency: Self.center, startIndex: 0)).map(\.text), Self.shift(cases[i].1))
            }
            for ((name, _), (texts, shift)) in zip(cases, results) {
                XCTAssertEqual(texts, [], "\(name), seed \(seed)")
                if !name.contains("50 Hz apart") { XCTAssertNil(shift, "\(name), seed \(seed)") }
            }
        }
    }
}

extension RTTYDecoderTests {
    /// W1AW sends these on the frequency of its RTTY bulletins.
    func testBulletinModesAreNotTwoTones() {
        let rate = 4_000.0
        // The live check looks at 2 s.
        for seconds in [2.0, 11] {
            let cases = Self.together(64) { i -> (String, Double?, [String]) in
                let many = i % 2 == 0, amplitude = i % 4 < 2 ? 10.0 : 1.5
                var rng = LCG(seed: UInt64(i + 1)), iq = Self.capture([], seconds: seconds, seed: UInt64(i + 1)).samples
                let slots = (0 ... Int(seconds * 32)).map { _ in rng.next() }
                var phase = 0.0, sign = 1.0, signs = [1.0]
                for s in slots { sign = s < 0.5 ? -sign : sign; signs.append(sign) }
                for k in 0 ..< iq.count / 2 {
                    let t = Double(k) / rate
                    var a = amplitude
                    if many {
                        // MFSK16: 16 tones and as many symbols a second, 15.625 apart.
                        phase += 2 * Double.pi * (-120 + 15.625 * Double(Int(slots[Int(t * 15.625)] * 16))) / rate
                    } else {
                        // PSK31: the amplitude goes through zero where the phase turns.
                        let bit = t * 31.25, n = Int(bit), f = bit - Double(n)
                        phase += 2 * Double.pi * 40 / rate
                        a *= signs[n] + (signs[n + 1] - signs[n]) * (1 - cos(Double.pi * f)) / 2
                    }
                    iq[2 * k] += Float(a * cos(phase))
                    iq[2 * k + 1] += Float(a * sin(phase))
                }
                return ("\(many ? "MFSK16" : "PSK31"), amplitude \(amplitude), \(seconds) s, case \(i)", Self.shift(iq),
                        Self.decode(IQBlock(samples: iq, sampleRate: rate, centerFrequency: Self.center, startIndex: 0)).map(\.text))
            }
            for (name, shift, texts) in cases {
                XCTAssertNil(shift, name)
                XCTAssertEqual(texts, [], name)
            }
        }
    }

    func testReadsAcrossACarrierBetweenTheTones() {
        for shift in [170.0, 450] {
            // No figures: a wide shift keeps them after a space.
            var signal = Signal(text: "RYRYRY CQ CQ DE KABC KABC PSE K")
            signal.format = RTTYFormat(shiftHz: shift)
            var iq = Self.capture([signal]).samples
            let middle = signal.markOffsetHz - shift / 2
            for k in 0 ..< iq.count / 2 {
                let phase = 2 * Double.pi * middle * Double(k) / 4_000
                iq[2 * k] += Float(3 * cos(phase))
                iq[2 * k + 1] += Float(3 * sin(phase))
            }
            let m = Self.decode(IQBlock(samples: iq, sampleRate: 4_000, centerFrequency: Self.center, startIndex: 0))
            XCTAssertEqual(m.map(\.text), [signal.text], "\(shift) Hz")
        }
    }
}

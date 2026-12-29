// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore
@testable import SIGINTDecode
import XCTest

final class CWDecoderTests: XCTestCase {
    static let message = "CQ CQ DE K1ABC K1ABC PSE K"
    static let center = 7_030_000.0

    struct Signal {
        var text = message
        var offsetHz = 120.0
        /// Key-down power over the noise in 2500 Hz; nil for amplitude 1 with no noise.
        var snr = 20.0
        var keying = CWModulator.Keying()
        var start = 0.5
        /// Period and depth (0 to 1) of slow fading.
        var fade: (period: Double, depth: Double)?
    }

    static func capture(_ signals: [Signal], rate: Double = 4_000, seconds: Double? = nil, noise: Bool = true, seed: UInt64 = 1) -> IQBlock {
        var rng = LCG(seed: seed)
        let all = signals.map { s in CWModulator.marks(s.text, keying: s.keying, spread: { rng.gaussian() }) }
        let end = zip(signals, all).map { s, m in s.start + (m.last.map { $0.start + $0.length } ?? 0) }.max() ?? 0
        let n = Int((seconds ?? end + 0.7) * rate)
        let sigma = noise ? (rate / 2_500 / 2).squareRoot() : 0
        var iq = [Float](repeating: 0, count: 2 * n)
        for i in 0 ..< 2 * n { iq[i] = Float(sigma * rng.gaussian()) }
        for (s, marks) in zip(signals, all) {
            var own = [Float](repeating: 0, count: 2 * n)
            CWModulator.add(marks, to: &own, sampleRate: rate, offsetHz: s.offsetHz, amplitude: pow(10, s.snr / 20),
                            startTime: s.start, edge: s.keying.edge)
            for k in 0 ..< n {
                let gain = s.fade.map { f in 1 - f.depth * (0.5 - 0.5 * cos(2 * Double.pi * Double(k) / rate / f.period)) } ?? 1
                iq[2 * k] += own[2 * k] * Float(gain)
                iq[2 * k + 1] += own[2 * k + 1] * Float(gain)
            }
        }
        return IQBlock(samples: iq, sampleRate: rate, centerFrequency: center, startIndex: 0)
    }

    static func decode(_ block: IQBlock, halfWidth: Double = 500, byCharacter: Bool = false) -> [DecodedMessage] {
        let registry = DecoderRegistry(decoders: [CWDecoder(), CWDecoder(byCharacter: true)])
        return registry.run(byCharacter ? CWDecoder.liveID : CWDecoder.id,
                            on: DecoderInput(block: block, lowerHz: center - halfWidth, upperHz: center + halfWidth, startTime: 0)).messages
    }

    /// Edits (insert, delete, replace) that turn one text into the other.
    static func edits(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        var row = Array(0 ... b.count)
        for i in 0 ..< a.count {
            var next = [i + 1]
            for j in 0 ..< b.count { next.append(min(row[j + 1] + 1, next[j] + 1, row[j] + (a[i] == b[j] ? 0 : 1))) }
            row = next
        }
        return row[b.count]
    }

    func testEveryPatternIsDifferent() {
        XCTAssertEqual(MorseCode.characters.count, MorseCode.patterns.count)
        XCTAssertEqual(MorseCode.character("...---..."), "<SOS>")
        XCTAssertEqual(MorseCode.character("......."), MorseCode.unknown)
    }

    func testReadsEverySpeed() throws {
        for wpm in [5.0, 8, 13, 20, 28, 40, 55] {
            let m = Self.decode(Self.capture([Signal(keying: .init(wordsPerMinute: wpm))]))
            XCTAssertEqual(m.map(\.text), [Self.message], "\(wpm) wpm")
            let read = try XCTUnwrap(m.first?.fields["wpm"].flatMap(Double.init))
            XCTAssertEqual(read, wpm, accuracy: 0.06 * wpm + 0.5)
        }
    }

    func testReadsEveryCharacter() {
        let text = "THE QUICK BROWN FOX JUMPS OVER THE LAZY DOG 0123456789 ?/.,=-:'\")@ <AR> <SK> <KN> <AS> <BK> <SOS>"
        XCTAssertEqual(Self.decode(Self.capture([Signal(text: text)])).map(\.text), [text])
    }

    func testFrequencyAndLevel() throws {
        let m = try XCTUnwrap(Self.decode(Self.capture([Signal(offsetHz: -233, snr: 10)])).first)
        XCTAssertEqual(m.frequencyHz, Self.center - 233, accuracy: 2)
        XCTAssertEqual(try XCTUnwrap(m.snrDB), 10, accuracy: 1.5)
        XCTAssertEqual(m.timeOffset, 0.5, accuracy: 0.05)
    }

    func testNoNoiseAndHardKeying() {
        // Clicks reach far to each side, and nothing hides them.
        let m = Self.decode(Self.capture([Signal(snr: 0, keying: .init(edge: 0))], noise: false))
        XCTAssertEqual(m.map(\.text), [Self.message])
    }

    func testWeakSignal() {
        var wrong = 0, sent = 0
        for seed in 1 ... 6 as ClosedRange<UInt64> {
            let m = Self.decode(Self.capture([Signal(snr: -3)], seed: seed))
            wrong += Self.edits(m.map(\.text).joined(separator: " "), Self.message)
            sent += Self.message.count
        }
        print("weak: \(wrong) of \(sent)")
        XCTAssertLessThanOrEqual(wrong, sent / 25)
    }

    func testHandKeyed() {
        var wrong = 0, sent = 0
        for seed in 1 ... 6 as ClosedRange<UInt64> {
            let m = Self.decode(Self.capture([Signal(snr: 12, keying: .init(wordsPerMinute: 16, dash: 3.4, jitter: 0.12))], seed: seed))
            wrong += Self.edits(m.map(\.text).joined(separator: " "), Self.message)
            sent += Self.message.count
        }
        print("hand: \(wrong) of \(sent)")
        XCTAssertLessThanOrEqual(wrong, sent / 25)
    }

    func testLongGapsBetweenCharacters() {
        // Practice transmissions: 18 wpm characters, every longer gap doubled.
        let keying = CWModulator.Keying(wordsPerMinute: 18)
        var marks = CWModulator.marks(Self.message, keying: keying), added = 0.0
        let original = marks
        for i in marks.indices.dropFirst() {
            let gap = original[i].start - original[i - 1].start - original[i - 1].length
            if gap > 2 * 1.2 / 18 { added += gap }
            marks[i].start += added
        }
        var iq = Self.capture([], seconds: 32).samples
        CWModulator.add(marks, to: &iq, sampleRate: 4_000, offsetHz: 40, amplitude: 5, startTime: 0.5)
        let m = Self.decode(IQBlock(samples: iq, sampleRate: 4_000, centerFrequency: Self.center, startIndex: 0))
        XCTAssertEqual(m.map(\.text), [Self.message])
    }

    func testFading() {
        // 14 dB down every 5 s.
        let text = Self.message + " " + Self.message
        let m = Self.decode(Self.capture([Signal(text: text, snr: 15, fade: (5, 0.8))], seed: 3))
        XCTAssertLessThanOrEqual(Self.edits(m.map(\.text).joined(separator: " "), text), 1)
    }

    func testSeveralSignalsAtOnce() {
        let signals = [Signal(offsetHz: -300, snr: 25), Signal(text: "QRZ? DE W9XYZ KN", offsetHz: -180, snr: 12, keying: .init(wordsPerMinute: 25)),
                       Signal(text: "TEST W9XYZ W9XYZ TEST", offsetHz: 340, snr: 8, keying: .init(wordsPerMinute: 32))]
        let m = Self.decode(Self.capture(signals))
        XCTAssertEqual(Set(m.map(\.text)), [Self.message, "QRZ? DE W9XYZ KN", "TEST W9XYZ W9XYZ TEST"])
    }

    func testTwoOperatorsOnOneFrequency() {
        let a = Signal(text: "K1ABC DE W9XYZ UR 599 <KN>", snr: 20, keying: .init(wordsPerMinute: 18))
        let length = CWModulator.marks(a.text, keying: a.keying).last.map { $0.start + $0.length } ?? 0
        let b = Signal(text: "R TU 579 579 <SK>", snr: 10, keying: .init(wordsPerMinute: 27), start: a.start + length + 4)
        let m = Self.decode(Self.capture([a, b]))
        XCTAssertEqual(m.map(\.text), [a.text, b.text])
        XCTAssertEqual(m.map { $0.fields["wpm"] }, ["18", "27"])
    }

    func testLongTextRunsOverSeveralStretches() {
        let text = (1 ... 14).map { "\($0) DE K1ABC TEST" }.joined(separator: " ")
        let m = Self.decode(Self.capture([Signal(text: text, keying: .init(wordsPerMinute: 18))]))
        XCTAssertEqual(m.map(\.text), [text])
    }

    func testCharactersCarryTheirTimes() {
        let m = Self.decode(Self.capture([Signal()]), byCharacter: true)
        XCTAssertEqual(m.map { ($0.fields["word"] == "true" ? " " : "") + $0.text }.joined(), " " + Self.message)
        XCTAssertEqual(m.map(\.timeOffset), m.map(\.timeOffset).sorted())
    }

    func testOtherSignalsGiveNothing() {
        let rate = 4_000.0, n = Int(12 * rate)
        for seed in 1 ... 2 as ClosedRange<UInt64> {
            var rng = LCG(seed: seed)
            let noise = (0 ..< 2 * n).map { _ in Float(0.9 * rng.gaussian()) }
            /// Adds a tone of 20 dB whose frequency offset depends on time.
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
            let cases: [(String, [Float])] = [
                ("noise", noise),
                ("steady carrier", adding { _ in 100 }),
                ("8 tones, 6.25 Hz (FT8)", adding { t in 50 + 6.25 * Double(slow[Int(t / 0.16)]) }),
                ("8 tones, 50 Hz apart", adding { t in 50 + 50 * Double(slow[Int(t / 0.02)]) }),
                ("2 tones, 45 baud (RTTY)", adding { t in slow[Int(t * 45.45)] < 4 ? -85 : 85 }),
                ("voice-like", adding({ t in voice += 0.001 * rng.gaussian(); return 150 + 60 * sin(9 * t) + 40 * voice },
                                      { t in 8 * syllables[Int(t / 0.12)] })),
            ]
            for (name, iq) in cases {
                let m = Self.decode(IQBlock(samples: iq, sampleRate: rate, centerFrequency: Self.center, startIndex: 0))
                XCTAssertEqual(m.map(\.text), [], "\(name), seed \(seed)")
            }
        }
    }
}

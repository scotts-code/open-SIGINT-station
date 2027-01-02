// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore
@testable import SIGINTDecode
import XCTest

final class FSKDecoderTests: XCTestCase {
    static let center = 7_000_000.0

    struct Signal: Sendable {
        var shift = 850.0
        var baud = 50.0
        var bits: [Bool] = []
        /// Power over the noise, in a width of the speed.
        var snr = 15.0
        var at = 130.0
        var rate = 6_000.0
        /// Bits' time of noise before it and after.
        var room = 20.0
        var gain: @Sendable (Bool, Double) -> Double = { _, _ in 1 }
    }

    static func random(_ count: Int, seed: UInt64) -> [Bool] {
        var rng = LCG(seed: seed)
        return (0 ..< count).map { _ in rng.next() < 0.5 }
    }

    static func capture(_ s: Signal, seed: UInt64 = 1) -> IQBlock {
        var rng = LCG(seed: seed)
        let start = s.room / s.baud, n = Int((2 * start + Double(s.bits.count) / s.baud) * s.rate)
        // Noise of power 1 in the width of the speed.
        let sigma = (s.rate / s.baud / 2).squareRoot(), a = pow(10, s.snr / 20)
        var iq = (0 ..< 2 * n).map { _ in Float(sigma * rng.gaussian()) }
        FSKModulator.add(s.bits, to: &iq, sampleRate: s.rate, centerHz: s.at, shiftHz: s.shift, baud: s.baud, startTime: start) { a * s.gain($0, $1) }
        return IQBlock(samples: iq, sampleRate: s.rate, centerFrequency: center, startIndex: 0)
    }

    static func decode(_ b: IQBlock, halfWidth: Double? = nil) -> [DecodedMessage] {
        let half = halfWidth ?? 0.45 * b.sampleRate
        return DecoderRegistry(decoders: [FSKDecoder()]).run(FSKDecoder.id, on: DecoderInput(
            block: b, lowerHz: center - half, upperHz: center + half, startTime: 0)).messages
    }

    static func summaries(_ m: [DecodedMessage]) -> [DecodedMessage] { m.filter { $0.fields["kind"] == "summary" } }
    static func bits(_ m: [DecodedMessage]) -> String {
        m.filter { $0.fields["kind"] == "bits" }.map(\.text).joined(separator: "\n").filter { "01?".contains($0) }
    }

    /// Bits sent that were read, and bits read wrong, at the best alignment.
    static func compare(_ read: String, _ sent: [Bool]) -> (right: Int, wrong: Int) {
        let r = Array(read), s = sent.map { $0 ? Character("1") : "0" }
        var best = (right: 0, wrong: Int.max)
        for offset in -400 ... 400 {
            var right = 0, wrong = 0
            for i in r.indices where s.indices.contains(i + offset) && r[i] != "?" {
                if r[i] == s[i + offset] { right += 1 } else { wrong += 1 }
            }
            if right > best.right { best = (right, wrong) }
        }
        return best
    }

    /// Shift and speed are measured and the bits read, for tones far apart
    /// for their speed and for tones that run together.
    func testShiftSpeedAndBits() {
        let cases: [(shift: Double, baud: Double, rate: Double)] = [
            (85, 50, 4_000), (170, 100, 4_000), (200, 200, 6_000), (400, 600, 8_000), (425, 75, 4_000), (850, 50, 6_000), (850, 110, 6_000),
            (1_000, 1_200, 16_000), (4_500, 512, 24_000), (4_800, 9_600, 48_000), (2_400, 4_800, 48_000), (20_000, 10_000, 100_000), (150, 31.7, 4_000),
        ]
        let results = RTTYDecoderTests.together(cases.count) { i -> (text: String, fields: [String: String], hz: Double, right: Int, wrong: Int, count: Int) in
            let c = cases[i], sent = Self.random(min(1_200, max(250, Int(c.baud * 4))), seed: UInt64(i + 10))
            let m = Self.decode(Self.capture(Signal(shift: c.shift, baud: c.baud, bits: sent, at: 0.03 * c.rate, rate: c.rate), seed: UInt64(i + 50)))
            let all = Self.summaries(m), one = all.first, b = Self.compare(Self.bits(m), sent)
            return (one?.text ?? "nothing", one?.fields ?? [:], (one?.frequencyHz ?? 0) - Self.center - 0.03 * c.rate, b.right, b.wrong, sent.count)
        }
        for (c, r) in zip(cases, results) {
            let name = "\(c.shift) Hz \(c.baud) baud: \(r)"
            if ProcessInfo.processInfo.environment["SHOW"] != nil { print(name) }
            XCTAssertEqual(Double(r.fields["shift"] ?? "") ?? 0, c.shift, accuracy: 0.06 * c.shift, name)
            XCTAssertEqual(Double(r.fields["baud"] ?? "") ?? 0, c.baud, accuracy: 0.005 * c.baud, name)
            XCTAssertEqual(r.hz, 0, accuracy: 0.05 * c.shift + 2, name)
            XCTAssertNil(r.fields["protocol"], name)
            XCTAssertGreaterThan(Double(r.right), 0.95 * Double(r.count), name)
            XCTAssertLessThan(Double(r.wrong), 0.01 * Double(r.count), name)
        }
    }

    /// Nothing is read from noise or from strong signals of other kinds.
    func testNothingInOtherSignals() {
        let kinds: [Int?] = [nil] + SlotFalseDecodeTests.others.indices.map { $0 }, seeds = 3
        let results = RTTYDecoderTests.together(kinds.count * seeds) { i -> [String] in
            let kind = kinds[i / seeds], rate = SlotFalseDecodeTests.rate
            var rng = LCG(seed: UInt64(900 + i)), iq = (0 ..< Int(2 * rate * SlotFalseDecodeTests.seconds)).map { _ in Float(rng.gaussian()) }
            if let kind {
                for hz in [-1_500.0, 100, 1_400] {
                    // Each at its own time, or the same text would keep them in step.
                    var one = [Float](repeating: 0, count: iq.count)
                    SlotFalseDecodeTests.others[kind].add(&one, hz + 50 * rng.next(), 4, &rng)
                    let turn = 2 * Int(rng.next() * Double(iq.count / 2 - 1))
                    for k in iq.indices { iq[k] += one[(k + turn) % iq.count] }
                }
            }
            let b = IQBlock(samples: iq, sampleRate: rate, centerFrequency: Self.center, startIndex: 0)
            return Self.summaries(Self.decode(b)).map(\.text)
        }
        for (i, found) in results.enumerated() {
            let name = kinds[i / seeds].map { SlotFalseDecodeTests.others[$0].name } ?? "noise"
            if ProcessInfo.processInfo.environment["SHOW"] != nil { print(name, found) }
            // Teletype is two tones, and is pointed to its own decoder.
            XCTAssertEqual(found.filter { name != "RTTY" || !$0.contains("Use the RTTY decoder") }, [], name)
        }
    }

    /// A short burst in a long stretch of noise is found, and only its bits are read.
    func testBurst() {
        let sent = Self.random(300, seed: 61)
        for (shift, baud) in [(4_500.0, 1_200.0), (1_200, 2_400)] {
            let m = Self.decode(Self.capture(Signal(shift: shift, baud: baud, bits: sent, at: 400, rate: 24_000, room: 1_200), seed: 62))
            let b = Self.compare(Self.bits(m), sent)
            XCTAssertEqual(Self.summaries(m).first?.fields["baud"], String(Int(baud)))
            XCTAssertGreaterThan(b.right, 285, "\(b)")
            XCTAssertLessThan(Self.bits(m).count, 330)
        }
    }

    // MARK: Known patterns

    /// A fleet broadcast like the ones on the air: every seventh bit follows
    /// the published sequence, the others look random.
    static func fleet(_ count: Int, seed: UInt64) -> [Bool] {
        let sync = FSKModulator.fleetSync(count: count / 7 + 1), other = random(count, seed: seed)
        return (0 ..< count).map { $0 % 7 == 3 ? !sync[$0 / 7] : other[$0] }
    }

    static func word(_ value: UInt64, _ length: Int) -> [Bool] { (0 ..< length).map { value >> UInt64(length - 1 - $0) & 1 == 1 } }

    /// Seven-bit characters with four marks, as SITOR sends.
    static func sitor(_ count: Int, seed: UInt64) -> [Bool] {
        var rng = LCG(seed: seed)
        let words = (UInt64(0) ..< 128).filter { $0.nonzeroBitCount == 4 }
        return (0 ..< count).flatMap { _ in word(words[min(words.count - 1, Int(rng.next() * Double(words.count)))], 7) }
    }

    /// Seven bits and the number of zeros among them.
    static func dsc(_ count: Int, seed: UInt64) -> [Bool] {
        var rng = LCG(seed: seed)
        return (0 ..< count).flatMap { _ -> [Bool] in
            let v = min(127, UInt64(rng.next() * 128))
            let zeros = UInt64(7 - v.nonzeroBitCount)
            return word(v, 7) + word(zeros, 3)
        }
    }

    func testKnownPatterns() {
        let kg84 = [Self.random(300, seed: 5), Self.word(0xFBCE_B0B8_DA44_CA81, 64), Self.random(300, seed: 6)].flatMap { $0 }
        let pager = [Self.random(576, seed: 11), Self.word(0x7CD2_15D8, 32), Self.random(512, seed: 12)].flatMap { $0 }
        let turned = Self.sitor(120, seed: 7).map { !$0 }
        let fading: @Sendable (Bool, Double) -> Double = { up, t in
            let place: Double = t / 3 + (up ? 1.2 : 0)
            return 0.25 + abs(sin(place))
        }
        struct Case: Sendable { var name: String, signal: Signal, expected: String? }
        var made: [Case] = []
        made.append(Case(name: "fleet", signal: Signal(bits: Self.fleet(1_000, seed: 3), snr: 12), expected: "kw46"))
        made.append(Case(name: "fleet, tones fading apart", signal: Signal(bits: Self.fleet(1_500, seed: 4), gain: fading), expected: "kw46"))
        made.append(Case(name: "KG-84", signal: Signal(baud: 75, bits: kg84), expected: "kg84"))
        made.append(Case(name: "SITOR", signal: Signal(shift: 170, baud: 100, bits: Self.sitor(120, seed: 7)), expected: "sitor"))
        made.append(Case(name: "SITOR upside down", signal: Signal(shift: 170, baud: 100, bits: turned), expected: "sitor"))
        made.append(Case(name: "DSC", signal: Signal(shift: 170, baud: 100, bits: Self.dsc(60, seed: 8)), expected: "dsc"))
        made.append(Case(name: "random", signal: Signal(shift: 170, baud: 100, bits: Self.random(900, seed: 9)), expected: nil))
        made.append(Case(name: "pager", signal: Signal(shift: 9_000, baud: 1_200, bits: pager, at: 300, rate: 24_000), expected: "pager"))
        let cases = made
        let results = RTTYDecoderTests.together(cases.count) { Self.decode(Self.capture(cases[$0].signal, seed: UInt64($0 + 70))) }
        for (c, m) in zip(cases, results) {
            let all = Self.summaries(m)
            if ProcessInfo.processInfo.environment["SHOW"] != nil { print(c.name, all.map(\.text)) }
            XCTAssertEqual(all.count, 1, c.name)
            XCTAssertEqual(all.first?.fields["protocol"], c.expected, c.name)
            XCTAssertEqual(all.first?.text.contains("No known pattern") ?? false, c.expected == nil, c.name)
            XCTAssertEqual(Self.bits(m).isEmpty, c.expected == "pager", "\(c.name): only a pager's bits are withheld")
        }
    }

    /// 50 baud data sent by a 75 baud modem: two of every three steps carry a bit each, the third repeats one.
    func testDataSlowerThanItsClock() {
        let data = Self.fleet(1_000, seed: 21)
        let sent = stride(from: 0, to: data.count, by: 2).flatMap { [data[$0], data[$0], data[$0 + 1]] }
        let m = Self.decode(Self.capture(Signal(baud: 75, bits: sent)))
        let one = Self.summaries(m).first
        XCTAssertEqual(one?.fields["baud"], "75")
        XCTAssertEqual(one?.fields["dataBaud"], "50")
        XCTAssertEqual(one?.fields["protocol"], "kw46", one?.text ?? "")
    }

    func testRepeatsAndFrames() {
        let word = Self.random(40, seed: 31), m = Self.decode(Self.capture(Signal(baud: 100, bits: (0 ..< 800).map { word[$0 % 40] })))
        XCTAssertTrue(Self.summaries(m).first?.text.contains("The same 40 bits repeat.") == true, "\(m.first?.text ?? "nothing")")
        let other = Self.random(1_000, seed: 32), framed = other.indices.map { $0 % 11 == 0 ? true : other[$0] }
        let f = Self.decode(Self.capture(Signal(baud: 100, bits: framed)))
        XCTAssertTrue(Self.summaries(f).first?.text.contains("frame of 11 bits") == true, "\(f.first?.text ?? "nothing")")
    }

    /// Live, every line comes once and none is missing.
    func testLiveLinesComeOnce() {
        let sent = Self.random(4_500, seed: 41), whole = Self.capture(Signal(baud: 75, bits: sent)), rate = Int(whole.sampleRate)
        let registry = DecoderRegistry(decoders: [FSKDecoder(live: true)]), memory = DecoderMemory()
        var out: [DecodedMessage] = []
        for end in stride(from: 5, through: 60, by: 5) {
            let from = max(0, end - Int(FSKDecoder.liveSeconds))
            let part = IQBlock(samples: Array(whole.samples[2 * from * rate ..< 2 * end * rate]), sampleRate: whole.sampleRate, centerFrequency: Self.center,
                               startIndex: 0)
            var input = DecoderInput(block: part, lowerHz: Self.center - 2_500, upperHz: Self.center + 2_500, startTime: Double(from),
                                     alreadyRead: end == 5 ? 0 : Double(end - 5 - from))
            input.memory = memory
            out += registry.run(FSKDecoder.liveID, on: input).messages
        }
        XCTAssertEqual(Self.summaries(out).count, 1, "\(Self.summaries(out).map(\.text))")
        let b = Self.compare(Self.bits(out), sent)
        XCTAssertGreaterThan(b.right, 4_300, "\(b)")
        XCTAssertLessThan(b.wrong, 5, "\(b)")
    }
}

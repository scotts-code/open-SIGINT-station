// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore
@testable import SIGINTDecode
import XCTest

final class SSTVTests: XCTestCase {
    private let dial = 14_230_000.0
    private let rate = 12_000.0

    /// Repeatable Gaussian noise added in place.
    private func addNoise(_ iq: inout [Float], power: Double, seed: UInt64 = 1) {
        var state = seed &* 0x9E37_79B9_7F4A_7C15 | 1
        func uniform() -> Double {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            return (Double(state >> 11) + 0.5) / 9_007_199_254_740_992
        }
        let sigma = (power / 2).squareRoot()
        for i in iq.indices {
            let radius: Double = (-2 * log(uniform())).squareRoot()
            iq[i] += Float(sigma * radius * cos(2 * Double.pi * uniform()))
        }
    }

    /// Color fields with a dark box in the middle.
    private func picture(_ mode: String) throws -> DecodedPicture {
        let size = try XCTUnwrap(SSTVModulator.size(of: mode))
        var rgb = Data(count: 3 * size.width * size.height)
        for y in 0 ..< size.height {
            for x in 0 ..< size.width {
                let at = 3 * (y * size.width + x), column = 8 * x / size.width
                let isBox = abs(2 * x - size.width) < size.width / 3 && (y / 12) % 2 == 1
                rgb[at] = isBox ? 30 : UInt8(60 + 20 * column)
                rgb[at + 1] = isBox ? 40 : UInt8(200 - 15 * column)
                rgb[at + 2] = isBox ? 60 : UInt8(90 + min(120, y))
            }
        }
        return DecodedPicture(width: size.width, height: size.height, rgb: rgb, rows: size.height, isFinished: true)
    }

    private struct Signal {
        var iq: [Float]
        var rate: Double
        var center: Double
    }

    /// The first `lines` lines from second 1 on. The signal-to-noise ratio is in 2,500 Hz.
    private func signal(_ mode: String, lines: Range<Int>, path: SSTVModulator.Path = .upperSideband, header: Bool = true, snrDB: Double = 25,
                        offsetHz: Double = 0, clockError: Double = 0, tail: Double = 0.5, seed: UInt64 = 1) throws -> Signal {
        let known = try XCTUnwrap(SSTVMode.named(mode))
        var isFM = false
        if case .fm = path { isFM = true }
        let rate = isFM ? 32_000.0 : self.rate
        let seconds = 1 + 0.91 + known.firstSync + Double(lines.count) * known.period + tail
        var iq = [Float](repeating: 0, count: 2 * Int(seconds * rate))
        let shift = path == .upperSideband ? -1_700.0 : path == .lowerSideband ? 1_700.0 : 0.0
        SSTVModulator.add(try picture(mode), mode: mode, to: &iq, sampleRate: rate, offsetHz: shift + offsetHz, path: path, startTime: 1,
                          header: header, lines: lines, clockError: clockError) { _ in 1 }
        addNoise(&iq, power: rate / 2_500 * pow(10, -snrDB / 10), seed: seed)
        // The dial frequency is always the same one.
        return Signal(iq: iq, rate: rate, center: dial - shift)
    }

    private func input(_ s: Signal, _ range: Range<Int>? = nil, width: Double? = nil, start: Double = 1_000, memory: DecoderMemory? = nil,
                       center: Double? = nil) -> DecoderInput {
        let range = range ?? 0 ..< s.iq.count / 2, f = center ?? s.center
        let width = width ?? (s.rate > 20_000 ? 22_000 : 3_200)
        let block = IQBlock(samples: Array(s.iq[(2 * range.lowerBound) ..< (2 * range.upperBound)]), sampleRate: s.rate, centerFrequency: f,
                            startIndex: 0)
        return DecoderInput(block: block, lowerHz: f - width / 2, upperHz: f + width / 2, startTime: start + Double(range.lowerBound) / s.rate,
                            memory: memory)
    }

    private func decode(_ s: Signal, width: Double? = nil) -> [DecodedMessage] {
        DecoderRegistry(decoders: [SSTVDecoder()]).run(SSTVDecoder.id, on: input(s, width: width)).messages
    }

    /// Root mean square difference of rows from those sent, `from` rows further down.
    private func difference(_ got: DecodedPicture, _ sent: DecodedPicture, rows: Range<Int>, from: Int = 0) -> Double {
        var sum = 0.0
        let line = 3 * sent.width
        for y in rows {
            for i in 0 ..< line {
                let d = Double(got.rgb[y * line + i]) - Double(sent.rgb[(y + from) * line + i])
                sum += d * d
            }
        }
        return (sum / Double(rows.count * line)).squareRoot()
    }

    func testModeTable() {
        // Seconds a whole picture takes, and codes, from Barber's paper.
        let known: [(String, Int, Double)] = [
            ("Martin M1", 44, 114.29), ("Martin M2", 40, 58.06), ("Scottie S1", 60, 109.62), ("Scottie S2", 56, 71.09),
            ("Scottie DX", 76, 268.88), ("Robot 36", 8, 36), ("Robot 72", 12, 72), ("PD50", 93, 49.68), ("PD90", 99, 89.99),
            ("PD120", 95, 126.10), ("PD160", 98, 160.88), ("PD180", 96, 187.05), ("PD240", 97, 248.0), ("PD290", 94, 288.68),
            ("Wraase SC2-180", 55, 182.02), ("Pasokon P3", 113, 203.05), ("Pasokon P5", 114, 304.58), ("Pasokon P7", 115, 406.10),
        ]
        XCTAssertEqual(SSTVModulator.modes.count, known.count)
        for (name, code, seconds) in known {
            let mode = SSTVMode.named(name)
            XCTAssertEqual(mode?.code, code, name)
            XCTAssertEqual(mode?.duration ?? 0, seconds, accuracy: 0.02, name)
        }
    }

    func testColorsGoBackAndForth() {
        let c = SSTVColor.yuv(200, 90, 30), back = SSTVColor.rgb(y: c.y, redMinusY: c.redMinusY, blueMinusY: c.blueMinusY)
        XCTAssertEqual(back.0, 200, accuracy: 0.1)
        XCTAssertEqual(back.1, 90, accuracy: 0.1)
        XCTAssertEqual(back.2, 30, accuracy: 0.1)
    }

    /// One mode of each kind, shortened, on either side of the dial.
    func testStartsFromTheHeader() throws {
        let cases: [(String, Int, SSTVModulator.Path)] = [
            ("Robot 36", 48, .upperSideband), ("Martin M2", 24, .lowerSideband), ("Scottie S2", 20, .upperSideband),
            ("PD50", 16, .lowerSideband),
        ]
        for (mode, lines, path) in cases {
            let found = decode(try signal(mode, lines: 0 ..< lines, path: path, offsetHz: 130))
            XCTAssertEqual(found.count, 1, mode)
            guard let m = found.first, let got = m.picture else { continue }
            let rows = lines * (mode == "PD50" ? 2 : 1)
            XCTAssertEqual(m.fields["mode"], mode)
            XCTAssertEqual(m.fields["sideband"], path == .upperSideband ? "upper" : "lower")
            XCTAssertNil(m.fields["late"])
            XCTAssertEqual(m.frequencyHz, dial + 130, accuracy: 10, mode)
            XCTAssertEqual(m.timeOffset, 1.91, accuracy: 0.02, mode)
            XCTAssertTrue(got.isFinished)
            XCTAssertGreaterThanOrEqual(got.rows, rows - 2, mode)
            XCTAssertLessThanOrEqual(got.rows, rows + 2, mode)
            XCTAssertTrue(m.text.hasPrefix("Part of an SSTV picture, \(mode)"), m.text)
            XCTAssertLessThan(difference(got, try picture(mode), rows: 0 ..< rows - 2), 30, mode)
        }
    }

    func testWeakSignal() throws {
        let found = decode(try signal("Robot 36", lines: 0 ..< 60, snrDB: 0))
        XCTAssertEqual(found.first?.fields["mode"], "Robot 36")
        let got = try XCTUnwrap(found.first?.picture)
        XCTAssertLessThan(difference(got, try picture("Robot 36"), rows: 0 ..< 50), 50)
        XCTAssertEqual(try XCTUnwrap(found.first?.snrDB), 0, accuracy: 2)
    }

    func testTonesOnAnFMChannel() throws {
        // As from a satellite: off tune by Doppler.
        let found = decode(try signal("Robot 36", lines: 0 ..< 48, path: .fm(deviation: 3_500), snrDB: 20, offsetHz: 2_500))
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found.first?.fields["fm"], "true")
        XCTAssertEqual(found.first?.frequencyHz, dial)
        let got = try XCTUnwrap(found.first?.picture)
        XCTAssertGreaterThanOrEqual(got.rows, 46)
        XCTAssertLessThan(difference(got, try picture("Robot 36"), rows: 0 ..< 46), 35)
    }

    func testJoinsAfterTheStart() throws {
        let found = decode(try signal("Robot 36", lines: 60 ..< 140, header: false, snrDB: 15, offsetHz: -90))
        XCTAssertEqual(found.count, 1)
        let m = try XCTUnwrap(found.first), got = try XCTUnwrap(m.picture)
        XCTAssertEqual(m.fields["mode"], "Robot 36")
        XCTAssertEqual(m.fields["late"], "true")
        XCTAssertTrue(m.text.hasSuffix("(joined after the start)"), m.text)
        XCTAssertEqual(m.frequencyHz, dial - 90, accuracy: 10)
        XCTAssertGreaterThanOrEqual(got.rows, 74)
        let first = Int(((m.timeOffset - 1) / 0.15).rounded())
        XCTAssertLessThan(difference(got, try picture("Robot 36"), rows: 4 ..< 70, from: 60 + first), 40)
    }

    func testSenderWithAnotherClock() throws {
        let found = decode(try signal("Martin M2", lines: 0 ..< 60, clockError: 4e-4))
        let m = try XCTUnwrap(found.first), got = try XCTUnwrap(m.picture)
        XCTAssertEqual(try XCTUnwrap(m.fields["clockErrorPPM"].flatMap { Double($0) }), 400, accuracy: 40)
        XCTAssertLessThan(difference(got, try picture("Martin M2"), rows: 0 ..< 56), 25)
    }

    func testLiveWindowsGiveOneGrowingPicture() throws {
        let s = try signal("Robot 36", lines: 0 ..< 80, snrDB: 20, tail: 23)
        let decoder = SSTVDecoder(live: true), registry = DecoderRegistry(decoders: [decoder]), memory = DecoderMemory()
        var ids: Set<String> = [], starts: [Double] = [], rows: [Int] = [], last: DecodedPicture?
        let count = s.iq.count / 2, step = Int(2 * s.rate), before = Int(0.7 * s.rate)
        for at in stride(from: 0, to: count, by: step) {
            let range = max(0, at - before) ..< min(count, at + step)
            for m in registry.run(SSTVDecoder.liveID, on: input(s, range, memory: memory)).messages {
                ids.insert(m.fields["picture"] ?? "")
                starts.append(m.timeOffset + Double(range.lowerBound) / s.rate)
                rows.append(m.picture?.rows ?? 0)
                last = m.picture
            }
        }
        XCTAssertEqual(ids.count, 1)
        XCTAssertGreaterThan(rows.count, 4)
        XCTAssertEqual(rows, rows.sorted())
        for start in starts { XCTAssertEqual(start, 1.91, accuracy: 0.03) }
        let got = try XCTUnwrap(last)
        XCTAssertTrue(got.isFinished)
        XCTAssertGreaterThanOrEqual(got.rows, 78)
        XCTAssertLessThan(difference(got, try picture("Robot 36"), rows: 0 ..< 78), 30)
    }

    func testAGapOrAnotherBandEndsThePicture() throws {
        let s = try signal("Robot 36", lines: 0 ..< 60)
        let half = Int(7 * s.rate), decoder = SSTVDecoder(live: true), registry = DecoderRegistry(decoders: [decoder])
        // A gap, the same samples again from the start, another band, broken samples.
        var broken = s
        for i in stride(from: 0, to: broken.iq.count, by: 501) { broken.iq[i] = i % 2 == 0 ? .nan : .infinity }
        let next: [DecoderInput] = [
            input(s, (half + 6_000) ..< (half + 30_000)), input(s, 0 ..< 24_000), input(s, half ..< (half + 24_000), center: s.center + 500),
            input(broken, half ..< (half + 24_000), width: 3_000),
        ]
        for one in next {
            let memory = DecoderMemory()
            XCTAssertEqual(registry.run(SSTVDecoder.liveID, on: input(s, 0 ..< half, memory: memory)).messages.first?.picture?.isFinished, false)
            let after = DecoderInput(block: one.block, lowerHz: one.lowerHz, upperHz: one.upperHz, startTime: one.startTime, memory: memory)
            XCTAssertEqual(registry.run(SSTVDecoder.liveID, on: after).messages.first?.picture?.isFinished, true)
        }
    }

    func testNoPictureInOtherSignals() {
        let count = Int(24 * rate)
        func check(_ name: String, _ iq: [Float]) {
            var iq = iq
            addNoise(&iq, power: rate / 2_500 * 0.01, seed: 3)
            XCTAssertEqual(decode(Signal(iq: iq, rate: rate, center: dial)).map(\.text), [], name)
        }
        let silent = [Float](repeating: 0, count: 2 * count)
        check("noise", silent)
        var iq = silent
        let codes = (0 ..< 180).map { (7 * $0 + $0 / 5) % 32 }
        RTTYModulator.add(RTTYModulator.elements(codes, format: RTTYFormat()), to: &iq, sampleRate: rate, markOffsetHz: -300,
                          format: RTTYFormat(), startTime: 0.2) { _, _ in 0.7 }
        check("radioteletype", iq)
        iq = silent
        PSK31Modulator.add(String(repeating: "the quick brown fox ", count: 10), to: &iq, sampleRate: rate, offsetHz: 200, startTime: 0.2) { _ in 1 }
        check("PSK31", iq)
        // A tick of 1200 Hz with each half second and a chord: music, or a time station.
        iq = silent
        for k in 0 ..< count {
            let t = Double(k) / rate, isTick = t.truncatingRemainder(dividingBy: 0.5) < 0.02
            let one: Double = 2 * Double.pi * -500 * t, two: Double = 2 * Double.pi * 233 * t
            iq[2 * k] = Float((isTick ? cos(one) : 0) + 0.4 * cos(two))
            iq[2 * k + 1] = Float((isTick ? sin(one) : 0) + 0.4 * sin(two))
        }
        check("ticks", iq)
    }

    func testOnlyInTheAmateurBands() throws {
        let s = try signal("Robot 36", lines: 0 ..< 12)
        let outcome = DecoderRegistry(decoders: [SSTVDecoder()]).run(SSTVDecoder.id, on: input(s, center: 15_000_000))
        guard case .blocked = outcome else { return XCTFail("\(outcome)") }
    }
}

// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore
@testable import SIGINTDecode
import XCTest

/// Noise for tests of the slot modes, with SNR in 2500 Hz.
enum SlotTestSignal {
    static func noise(rate: Double, seconds: Double, rng: inout LCG) -> [Float] {
        let sigma = (rate / 2500 / 2).squareRoot()
        return (0 ..< 2 * Int(rate * seconds)).map { _ in Float(sigma * rng.gaussian()) }
    }

    /// Two paths that fade on their own, `doppler` Hz fast, `delay` seconds apart.
    static func faded(_ iq: [Float], rate: Double, doppler: Double, delay: Double, rng: inout LCG) -> [Float] {
        let n = iq.count / 2, late = Int(delay * rate)
        var out = [Float](repeating: 0, count: iq.count)
        for path in 0 ..< 2 {
            let parts = (0 ..< 32).map { _ in (re: rng.gaussian() / 128.0.squareRoot(), im: rng.gaussian() / 128.0.squareRoot(),
                                              w: Double.pi * rng.gaussian() * doppler) }
            var gain = (0.0, 0.0)
            for i in (path * late) ..< n {
                if i % 64 == 0 || i == path * late {
                    let t = Double(i) / rate
                    gain = parts.reduce((0, 0)) { g, p in
                        (g.0 + p.re * cos(p.w * t) - p.im * sin(p.w * t), g.1 + p.re * sin(p.w * t) + p.im * cos(p.w * t))
                    }
                }
                let j = i - path * late, x = Double(iq[2 * j]), y = Double(iq[2 * j + 1])
                out[2 * i] += Float(x * gain.0 - y * gain.1)
                out[2 * i + 1] += Float(x * gain.1 + y * gain.0)
            }
        }
        return out
    }

    static func input(_ iq: [Float], rate: Double, center: Double, half: Double = 1_500) -> DecoderInput {
        DecoderInput(block: IQBlock(samples: iq, sampleRate: rate, centerFrequency: center, startIndex: 0), lowerHz: center - half, upperHz: center + half)
    }
}

final class FT4Tests: XCTestCase {
    private let center = 14.0815e6
    private let rate = 6_000.0
    private let registry = DecoderRegistry(decoders: [FT4Decoder()])

    private func capture(_ signals: [(text: String, hz: Double, snr: Double, start: Double)], seconds: Double = 7.5, seed: UInt64 = 1) throws -> DecoderInput {
        var rng = LCG(seed: seed)
        var iq = SlotTestSignal.noise(rate: rate, seconds: seconds, rng: &rng)
        for s in signals {
            FT4Codec.add(try FT8Message.pack(s.text), to: &iq, sampleRate: rate, baseHz: s.hz, startTime: s.start, amplitude: pow(10, s.snr / 20),
                         phase: rng.next() * 6)
        }
        return SlotTestSignal.input(iq, rate: rate, center: center)
    }

    func testTonesHoldTheSyncBlocksAndAGoodCodeword() throws {
        let message = try FT8Message.pack("CQ K1ABC FN42")
        let tones = FT4Codec.tones(for: message)
        XCTAssertEqual(tones.count, 103)
        XCTAssertEqual(Array(tones[0 ..< 4]), [0, 1, 3, 2])
        XCTAssertEqual(Array(tones[99 ..< 103]), [3, 2, 0, 1])
        // The code made from the parity checks is FT8's, made from its generator.
        let scrambled = FT4Codec.scrambled(message)
        XCTAssertEqual(FT4Codec.mode.code.encode(scrambled), FT8Codec.ldpcEncode(scrambled + FT8Codec.crc(scrambled)))
        XCTAssertEqual(FT4Codec.scrambled(scrambled), message)
    }

    func testReadsSeveralSignals() throws {
        let input = try capture([("CQ K1ABC FN42", -900, 0, 0.5), ("K1ABC W9XYZ -11", 130, -10, 0.8), ("TNX BOB 73 GL", 700, -14, 0.2)])
        let found = registry.run("ft4", on: input).messages
        XCTAssertEqual(Set(found.map(\.text)), ["CQ K1ABC FN42", "K1ABC W9XYZ -11", "TNX BOB 73 GL"])
        let first = try XCTUnwrap(found.first { $0.fields["grid"] == "FN42" })
        XCTAssertEqual(first.frequencyHz, center - 900, accuracy: 3)
        XCTAssertEqual(first.timeOffset, 0.5, accuracy: 0.02)
        XCTAssertEqual(try XCTUnwrap(first.snrDB), 0, accuracy: 2)
    }

    /// Weaker signals are found under stronger ones once those are taken out.
    func testReadsASignalUnderAStrongerOne() throws {
        for seed in 1 ... 3 as ClosedRange<UInt64> {
            let input = try capture([("CQ K1ABC FN42", 0, 5, 0.5), ("K1ABC W9XYZ -11", 31, -6, 0.6)], seed: seed)
            XCTAssertEqual(Set(registry.run("ft4", on: input).messages.map(\.text)), ["CQ K1ABC FN42", "K1ABC W9XYZ -11"], "seed \(seed)")
        }
    }

    /// Measured when written, of 100: all at -15 dB, 91 at -16.5, 70 at -17.
    func testReadsWeakSignals() throws {
        var read = 0
        for seed in 1 ... 10 as ClosedRange<UInt64> {
            read += registry.run("ft4", on: try capture([("K1ABC W9XYZ EN37", 211, -15, 0.7)], seed: seed)).messages.map(\.text) == ["K1ABC W9XYZ EN37"] ? 1 : 0
        }
        XCTAssertGreaterThanOrEqual(read, 9)
    }

    func testReadsFadingSignals() throws {
        var read = 0
        for seed in 1 ... 10 as ClosedRange<UInt64> {
            var rng = LCG(seed: seed)
            var iq = [Float](repeating: 0, count: 2 * Int(7.5 * rate))
            FT4Codec.add(try FT8Message.pack("CQ K1ABC FN42"), to: &iq, sampleRate: rate, baseHz: 300, startTime: 0.5, amplitude: pow(10, -10.0 / 20))
            iq = SlotTestSignal.faded(iq, rate: rate, doppler: 1, delay: 1e-3, rng: &rng)
            let noise = SlotTestSignal.noise(rate: rate, seconds: 7.5, rng: &rng)
            let input = SlotTestSignal.input(zip(iq, noise).map { $0 + $1 }, rate: rate, center: center)
            read += registry.run("ft4", on: input).messages.map(\.text) == ["CQ K1ABC FN42"] ? 1 : 0
        }
        XCTAssertGreaterThanOrEqual(read, 8)
    }

    func testReadsALongBoxOnce() throws {
        let input = try capture([("CQ K1ABC FN42", 0, -8, 0.5), ("K1ABC W9XYZ EN37", 4, -8, 8), ("CQ K1ABC FN42", 0, -8, 15.5)], seconds: 24)
        let found = registry.run("ft4", on: input).messages
        XCTAssertEqual(found.map(\.text), ["CQ K1ABC FN42", "K1ABC W9XYZ EN37", "CQ K1ABC FN42"])
        for (message, start) in zip(found, [0.5, 8, 15.5]) { XCTAssertEqual(message.timeOffset, start, accuracy: 0.02) }
    }

    func testATrialSaysHowItWent() throws {
        func attempt(_ input: DecoderInput) throws -> DecodeTrial {
            guard case let .tried(trial) = registry.attempt("ft4", on: input) else { throw CancellationError() }
            return trial
        }
        func narrow(_ input: DecoderInput) -> DecoderInput { DecoderInput(block: input.block, lowerHz: center - 70, upperHz: center + 170) }
        let good = try attempt(narrow(capture([("CQ K1ABC FN42", 0, -10, 0.5)])))
        XCTAssertEqual(good.verdict, .decoded)
        XCTAssertEqual(try XCTUnwrap(good.snrDB), -10, accuracy: 2)
        XCTAssertLessThan(try XCTUnwrap(good.bitErrorRate), 0.15)
        XCTAssertEqual(try attempt(narrow(capture([]))).verdict, .tooWeak)
    }
}

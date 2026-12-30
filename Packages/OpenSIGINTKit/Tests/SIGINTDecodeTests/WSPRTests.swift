// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore
@testable import SIGINTDecode
import XCTest

final class WSPRCodecTests: XCTestCase {
    func testPackRoundTrip() throws {
        for m in [WSPRCodec.Message(callsign: "K1ABC", locator: "FN42", powerDBm: 37),
                  WSPRCodec.Message(callsign: "G4XYZ", locator: "IO91", powerDBm: 23),
                  WSPRCodec.Message(callsign: "AB1CDE", locator: "AA00", powerDBm: 0),
                  WSPRCodec.Message(callsign: "W1AW", locator: "RR99", powerDBm: 60)] {
            let bits = try WSPRCodec.pack(m)
            XCTAssertEqual(bits.count, 50)
            XCTAssertEqual(WSPRCodec.unpack(bits), m)
        }
        XCTAssertThrowsError(try WSPRCodec.pack(.init(callsign: "K1ABC", locator: "FN42", powerDBm: 35)))
        XCTAssertThrowsError(try WSPRCodec.pack(.init(callsign: "K1ABC", locator: "ZZ42", powerDBm: 30)))
    }

    func testSymbolsCarrySyncAndInterleaverIsAPermutation() throws {
        XCTAssertEqual(WSPRCodec.sync.count, 162)
        XCTAssertEqual(Set(WSPRCodec.interleave).count, 162)
        let symbols = try WSPRCodec.symbols(for: .init(callsign: "K1ABC", locator: "FN42", powerDBm: 37))
        XCTAssertEqual(symbols.count, 162)
        for (i, s) in symbols.enumerated() { XCTAssertEqual(s & 1, Int(WSPRCodec.sync[i])) }
    }

    func testFanoCorrectsNoise() throws {
        let m = WSPRCodec.Message(callsign: "K1ABC", locator: "FN42", powerDBm: 37)
        let message = try WSPRCodec.pack(m)
        let coded = WSPRCodec.convolve(message)
        var rng = LCG(seed: 11)
        var ok = 0
        for _ in 0 ..< 10 {
            let sigma = 0.8
            let llr: [Double] = coded.map { c in
                let y = (c == 0 ? 1.0 : -1.0) + sigma * rng.gaussian()
                return 2 * y / (sigma * sigma)
            }
            if WSPRCodec.fanoDecode(llr) == message { ok += 1 }
        }
        XCTAssertGreaterThanOrEqual(ok, 9)
    }
}

final class WSPRDecoderTests: XCTestCase {
    /// Two minutes at `rate` with WSPR signals and white noise; SNR in
    /// 2500 Hz.
    static func capture(rate: Double, centerHz: Double, signals: [(WSPRCodec.Message, Double, Double)], seed: UInt64) throws -> IQBlock {
        var rng = LCG(seed: seed)
        let duration = 120.0
        let n = Int(duration * rate)
        let sigma = (rate / 2500 / 2).squareRoot()
        var iq = [Float](repeating: 0, count: 2 * n)
        for i in 0 ..< 2 * n { iq[i] = Float(sigma * rng.gaussian()) }
        for (m, rf, snr) in signals {
            let w = WSPRModulator.waveform(symbols: try WSPRCodec.symbols(for: m), baseHz: rf - centerHz, sampleRate: rate,
                                           amplitude: pow(10, snr / 20), startTime: 1, duration: duration, phase: rng.next() * 6)
            for i in 0 ..< 2 * n { iq[i] += w[i] }
        }
        return IQBlock(samples: iq, sampleRate: rate, centerFrequency: centerHz, startIndex: 0)
    }

    func testDecodesTwoBeaconsThroughTheRegistry() throws {
        let dial = 14.0956e6
        let a = WSPRCodec.Message(callsign: "K1ABC", locator: "FN42", powerDBm: 37)
        let b = WSPRCodec.Message(callsign: "G4XYZ", locator: "IO91", powerDBm: 23)
        let block = try Self.capture(rate: 1_500, centerHz: dial + 1500,
                                     signals: [(a, dial + 1450.3, -20), (b, dial + 1530.7, -24)], seed: 2)
        let registry = DecoderRegistry(decoders: [WSPRDecoder()])
        let start = Date()
        let messages = registry.run("wspr", on: DecoderInput(block: block, lowerHz: dial + 1400, upperHz: dial + 1600)).messages
        print("WSPR decode took \(Date().timeIntervalSince(start)) s:", messages.map { "\($0.text) \($0.frequencyHz - dial) Hz t=\($0.timeOffset) snr=\($0.snrDB ?? 0)" })
        XCTAssertEqual(Set(messages.map(\.text)), ["K1ABC FN42 37", "G4XYZ IO91 23"])
        if let k = messages.first(where: { $0.text == "K1ABC FN42 37" }) {
            XCTAssertEqual(k.frequencyHz, dial + 1450.3, accuracy: 0.4)
            XCTAssertEqual(k.timeOffset, 1, accuracy: 0.35)
            XCTAssertEqual(k.snrDB ?? 99, -20, accuracy: 3)
        }
    }

    func testNoiseAloneDecodesNothing() throws {
        let block = try Self.capture(rate: 375, centerHz: 7.0401e6, signals: [], seed: 5)
        let registry = DecoderRegistry(decoders: [WSPRDecoder()])
        XCTAssertEqual(registry.run("wspr", on: DecoderInput(block: block, lowerHz: 7.04e6, upperHz: 7.0402e6)).messages, [])
    }

    /// Every seed decodes at -26 dB in 2500 Hz. When written, all 5 seeds
    /// decoded down to -28 dB with no frequency drift.
    func testSensitivity() throws {
        let m = WSPRCodec.Message(callsign: "K1ABC", locator: "FN42", powerDBm: 37)
        for seed in 1 ... 5 as ClosedRange<UInt64> {
            let block = try Self.capture(rate: 375, centerHz: 7.0401e6, signals: [(m, 7.0401e6 + 20, -26)], seed: seed)
            let input = DecoderInput(block: block, lowerHz: 7.0401e6 - 60, upperHz: 7.0401e6 + 60)
            XCTAssertEqual(DecoderRegistry(decoders: [WSPRDecoder()]).run("wspr", on: input).messages.map(\.text), [m.text], "seed \(seed)")
        }
    }
}

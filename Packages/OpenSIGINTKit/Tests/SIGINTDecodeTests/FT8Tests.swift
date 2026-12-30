// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore
@testable import SIGINTDecode
import XCTest

final class FT8CodecTests: XCTestCase {
    func bits(_ s: String) -> [UInt8] { s.map { $0 == "1" ? 1 : 0 } }

    /// The generator matrix and the parity checks come from different
    /// tables; every encoded word must satisfy every check.
    func testGeneratorAndChecksAgree() throws {
        var rng = SystemRandomNumberGenerator()
        for _ in 0 ..< 20 {
            let message = (0 ..< 77).map { _ in UInt8.random(in: 0 ... 1, using: &rng) }
            let codeword = FT8Codec.ldpcEncode(message + FT8Codec.crc(message))
            XCTAssertEqual(codeword.count, 174)
            XCTAssertEqual(FT8Codec.failedChecks(codeword), 0)
        }
        // Each bit takes part in exactly three checks (column weight 3).
        XCTAssertTrue(FT8Codec.bitChecks.allSatisfy { $0.count == 3 })
    }

    func testCRCDetectsErrors() {
        let message = try! FT8Message.pack("CQ K1ABC FN42")
        var payload = message + FT8Codec.crc(message)
        XCTAssertEqual(FT8Codec.checkCRC(payload), message)
        payload[10] ^= 1
        XCTAssertNil(FT8Codec.checkCRC(payload))
    }

    func testToneLayout() throws {
        let tones = FT8Codec.tones(for: try FT8Message.pack("CQ K1ABC FN42"))
        XCTAssertEqual(tones.count, 79)
        XCTAssertEqual(Array(tones[0 ..< 7]), FT8Codec.costas)
        XCTAssertEqual(Array(tones[36 ..< 43]), FT8Codec.costas)
        XCTAssertEqual(Array(tones[72 ..< 79]), FT8Codec.costas)
        XCTAssertTrue(tones.allSatisfy { (0 ... 7).contains($0) })
    }

    func testMessageRoundTrips() throws {
        let messages = ["CQ K1ABC FN42", "K1ABC W9XYZ -11", "W9XYZ K1ABC R-09", "K1ABC W9XYZ RRR", "W9XYZ K1ABC RR73",
                        "K1ABC W9XYZ 73", "CQ DX K1ABC FN42", "CQ 145 W9XYZ EN37", "QRZ W9XYZ EN37", "K1ABC/R W9XYZ EN37",
                        "G4ABC/P PA9XYZ JO22", "K1ABC W9XYZ", "TNX BOB 73 GL", "HELLO WORLD", "3DA0XYZ K1ABC +05", "CQ K1A FN42"]
        for m in messages {
            let packed = try FT8Message.pack(m)
            XCTAssertEqual(packed.count, 77, m)
            XCTAssertEqual(FT8Message.unpack(packed)?.text, m, m)
        }
        XCTAssertEqual(FT8Message.unpack(try FT8Message.pack("CQ K1ABC FN42"))?.i3, 1)
        XCTAssertEqual(FT8Message.unpack(try FT8Message.pack("TNX BOB 73 GL"))?.i3, 0)
        XCTAssertEqual(FT8Message.unpack(try FT8Message.pack("G4ABC/P PA9XYZ JO22"))?.i3, 2)
        XCTAssertThrowsError(try FT8Message.pack("THIS TEXT IS FAR TOO LONG"))
    }

    /// Belief propagation corrects noisy bits.
    func testLDPCCorrectsNoise() throws {
        let message = try FT8Message.pack("K1ABC W9XYZ -11")
        let codeword = FT8Codec.ldpcEncode(message + FT8Codec.crc(message))
        var rng = LCG(seed: 7)
        var corrected = 0
        for _ in 0 ..< 20 {
            // BPSK over AWGN at Es/N0 = 2.5 dB (about 5 dB Eb/N0 at rate
            // 91/174), which leaves several hard-decision errors.
            let sigma = 0.75
            var llr = [Double](repeating: 0, count: codeword.count)
            for i in 0 ..< llr.count {
                let y = (codeword[i] == 0 ? 1.0 : -1.0) + sigma * rng.gaussian()
                llr[i] = 2 * y / (sigma * sigma)
            }
            let (out, failed) = FT8Codec.ldpcDecode(llr)
            if failed == 0 && out == codeword { corrected += 1 }
        }
        XCTAssertGreaterThanOrEqual(corrected, 15)
    }
}

struct LCG {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> Double {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Double(state >> 11) / Double(1 << 53)
    }
    mutating func gaussian() -> Double {
        let u1 = max(next(), 1e-12), u2 = next()
        return (-2 * log(u1)).squareRoot() * cos(2 * Double.pi * u2)
    }
}

enum FT8TestSignal {
    /// A 15 s capture at `rate` around `centerHz` with FT8 transmissions
    /// and white noise. SNR is in 2500 Hz, the FT8 convention.
    static func capture(rate: Double, centerHz: Double, signals: [(String, Double, Double, Double)], seed: UInt64 = 1) throws -> IQBlock {
        var rng = LCG(seed: seed)
        let duration = 15.0
        let n = Int(duration * rate)
        // Complex noise with total power `rate` / 2500 per 2500 Hz -> unit
        // power density: sigma^2 per component so noise in 2500 Hz is 1.
        let sigma = (rate / 2500 / 2).squareRoot()
        var iq = [Float](repeating: 0, count: 2 * n)
        for i in 0 ..< 2 * n { iq[i] = Float(sigma * rng.gaussian()) }
        for (text, rfHz, snrDB, start) in signals {
            let tones = FT8Codec.tones(for: try FT8Message.pack(text))
            let amplitude = pow(10, snrDB / 20)
            let w = FT8Modulator.waveform(tones: tones, baseHz: rfHz - centerHz, sampleRate: rate, amplitude: amplitude,
                                          startTime: start, duration: duration, phase: Double(rng.next()) * 6)
            for i in 0 ..< 2 * n { iq[i] += w[i] }
        }
        return IQBlock(samples: iq, sampleRate: rate, centerFrequency: centerHz, startIndex: 0)
    }
}

final class FT8DecoderTests: XCTestCase {
    func capture(rate: Double, centerHz: Double, signals: [(String, Double, Double, Double)], seed: UInt64 = 1) throws -> IQBlock {
        try FT8TestSignal.capture(rate: rate, centerHz: centerHz, signals: signals, seed: seed)
    }

    func testDecodesSeveralSignalsThroughTheRegistry() throws {
        let dial = 14.074e6
        let block = try capture(rate: 12_000, centerHz: dial + 1500, signals: [
            ("CQ K1ABC FN42", dial + 600, -5, 0.5),
            ("K1ABC W9XYZ -11", dial + 1234, -12, 0.7),
            ("TNX BOB 73 GL", dial + 2210, -15, 0.3),
        ])
        let registry = DecoderRegistry(decoders: [FT8Decoder()])
        let input = DecoderInput(block: block, lowerHz: dial + 100, upperHz: dial + 3000)
        let start = Date()
        let messages = registry.run("ft8", on: input).messages
        print("FT8 decode took \(Date().timeIntervalSince(start)) s:", messages.map { "\($0.text) \($0.frequencyHz - dial) Hz t=\($0.timeOffset) snr=\($0.snrDB ?? 0)" })
        let texts = Set(messages.map(\.text))
        XCTAssertEqual(texts, ["CQ K1ABC FN42", "K1ABC W9XYZ -11", "TNX BOB 73 GL"])
        if let cq = messages.first(where: { $0.text == "CQ K1ABC FN42" }) {
            XCTAssertEqual(cq.frequencyHz, dial + 600, accuracy: 3.2)
            XCTAssertEqual(cq.timeOffset, 0.5, accuracy: 0.09)
            XCTAssertEqual(cq.snrDB ?? 99, -5, accuracy: 3)
            XCTAssertEqual(cq.fields["grid"], "FN42")
        }
    }

    func testNoiseAloneDecodesNothing() throws {
        let block = try capture(rate: 6_400, centerHz: 7.0755e6, signals: [], seed: 3)
        let registry = DecoderRegistry(decoders: [FT8Decoder()])
        let input = DecoderInput(block: block, lowerHz: 7.074e6 + 200, upperHz: 7.074e6 + 2800)
        XCTAssertEqual(registry.run("ft8", on: input).messages, [])
    }
}

/// Sensitivity: every seed decodes at -17 dB (SNR in 2500 Hz). Measured
/// when written: 5 of 5 at -18 dB, 2 of 5 at -19 dB, none at -20 dB
/// (WSJT-X reaches about -21 dB with its extra decoding passes).
final class FT8SensitivityTests: XCTestCase {
    func testDecodesAtMinus17dB() throws {
        for seed in 1 ... 5 as ClosedRange<UInt64> {
            let block = try FT8TestSignal.capture(rate: 6_400, centerHz: 7.0755e6,
                                                  signals: [("CQ K1ABC FN42", 7.0755e6 + 100, -17, 0.5)], seed: seed)
            let registry = DecoderRegistry(decoders: [FT8Decoder()])
            let input = DecoderInput(block: block, lowerHz: 7.0755e6 - 500, upperHz: 7.0755e6 + 500)
            XCTAssertEqual(registry.run("ft8", on: input).messages.map(\.text), ["CQ K1ABC FN42"], "seed \(seed)")
        }
    }
}

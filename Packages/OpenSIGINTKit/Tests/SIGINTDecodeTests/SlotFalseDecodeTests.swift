// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore
@testable import SIGINTDecode
import XCTest

/// FT4 must read nothing from noise and from signals of other kinds.
final class SlotFalseDecodeTests: XCTestCase {
    static let center = 14.0815e6, rate = 6_000.0, seconds = 8.0

    /// Strong signals of other kinds, 8 s each, several across the band.
    static let others: [(name: String, add: @Sendable (inout [Float], Double, Double, inout LCG) -> Void)] = [
        ("FT8", { iq, hz, a, rng in
            let bits = (0 ..< 77).map { _ in UInt8(rng.next() < 0.5 ? 0 : 1) }
            let w = FT8Modulator.waveform(tones: FT8Codec.tones(for: bits), baseHz: hz, sampleRate: rate, amplitude: a, startTime: -rng.next() * 4,
                                          duration: seconds)
            for i in 0 ..< min(iq.count, w.count) { iq[i] += w[i] }
        }),
        ("RTTY", { iq, hz, a, _ in
            let format = RTTYFormat()
            let e = RTTYModulator.elements(format.code.codes("RYRYRY CQ CQ DE K1ABC K1ABC UR 599 001 TU QRZ?"), format: format, idle: { _ in 0 })
            RTTYModulator.add(e, to: &iq, sampleRate: rate, markOffsetHz: hz, format: format, startTime: 0) { _, _ in a }
        }),
        ("PSK31", { iq, hz, a, _ in
            PSK31Modulator.add("CQ CQ DE K1ABC K1ABC THE QUICK BROWN FOX", to: &iq, sampleRate: rate, offsetHz: hz, startTime: 0) { _ in a }
        }),
        ("MFSK16", { iq, hz, a, _ in
            MFSK16Modulator.add("CQ CQ de K1ABC the quick brown fox jumps over it", to: &iq, sampleRate: rate, lowestToneHz: hz, startTime: 0) { _ in a }
        }),
        ("Morse", { iq, hz, a, rng in
            let keying = CWModulator.Keying()
            let marks = CWModulator.marks("CQ CQ DE K1ABC K1ABC PSE K", keying: keying, spread: { 0 })
            CWModulator.add(marks, to: &iq, sampleRate: rate, offsetHz: hz, amplitude: a, startTime: rng.next(), edge: keying.edge)
        }),
        ("carrier", { iq, hz, a, rng in
            let drift = 3 * rng.gaussian()
            for i in 0 ..< iq.count / 2 {
                let t = Double(i) / rate, p = 2 * Double.pi * (hz + drift * t / 2) * t
                iq[2 * i] += Float(a * cos(p))
                iq[2 * i + 1] += Float(a * sin(p))
            }
        }),
        ("voice-like", { iq, hz, a, rng in
            // A buzz with a wandering pitch, shaped in syllables.
            var phase = [Double](repeating: 0, count: 12), gains = phase, pitch = 120.0
            for i in 0 ..< iq.count / 2 {
                if i % 960 == 0 {
                    pitch = 90 + 80 * rng.next()
                    for h in gains.indices { gains[h] = rng.next() * rng.next() }
                }
                let syllable = pow(sin(Double.pi * 4 * Double(i) / rate), 2)
                for h in gains.indices {
                    phase[h] += 2 * Double.pi * (hz - 600 + pitch * Double(h + 1)) / rate
                    iq[2 * i] += Float(a * syllable * gains[h] * cos(phase[h]))
                    iq[2 * i + 1] += Float(a * syllable * gains[h] * sin(phase[h]))
                }
            }
        }),
        ("clicks", { iq, _, a, rng in
            for _ in 0 ..< 60 {
                let at = Int(rng.next() * Double(iq.count / 2 - 8))
                for k in 0 ..< 6 { iq[2 * (at + k)] += Float(30 * a * rng.gaussian()) }
            }
        }),
    ]

    /// Texts read from one capture of a kind; nil for noise alone.
    static func read(_ kind: Int?, seed: UInt64) -> [String] {
        var rng = LCG(seed: seed &* 7_919 &+ UInt64(kind ?? 99))
        var iq = SlotTestSignal.noise(rate: rate, seconds: seconds, rng: &rng)
        if let kind {
            for n in 0 ..< 3 { others[kind].add(&iq, -1_100 + 900 * Double(n) + 200 * rng.next(), pow(10, (-5 + 25 * rng.next()) / 20), &rng) }
        }
        return DecoderRegistry(decoders: [FT4Decoder()]).run("ft4", on: SlotTestSignal.input(iq, rate: rate, center: center)).messages
            .map { "\($0.text) (\(String(format: "%.1f", $0.snrDB ?? 0)) dB)" }
    }

    /// Measured when written: see Docs/decoders.md.
    func testNothingIsReadFromOtherSignals() {
        let runs = ProcessInfo.processInfo.environment["FALSE_DECODE_RUNS"].flatMap(Int.init) ?? 2
        let kinds = [nil] + Self.others.indices.map { Optional($0) }
        let results = RTTYDecoderTests.together(kinds.count * runs) { i in Self.read(kinds[i % kinds.count], seed: UInt64(i / kinds.count + 1)) }
        for (k, kind) in kinds.enumerated() {
            let texts = stride(from: k, to: results.count, by: kinds.count).flatMap { results[$0] }
            XCTAssertEqual(texts, [], kind.map { Self.others[$0].name } ?? "noise")
        }
    }
}

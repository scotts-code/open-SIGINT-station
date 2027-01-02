// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// A P25 Phase 1 voice call as complex baseband (C4FM), to make test
/// signals. The voice fields hold filler bits. open-SIGINT-station never
/// transmits.
enum P25Modulator {
    /// The bits of a call: header, `superframes` of two voice frames, terminator.
    static func bits(nac: UInt16, call: P25Codec.Call, protection: P25Codec.Protection, superframes: Int, header: Bool = true) -> [UInt8] {
        var filler: UInt32 = 0x1234_5678
        func voice(_ count: Int) -> [UInt8] {
            (0 ..< count).map { _ in
                filler = filler &* 1_664_525 &+ 1_013_904_223
                return UInt8(filler >> 31)
            }
        }
        let key = [UInt8(protection.key >> 8), UInt8(protection.key & 0xFF)]
        var out: [UInt8] = []
        if header {
            var group = 0
            if case let .group(number) = call.target { group = number }
            let content = protection.startingValue + [0, protection.cipher] + key + [UInt8(group >> 8), UInt8(group & 0xFF)]
            let words = P25ReedSolomon.encode(P25Codec.words(content), check: 16)
            out += frame(nac, .header, words.flatMap(P25Codec.golay) + [UInt8](repeating: 0, count: 10))
        }
        for _ in 0 ..< superframes {
            for (unit, words) in [(P25Codec.Unit.voice1, P25ReedSolomon.encode(P25Codec.words(call.linkControl), check: 12)),
                                  (.voice2, P25ReedSolomon.encode(P25Codec.words(protection.startingValue + [protection.cipher] + key), check: 8))] {
                var body = voice(288)
                for group in 0 ..< 6 { body += words[4 * group ..< 4 * group + 4].flatMap(P25Codec.hamming) + voice(144) }
                body += voice(32 + 144)  // low-speed data and the last voice frame
                out += frame(nac, unit, body)
            }
        }
        return out + frame(nac, .terminator, [UInt8](repeating: 0, count: 28))
    }

    static func frame(_ nac: UInt16, _ unit: P25Codec.Unit, _ body: [UInt8]) -> [UInt8] {
        P25Codec.withStatus(P25Codec.sync + BitField.bits(P25Codec.identifier(nac: nac, unit: unit), count: 64) + body)
    }

    private static let pulse = FourLevelModulator.pulse(edge: 0.6) { f in
        FourLevelModulator.raisedCosine(f) * Double.pi * f / sin(Double.pi * f)
    }

    static func waveform(bits: [UInt8], offsetHz: Double = 0, sampleRate: Double, amplitude: Double = 1, startTime: Double = 0,
                         duration: Double) -> [Float] {
        FourLevelModulator.waveform(bits: bits, pulse: pulse, stepHz: 600, offsetHz: offsetHz, sampleRate: sampleRate, amplitude: amplitude,
                                    startTime: startTime, duration: duration)
    }
}

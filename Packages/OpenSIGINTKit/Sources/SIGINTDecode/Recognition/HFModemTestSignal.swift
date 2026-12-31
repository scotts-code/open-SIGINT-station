// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// ALE and serial tone waveforms with random contents, as complex baseband
/// of amplitude 1, for test signals. They carry no real message or address:
/// only what the recognizers look for is as in the standards.
public enum HFModemTestSignal {
    /// Tones from the center, phase continuous.
    public static func fsk(_ tones: [Int], spacing: Double, lowest: Double, baud: Double, rate: Double) -> [Float] {
        let n = Int(Double(tones.count) / baud * rate)
        var out = [Float](repeating: 0, count: 2 * n), phase = 0.3
        for i in 0 ..< n {
            let tone = tones[min(tones.count - 1, Int(Double(i) / rate * baud))]
            phase += 2 * Double.pi * (lowest + spacing * Double(tone)) / rate
            out[2 * i] = Float(cos(phase))
            out[2 * i + 1] = Float(sin(phase))
        }
        return out
    }

    /// ALE words with random contents: 49 bits, three times, three bits a
    /// tone. The lowest tone is 875 Hz under the center plus `offset`.
    public static func ale(words: Int, rate: Double, offset: Double = 0, repeats: Bool = true, rng: inout some RandomNumberGenerator) -> [Float] {
        var bits: [UInt8] = []
        for _ in 0 ..< words {
            let word = (0 ..< 49).map { _ in UInt8(Bool.random(using: &rng) ? 1 : 0) }
            for _ in 0 ..< 3 { bits += repeats ? word : (0 ..< 49).map { _ in UInt8(Bool.random(using: &rng) ? 1 : 0) } }
        }
        return ale(bits: bits, rate: rate, offset: offset)
    }

    /// A readable ALE transmission between made-up stations: a call when
    /// `to` is given, a sounding otherwise, sent `times` times over.
    public static func ale(to: String? = nil, from: String, times: Int = 2, rate: Double, offset: Double = 0) -> [Float] {
        var words: [ALEWord] = []
        for _ in 0 ..< times {
            if let to { words += address(.to, to) }
        }
        for _ in 0 ..< (to == nil ? times : 1) { words += address(.thisIs, from) }
        return ale(words, rate: rate, offset: offset)
    }

    static func ale(_ words: [ALEWord], rate: Double, offset: Double = 0) -> [Float] {
        ale(bits: words.flatMap { $0.bits + $0.bits + $0.bits }, rate: rate, offset: offset)
    }

    /// An address as words: its kind, then data and rep in turn.
    static func address(_ kind: ALEWord.Kind, _ text: String) -> [ALEWord] {
        var characters = Array(text.utf8)
        while characters.count % 3 != 0 { characters.append(64) }
        return stride(from: 0, to: characters.count, by: 3).map { i in
            ALEWord(kind: i == 0 ? kind : i % 6 == 3 ? .data : .rep, characters: Array(characters[i ..< i + 3]))
        }
    }

    private static func ale(bits: [UInt8], rate: Double, offset: Double) -> [Float] {
        var tones: [Int] = []
        for i in stride(from: 0, to: bits.count, by: 3) {
            let value = bits[i] << 2 | bits[i + 1] << 1 | bits[i + 2]
            tones.append(ALERecognizer.toneBits.firstIndex(of: value)!)
        }
        return fsk(tones, spacing: 250, lowest: offset - 875, baud: 125, rate: rate)
    }

    /// 8-PSK with root raised cosine pulses (roll-off 0.35).
    public static func psk(_ symbols: [UInt8], rate: Double, offset: Double = 0, baud: Double = 2_400) -> [Float] {
        let n = Int(Double(symbols.count) / baud * rate), a = 0.35
        func pulse(_ t: Double) -> Double {
            if abs(t) < 1e-9 { return 1 - a + 4 * a / Double.pi }
            if abs(abs(t) - 1 / (4 * a)) < 1e-6 {
                return a / 2.0.squareRoot() * ((1 + 2 / Double.pi) * sin(Double.pi / (4 * a)) + (1 - 2 / Double.pi) * cos(Double.pi / (4 * a)))
            }
            return (sin(Double.pi * t * (1 - a)) + 4 * a * t * cos(Double.pi * t * (1 + a))) / (Double.pi * t * (1 - pow(4 * a * t, 2)))
        }
        var out = [Float](repeating: 0, count: 2 * n)
        for i in 0 ..< n {
            let at = Double(i) / rate * baud
            var re = 0.0, im = 0.0
            for k in max(0, Int(at) - 5) ... min(symbols.count - 1, Int(at) + 6) where k >= 0 && k < symbols.count {
                let p = pulse(at - Double(k)), angle = Double.pi / 4 * Double(symbols[k])
                re += p * cos(angle)
                im += p * sin(angle)
            }
            let turn = 2 * Double.pi * offset * Double(i) / rate
            out[2 * i] = Float(re * cos(turn) - im * sin(turn))
            out[2 * i + 1] = Float(re * sin(turn) + im * cos(turn))
        }
        return out
    }

    public enum Speed: Sendable { case fast, slow, slowest }

    /// A serial tone transmission with random data. `segments` of preamble
    /// (3 for short interleaving), then `seconds` of data.
    public static func serialTone(_ speed: Speed, segments: Int = 3, seconds: Double, rng: inout some RandomNumberGenerator) -> [UInt8] {
        var symbols: [UInt8] = []
        for left in (0 ..< segments).reversed() {
            let count = [left >> 4 & 3, left >> 2 & 3, left & 3].map { [4, 6, 5, 7][$0] }
            for s in [0, 1, 3, 0, 1, 3, 1, 2, 0, 6, 4] + count + [0] { symbols += SerialTone.spread(s) }
        }
        let n = Int(seconds * 2_400)
        func random(_ below: UInt8) -> UInt8 { UInt8.random(in: 0 ..< below, using: &rng) }
        var data: [UInt8] = []
        while data.count < n {
            switch speed {
            case .fast: data += (0 ..< 32).map { _ in random(8) } + [UInt8](repeating: 0, count: 16)
            case .slow: data += (0 ..< 20).map { _ in 4 * random(2) } + [UInt8](repeating: 0, count: 20)
            case .slowest:
                let walsh = SerialTone.spreading[Int(random(4))]
                data += (0 ..< 32).map { walsh[$0 % 4] }
            }
        }
        for (i, s) in data.prefix(n).enumerated() { symbols.append((s + SerialTone.dataScrambler[i % 160]) % 8) }
        return symbols
    }
}

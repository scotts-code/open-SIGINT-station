// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// The layers of a System Fusion (C4FM) signal that carry call signs, from
/// Yaesu's published "Amateur Radio Digital Standards" (1V01). Voice is skipped.
enum FusionCodec {
    static let sync = BitField.bits(0xD4_71C9_634D, count: 40)
    /// Symbols in a frame of 100 ms, and before its payload.
    static let frameSymbols = 480, payloadStart = 120

    // MARK: Shared coding

    /// x^16 + x^12 + x^5 + 1 from 0, sent inverted.
    static func crc(_ bits: some Sequence<UInt8>) -> UInt16 {
        var value: UInt16 = 0
        for bit in bits { value = (value >> 15 ^ UInt16(bit)) == 1 ? value << 1 ^ 0x1021 : value << 1 }
        return ~value
    }

    static func withCRC(_ bits: [UInt8]) -> [UInt8] { bits + BitField.bits(UInt64(crc(bits)), count: 16) }

    /// The bits before their CRC, if it holds.
    static func checked(_ bits: some Collection<UInt8>, count: Int) -> [UInt8]? {
        let data = Array(bits.prefix(count))
        return UInt64(crc(data)) == BitField.value(bits.dropFirst(count).prefix(16)) ? data : nil
    }

    /// Rate 1/2, constraint length 5: 1 + D^3 + D^4 and 1 + D + D^2 + D^4. Four 0 bits end it.
    static func convolve(_ bits: [UInt8]) -> [UInt8] {
        var state: UInt8 = 0
        return (bits + [0, 0, 0, 0]).flatMap { bit in
            let all = bit << 4 | state
            state = all >> 1
            return output(all)
        }
    }

    /// The register holds the newest bit highest.
    private static func output(_ register: UInt8) -> [UInt8] {
        [UInt8((register & 0b10011).nonzeroBitCount & 1), UInt8((register & 0b11101).nonzeroBitCount & 1)]
    }

    private static let signs: [(Float, Float)] = (0 ..< 32).map { register in
        let bits = output(UInt8(register))
        return (bits[0] == 1 ? 1 : -1, bits[1] == 1 ? 1 : -1)
    }

    /// Soft-decision Viterbi for `convolve`, without the four end bits.
    static func viterbi(_ coded: [Float]) -> [UInt8] {
        let steps = coded.count / 2
        var metric = [Float](repeating: -1e9, count: 16)
        metric[0] = 0
        var from = [UInt8](repeating: 0, count: 16 * steps)
        for t in 0 ..< steps {
            var next = [Float](repeating: -1e9, count: 16)
            for register in 0 ..< 32 {
                let value = metric[register & 15] + signs[register].0 * coded[2 * t] + signs[register].1 * coded[2 * t + 1]
                if value > next[register >> 1] {
                    next[register >> 1] = value
                    from[16 * t + register >> 1] = UInt8(register & 15)
                }
            }
            metric = next
        }
        var out = [UInt8](repeating: 0, count: steps)
        var state = 0
        for t in stride(from: steps - 1, through: 0, by: -1) {
            out[t] = UInt8(state >> 3)
            state = Int(from[16 * t + state])
        }
        return Array(out.dropLast(4))
    }

    /// Symbols are written down `rows` columns-first and sent row by row:
    /// the place on the air of symbol `i`.
    private static func place(_ i: Int, rows: Int, columns: Int) -> Int { i % rows * columns + i / rows }

    static func interleave(_ bits: [UInt8], rows: Int, columns: Int) -> [UInt8] {
        var out = bits
        for i in 0 ..< rows * columns {
            let to = place(i, rows: rows, columns: columns)
            out[2 * to] = bits[2 * i]
            out[2 * to + 1] = bits[2 * i + 1]
        }
        return out
    }

    static func deinterleave(_ soft: [Float], rows: Int, columns: Int) -> [Float] {
        (0 ..< rows * columns).flatMap { i in
            let at = place(i, rows: rows, columns: columns)
            return [soft[2 * at], soft[2 * at + 1]]
        }
    }

    /// The whitening sequence, PN9 (x^9 + x^5 + 1).
    static let whitening: [UInt8] = {
        var register: [UInt8] = [1, 0, 0, 1, 0, 0, 1, 1, 1]
        return (0 ..< 160).map { _ in
            let bit = register[0]
            register = register.dropFirst() + [bit ^ register[4]]
            return bit
        }
    }()

    // MARK: Frame information

    /// What each frame says about itself (the FICH).
    struct FrameInfo: Equatable {
        enum Part: UInt8 {
            case header, communication, terminator, test
        }

        enum Mode: UInt8 {
            case voiceAndData1, data, voiceAndData2, fullVoice
        }

        var part: Part
        /// 0: everyone; 1: by radio ID; 3: one station.
        var call: UInt8
        var number: UInt8
        var last: UInt8
        var mode: Mode

        init(part: Part, call: UInt8 = 0, number: UInt8 = 0, last: UInt8 = 7, mode: Mode = .voiceAndData2) {
            self.part = part
            self.call = call
            self.number = number
            self.last = last
            self.mode = mode
        }

        init?(soft: [Float]) {
            let bits = viterbi(deinterleave(soft, rows: 5, columns: 20))
            var data: [UInt8] = []
            for i in 0 ..< 4 {
                guard let (word, _) = GolayC75.decode(UInt32(BitField.value(bits[24 * i ..< 24 * i + 24]))) else { return nil }
                data += BitField.bits(UInt64(word), count: 12)
            }
            guard let checked = checked(data, count: 32) else { return nil }
            let value = UInt32(BitField.value(checked))
            guard let part = Part(rawValue: UInt8(value >> 30)), let mode = Mode(rawValue: UInt8(value >> 8 & 3)) else { return nil }
            self.init(part: part, call: UInt8(value >> 26 & 3), number: UInt8(value >> 19 & 7), last: UInt8(value >> 16 & 7), mode: mode)
        }

        var coded: [UInt8] {
            var value = UInt64(part.rawValue) << 30 | UInt64(call) << 26 | UInt64(number) << 19
            value |= UInt64(last) << 16 | UInt64(mode.rawValue) << 8
            let data = withCRC(BitField.bits(value, count: 32))
            let words = (0 ..< 4).flatMap { i in
                BitField.bits(UInt64(GolayC75.encode(UInt32(BitField.value(data[12 * i ..< 12 * i + 12])))), count: 24)
            }
            return interleave(convolve(words), rows: 5, columns: 20)
        }
    }

    // MARK: Data channel

    /// A data channel block of 10 or 20 bytes, from the soft bits of its
    /// five parts put together. nil when the CRC fails.
    static func readBlock(_ soft: [Float]) -> [UInt8]? {
        let rows = soft.count / 40
        let bits = viterbi(deinterleave(soft, rows: rows, columns: 20))
        guard let data = checked(bits, count: bits.count - 16) else { return nil }
        return BitField.bytes(zip(data, whitening).map { $0 ^ $1 })
    }

    static func codeBlock(_ bytes: [UInt8]) -> [UInt8] {
        let bits = zip(bytes.flatMap { BitField.bits(UInt64($0), count: 8) }, whitening).map { $0 ^ $1 }
        let coded = convolve(withCRC(bits))
        return interleave(coded, rows: coded.count / 40, columns: 20)
    }

    /// Where the parts of data channel `channel` (0 or 1) stand in the
    /// payload's bits. Frames with voice have one channel.
    static func parts(_ info: FrameInfo, channel: Int = 0) -> [Range<Int>] {
        let bits = info.part == .communication && info.mode == .voiceAndData2 ? 40 : 72
        return (0 ..< 5).map { 144 * $0 + 72 * channel ..< 144 * $0 + 72 * channel + bits }
    }

    /// Ten characters as sent, without the spaces after them. nil when
    /// they are not text or there are none.
    static func name(_ bytes: some Collection<UInt8>) -> String? {
        guard bytes.allSatisfy({ (0x20 ... 0x7E).contains($0) }) else { return nil }
        let text = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? nil : text
    }
}

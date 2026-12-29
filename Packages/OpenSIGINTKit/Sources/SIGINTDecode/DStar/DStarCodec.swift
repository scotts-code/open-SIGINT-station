// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// The bit-level parts of D-STAR's digital voice (DV) mode, from the
/// published standard ("Technical Requirements for Wireless System of
/// D-STAR", Japan Amateur Radio League): the radio header with its CRC,
/// convolutional code, interleaver and scrambler, and the slow data sent
/// between voice frames. The voice itself is not decoded.
///
/// Bytes go on the air least significant bit first.
public enum DStarCodec {
    public static let symbolRate = 4_800.0
    /// Bits of the coded radio header.
    static let headerBits = 660
    static let headerBytes = 41
    /// One DV frame: 72 bits of voice, then 24 bits of data, 20 ms.
    static let voiceBits = 72
    static let dataBits = 24
    static let frameBits = voiceBits + dataBits
    /// Every 21st frame's data field carries the sync pattern instead.
    static let framesPerSuperframe = 21
    static let superframeBits = framesPerSuperframe * frameBits

    /// The end of the bit sync (alternating bits) and the frame sync that
    /// comes just before the header.
    static let headerSync: [UInt8] = bits("101010101010101010101010" + "111011001010000")
    /// The data field of each superframe's first frame.
    static let dataSync: [UInt8] = bits("101010101011010001101000")
    /// Sent once when the transmission ends.
    static let endPattern: [UInt8] = bits("10101010101010101010101010101010" + "0001001101011110")

    static func bits(_ text: String) -> [UInt8] { text.map { $0 == "1" ? 1 : 0 } }

    // MARK: Building blocks

    /// The scrambler sequence x^7 + x^4 + 1, started with all ones.
    static func scrambler(count: Int) -> [UInt8] {
        var state = [UInt8](repeating: 1, count: 7)
        return (0 ..< count).map { _ in
            let bit = state[6] ^ state[3]
            state.removeLast()
            state.insert(bit, at: 0)
            return bit
        }
    }

    static let headerScrambler = scrambler(count: headerBits)
    static let dataScrambler = scrambler(count: dataBits)

    /// Where each transmitted header bit goes in the coded header: the
    /// block is written in rows of 24 and sent column by column.
    static let interleaver: [Int] = {
        var order: [Int] = []
        order.reserveCapacity(headerBits)
        for column in 0 ..< 24 {
            var k = column
            while k < headerBits {
                order.append(k)
                k += 24
            }
        }
        return order
    }()

    /// CRC-CCITT, least significant bit first, over the header's first 39 bytes.
    static func crc(_ bytes: some Sequence<UInt8>) -> UInt16 {
        var value: UInt16 = 0xFFFF
        for byte in bytes {
            value ^= UInt16(byte)
            for _ in 0 ..< 8 { value = value & 1 == 1 ? (value >> 1) ^ 0x8408 : value >> 1 }
        }
        return ~value
    }

    static func unpack(_ bytes: [UInt8]) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(8 * bytes.count)
        for byte in bytes {
            for i: UInt8 in 0 ..< 8 { out.append((byte >> i) & 1) }
        }
        return out
    }

    static func pack(_ bits: ArraySlice<UInt8>) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: bits.count / 8)
        for (i, bit) in bits.enumerated() where i / 8 < out.count { out[i / 8] |= bit << UInt8(i % 8) }
        return out
    }

    // MARK: Header

    /// Rate 1/2, constraint length 3: outputs 1 + D + D^2 and 1 + D^2.
    static func convolve(_ bits: [UInt8]) -> [UInt8] {
        var a: UInt8 = 0, b: UInt8 = 0
        var out: [UInt8] = []
        out.reserveCapacity(2 * bits.count)
        for bit in bits {
            out.append(bit ^ a ^ b)
            out.append(bit ^ b)
            b = a
            a = bit
        }
        return out
    }

    /// The 660 bits sent for a header.
    static func encodeHeader(_ header: DStarHeader) -> [UInt8] {
        let coded = convolve(unpack(header.bytes) + [0, 0])
        return zip(interleaver, headerScrambler).map { index, s in coded[index] ^ s }
    }

    /// Decodes 660 soft bits (positive for a 1, about +/-1 when clean).
    /// Returns nil unless the CRC holds. `corrected` is the share of the
    /// 660 received bits that the code changed.
    static func decodeHeader(_ soft: [Float]) -> (header: DStarHeader, corrected: Double)? {
        guard soft.count == headerBits else { return nil }
        var coded = [Float](repeating: 0, count: headerBits)
        for i in 0 ..< headerBits {
            coded[interleaver[i]] = headerScrambler[i] == 1 ? -soft[i] : soft[i]
        }
        let decoded = viterbi(coded)
        guard let header = DStarHeader(bytes: pack(decoded[0 ..< 8 * headerBytes])) else { return nil }
        let again = convolve(decoded)
        var wrong = 0
        for i in 0 ..< headerBits where (again[i] == 1) != (coded[i] > 0) { wrong += 1 }
        return (header, Double(wrong) / Double(headerBits))
    }

    /// Soft-decision Viterbi for `convolve`, ending in state 0.
    static func viterbi(_ coded: [Float]) -> [UInt8] {
        let steps = coded.count / 2
        // State: previous bit + 2 x the one before it.
        var metric: [Float] = [0, -1e9, -1e9, -1e9]
        var from = [UInt8](repeating: 0, count: 4 * steps)
        for t in 0 ..< steps {
            let x = coded[2 * t], y = coded[2 * t + 1]
            var next: [Float] = [-1e9, -1e9, -1e9, -1e9]
            for state in 0 ..< 4 {
                let a = state & 1, b = state >> 1
                for bit in 0 ... 1 {
                    let first: Float = bit ^ a ^ b == 1 ? x : -x
                    let second: Float = bit ^ b == 1 ? y : -y
                    let value = metric[state] + first + second
                    let to = bit | (a << 1)
                    if value > next[to] {
                        next[to] = value
                        from[4 * t + to] = UInt8(state)
                    }
                }
            }
            metric = next
        }
        var out = [UInt8](repeating: 0, count: steps)
        var state = 0
        for t in stride(from: steps - 1, through: 0, by: -1) {
            out[t] = UInt8(state & 1)
            state = Int(from[4 * t + state])
        }
        return out
    }

    // MARK: Slow data

    /// Two frames' data fields carry one 6-byte block. The first byte says
    /// what the other five are.
    static let blockBytes = 6
    static let filler: UInt8 = 0x66

    /// The blocks that carry a 20-character message.
    static func messageBlocks(_ text: String) -> [[UInt8]] {
        var chars = Array(text.utf8.prefix(20))
        chars += [UInt8](repeating: 0x20, count: 20 - chars.count)
        var blocks: [[UInt8]] = []
        for i in 0 ..< 4 {
            var block: [UInt8] = [0x40 + UInt8(i)]
            block += chars[(5 * i) ..< (5 * i + 5)]
            blocks.append(block)
        }
        return blocks
    }

    /// The blocks that repeat the header for receivers that missed the start.
    static func headerBlocks(_ header: DStarHeader) -> [[UInt8]] {
        let bytes = header.bytes
        var blocks: [[UInt8]] = []
        for i in stride(from: 0, to: bytes.count, by: 5) {
            blocks.append(block(type: 0x50, Array(bytes[i ..< min(i + 5, bytes.count)])))
        }
        return blocks
    }

    /// Up to 5 bytes behind a type byte that also gives their count.
    static func block(type: UInt8, _ part: [UInt8]) -> [UInt8] {
        var out: [UInt8] = [type + UInt8(part.count)]
        out += part
        out += [UInt8](repeating: filler, count: 5 - part.count)
        return out
    }

    /// The header repeated in one superframe's blocks, if it is all there
    /// and its CRC holds.
    static func header(inBlocks blocks: [[UInt8]]) -> DStarHeader? {
        var bytes: [UInt8] = []
        for block in blocks where block[0] >> 4 == 5 {
            bytes += block[1 ..< 1 + min(5, Int(block[0] & 0x0F))]
        }
        guard bytes.count == headerBytes else { return nil }
        return DStarHeader(bytes: bytes)
    }
}

/// The radio header sent at the start of every D-STAR transmission: who is
/// calling, whom, and through which repeaters.
public struct DStarHeader: Equatable, Sendable {
    public var flags: [UInt8]
    /// The repeater the call leaves through ("RPT2"), "DIRECT" for simplex.
    public var destinationRepeater: String
    /// The repeater the call enters through ("RPT1").
    public var departureRepeater: String
    /// The station called ("UR"), "CQCQCQ" for anyone.
    public var called: String
    /// The station transmitting ("MY").
    public var caller: String
    /// Four more characters after the caller's callsign, often the radio's model.
    public var callerNote: String

    public init(caller: String, callerNote: String = "", called: String = "CQCQCQ", departureRepeater: String = "DIRECT",
                destinationRepeater: String = "DIRECT", flags: [UInt8] = [0, 0, 0]) {
        self.flags = flags
        self.destinationRepeater = destinationRepeater
        self.departureRepeater = departureRepeater
        self.called = called
        self.caller = caller
        self.callerNote = callerNote
    }

    /// From the 41 header bytes; nil when the CRC fails or a callsign holds
    /// characters that cannot be shown.
    init?(bytes: [UInt8]) {
        guard bytes.count == DStarCodec.headerBytes else { return nil }
        let crc = DStarCodec.crc(bytes[0 ..< 39])
        guard bytes[39] == UInt8(crc & 0xFF), bytes[40] == UInt8(crc >> 8) else { return nil }
        guard bytes[3 ..< 39].allSatisfy({ (0x20 ... 0x7E).contains($0) }) else { return nil }
        func text(_ range: Range<Int>) -> String {
            String(decoding: bytes[range], as: UTF8.self).trimmingCharacters(in: .whitespaces)
        }
        flags = Array(bytes[0 ..< 3])
        destinationRepeater = text(3 ..< 11)
        departureRepeater = text(11 ..< 19)
        called = text(19 ..< 27)
        caller = text(27 ..< 35)
        callerNote = text(35 ..< 39)
    }

    var bytes: [UInt8] {
        func field(_ text: String, _ count: Int) -> [UInt8] {
            let chars = Array(text.utf8.prefix(count))
            return chars + [UInt8](repeating: 0x20, count: count - chars.count)
        }
        var out = Array((flags + [0, 0, 0]).prefix(3))
        out += field(destinationRepeater, 8)
        out += field(departureRepeater, 8)
        out += field(called, 8)
        out += field(caller, 8)
        out += field(callerNote, 4)
        let crc = DStarCodec.crc(out)
        return out + [UInt8(crc & 0xFF), UInt8(crc >> 8)]
    }

    public var isData: Bool { flags[0] & 0x80 != 0 }
    public var isThroughRepeater: Bool { flags[0] & 0x40 != 0 }
    public var isEmergency: Bool { flags[0] & 0x08 != 0 }

    /// "K1ABC/ID51 to CQCQCQ, direct".
    public var summary: String {
        var text = isEmergency ? "EMERGENCY: " : ""
        text += callerNote.isEmpty ? caller : caller + "/" + callerNote
        text += " to " + (called.isEmpty ? "(blank)" : called)
        let names = [departureRepeater, destinationRepeater].filter { !$0.isEmpty && $0 != "DIRECT" }
        if names.isEmpty {
            text += ", direct"
        } else {
            text += ", via " + names.joined(separator: " and ")
        }
        return text
    }
}

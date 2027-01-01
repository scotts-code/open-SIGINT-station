// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// One frame of a GRAW DFM sonde, sent without a pause every 0.224 s: one
/// block about the sensors or the sonde, and two about its place.
struct DFMFrame: Equatable {
    /// The bits that start every frame, each sent as two chips.
    static let sync: [UInt8] = (0 ..< 32).map { (n: Int) -> UInt8 in
        let word: UInt32 = 0x9A99_5A55
        return UInt8((word >> UInt32(31 - n)) & 1)
    }
    static let chipRate = 2_500.0
    /// How far each tone is from the middle. The data sheet gives only the width, less than 12 kHz.
    static let deviation = 1_500.0 ... 5_000.0
    static let chips = 560
    static let seconds = 0.224

    struct Block: Equatable {
        /// What the block is about.
        var channel: Int
        /// Six half bytes for the first block, twelve for the others.
        var value: UInt64
    }

    /// Blocks read without doubt.
    var config: Block?
    var places: [Block]

    /// Half bytes, four bits each, per block.
    private static let sizes = [7, 13, 13]

    /// The frame as hexadecimal digits; "-" for each digit of a block in doubt.
    var text: String {
        var blocks: [Block?] = [config]
        for i in 0 ..< 2 { blocks.append(i < places.count ? places[i] : nil) }
        let parts: [String] = blocks.enumerated().map { (i: Int, block: Block?) -> String in
            guard let block else { return String(repeating: "-", count: Self.sizes[i]) }
            let digits = Self.sizes[i] - 1
            let value = String(block.value, radix: 16)
            let padded = String(repeating: "0", count: max(0, digits - value.count)) + value
            // The channel is first in the first block, last in the others.
            return i == 0 ? String(block.channel, radix: 16) + padded : padded + String(block.channel, radix: 16)
        }
        return parts.joined(separator: " ")
    }

    init(config: Block?, places: [Block]) {
        self.config = config
        self.places = places
    }

    init?(text: String) {
        let parts = text.split(separator: " ").map(String.init)
        guard parts.count == 3, zip(parts, Self.sizes).allSatisfy({ $0.count == $1 }) else { return nil }
        let first = parts[0].prefix(1), rest = parts[0].dropFirst()
        config = Int(first, radix: 16).flatMap { c in UInt64(rest, radix: 16).map { Block(channel: c, value: $0) } }
        places = parts[1...].compactMap { part in
            Int(part.suffix(1), radix: 16).flatMap { c in UInt64(part.dropLast(), radix: 16).map { Block(channel: c, value: $0) } }
        }
    }

    /// The 16 words of the Hamming code, by the half byte each stands for.
    static let words: [UInt8] = (0 ..< 16).map { (n: Int) -> UInt8 in
        let rows: [UInt8] = [0b0001_1110, 0b0010_1101, 0b0100_1011, 0b1000_0111]
        var word: UInt8 = 0
        for bit in 0 ..< 4 where (n >> bit) & 1 == 1 { word ^= rows[bit] }
        return word
    }

    /// Reads a frame from its chips, sync included, positive for a 1.
    static func read(chips soft: [Float]) -> DFMFrame? {
        guard soft.count >= chips else { return nil }
        // A bit is two chips, the second as the bit and the first its opposite.
        var bits: [Float] = []
        var total: Float = 0
        for n in 16 ..< chips / 2 {
            let bit: Float = soft[2 * n + 1] - soft[2 * n]
            bits.append(bit)
            total += abs(bit)
        }
        let usual: Float = total / Float(bits.count)
        guard usual > 0 else { return nil }
        var at = 0, blocks: [[UInt8]?] = []
        for size in sizes {
            var digits: [UInt8]? = []
            for word in 0 ..< size {
                // The bits of the words are sent in turn: all first bits, all second bits and so on.
                var best = -Float.infinity, next = -Float.infinity, which: UInt8 = 0
                for (n, code) in words.enumerated() {
                    var fit: Float = 0
                    for bit in 0 ..< 8 {
                        let x = bits[at + bit * size + word]
                        let isOne: Bool = (code >> UInt8(7 - bit)) & 1 == 1
                        fit += isOne ? x : -x
                    }
                    if fit > best { (best, next, which) = (fit, best, UInt8(n)) } else if fit > next { next = fit }
                }
                // Words differ in 4 bits or more, so the next best is 8 bits' worth behind when all is well.
                if best - next < 2.5 * usual { digits = nil } else { digits?.append(which) }
            }
            blocks.append(digits)
            at += 8 * size
        }
        func number(_ digits: ArraySlice<UInt8>) -> UInt64 {
            var value: UInt64 = 0
            for digit in digits { value = (value << 4) | UInt64(digit) }
            return value
        }
        let config: Block? = blocks[0].map { (d: [UInt8]) -> Block in Block(channel: Int(d[0]), value: number(d[1...])) }
        var places: [Block] = []
        for case let d? in blocks[1...] { places.append(Block(channel: Int(d[12]), value: number(d[..<12]))) }
        // Two of the three must be sure, and something in them.
        guard (config == nil ? 0 : 1) + places.count >= 2,
              (config?.value ?? 0) != 0 || places.contains(where: { $0.value != 0 }) else { return nil }
        // There are 9 kinds of place block.
        guard places.allSatisfy({ $0.channel <= 8 }) else { return nil }
        return DFMFrame(config: config, places: places)
    }

    /// The chips of a frame, sync included (for test signals).
    var chips: [UInt8] {
        var bits: [UInt8] = []
        for (i, size) in Self.sizes.enumerated() {
            let first: Block = config ?? Block(channel: 0, value: 0)
            let block: Block = i == 0 ? first : places[i - 1]
            var digits: [UInt8] = []
            for n in 0 ..< size - 1 {
                let shift = UInt64(4 * (size - 2 - n))
                digits.append(UInt8((block.value >> shift) & 15))
            }
            if i == 0 { digits.insert(UInt8(block.channel), at: 0) } else { digits.append(UInt8(block.channel)) }
            for bit in 0 ..< 8 {
                for digit in digits { bits.append((Self.words[Int(digit)] >> UInt8(7 - bit)) & 1) }
            }
        }
        var out: [UInt8] = Self.sync
        for bit in bits { out += [1 - bit, bit] }
        return out
    }
}

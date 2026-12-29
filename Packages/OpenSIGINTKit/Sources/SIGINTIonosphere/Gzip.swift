// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// Unpacks gzip files (RFC 1952) with a small DEFLATE decoder (RFC 1951),
/// written from the specifications so that it works and is tested the same
/// way on every platform. Public GNSS archives serve their files this way.
enum Gzip {
    enum Failure: Error, Equatable {
        case damaged
        case tooLarge
    }

    static func isGzip(_ bytes: [UInt8]) -> Bool { bytes.count > 2 && bytes[0] == 0x1F && bytes[1] == 0x8B }

    /// - Parameter limit: the most bytes to unpack, so that a damaged or
    ///   hostile file can't fill the memory.
    static func unpack(_ input: [UInt8], limit: Int) throws -> [UInt8] {
        var output: [UInt8] = []
        output.reserveCapacity(min(input.count * 4, limit))
        var position = 0
        // A gzip file may hold several members one after another.
        repeat {
            position = try member(input, from: position, into: &output, limit: limit)
        } while position + 2 < input.count && input[position] == 0x1F && input[position + 1] == 0x8B
        return output
    }

    private static func member(_ input: [UInt8], from start: Int, into output: inout [UInt8], limit: Int) throws -> Int {
        guard start + 18 <= input.count, input[start] == 0x1F, input[start + 1] == 0x8B, input[start + 2] == 8 else { throw Failure.damaged }
        let flags = input[start + 3]
        var p = start + 10
        if flags & 4 != 0 { // extra field
            guard p + 2 <= input.count else { throw Failure.damaged }
            p += 2 + Int(input[p]) + Int(input[p + 1]) << 8
        }
        for bit: UInt8 in [8, 16] where flags & bit != 0 { // name, comment
            while p < input.count, input[p] != 0 { p += 1 }
            p += 1
        }
        if flags & 2 != 0 { p += 2 } // header checksum
        guard p < input.count else { throw Failure.damaged }

        let first = output.count
        var reader = BitReader(bytes: input, position: p)
        try inflate(&reader, into: &output, base: first, limit: limit)
        let end = reader.byteBoundary()
        guard end + 8 <= input.count else { throw Failure.damaged }
        func word(_ at: Int) -> UInt32 {
            UInt32(input[at]) | UInt32(input[at + 1]) << 8 | UInt32(input[at + 2]) << 16 | UInt32(input[at + 3]) << 24
        }
        guard word(end) == crc32(output[first...]), word(end + 4) == UInt32(truncatingIfNeeded: output.count - first) else { throw Failure.damaged }
        return end + 8
    }

    // MARK: DEFLATE

    private struct BitReader {
        let bytes: [UInt8]
        var position: Int
        var buffer: UInt64 = 0
        var count = 0

        init(bytes: [UInt8], position: Int) {
            self.bytes = bytes
            self.position = position
        }

        mutating func fill() {
            while count <= 48, position < bytes.count {
                buffer |= UInt64(bytes[position]) << UInt64(count)
                position += 1
                count += 8
            }
        }

        mutating func bits(_ n: Int) throws -> Int {
            if n == 0 { return 0 }
            if count < n { fill() }
            guard count >= n else { throw Failure.damaged }
            let value = Int(buffer & ((1 << UInt64(n)) - 1))
            buffer >>= UInt64(n)
            count -= n
            return value
        }

        /// Drops the rest of the current byte; returns the next byte's index.
        mutating func byteBoundary() -> Int {
            position -= count / 8
            buffer = 0
            count = 0
            return position
        }
    }

    /// A Huffman code as counts per length and symbols in code order.
    private struct Huffman {
        var counts = [Int](repeating: 0, count: 16)
        var symbols: [Int]

        init(lengths: ArraySlice<Int>) {
            symbols = [Int](repeating: 0, count: lengths.count)
            for length in lengths { counts[length] += 1 }
            counts[0] = 0
            var offsets = [Int](repeating: 0, count: 16)
            for i in 1 ..< 16 { offsets[i] = offsets[i - 1] + counts[i - 1] }
            for (symbol, length) in lengths.enumerated() where length != 0 {
                symbols[offsets[length]] = symbol
                offsets[length] += 1
            }
        }

        func decode(_ reader: inout BitReader) throws -> Int {
            if reader.count < 15 { reader.fill() }
            var code = 0, first = 0, index = 0
            for length in 1 ..< 16 {
                guard reader.count >= length else { throw Failure.damaged }
                code |= Int((reader.buffer >> UInt64(length - 1)) & 1)
                let count = counts[length]
                if code - count < first {
                    reader.buffer >>= UInt64(length)
                    reader.count -= length
                    return symbols[index + (code - first)]
                }
                index += count
                first = (first + count) << 1
                code <<= 1
            }
            throw Failure.damaged
        }
    }

    private static let lengthBase = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258]
    private static let lengthExtra = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0]
    private static let distanceBase = [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1_025, 1_537, 2_049, 3_073,
                                       4_097, 6_145, 8_193, 12_289, 16_385, 24_577]
    private static let distanceExtra = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13]
    private static let codeLengthOrder = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]

    private static func inflate(_ reader: inout BitReader, into output: inout [UInt8], base: Int, limit: Int) throws {
        var last = false
        while !last {
            last = try reader.bits(1) == 1
            switch try reader.bits(2) {
            case 0: // stored
                let p = reader.byteBoundary()
                guard p + 4 <= reader.bytes.count else { throw Failure.damaged }
                let count = Int(reader.bytes[p]) | Int(reader.bytes[p + 1]) << 8
                let check = Int(reader.bytes[p + 2]) | Int(reader.bytes[p + 3]) << 8
                guard count == ~check & 0xFFFF, p + 4 + count <= reader.bytes.count else { throw Failure.damaged }
                guard output.count + count <= limit else { throw Failure.tooLarge }
                output.append(contentsOf: reader.bytes[(p + 4) ..< (p + 4 + count)])
                reader.position = p + 4 + count
            case 1:
                var lengths = [Int](repeating: 8, count: 288)
                for i in 144 ..< 256 { lengths[i] = 9 }
                for i in 256 ..< 280 { lengths[i] = 7 }
                try codes(&reader, literals: Huffman(lengths: lengths[...]), distances: Huffman(lengths: [Int](repeating: 5, count: 30)[...]),
                          into: &output, base: base, limit: limit)
            case 2:
                let (literals, distances) = try dynamicCodes(&reader)
                try codes(&reader, literals: literals, distances: distances, into: &output, base: base, limit: limit)
            default:
                throw Failure.damaged
            }
        }
    }

    private static func dynamicCodes(_ reader: inout BitReader) throws -> (Huffman, Huffman) {
        let literalCount = try reader.bits(5) + 257
        let distanceCount = try reader.bits(5) + 1
        let codeCount = try reader.bits(4) + 4
        guard literalCount <= 286, distanceCount <= 30 else { throw Failure.damaged }
        var codeLengths = [Int](repeating: 0, count: 19)
        for i in 0 ..< codeCount { codeLengths[codeLengthOrder[i]] = try reader.bits(3) }
        let lengthCode = Huffman(lengths: codeLengths[...])
        var lengths: [Int] = []
        while lengths.count < literalCount + distanceCount {
            let symbol = try lengthCode.decode(&reader)
            switch symbol {
            case 0 ..< 16:
                lengths.append(symbol)
            case 16:
                guard let previous = lengths.last else { throw Failure.damaged }
                lengths += [Int](repeating: previous, count: try reader.bits(2) + 3)
            case 17:
                lengths += [Int](repeating: 0, count: try reader.bits(3) + 3)
            default:
                lengths += [Int](repeating: 0, count: try reader.bits(7) + 11)
            }
        }
        guard lengths.count == literalCount + distanceCount else { throw Failure.damaged }
        return (Huffman(lengths: lengths[..<literalCount]), Huffman(lengths: lengths[literalCount...]))
    }

    private static func codes(_ reader: inout BitReader, literals: Huffman, distances: Huffman, into output: inout [UInt8], base: Int,
                              limit: Int) throws {
        while true {
            let symbol = try literals.decode(&reader)
            if symbol < 256 {
                guard output.count < limit else { throw Failure.tooLarge }
                output.append(UInt8(symbol))
            } else if symbol == 256 {
                return
            } else {
                guard symbol - 257 < lengthBase.count else { throw Failure.damaged }
                let length = lengthBase[symbol - 257] + (try reader.bits(lengthExtra[symbol - 257]))
                let code = try distances.decode(&reader)
                guard code < distanceBase.count else { throw Failure.damaged }
                let distance = distanceBase[code] + (try reader.bits(distanceExtra[code]))
                guard distance <= output.count - base else { throw Failure.damaged }
                guard output.count + length <= limit else { throw Failure.tooLarge }
                // The copy may overlap itself, so it goes byte by byte.
                let from = output.count - distance
                for i in 0 ..< length { output.append(output[from + i]) }
            }
        }
    }

    // MARK: Checksum

    private static let crcTable: [UInt32] = (0 ..< 256).map { (n: UInt32) -> UInt32 in
        var c = n
        for _ in 0 ..< 8 { c = c & 1 == 1 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    static func crc32(_ bytes: ArraySlice<UInt8>) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        for byte in bytes { c = crcTable[Int((c ^ UInt32(byte)) & 0xFF)] ^ (c >> 8) }
        return ~c
    }
}

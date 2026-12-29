// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

// The LoRa coding chain, transmit order:
//
//   payload bytes -> whitening -> nibbles (low nibble first) -> + CRC nibbles
//   -> + explicit header nibbles -> Hamming codewords -> diagonal interleaver
//   -> Gray decoding and a shift of one -> chirp symbol values
//
// The receiver runs it backwards. Semtech does not publish the chain; it was
// reverse engineered and is described in:
//
// - M. Knight and B. Seeber, "Decoding LoRa: Realizing a Modern LPWAN with
//   SDR", GNU Radio Conference 2016.
// - P. Robyns et al., "A Multi-Channel Software Decoder for the LoRa
//   Modulation Scheme", IoTBDS 2018.
// - J. Tapparel et al., "An Open-Source LoRa Physical Layer Prototype on GNU
//   Radio", IEEE SPAWC 2020. Its implementation, gr-lora_sdr, is checked
//   against commercial transceivers, and the bit orders here match it.
//
// This file is an independent implementation written from those
// descriptions; no code is copied from them.

/// Data whitening: XOR with the output of an 8-bit LFSR,
/// x^8 + x^6 + x^5 + x^4 + 1, seeded with 0xFF. Only payload bytes are
/// whitened, never the header or the CRC.
public enum LoRaWhitening {
    /// The first `count` bytes of the whitening sequence: FF FE FC F8 F0 E1 ...
    public static func sequence(count: Int) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(count)
        var state: UInt8 = 0xFF
        for _ in 0..<count {
            out.append(state)
            let feedback = ((state >> 7) ^ (state >> 5) ^ (state >> 4) ^ (state >> 3)) & 1
            state = (state << 1) | feedback
        }
        return out
    }

    /// Whitens or dewhitens (the operation is its own inverse).
    public static func apply(_ bytes: [UInt8]) -> [UInt8] {
        zip(bytes, sequence(count: bytes.count)).map { $0 ^ $1 }
    }
}

/// The result of decoding one Hamming codeword.
public enum LoRaCodewordStatus: Sendable, Equatable {
    case clean
    /// One bit was wrong and was corrected (coding rates 4/7 and 4/8).
    case corrected
    /// An error was found that could not be corrected; the nibble is a best guess.
    case uncorrectable
}

/// Hamming codes on 4-bit nibbles.
///
/// A codeword is `4 + CR` bits, written most significant bit first as it
/// goes into the interleaver. Its first four bits are the nibble's bits
/// least significant first (d0 d1 d2 d3), then parity bits
/// p0 = d0^d1^d2, p1 = d1^d2^d3, p2 = d0^d1^d3, p3 = d0^d2^d3; rates below
/// 4/8 keep the first CR of them. Rate 4/5 instead adds one even parity bit
/// over all four data bits.
public enum LoRaHamming {
    public static func encode(nibble: UInt8, rate: LoRaCodingRate) -> UInt8 {
        let d0 = nibble & 1, d1 = (nibble >> 1) & 1, d2 = (nibble >> 2) & 1, d3 = (nibble >> 3) & 1
        let data = d0 << 3 | d1 << 2 | d2 << 1 | d3
        if rate == .cr45 {
            return data << 1 | (d0 ^ d1 ^ d2 ^ d3)
        }
        let p0 = d0 ^ d1 ^ d2, p1 = d1 ^ d2 ^ d3, p2 = d0 ^ d1 ^ d3, p3 = d0 ^ d2 ^ d3
        let full = data << 4 | p0 << 3 | p1 << 2 | p2 << 1 | p3
        return full >> (4 - rate.rawValue)
    }

    /// Decodes by minimum Hamming distance over all 16 nibbles, which is the
    /// optimal hard decision and obviously correct. Rates 4/5 and 4/6 can
    /// only detect errors; 4/7 corrects one; 4/8 corrects one and detects two.
    public static func decode(codeword: UInt8, rate: LoRaCodingRate) -> (nibble: UInt8, status: LoRaCodewordStatus) {
        let mask = UInt8((1 << rate.codewordBits) - 1)
        let received = codeword & mask
        var best: UInt8 = 0
        var bestDistance = Int.max
        for nibble: UInt8 in 0..<16 {
            let distance = (encode(nibble: nibble, rate: rate) ^ received).nonzeroBitCount
            if distance < bestDistance {
                bestDistance = distance
                best = nibble
            }
        }
        if bestDistance == 0 { return (best, .clean) }
        switch rate {
        case .cr45, .cr46:
            // Detection only: take the data bits as they arrived.
            let dataBits = received >> (rate.codewordBits - 4)
            let nibble = (dataBits >> 3 & 1) | (dataBits >> 1 & 2) | (dataBits << 1 & 4) | (dataBits << 3 & 8)
            return (nibble, .uncorrectable)
        case .cr47, .cr48:
            return (best, bestDistance == 1 ? .corrected : .uncorrectable)
        }
    }
}

/// Gray coding between interleaver words and chirp values.
///
/// The transmitter takes an interleaver word w, Gray-decodes it
/// (g = w ^ w>>1 ^ w>>2 ...) and sends chirp value (g + 1) mod 2^SF. The
/// receiver undoes the shift, then Gray-encodes (w = g ^ g>>1), so a
/// demodulation error of one bin flips only one bit.
public enum LoRaGray {
    public static func symbol(fromWord word: Int, spreadingFactor sf: Int) -> Int {
        var g = word
        var shifted = word >> 1
        while shifted != 0 {
            g ^= shifted
            shifted >>= 1
        }
        return (g + 1) & ((1 << sf) - 1)
    }

    /// The interleaver word from a chirp value. Reduced-rate symbols (the
    /// header block, and every block with low data rate optimization) carry
    /// only SF - 2 bits: the two least significant bits are dropped.
    public static func word(fromSymbol symbol: Int, spreadingFactor sf: Int, reducedRate: Bool) -> Int {
        let n = 1 << sf
        var g = ((symbol - 1) % n + n) % n
        if reducedRate { g >>= 2 }
        return g ^ (g >> 1)
    }
}

/// The diagonal interleaver. One block maps `rows` codewords of `cwBits`
/// bits onto `cwBits` symbols of `rows` bits each, where rows is SF, or
/// SF - 2 for reduced-rate blocks.
///
/// Bit j (most significant first) of symbol i is bit i (most significant
/// first) of codeword (i - j - 1) mod rows. A reduced-rate symbol is
/// completed to SF bits with a parity bit over its row and a zero.
public enum LoRaInterleaver {
    public static func interleave(codewords: [UInt8], cwBits: Int, rows: Int, spreadingFactor sf: Int) -> [Int] {
        precondition(codewords.count == rows)
        var words: [Int] = []
        for i in 0..<cwBits {
            var word = 0
            var parity = 0
            for j in 0..<rows {
                let cw = codewords[((i - j - 1) % rows + rows) % rows]
                let bit = Int(cw >> (cwBits - 1 - i)) & 1
                word = word << 1 | bit
                parity ^= bit
            }
            if rows < sf {
                word = (word << 1 | parity) << (sf - rows - 1)
            }
            words.append(word)
        }
        return words
    }

    /// The inverse: `words` holds cwBits words of `rows` bits.
    public static func deinterleave(words: [Int], cwBits: Int, rows: Int) -> [UInt8] {
        precondition(words.count == cwBits)
        var codewords = [UInt8](repeating: 0, count: rows)
        for i in 0..<cwBits {
            for j in 0..<rows {
                let bit = (words[i] >> (rows - 1 - j)) & 1
                let k = ((i - j - 1) % rows + rows) % rows
                codewords[k] |= UInt8(bit << (cwBits - 1 - i))
            }
        }
        return codewords
    }
}

/// The explicit header: payload length, coding rate, CRC flag and a 5-bit
/// checksum, sent as five nibbles in the first, most robust block.
public struct LoRaHeader: Sendable, Equatable {
    public var payloadLength: Int
    public var codingRate: LoRaCodingRate
    public var hasCRC: Bool

    public init(payloadLength: Int, codingRate: LoRaCodingRate, hasCRC: Bool) {
        self.payloadLength = payloadLength
        self.codingRate = codingRate
        self.hasCRC = hasCRC
    }

    /// The five header nibbles.
    public var nibbles: [UInt8] {
        let n0 = UInt8(payloadLength >> 4 & 0xF)
        let n1 = UInt8(payloadLength & 0xF)
        let n2 = UInt8(codingRate.rawValue << 1) | (hasCRC ? 1 : 0)
        let c = Self.checksum(n0, n1, n2)
        return [n0, n1, n2, c >> 4, c & 0xF]
    }

    /// The 5-bit header checksum (c4 c3 c2 c1 c0) over the first three nibbles.
    public static func checksum(_ n0: UInt8, _ n1: UInt8, _ n2: UInt8) -> UInt8 {
        func b(_ n: UInt8, _ i: Int) -> UInt8 { (n >> i) & 1 }
        let c4 = b(n0, 3) ^ b(n0, 2) ^ b(n0, 1) ^ b(n0, 0)
        let c3 = b(n0, 3) ^ b(n1, 3) ^ b(n1, 2) ^ b(n1, 1) ^ b(n2, 0)
        let c2 = b(n0, 2) ^ b(n1, 3) ^ b(n1, 0) ^ b(n2, 3) ^ b(n2, 1)
        let c1 = b(n0, 1) ^ b(n1, 2) ^ b(n1, 0) ^ b(n2, 2) ^ b(n2, 1) ^ b(n2, 0)
        let c0 = b(n0, 0) ^ b(n1, 1) ^ b(n2, 3) ^ b(n2, 2) ^ b(n2, 1) ^ b(n2, 0)
        return c4 << 4 | c3 << 3 | c2 << 2 | c1 << 1 | c0
    }

    /// Parses five nibbles, checking the checksum.
    public static func parse(_ nibbles: [UInt8]) throws -> LoRaHeader {
        guard nibbles.count >= 5 else { throw LoRaDecodeError.invalidHeader("needs five nibbles") }
        let expected = checksum(nibbles[0], nibbles[1], nibbles[2])
        guard ((nibbles[3] & 1) << 4 | nibbles[4]) == expected else { throw LoRaDecodeError.headerChecksumMismatch }
        let cr = Int(nibbles[2] >> 1)
        guard let rate = LoRaCodingRate(rawValue: cr) else { throw LoRaDecodeError.invalidHeader("coding rate code \(cr)") }
        let length = Int(nibbles[0]) << 4 | Int(nibbles[1])
        guard length > 0 else { throw LoRaDecodeError.invalidHeader("zero payload length") }
        return LoRaHeader(payloadLength: length, codingRate: rate, hasCRC: nibbles[2] & 1 == 1)
    }
}

/// The payload CRC: CRC-16/CCITT (polynomial 0x1021, initial value 0) over
/// all but the last two payload bytes, then XORed with those two bytes
/// (the second-last in the high byte). Sent as four nibbles, least
/// significant first, after the payload.
public enum LoRaCRC {
    public static func ccitt(_ bytes: ArraySlice<UInt8>, initial: UInt16 = 0) -> UInt16 {
        var crc = initial
        for byte in bytes {
            crc ^= UInt16(byte) << 8
            for _ in 0..<8 {
                crc = crc & 0x8000 != 0 ? (crc << 1) ^ 0x1021 : crc << 1
            }
        }
        return crc
    }

    public static func payloadCRC(_ payload: [UInt8]) -> UInt16 {
        let n = payload.count
        guard n >= 2 else { return n == 1 ? UInt16(payload[0]) : 0 }
        return ccitt(payload[0..<(n - 2)]) ^ UInt16(payload[n - 1]) ^ (UInt16(payload[n - 2]) << 8)
    }
}

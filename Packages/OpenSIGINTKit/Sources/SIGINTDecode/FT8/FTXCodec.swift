// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// The FT8 channel coding: 77-bit message, 14-bit CRC, (174,91) LDPC code,
/// Gray-coded 8-FSK symbols and Costas sync arrays. Written for this project
/// from the protocol description (S. Franke, B. Somerville and J. Taylor,
/// "The FT4 and FT8 Communication Protocols", QEX July/August 2020); the
/// LDPC tables come from ft8_lib (see FTXTables.swift).
///
/// Bits are arrays of 0 and 1, most significant first.
public enum FT8Codec {
    public static let messageBits = 77
    public static let crcBits = 14
    public static let payloadBits = 91
    public static let codewordBits = 174
    public static let symbolCount = 79
    public static let dataSymbols = 58
    /// Symbol length, s; the tone spacing is its inverse, 6.25 Hz.
    public static let symbolPeriod = 0.16
    public static let toneSpacing = 6.25
    /// Costas array sent at symbols 0, 36 and 72.
    public static let costas: [Int] = [3, 1, 4, 0, 6, 5, 2]
    public static let syncStarts: [Int] = [0, 36, 72]
    /// Gray map: 3 codeword bits -> tone.
    public static let gray: [Int] = [0, 1, 3, 2, 5, 6, 4, 7]

    // MARK: - CRC

    /// CRC-14, polynomial 0x2757 (0x6757 with the top bit), initial value 0,
    /// over the 77 message bits zero-extended to 82 bits.
    public static func crc(_ message: [UInt8]) -> [UInt8] {
        precondition(message.count == messageBits)
        var remainder: UInt16 = 0
        let bits = message + [UInt8](repeating: 0, count: 5)
        for b in bits {
            let top = (remainder >> 13) & 1
            remainder = ((remainder << 1) | UInt16(b)) & 0x3FFF
            if top == 1 { remainder ^= 0x2757 }
        }
        // Flush 14 zero bits through (the division appends the CRC width).
        for _ in 0 ..< 14 {
            let top = (remainder >> 13) & 1
            remainder = (remainder << 1) & 0x3FFF
            if top == 1 { remainder ^= 0x2757 }
        }
        var out: [UInt8] = []
        for i in stride(from: 13, through: 0, by: -1) { out.append(UInt8((remainder >> UInt16(i)) & 1)) }
        return out
    }

    // MARK: - LDPC

    /// The 174-bit codeword for 91 bits of message and CRC.
    public static func ldpcEncode(_ payload: [UInt8]) -> [UInt8] {
        precondition(payload.count == payloadBits)
        var codeword = payload
        for row in FTXTables.generator {
            var parity: UInt8 = 0
            for j in 0 ..< payloadBits where payload[j] == 1 {
                parity ^= (row[j / 8] >> UInt8(7 - j % 8)) & 1
            }
            codeword.append(parity)
        }
        return codeword
    }

    /// Codeword bits taking part in each parity check, 0-based.
    static let checkBits: [[Int]] = FTXTables.checks.map { row in row.filter { $0 > 0 }.map { Int($0) - 1 } }

    /// Parity checks each codeword bit takes part in.
    static let bitChecks: [[Int]] = {
        var out = [[Int]](repeating: [], count: codewordBits)
        for (m, bits) in checkBits.enumerated() { for n in bits { out[n].append(m) } }
        return out
    }()

    /// Number of parity checks the hard decisions of `codeword` violate.
    public static func failedChecks(_ codeword: [UInt8]) -> Int {
        var failed = 0
        for bits in checkBits {
            var p: UInt8 = 0
            for n in bits { p ^= codeword[n] }
            if p != 0 { failed += 1 }
        }
        return failed
    }

    /// Belief-propagation (sum-product) decoding. `llr` is the log
    /// likelihood ratio of each codeword bit, positive for 0. Returns the
    /// hard-decision codeword and the number of failed checks (0 = a valid
    /// codeword).
    public static func ldpcDecode(_ llr: [Double], maxIterations: Int = 30) -> (codeword: [UInt8], failedChecks: Int) {
        precondition(llr.count == codewordBits)
        // Messages from checks to bits, indexed [check][position in check].
        var toBit = checkBits.map { [Double](repeating: 0, count: $0.count) }
        var best: [UInt8] = llr.map { $0 < 0 ? 1 : 0 }
        var bestFailed = failedChecks(best)
        if bestFailed == 0 { return (best, 0) }
        for _ in 0 ..< maxIterations {
            // Bit totals.
            var total = llr
            for (m, bits) in checkBits.enumerated() {
                for (k, n) in bits.enumerated() { total[n] += toBit[m][k] }
            }
            let hard: [UInt8] = total.map { $0 < 0 ? 1 : 0 }
            let failed = failedChecks(hard)
            if failed < bestFailed {
                best = hard
                bestFailed = failed
                if failed == 0 { break }
            }
            // Check updates with the tanh rule, excluding each edge's own
            // incoming message.
            for (m, bits) in checkBits.enumerated() {
                var t = [Double](repeating: 0, count: bits.count)
                for (k, n) in bits.enumerated() {
                    let incoming = total[n] - toBit[m][k]
                    t[k] = tanh(max(-20, min(20, incoming)) / 2)
                }
                for k in 0 ..< bits.count {
                    var product = 1.0
                    for j in 0 ..< bits.count where j != k { product *= t[j] }
                    product = max(-0.999_999, min(0.999_999, product))
                    toBit[m][k] = 2 * atanh(product)
                }
            }
        }
        return (best, bestFailed)
    }

    // MARK: - Symbols

    /// The 79 channel tones (0...7) for a 77-bit message.
    public static func tones(for message: [UInt8]) -> [Int] {
        let codeword = ldpcEncode(message + crc(message))
        var tones = [Int](repeating: 0, count: symbolCount)
        for s in syncStarts { for i in 0 ..< 7 { tones[s + i] = costas[i] } }
        var bit = 0
        for i in 0 ..< symbolCount where !isSync(i) {
            let v = Int(codeword[bit]) << 2 | Int(codeword[bit + 1]) << 1 | Int(codeword[bit + 2])
            tones[i] = gray[v]
            bit += 3
        }
        return tones
    }

    public static func isSync(_ symbol: Int) -> Bool {
        syncStarts.contains { symbol >= $0 && symbol < $0 + 7 }
    }

    /// Symbol indices that carry data, in codeword order.
    public static let dataSymbolIndices: [Int] = (0 ..< symbolCount).filter { !isSync($0) }

    /// Checks the CRC of a decoded 91-bit payload and returns the 77
    /// message bits if it holds.
    public static func checkCRC(_ payload: [UInt8]) -> [UInt8]? {
        let message = Array(payload[0 ..< messageBits])
        return crc(message) == Array(payload[messageBits ..< payloadBits]) ? message : nil
    }
}

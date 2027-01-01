// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// The Reed-Solomon code of the RS41's frames: RS(255,231) over GF(256) with
/// polynomial 0x11D and roots 2^0 to 2^23. It puts up to 12 wrong bytes right.
/// A word's bytes are coefficients in rising powers, the 24 check bytes first.
enum SondeReedSolomon {
    static let checkBytes = 24

    private static let tables: (exp: [UInt8], log: [Int]) = {
        var exp = [UInt8](repeating: 0, count: 510), log = [Int](repeating: 0, count: 256)
        var x = 1
        for i in 0 ..< 255 {
            exp[i] = UInt8(x)
            exp[i + 255] = UInt8(x)
            log[x] = i
            x <<= 1
            if x > 255 { x ^= 0x11D }
        }
        return (exp, log)
    }()

    private static func times(_ a: UInt8, _ b: UInt8) -> UInt8 {
        a == 0 || b == 0 ? 0 : tables.exp[tables.log[Int(a)] + tables.log[Int(b)]]
    }

    /// a divided by b, which is not 0.
    private static func over(_ a: UInt8, _ b: UInt8) -> UInt8 {
        a == 0 ? 0 : tables.exp[tables.log[Int(a)] + 255 - tables.log[Int(b)]]
    }

    private static func value(_ p: [UInt8], at x: UInt8) -> UInt8 {
        var y: UInt8 = 0
        for c in p.reversed() { y = times(y, x) ^ c }
        return y
    }

    /// The check bytes for a message.
    static func check(_ message: [UInt8]) -> [UInt8] {
        // The generator, rising powers, without its leading 1.
        var g: [UInt8] = [1]
        for i in 0 ..< checkBytes {
            var next = [UInt8](repeating: 0, count: g.count + 1)
            for (k, c) in g.enumerated() {
                next[k + 1] ^= c
                next[k] ^= times(c, tables.exp[i])
            }
            g = next
        }
        var rest = [UInt8](repeating: 0, count: checkBytes)
        for byte in message.reversed() {
            let lead = byte ^ rest[checkBytes - 1]
            for k in stride(from: checkBytes - 1, through: 0, by: -1) {
                rest[k] = (k > 0 ? rest[k - 1] : 0) ^ times(lead, g[k])
            }
        }
        return rest
    }

    /// Puts a word right. Returns how many bytes were wrong, or nil when too many are.
    static func correct(_ word: inout [UInt8]) -> Int? {
        let syndromes: [UInt8] = (0 ..< checkBytes).map { value(word, at: tables.exp[$0]) }
        guard syndromes.contains(where: { $0 != 0 }) else { return 0 }
        // Berlekamp-Massey: the shortest recurrence the syndromes follow.
        var locator: [UInt8] = [1], before: [UInt8] = [1]
        var errors = 0, gap = 1
        var last: UInt8 = 1
        for n in 0 ..< checkBytes {
            var miss = syndromes[n]
            for i in 1 ..< max(2, locator.count) where i <= errors && i < locator.count { miss ^= times(locator[i], syndromes[n - i]) }
            guard miss != 0 else {
                gap += 1
                continue
            }
            let scale = over(miss, last)
            var next = locator + [UInt8](repeating: 0, count: max(0, before.count + gap - locator.count))
            for (i, c) in before.enumerated() { next[i + gap] ^= times(scale, c) }
            if 2 * errors <= n {
                before = locator
                last = miss
                errors = n + 1 - errors
                gap = 1
            } else {
                gap += 1
            }
            locator = next
        }
        guard errors <= checkBytes / 2 else { return nil }
        var evaluator = [UInt8](repeating: 0, count: checkBytes)
        for i in 0 ..< checkBytes {
            for j in 0 ... i where j < locator.count { evaluator[i] ^= times(locator[j], syndromes[i - j]) }
        }
        var slope = [UInt8](repeating: 0, count: locator.count)
        for i in stride(from: 1, to: locator.count, by: 2) { slope[i - 1] = locator[i] }
        var found = 0
        for place in 0 ..< 255 {
            let x = tables.exp[place], inverse = tables.exp[(255 - place) % 255]
            guard value(locator, at: inverse) == 0 else { continue }
            // Beyond the word's end there are only zeros, which cannot be wrong.
            guard place < word.count else { return nil }
            let bottom = value(slope, at: inverse)
            guard bottom != 0 else { return nil }
            word[place] ^= times(x, over(value(evaluator, at: inverse), bottom))
            found += 1
        }
        guard found == errors, (0 ..< checkBytes).allSatisfy({ value(word, at: tables.exp[$0]) == 0 }) else { return nil }
        return found
    }
}

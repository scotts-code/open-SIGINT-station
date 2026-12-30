// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// One step of a line decoding chain. Steps run in order on the chips of
/// each burst; together they turn chips into the frame's bits. These are
/// textbook line codes (see any data communications text), written here
/// from their definitions.
public enum LineStep: Codable, Sendable, Equatable, Hashable {
    /// Swap 0 and 1.
    case invert
    /// Pairs of chips to one bit. IEEE 802.3: 1 0 is 0 and 0 1 is 1;
    /// G. E. Thomas (the other convention): 1 0 is 1 and 0 1 is 0. The pair
    /// alignment with fewer invalid pairs (0 0 or 1 1) is chosen.
    case manchester(ieee: Bool)
    /// Pulse-width bits: each bit starts with a 0 to 1 edge, and is 1 when
    /// it is on for more than half its length.
    case pwm
    /// NRZ-I: a change between chips is 1, no change is 0.
    case differential
    /// Reverse the bit order inside each byte (for protocols that send the
    /// least significant bit first).
    case lsbFirst
    /// Drop everything before the first match of a bit pattern ("0010110111010100"
    /// or hex like "0x2DD4"); the pattern is kept.
    case startAt(pattern: String)
    /// Drop everything up to and including the first match of a pattern.
    case startAfter(pattern: String)

    public var title: String {
        switch self {
        case .invert: return "Invert"
        case .manchester(let ieee): return ieee ? "Manchester (IEEE 802.3)" : "Manchester (Thomas)"
        case .pwm: return "Pulse width"
        case .differential: return "Differential (NRZ-I)"
        case .lsbFirst: return "LSB first"
        case .startAt(let p): return "Start at \(p)"
        case .startAfter(let p): return "Start after \(p)"
        }
    }

    /// Parses "0x2DD4", "2dd4h" style hex, or a string of 0 and 1.
    public static func bits(fromPattern pattern: String) -> [Bool]? {
        let text = pattern.trimmingCharacters(in: .whitespaces).lowercased()
        if !text.isEmpty, text.allSatisfy({ $0 == "0" || $0 == "1" }), !text.hasPrefix("0x") {
            return text.map { $0 == "1" }
        }
        let hex = text.hasPrefix("0x") ? String(text.dropFirst(2)) : text
        guard !hex.isEmpty, hex.allSatisfy(\.isHexDigit) else { return nil }
        var out: [Bool] = []
        for c in hex {
            let v = Int(String(c), radix: 16)!
            for i in (0..<4).reversed() { out.append((v >> i) & 1 == 1) }
        }
        return out
    }
}

/// What a chain did to one burst.
public struct LineResult: Sendable, Equatable {
    public var bits: [Bool]
    /// Invalid Manchester pairs, dropped.
    public var codeErrors: Int
    /// A start pattern was asked for and not found: the bits are empty.
    public var patternMissing: Bool
}

public enum LineDecoder {
    public static func run(_ steps: [LineStep], on chips: [Bool]) -> LineResult {
        var bits = chips
        var errors = 0
        var missing = false
        for step in steps {
            switch step {
            case .invert:
                bits = bits.map { !$0 }
            case .manchester(let ieee):
                let (out, bad) = manchester(bits, ieee: ieee)
                bits = out
                errors += bad
            case .pwm:
                bits = pwm(bits)
            case .differential:
                var previous = false
                bits = bits.map { chip in
                    defer { previous = chip }
                    return chip != previous
                }
            case .lsbFirst:
                var out: [Bool] = []
                out.reserveCapacity(bits.count)
                var i = 0
                while i < bits.count {
                    let end = min(bits.count, i + 8)
                    out += bits[i..<end].reversed()
                    i = end
                }
                bits = out
            case .startAt(let pattern), .startAfter(let pattern):
                guard let p = LineStep.bits(fromPattern: pattern), let at = find(p, in: bits) else {
                    bits = []
                    missing = true
                    continue
                }
                if case .startAt = step { bits = Array(bits[at...]) } else { bits = Array(bits[(at + p.count)...]) }
            }
        }
        return LineResult(bits: bits, codeErrors: errors, patternMissing: missing)
    }

    static func manchester(_ chips: [Bool], ieee: Bool) -> ([Bool], Int) {
        func decode(from start: Int) -> ([Bool], Int) {
            var out: [Bool] = []
            var bad = 0
            var i = start
            while i + 1 < chips.count {
                let a = chips[i], b = chips[i + 1]
                if a == b {
                    bad += 1
                } else {
                    // IEEE: 0 1 is 1. Thomas: 1 0 is 1.
                    out.append(ieee ? b : a)
                }
                i += 2
            }
            return (out, bad)
        }
        let even = decode(from: 0), odd = decode(from: 1)
        return odd.1 < even.1 ? odd : even
    }

    static func pwm(_ chips: [Bool]) -> [Bool] {
        // Group at each 0 to 1 edge.
        var groups: [(on: Int, length: Int)] = []
        var i = 0
        while i < chips.count {
            guard chips[i] else { i += 1; continue }
            var on = 0, length = 0
            while i < chips.count, chips[i] { on += 1; length += 1; i += 1 }
            while i < chips.count, !chips[i] { length += 1; i += 1 }
            groups.append((on, length))
        }
        guard !groups.isEmpty else { return [] }
        let typical = FloatStats.percentile(groups.dropLast().map(\.length), 0.5)
        return groups.enumerated().map { index, group in
            // The last group has lost its trailing off chips: judge it
            // against the typical bit length.
            let length = index == groups.count - 1 && typical > 0 ? max(group.length, typical) : group.length
            return 2 * group.on > length
        }
    }

    static func find(_ pattern: [Bool], in bits: [Bool]) -> Int? {
        guard !pattern.isEmpty, pattern.count <= bits.count else { return nil }
        for start in 0...(bits.count - pattern.count) where Array(bits[start..<(start + pattern.count)]) == pattern {
            return start
        }
        return nil
    }
}

extension Array where Element == Bool {
    /// "0101..." text.
    public var bitString: String { map { $0 ? "1" : "0" }.joined() }

    /// Bytes, most significant bit first, the last one padded with zeros.
    public var packedBytes: [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity((count + 7) / 8)
        var i = 0
        while i < count {
            var byte: UInt8 = 0
            for k in 0..<8 where i + k < count && self[i + k] { byte |= 1 << UInt8(7 - k) }
            out.append(byte)
            i += 8
        }
        return out
    }

    public var hexString: String { packedBytes.map { String(format: "%02x", $0) }.joined() }
}

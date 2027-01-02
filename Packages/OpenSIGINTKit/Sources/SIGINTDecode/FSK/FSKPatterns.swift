// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// A published pattern found in the bits of a two-tone signal. It says what
/// system sends them, and nothing about what they say: encrypted systems are
/// recognized by the part they send in the clear for timing, and named.
public enum FSKProtocol: String, Sendable, CaseIterable {
    /// Every seventh bit follows the recurrence x^31 + x^3 + 1, which the US
    /// Navy's KW-46 fleet broadcast equipment sends unencrypted to keep
    /// receivers in step.
    case kw46
    /// The 64-bit frame sync that KG-84 and compatible equipment (KIV-7) send
    /// before an encrypted message.
    case kg84
    /// Seven-bit characters with exactly four marks, Recommendation ITU-R
    /// M.476: SITOR, and NAVTEX.
    case sitor
    /// Ten-bit characters whose last three count the zeros of the others,
    /// Recommendation ITU-R M.493: digital selective calling at sea.
    case dsc
    /// The frame sync of a POCSAG or FLEX pager. Paging messages are private,
    /// so the bits of these are not shown.
    case pager

    /// What the app calls it.
    public var name: String {
        switch self {
        case .kw46: return "KW-46 sync pattern"
        case .kg84: return "KG-84 sync pattern"
        case .sitor: return "SITOR or NAVTEX characters"
        case .dsc: return "digital selective calling (DSC)"
        case .pager: return "pager sync pattern"
        }
    }

    /// A sentence about it, for the result.
    public var explanation: String {
        switch self {
        case .kw46: return "Encrypted. US Navy and NATO fleet broadcasts send this."
        case .kg84: return "Encrypted. Military teletype links send this at the start of a message."
        case .sitor: return "Ships and coast stations send text this way. This decoder does not read the text."
        case .dsc: return "Ships and coast stations call each other this way. This decoder does not read the calls."
        case .pager: return "Paging messages are private, so the bits are not shown."
        }
    }

    public var isEncrypted: Bool { self == .kw46 || self == .kg84 }
    /// The bits may be listed.
    public var showsBits: Bool { self != .pager }
}

/// What the bits of a two-tone signal look like, without reading them.
public struct FSKStructure: Sendable, Equatable {
    public var found: FSKProtocol?
    /// Bits in a frame, and the first bit that starts one, as far as known.
    public var frame: Int?
    public var frameStart = 0
    /// The whole signal repeats after this many bits.
    public var repeatsAfter: Int?
}

/// Looks for structure and published sync patterns in bits. Every check asks
/// for far more agreement than chance gives among all the places tried.
enum FSKPatterns {
    /// - Parameter speed: bits a second.
    static func examine(_ bits: [Double], baud speed: Double) -> FSKStructure {
        var out = FSKStructure()
        func isNear(_ b: Double) -> Bool { abs(speed - b) < 0.01 * b }
        if isNear(512) || isNear(1_200) || isNear(2_400), find(0x7CD2_15D8, length: 32, errors: 1, in: bits) != nil {
            out.found = .pager
        } else if isNear(1_600), find(0xA6C6_AAAA, length: 32, errors: 1, in: bits) != nil {
            out.found = .pager
        } else if isNear(50) || isNear(75) || isNear(100), let phase = kw46(bits) {
            (out.found, out.frame, out.frameStart) = (.kw46, 7, (phase + 1) % 7)
        } else if let place = find(0xFBCE_B0B8_DA44_CA81, length: 64, errors: 6, in: bits) {
            (out.found, out.frameStart) = (.kg84, place)
        } else if isNear(100), let phase = constantWeight(bits) {
            (out.found, out.frame, out.frameStart) = (.sitor, 7, phase)
        } else if isNear(100), let phase = countedZeros(bits) {
            (out.found, out.frame, out.frameStart) = (.dsc, 10, phase)
        }
        if out.found == nil {
            out.repeatsAfter = repeats(bits)
            if out.repeatsAfter == nil, let frame = steadyColumn(bits) { (out.frame, out.frameStart) = (frame.length, frame.start) }
        }
        return out
    }

    // MARK: Structure

    /// Sum of products over the sum of their sizes: 1 when all are above zero, 0 by chance.
    private static func agreement(_ products: some Sequence<Double>) -> Double {
        var sum = 0.0, size = 0.0
        for p in products { sum += p; size += abs(p) }
        return size > 0 ? sum / size : 0
    }

    /// The shortest distance after which the bits come again, when they do all through.
    static func repeats(_ bits: [Double]) -> Int? {
        let most = min(bits.count / 3, 2_048), used = min(bits.count, 3 * most)
        guard most > 8 else { return nil }
        for lag in 1 ... most where agreement((0 ..< used - lag).lazy.map({ bits[$0] * bits[$0 + lag] })) > 0.85 { return lag }
        return nil
    }

    /// Frames in which some place always holds the same bit while the signal
    /// as a whole varies, such as start and stop bits.
    static func steadyColumn(_ bits: [Double]) -> (length: Int, start: Int)? {
        var best: (length: Int, start: Int, score: Double)?
        for length in 5 ... 128 where bits.count >= 20 * length {
            let means = (0 ..< length).map { place in agreement(stride(from: place, to: bits.count, by: length).lazy.map { bits[$0] }) }
            // Most places must vary, or it is a resting signal.
            guard means.filter({ abs($0) < 0.5 }).count * 2 > length, let place = means.indices.max(by: { abs(means[$0]) < abs(means[$1]) }),
                  abs(means[place]) > 0.9 else { continue }
            // A multiple of the frame does as well, so it must do better.
            if abs(means[place]) > (best?.score ?? 0) + 0.05 { best = (length, place, abs(means[place])) }
        }
        return best.map { ($0.length, $0.start) }
    }

    // MARK: Published patterns

    /// First place of a fixed pattern, either way up.
    static func find(_ pattern: UInt64, length: Int, errors: Int, in bits: [Double]) -> Int? {
        guard bits.count >= length else { return nil }
        let mask: UInt64 = length == 64 ? .max : (1 << UInt64(length)) - 1
        var held: UInt64 = 0, unsure: UInt64 = 0
        for (i, b) in bits.enumerated() {
            held = (held << 1 | (b > 0 ? 1 : 0)) & mask
            unsure = (unsure << 1 | (abs(b) < FSKReading.least ? 1 : 0)) & mask
            guard i >= length - 1, unsure.nonzeroBitCount <= length / 8 else { continue }
            let wrong = (held ^ pattern).nonzeroBitCount
            if wrong <= errors || length - wrong <= errors { return i - length + 1 }
        }
        return nil
    }

    /// Place of the KW-46 sync bit in each seven; nil when there is none.
    static func kw46(_ bits: [Double]) -> Int? {
        // Long signals in pieces, in case the bits slip somewhere.
        let piece = 7 * 224
        for from in stride(from: 0, to: min(bits.count, 4 * piece), by: piece) {
            let part = Array(bits[from ..< min(bits.count, from + piece)])
            let scores = (0 ..< 7).map { place in
                SyncSequence.score(stride(from: place, to: part.count, by: 7).map { part[$0] })
            }
            guard let top = scores.indices.max(by: { scores[$0] < scores[$1] }) else { continue }
            // The six encrypted places must not follow the rule, as they
            // would in a test pattern or a signal at rest.
            let others = scores.indices.filter { $0 != top }.map { scores[$0] }.max() ?? 0
            if scores[top] > SyncSequence.clear, others < SyncSequence.clear { return (from + top) % 7 }
        }
        return nil
    }

    /// Start of the seven-bit characters when nearly all have four of one tone.
    static func constantWeight(_ bits: [Double]) -> Int? {
        characters(bits, length: 7, least: 0.8) { word in word.filter { $0 }.count == 4 }
    }

    /// Start of the ten-bit characters when the last three count the zeros before them.
    static func countedZeros(_ bits: [Double]) -> Int? {
        characters(bits, length: 10, least: 0.7) { word in
            word[0 ..< 7].filter { !$0 }.count == (word[7] ? 4 : 0) + (word[8] ? 2 : 0) + (word[9] ? 1 : 0)
        }
    }

    private static func characters(_ bits: [Double], length: Int, least: Double, isValid: ([Bool]) -> Bool) -> Int? {
        var best: (phase: Int, share: Double)?, kinds = Set<[Bool]>()
        for sign in [1.0, -1.0] {
            for phase in 0 ..< length {
                var good = 0, all = 0, seen = Set<[Bool]>()
                for i in stride(from: phase, through: bits.count - length, by: length) {
                    let word = bits[i ..< i + length]
                    guard word.allSatisfy({ abs($0) >= FSKReading.least }) else { continue }
                    all += 1
                    let w = word.map { $0 * sign > 0 }
                    if isValid(w) { good += 1; seen.insert(w) }
                }
                guard all >= 20 else { continue }
                let share = Double(good) / Double(all)
                if share > max(least, best?.share ?? 0) { (best, kinds) = ((phase, share), seen) }
            }
        }
        // A signal at rest repeats one or two characters, which proves little.
        return kinds.count >= 5 ? best?.phase : nil
    }
}

/// The sequence of the recurrence x^31 + x^3 + 1, as fleet broadcasts send it
/// for timing. Published; it holds no message.
///
/// Each bit is the sum of two before it, so 31 bits give all the others. The
/// 31 clearest are taken, the rest worked out from them, and compared with
/// what was received. Wrong ones among the 31 are found by turning over one
/// or two at a time.
enum SyncSequence {
    /// Least score that is not chance. In noise all the tries together
    /// pass 4.5 once in a thousand signals, and 5.3 once in twenty thousand.
    static let clear = 5.6
    private static let length = 31

    /// How well bits fit the sequence, in standard deviations of chance; 0 for too few.
    static func score(_ bits: [Double]) -> Double {
        let bits = Array(bits.prefix(256))
        // A place that hardly changes fits any rule.
        let size = bits.reduce(0) { $0 + abs($1) }
        guard bits.count >= length + 40, size > 0, abs(bits.reduce(0, +)) < 0.5 * size else { return 0 }
        // The bits may come in the order of either form of the polynomial.
        return max(score(bits, near: 3), score(bits, near: 28))
    }

    private static func score(_ bits: [Double], near: Int) -> Double {
        // Each bit as a sum of 31 unknowns, and a last one that is set when the
        // tones are the other way round.
        var sums: [UInt32] = []
        for k in bits.indices { sums.append(k < length ? 1 << UInt32(k) : sums[k - length] ^ sums[k - near]) }
        for k in sums.indices { sums[k] |= 1 << 31 }
        // The clearest bits that fix all 32 unknowns.
        var rows: [(sum: UInt32, from: UInt32)] = [], pivots: [UInt32] = [], known: [Int] = []
        for k in bits.indices.sorted(by: { abs(bits[$0]) > abs(bits[$1]) }) {
            var sum = sums[k], from: UInt32 = 1 << UInt32(known.count)
            for (row, pivot) in zip(rows, pivots) where sum & pivot != 0 {
                sum ^= row.sum
                from ^= row.from
            }
            guard sum != 0 else { continue }
            let pivot = sum & (~sum &+ 1)
            for i in rows.indices where rows[i].sum & pivot != 0 {
                rows[i].sum ^= sum
                rows[i].from ^= from
            }
            rows.append((sum, from))
            pivots.append(pivot)
            known.append(k)
            if known.count == 32 { break }
        }
        guard known.count == 32 else { return 0 }
        func isOdd(_ x: UInt32) -> Bool { x.nonzeroBitCount & 1 == 1 }
        let received = known.enumerated().reduce(UInt32(0)) { bits[$1.element] > 0 ? $0 | 1 << UInt32($1.offset) : $0 }
        let rest = bits.indices.filter { !known.contains($0) }
        // Which of the known bits each other bit is the sum of.
        let parts = rest.map { k -> UInt32 in
            var from: UInt32 = 0
            for (row, pivot) in zip(rows, pivots) where sums[k] & pivot != 0 { from ^= row.from }
            return from
        }
        let values = rest.map { bits[$0] }
        let scale = values.reduce(0) { $0 + $1 * $1 }.squareRoot()
        guard scale > 0 else { return 0 }
        var best = 0.0
        func attempt(_ state: UInt32) {
            var sum = 0.0
            for i in values.indices { sum += isOdd(parts[i] & state) ? values[i] : -values[i] }
            best = max(best, sum / scale)
        }
        attempt(received)
        for i in 0 ..< 32 {
            let one = received ^ 1 << UInt32(i)
            attempt(one)
            for j in 0 ..< i { attempt(one ^ 1 << UInt32(j)) }
        }
        return best
    }
}

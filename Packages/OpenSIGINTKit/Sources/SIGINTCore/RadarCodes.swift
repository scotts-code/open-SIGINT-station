// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// The pulse compression codes a radar puts inside its pulses, as phase
/// tables. The signal generator renders them and the intrapulse analysis
/// tests a pulse against them, so both use this one definition.
///
/// Sources: N. Levanon and E. Mozeson, "Radar Signals" (Wiley, 2004),
/// chapters 6 and 5; B. L. Lewis and F. F. Kretschmer, "A new class of
/// polyphase pulse compression codes and techniques", IEEE Trans. AES 17(3),
/// 1981 (P3, P4) and "Linear frequency modulation derived polyphase pulse
/// compression codes", IEEE Trans. AES 18(5), 1982 (P1, P2); R. L. Frank,
/// "Polyphase codes with good nonperiodic correlation properties", IEEE
/// Trans. IT 9(1), 1963; J. P. Costas, "A study of a class of detection
/// waveforms having nearly ideal range-Doppler ambiguity properties",
/// Proc. IEEE 72(8), 1984; S. W. Golomb and H. Taylor, "Constructions and
/// properties of Costas arrays", Proc. IEEE 72(9), 1984 (Welch construction).
public enum PhaseCodeFamily: String, Codable, Sendable, CaseIterable {
    /// Binary (0 or π) codes whose aperiodic sidelobes are at most 1/N of
    /// the peak. Lengths 2, 3, 4, 5, 7, 11 and 13 exist.
    case barker
    /// Frank code: N² chips, a stepped-frequency approximation of LFM.
    case frank
    /// Lewis-Kretschmer P1: Frank with the frequency steps centered on the carrier.
    case p1
    /// Lewis-Kretschmer P2: like P1 with phases symmetric in each group; N even.
    case p2
    /// Lewis-Kretschmer P3: samples of an LFM chirp's phase, M chips.
    case p3
    /// Lewis-Kretschmer P4: P3 centered on the carrier, M chips.
    case p4

    /// Name for display.
    public var displayName: String {
        switch self {
        case .barker: return "Barker"
        case .frank: return "Frank"
        case .p1: return "P1"
        case .p2: return "P2"
        case .p3: return "P3"
        case .p4: return "P4"
        }
    }

    /// Whether `order` names a code of this family. Barker's order is its
    /// length; Frank, P1 and P2 take N (N² chips); P3 and P4 take the chip
    /// count M.
    public func isValid(order: Int) -> Bool {
        switch self {
        case .barker: return PhaseCode.barkerSequences[order] != nil
        case .frank, .p1: return order >= 2
        case .p2: return order >= 2 && order % 2 == 0
        case .p3, .p4: return order >= 2
        }
    }
}

/// One phase code: a family and its order.
public struct PhaseCode: Codable, Sendable, Equatable, Hashable {
    public var family: PhaseCodeFamily
    /// Barker: the length. Frank, P1, P2: N, for N² chips. P3, P4: chips.
    public var order: Int

    public init(_ family: PhaseCodeFamily, order: Int) {
        self.family = family
        self.order = order
    }

    /// Every known Barker sequence (the length-2 one has two forms; +- is used).
    public static let barkerSequences: [Int: [Int]] = [
        2: [1, -1],
        3: [1, 1, -1],
        4: [1, 1, -1, 1],
        5: [1, 1, 1, -1, 1],
        7: [1, 1, 1, -1, -1, 1, -1],
        11: [1, 1, 1, -1, -1, -1, 1, -1, -1, 1, -1],
        13: [1, 1, 1, 1, 1, -1, -1, 1, 1, -1, 1, -1, 1],
    ]

    public var isValid: Bool { family.isValid(order: order) }

    /// Chips per pulse.
    public var chipCount: Int {
        switch family {
        case .barker, .p3, .p4: return order
        case .frank, .p1, .p2: return order * order
        }
    }

    /// "Barker-13", "Frank 16 (N=4)", "P4 64".
    public var name: String {
        switch family {
        case .barker: return "Barker-\(order)"
        case .frank, .p1, .p2: return "\(family.displayName) \(chipCount) (N=\(order))"
        case .p3, .p4: return "\(family.displayName) \(order)"
        }
    }

    /// Phase of each chip, radians, in transmission order. For Frank, P1 and
    /// P2 the chip index is (j - 1) N + i with i (1...N) the chip within a
    /// frequency step and j (1...N) the step, as in Lewis and Kretschmer.
    public func phases() -> [Double] {
        let pi = Double.pi
        switch family {
        case .barker:
            return (Self.barkerSequences[order] ?? []).map { $0 > 0 ? 0 : pi }
        case .frank, .p1, .p2:
            let n = Double(order)
            var result: [Double] = []
            result.reserveCapacity(order * order)
            for j in 1 ... max(order, 1) {
                for i in 1 ... max(order, 1) {
                    let di: Double = Double(i)
                    let dj: Double = Double(j)
                    switch family {
                    case .frank:
                        let steps: Double = (di - 1) * (dj - 1)
                        result.append(2 * pi / n * steps)
                    case .p1:
                        let scale: Double = n - (2 * dj - 1)
                        let index: Double = (dj - 1) * n + (di - 1)
                        result.append(-pi / n * scale * index)
                    default:
                        let first: Double = pi / 2 * (n - 1) / n
                        let second: Double = pi / n * (di - 1)
                        let factor: Double = n + 1 - 2 * dj
                        result.append((first - second) * factor)
                    }
                }
            }
            return result
        case .p3:
            let m = Double(order)
            return (0 ..< order).map { (k: Int) -> Double in
                let x = Double(k)
                return pi * x * x / m
            }
        case .p4:
            let m = Double(order)
            return (0 ..< order).map { (k: Int) -> Double in
                let x = Double(k)
                let quadratic: Double = pi * x * x / m
                return quadratic - pi * x
            }
        }
    }

    /// Ratio of the peak aperiodic autocorrelation sidelobe to the main
    /// peak, in dB (Barker-13: -22.3 dB).
    public func peakSidelobeDB() -> Double {
        let p = phases()
        let n = p.count
        guard n > 1 else { return -.infinity }
        var worst = 0.0
        for lag in 1 ..< n {
            var re = 0.0, im = 0.0
            for k in 0 ..< (n - lag) {
                let d = p[k + lag] - p[k]
                re += Foundation.cos(d)
                im += Foundation.sin(d)
            }
            worst = max(worst, (re * re + im * im).squareRoot())
        }
        return 20 * log10(max(worst, 1e-12) / Double(n))
    }
}

/// Costas frequency-hopping sequences.
public enum CostasArray {
    /// True when `sequence` is a permutation of 0..<n whose displacement
    /// vectors are all distinct: the Costas property, which gives a
    /// thumbtack ambiguity function.
    public static func isCostas(_ sequence: [Int]) -> Bool {
        isPermutation(sequence) && hasDistinctDifferences(sequence)
    }

    /// True when `sequence` holds each of 0..<count once.
    public static func isPermutation(_ sequence: [Int]) -> Bool {
        sequence.sorted() == Array(0 ..< sequence.count)
    }

    static func hasDistinctDifferences(_ sequence: [Int]) -> Bool {
        let n = sequence.count
        guard n > 2 else { return true }
        for lag in 1 ..< n {
            var seen = Set<Int>()
            for k in 0 ..< (n - lag) where !seen.insert(sequence[k + lag] - sequence[k]).inserted {
                return false
            }
        }
        return true
    }

    /// The exponential Welch Costas array of order p - 1 for a prime p and
    /// a primitive root g of p: element i (0-based) is g^(i+1) mod p, minus
    /// 1 so the values run 0..<p-1. Nil when g is not a primitive root.
    public static func welch(prime p: Int, root g: Int) -> [Int]? {
        guard p > 2, g > 1, g < p else { return nil }
        var value = 1
        var result: [Int] = []
        for _ in 0 ..< (p - 1) {
            value = value * g % p
            result.append(value - 1)
        }
        return isPermutation(result) ? result : nil
    }
}

// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// One block of signal as a waterfall shows it: when, where, how wide and
/// how strong. No raw I/Q is needed.
public struct BurstBlock: Sendable, Codable, Equatable {
    /// Start, s, on any clock shared by the blocks.
    public var start: Double
    public var duration: Parameter
    public var centerFrequency: Parameter
    public var width: Parameter
    /// Level, dB on the waterfall's scale, for comparing blocks.
    public var level: Parameter

    public init(start: Double, duration: Parameter, centerFrequency: Parameter, width: Parameter,
                level: Parameter = .notMeasured(reason: "level not measured")) {
        self.start = start
        self.duration = duration
        self.centerFrequency = centerFrequency
        self.width = width
        self.level = level
    }
}

/// The pattern a set of bursts makes: which come in pairs, how far apart,
/// and on which frequencies.
public struct BurstSchedule: Sendable, Codable, Equatable {
    public struct Pair: Sendable, Codable, Equatable {
        public var first: BurstBlock
        public var second: BurstBlock
        /// Start of the first to start of the second, s.
        public var spacing: Double { second.start - first.start }
    }

    /// In time order.
    public private(set) var blocks: [BurstBlock]
    public private(set) var pairs: [Pair]
    /// The separate frequencies used, Hz, lowest first.
    public private(set) var frequencies: [Double]

    /// - Parameter longestSpacing: blocks on one frequency that start
    ///   further apart than this are not a pair, s.
    public init(blocks: [BurstBlock], longestSpacing: Double = 10) {
        let sorted = blocks.sorted { $0.start < $1.start }
        self.blocks = sorted
        var pairs: [Pair] = []
        var paired = Set<Int>()
        for i in sorted.indices where !paired.contains(i) {
            for j in sorted.indices where j > i && !paired.contains(j) {
                if sorted[j].start - sorted[i].start > longestSpacing { break }
                if Self.sameFrequency(sorted[i], sorted[j]) {
                    pairs.append(Pair(first: sorted[i], second: sorted[j]))
                    paired.formUnion([i, j])
                    break
                }
            }
        }
        self.pairs = pairs
        var frequencies: [Double] = []
        var kept: [BurstBlock] = []
        for block in sorted where !kept.contains(where: { Self.sameFrequency($0, block) }) {
            guard let f = block.centerFrequency.value else { continue }
            kept.append(block)
            frequencies.append(f.value)
        }
        self.frequencies = frequencies.sorted()
    }

    /// The bursts' usual width: the median, with the median uncertainty of
    /// one block, since errors in reading edges are shared by all of them.
    public var width: Parameter {
        let widths = blocks.compactMap { $0.width.value }.filter { $0.bound == .estimate }.sorted { $0.value < $1.value }
        guard !widths.isEmpty else { return .notMeasured(reason: "no burst's width was measured") }
        let u = widths.map(\.standardUncertainty).sorted()[widths.count / 2]
        return .measured(MeasuredValue(widths[widths.count / 2].value, uncertainty: u, unit: .hertz))
    }

    private static func sameFrequency(_ a: BurstBlock, _ b: BurstBlock) -> Bool {
        guard let fa = a.centerFrequency.value, let fb = b.centerFrequency.value else { return false }
        let half = max(a.width.value?.value ?? 0, b.width.value?.value ?? 0) / 2
        return abs(fa.value - fb.value) <= max(half, 2 * (fa.standardUncertainty + fb.standardUncertainty))
    }
}

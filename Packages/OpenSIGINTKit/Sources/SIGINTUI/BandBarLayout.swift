// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Where the spectrum ends and the waterfall starts, with the band plan
/// bars between them. With both bars off the two are the same.
public struct BandBarGeometry: Equatable, Sendable {
    public static let barHeight = 17.0

    /// The bottom of the spectrum.
    public var split: Double
    public var showsBands: Bool
    public var showsModes: Bool

    public init(split: Double, showsBands: Bool, showsModes: Bool) {
        self.split = split
        self.showsBands = showsBands
        self.showsModes = showsModes
    }

    public enum Bar: Equatable, Sendable { case bands, modes }

    public var barsHeight: Double { Self.barHeight * ((showsBands ? 1 : 0) + (showsModes ? 1 : 0)) }
    public var waterfallTop: Double { split + barsHeight }
    public var modesTop: Double { split + (showsBands ? Self.barHeight : 0) }

    /// The bar at `y`, or nil on the spectrum or the waterfall.
    public func bar(at y: Double) -> Bar? {
        guard y >= split, y < waterfallTop else { return nil }
        return showsBands && y < split + Self.barHeight ? .bands : .modes
    }
}

/// The two bars laid out for one view: blocks, edges, marks and the labels
/// that fit. Positions are points from the left edge.
public struct BandBarLayout: Equatable, Sendable {
    public struct Label: Equatable, Sendable {
        public var text: String
        /// The middle of the text.
        public var x: Double
        public var width: Double
    }

    public struct Block: Equatable, Sendable {
        /// The first entry, when several narrow ones share the block.
        public var entry: BandBarEntry
        /// How many entries share the block.
        public var count = 1
        public var lower: Double
        public var upper: Double
        public var label: Label?

        public var width: Double { upper - lower }
    }

    public struct Mark: Equatable, Sendable {
        public var entry: BandBarEntry
        public var lower: Double
        public var upper: Double
    }

    public struct MarkLabel: Equatable, Sendable {
        public var label: Label
        /// Drawn on the mark itself, so it needs dark text.
        public var isOnMark: Bool
    }

    public private(set) var bands: [Block] = []
    public private(set) var modes: [Block] = []
    /// Where the amateur rules change.
    public private(set) var ruleEdges: [Double] = []
    public private(set) var marks: [Mark] = []
    public private(set) var markLabels: [MarkLabel] = []

    /// The narrow entries before they were joined, for pointing at.
    private var modePieces: [Block] = []
    private var allMarks: [Mark] = []

    /// Room for the "Band" and "Expect" tags at the left.
    public static let tagWidth = 46.0
    static let thinnest = 22.0
    static let labelPadding = 10.0

    /// - Parameter measure: the width of a text in the bars' font.
    public init(plan: BandBarPlan, lowHz: Double, highHz: Double, width: Double, measure: (String) -> Double) {
        guard highHz > lowHz, width > 0 else { return }
        func x(_ hertz: Double) -> Double { (hertz - lowHz) / (highHz - lowHz) * width }

        bands = Self.pieces(plan.bands, width: width, x: x)
        for i in bands.indices {
            bands[i].label = Self.fit([bands[i].entry.name, bands[i].entry.short], from: max(bands[i].lower, Self.tagWidth + 2),
                                      to: bands[i].upper, measure: measure)
        }

        modePieces = Self.pieces(plan.modes, width: width, x: x)
        modes = Self.joinThin(modePieces, width: width)
        ruleEdges = Array(Set(plan.rules.flatMap { [x($0.lowerMHz * 1e6), x($0.upperMHz * 1e6)] })).filter { $0 > 0 && $0 < width }.sorted()

        for channel in plan.channels {
            let lower = x(channel.lowerHz), upper = x(channel.upperHz)
            guard upper > -1, lower < width + 1 else { continue }
            let middle = (lower + upper) / 2
            allMarks.append(Mark(entry: channel, lower: min(lower, middle - 1), upper: max(upper, middle + 1)))
        }
        let runs = modes.filter { $0.count > 1 }
        marks = allMarks.filter { mark in
            mark.upper > Self.tagWidth + 2 && mark.lower < width
                && !runs.contains { mark.lower >= $0.lower - 1 && mark.upper <= $0.upper + 1 }
        }
        var used = marks.map { ($0.lower - 1, $0.upper + 1) }
        labelMarks(width: width, used: &used, measure: measure)
        labelModes(used: used, measure: measure)
    }

    /// The entry under `x`. On the modes bar a channel wins when the pointer
    /// is within 6 points of it.
    public func entry(at x: Double, in bar: BandBarGeometry.Bar) -> BandBarEntry? {
        if bar == .modes {
            let near = allMarks.map { ($0.entry, max($0.lower - x, x - $0.upper, 0)) }.min { $0.1 < $1.1 }
            if let near, near.1 < 6 { return near.0 }
        }
        return (bar == .bands ? bands : modePieces).first { $0.lower <= x && x <= $0.upper }?.entry
    }

    // MARK: - Steps

    /// Splits the width so each stretch belongs to the narrowest entry
    /// there. Fillers give way to anything else.
    private static func pieces(_ entries: [BandBarEntry], width: Double, x: (Double) -> Double) -> [Block] {
        var visible: [Block] = []
        var edges: Set<Double> = [0, width]
        for entry in entries {
            let lower = x(entry.lowerHz), upper = x(entry.upperHz)
            guard upper > 0, lower < width else { continue }
            visible.append(Block(entry: entry, lower: lower, upper: upper))
            edges.insert(max(0, lower))
            edges.insert(min(width, upper))
        }
        let sorted = edges.sorted()
        var pieces: [Block] = []
        for (start, end) in zip(sorted, sorted.dropFirst()) {
            let middle = (start + end) / 2
            let best = visible.filter { $0.lower <= middle && middle <= $0.upper }.min {
                $0.entry.isFiller == $1.entry.isFiller ? $0.width < $1.width : !$0.entry.isFiller
            }
            guard let best else { continue }
            if let last = pieces.last, last.entry == best.entry, last.upper == start {
                pieces[pieces.count - 1].upper = end
            } else {
                pieces.append(Block(entry: best.entry, lower: start, upper: end))
            }
        }
        return pieces
    }

    /// Neighbors too narrow to label become one block. Pieces cut by the
    /// view's edge are left alone.
    private static func joinThin(_ pieces: [Block], width: Double) -> [Block] {
        var blocks: [Block] = []
        var lastIsThin = false
        for piece in pieces {
            let thin = piece.width < thinnest && piece.lower > 0 && piece.upper < width
            if thin, lastIsThin, let last = blocks.last, piece.lower - last.upper < 6 {
                blocks[blocks.count - 1].upper = piece.upper
                blocks[blocks.count - 1].count += 1
            } else {
                blocks.append(piece)
            }
            lastIsThin = thin
        }
        return blocks
    }

    private static func fit(_ texts: [String], from lower: Double, to upper: Double, measure: (String) -> Double) -> Label? {
        for text in texts where !text.isEmpty {
            let width = measure(text)
            if width + labelPadding <= upper - lower { return Label(text: text, x: (lower + upper) / 2, width: width) }
        }
        return nil
    }

    /// Which channel names a group of close ones.
    static func importance(_ name: String) -> Int {
        if ["FT8", "APRS", "Distress"].contains(where: name.contains) { return 3 }
        if name.contains("calling") { return 2 }
        return name.contains("WSPR") || name.contains("FT4") ? 1 : 0
    }

    private mutating func labelMarks(width: Double, used: inout [(Double, Double)], measure: (String) -> Double) {
        var groups: [[Mark]] = []
        var end = -Double.infinity
        for mark in marks {
            if !groups.isEmpty, mark.lower - end < 14, mark.upper - mark.lower <= 30 {
                groups[groups.count - 1].append(mark)
                end = max(end, mark.upper)
            } else {
                groups.append([mark])
                end = mark.upper
            }
        }
        // Most important first; equal ones keep their order.
        func rank(_ group: [Mark]) -> Int { group.map { Self.importance($0.entry.name) }.max() ?? 0 }
        let order: [Int] = groups.indices.sorted { a, b in
            let rankA = rank(groups[a]), rankB = rank(groups[b])
            return rankA == rankB ? a < b : rankA > rankB
        }
        for index in order {
            let group: [Mark] = groups[index]
            let rank = rank(group)
            guard let top = group.first(where: { Self.importance($0.entry.name) == rank }) else { continue }
            let lower = group.map(\.lower).min() ?? 0, upper = group.map(\.upper).max() ?? 0
            let more = group.count > 1 ? ", \(group.count - 1) more" : ""
            for text in [top.entry.name + more, top.entry.short + more, top.entry.short] {
                let textWidth = measure(text)
                if group.count == 1, textWidth + 8 <= min(upper, width) - max(lower, Self.tagWidth) {
                    let middle = (min(upper, width) + max(lower, Self.tagWidth)) / 2
                    markLabels.append(MarkLabel(label: Label(text: text, x: middle, width: textWidth), isOnMark: true))
                    break
                }
                let start = upper + 1, stop = start + textWidth + 6
                if start >= Self.tagWidth, stop < width, !used.contains(where: { start < $0.1 - 2 && stop > $0.0 }) {
                    markLabels.append(MarkLabel(label: Label(text: text, x: (start + stop) / 2, width: textWidth), isOnMark: false))
                    used.append((start, stop))
                    break
                }
            }
        }
    }

    /// Puts each block's label in the free gap nearest its middle.
    private mutating func labelModes(used: [(Double, Double)], measure: (String) -> Double) {
        for i in modes.indices {
            let block = modes[i]
            var gaps = [(max(block.lower, Self.tagWidth + 6), block.upper)]
            for taken in used {
                gaps = gaps.flatMap { gap in
                    taken.1 <= gap.0 || taken.0 >= gap.1 ? [gap] : [(gap.0, taken.0), (taken.1, gap.1)]
                }
            }
            let middle = (block.lower + block.upper) / 2
            let texts = block.count > 1 ? ["\(block.count) uses, zoom in", "\(block.count) uses"] : [block.entry.name, block.entry.short]
            for text in texts where !text.isEmpty {
                let textWidth = measure(text), half = (textWidth + Self.labelPadding) / 2
                let places = gaps.filter { $0.1 - $0.0 >= half * 2 }.map { min(max(middle, $0.0 + half), $0.1 - half) }
                if let place = places.min(by: { abs($0 - middle) < abs($1 - middle) }) {
                    modes[i].label = Label(text: text, x: place, width: textWidth)
                    break
                }
            }
        }
    }
}

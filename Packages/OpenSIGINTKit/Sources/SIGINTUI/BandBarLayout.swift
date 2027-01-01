// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// Where the spectrum ends and the waterfall starts, with the band plan
/// bars between them. With all bars off the two are the same.
public struct BandBarGeometry: Equatable, Sendable {
    public static let barHeight = 17.0

    /// The bottom of the spectrum.
    public var split: Double
    public var showsBands: Bool
    public var showsModes: Bool
    public var showsChannels: Bool
    public var showsMine: Bool
    public var showsMemories: Bool
    /// The name tags of the running decoders.
    public var showsDecoders: Bool

    public init(split: Double, showsBands: Bool, showsModes: Bool, showsChannels: Bool, showsMine: Bool = false,
                showsMemories: Bool = false, showsDecoders: Bool = false) {
        self.split = split
        self.showsBands = showsBands
        self.showsModes = showsModes
        self.showsChannels = showsChannels
        self.showsMine = showsMine
        self.showsMemories = showsMemories
        self.showsDecoders = showsDecoders
    }

    public enum Bar: Equatable, Sendable, CaseIterable { case bands, modes, channels, mine, memories, decoders }

    /// The bars shown, top to bottom.
    public var bars: [Bar] {
        Bar.allCases.filter { bar in
            switch bar {
            case .bands: return showsBands
            case .modes: return showsModes
            case .channels: return showsChannels
            case .mine: return showsMine
            case .memories: return showsMemories
            case .decoders: return showsDecoders
            }
        }
    }

    public var barsHeight: Double { Self.barHeight * Double(bars.count) }
    public var waterfallTop: Double { split + barsHeight }

    /// Where `bar` starts, or nil when it is not shown.
    public func top(of bar: Bar) -> Double? {
        bars.firstIndex(of: bar).map { split + Self.barHeight * Double($0) }
    }

    /// The bar at `y`, or nil on the spectrum or the waterfall.
    public func bar(at y: Double) -> Bar? {
        guard y >= split, y < waterfallTop else { return nil }
        return bars[min(Int((y - split) / Self.barHeight), bars.count - 1)]
    }
}

/// The bars laid out for one view: blocks, edges, marks and the labels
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

    /// A channel on the channels bar.
    public struct Mark: Equatable, Sendable {
        public var entry: BandBarEntry
        public var lower: Double
        public var upper: Double
        /// Its number, when all numbers fit.
        public var number: Label?
        /// Its name, beside the mark.
        public var name: Label?

        var middle: Double { (lower + upper) / 2 }
    }

    public private(set) var bands: [Block] = []
    /// Labels and edges of the modes bar; narrow neighbors share a block.
    public private(set) var modes: [Block] = []
    /// The same bar before narrow entries were joined, for their colors.
    public private(set) var modePieces: [Block] = []
    /// Where the amateur rules change.
    public private(set) var ruleEdges: [Double] = []
    public private(set) var channels: [Mark] = []
    /// The user's own bands and uses, then the channels drawn over them.
    public private(set) var mineBlocks: [Block] = []
    public private(set) var mineChannels: [Mark] = []

    /// Room for the "Band", "Expect", "Channel" and "Mine" tags at the left.
    public static let tagWidth = 50.0
    static let thinnest = 22.0
    static let labelPadding = 10.0

    /// - Parameter measure: the width of a text in the bars' font.
    public init(plan: BandBarPlan, lowHz: Double, highHz: Double, width: Double, measure: (String) -> Double) {
        self.init(plan: plan, width: highHz > lowHz ? width : 0, x: { ($0 - lowHz) / (highHz - lowHz) * width }, measure: measure)
    }

    /// With any scale, such as the Band Plan window's logarithmic one.
    /// - Parameters:
    ///   - x: where a frequency lies, points from the left.
    ///   - names: whether a channel may get a name.
    init(plan: BandBarPlan, width: Double, x: (Double) -> Double, names: (BandBarEntry) -> Bool = { _ in true },
         measure: (String) -> Double) {
        guard width > 0 else { return }

        bands = Self.pieces(plan.bands, width: width, x: x)
        for i in bands.indices { bands[i].label = Self.label(for: bands[i], measure: measure) }

        modePieces = Self.pieces(plan.modes, width: width, x: x)
        modes = Self.joinThin(modePieces, width: width)
        for i in modes.indices { modes[i].label = Self.label(for: modes[i], measure: measure) }
        ruleEdges = Array(Set(plan.rules.flatMap { [x($0.lowerMHz * 1e6), x($0.upperMHz * 1e6)] })).filter { $0 > 0 && $0 < width }.sorted()

        // The user's channels are placed with the same steps, then set aside.
        placeChannels(plan.mine.filter { $0.channelHertz != nil }, width: width, x: x, names: names, measure: measure)
        mineChannels = channels
        placeChannels(plan.channels, width: width, x: x, names: names, measure: measure)

        var used: [(Double, Double)] = []
        for mark in mineChannels {
            used.append((mark.lower, mark.upper))
            guard let name = mark.name else { continue }
            let half: Double = name.width / 2 + 3
            used.append((name.x - half, name.x + half))
        }
        mineBlocks = Self.pieces(plan.mine.filter { $0.channelHertz == nil }, width: width, x: x)
        for i in mineBlocks.indices {
            var free = mineBlocks[i]
            (free.lower, free.upper) = Self.widestGap(from: max(free.lower, Self.tagWidth + 2), to: free.upper, between: used)
            mineBlocks[i].label = Self.label(for: free, measure: measure)
        }
    }

    /// The widest stretch that `used` leaves empty.
    private static func widestGap(from lower: Double, to upper: Double, between used: [(Double, Double)]) -> (Double, Double) {
        var best = (lower, lower), start = lower
        for (left, right) in used.sorted(by: { $0.0 < $1.0 }) where right > lower && left < upper {
            if left - start > best.1 - best.0 { best = (start, left) }
            start = max(start, right)
        }
        return upper - start > best.1 - best.0 ? (start, upper) : best
    }

    private mutating func placeChannels(_ entries: [BandBarEntry], width: Double, x: (Double) -> Double,
                                        names: (BandBarEntry) -> Bool, measure: (String) -> Double) {
        channels = []
        for channel in entries {
            let lower = x(channel.lowerHz), upper = x(channel.upperHz)
            guard upper > Self.tagWidth, lower < width else { continue }
            let middle = (lower + upper) / 2
            channels.append(Mark(entry: channel, lower: min(lower, middle - 1), upper: max(upper, middle + 1)))
        }
        channels.sort { $0.middle < $1.middle }
        separateNumbered()
        let numbered = numberChannels(width: width, measure: measure)
        nameChannels(width: width, numbered: numbered, names: names, measure: measure)
    }

    /// The entry under `x`; for channels, the one within 7 points whose
    /// middle is nearest.
    public func entry(at x: Double, in bar: BandBarGeometry.Bar) -> BandBarEntry? {
        func nearest(_ marks: [Mark]) -> BandBarEntry? {
            marks.filter { $0.lower - 7 < x && x < $0.upper + 7 }.min { abs($0.middle - x) < abs($1.middle - x) }?.entry
        }
        func block(_ blocks: [Block]) -> BandBarEntry? { blocks.first { $0.lower <= x && x <= $0.upper }?.entry }
        switch bar {
        case .bands: return block(bands)
        case .modes: return block(modePieces)
        case .channels: return nearest(channels)
        case .mine: return nearest(mineChannels) ?? block(mineBlocks)
        // Laid out on its own: see `MemoryBarLayout`.
        case .memories: return nil
        case .decoders: return nil
        }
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

    /// The longest label that fits between the tag and the block's end.
    private static func label(for block: Block, measure: (String) -> Double) -> Label? {
        let texts = block.count > 1 ? ["\(block.count) uses, zoom in", "\(block.count) uses"] : [block.entry.name, block.entry.short]
        let lower = max(block.lower, tagWidth + 2)
        for text in texts where !text.isEmpty {
            let width = measure(text)
            if width + labelPadding <= block.upper - lower { return Label(text: text, x: (lower + block.upper) / 2, width: width) }
        }
        return nil
    }

    // MARK: - Channels

    /// Channels of one service can be wider than their spacing (GMRS); their
    /// marks end halfway to the next one.
    private mutating func separateNumbered() {
        let numbered = channels.indices.filter { channels[$0].entry.number != nil }
        let middles = channels.map(\.middle)
        for (a, b) in zip(numbered, numbered.dropFirst()) {
            let half = (middles[a] + middles[b]) / 2
            if channels[a].upper > half - 1 { channels[a].upper = max(half - 1, middles[a] + 1) }
            if channels[b].lower < half + 1 { channels[b].lower = min(half + 1, middles[b] - 1) }
        }
    }

    /// Numbers appear for a whole service at once, when each fits.
    /// - Returns: the services that got them.
    private mutating func numberChannels(width: Double, measure: (String) -> Double) -> Set<String> {
        var widths: [String: Double] = [:]
        var gaps: [String: Double] = [:]
        var last: (middle: Double, service: String)?
        for mark in channels {
            guard let number = mark.entry.number, let service = mark.entry.service else { continue }
            widths[service] = max(widths[service] ?? 0, measure(number) + 4)
            if let last {
                let gap = mark.middle - last.middle
                gaps[service] = min(gaps[service] ?? .infinity, gap)
                gaps[last.service] = min(gaps[last.service] ?? .infinity, gap)
            }
            last = (mark.middle, service)
        }
        let fitting = Set(widths.filter { $0.value <= gaps[$0.key] ?? .infinity }.keys)
        for i in channels.indices {
            guard let number = channels[i].entry.number, let service = channels[i].entry.service, fitting.contains(service) else { continue }
            let textWidth = measure(number), middle = channels[i].middle
            guard middle - textWidth / 2 > Self.tagWidth, middle + textWidth / 2 < width else { continue }
            channels[i].number = Label(text: number, x: middle, width: textWidth)
        }
        return fitting
    }

    /// Which channels get their name first.
    static func importance(_ entry: BandBarEntry) -> Int {
        if entry.isOwn { return 4 }
        let name = entry.name
        if ["FT8", "APRS", "ADS-B", "Distress", "mergency"].contains(where: name.contains) { return 3 }
        if name.contains("alling") { return 2 }
        return name.contains("WSPR") || name.contains("FT4") ? 1 : 0
    }

    /// Names go right of their mark, else left, else are shortened, else
    /// left out. They may cover plain marks, but no number, name or mark of
    /// another named channel.
    private mutating func nameChannels(width: Double, numbered: Set<String>, names: (BandBarEntry) -> Bool, measure: (String) -> Double) {
        let named = channels.indices.filter { !channels[$0].entry.isMinor }
        var used: [(Double, Double)] = named.map { (channels[$0].lower - 1, channels[$0].upper + 1) }
        for mark in channels {
            if let number = mark.number { used.append((number.x - number.width / 2 - 2, number.x + number.width / 2 + 2)) }
        }
        let order = named.filter { names(channels[$0].entry) }.sorted { a, b in
            let rankA = Self.importance(channels[a].entry), rankB = Self.importance(channels[b].entry)
            return rankA == rankB ? a < b : rankA > rankB
        }
        /// Marks whose name is in a neighbor's label.
        var shared: Set<Int> = []
        for i in order where !shared.contains(i) {
            let entry = channels[i].entry
            var suffix = ""
            if let number = entry.number, !numbered.contains(entry.service ?? "") { suffix = ", ch. \(number)" }
            for text in [entry.name, entry.short] where channels[i].name == nil {
                let textWidth = measure(text + suffix), room = textWidth + 6
                for start in [channels[i].upper + 1, channels[i].lower - 1 - room] {
                    let stop = start + room
                    guard start >= Self.tagWidth, stop <= width, !used.contains(where: { start < $0.1 - 1 && stop > $0.0 + 1 }) else { continue }
                    channels[i].name = Label(text: text + suffix, x: (start + stop) / 2, width: textWidth)
                    used.append((start, stop))
                    break
                }
            }
            // Crowded out by the next mark: one label for both, in their order.
            guard channels[i].name == nil, entry.number == nil, let next = named.first(where: { $0 > i }),
                  channels[next].name == nil, channels[next].entry.number == nil, channels[next].entry.family == entry.family,
                  names(channels[next].entry), channels[next].lower - channels[i].upper < 8 else { continue }
            let text = entry.short + ", " + channels[next].entry.short
            let textWidth = measure(text), room = textWidth + 6
            for start in [channels[next].upper + 1, channels[i].lower - 1 - room] {
                let stop = start + room
                guard start >= Self.tagWidth, stop <= width, !used.contains(where: { start < $0.1 - 1 && stop > $0.0 + 1 }) else { continue }
                channels[i].name = Label(text: text, x: (start + stop) / 2, width: textWidth)
                used.append((start, stop))
                shared.insert(next)
                break
            }
        }
    }
}

// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

/// Frequencies visited, for Back and Forward, like a web browser's history:
/// going back and then somewhere new drops the frequencies ahead. Kept for
/// one session only.
public struct FrequencyHistory: Equatable, Sendable {
    /// Oldest first.
    public private(set) var entries: [Double] = []
    /// The entry in use, or nil before the first.
    public private(set) var index: Int?
    /// How many entries are kept; the oldest go first.
    public var limit: Int
    /// Frequencies this close count as the same place, Hz.
    public var tolerance: Double

    public init(limit: Int = 30, tolerance: Double = 1) {
        self.limit = max(limit, 2)
        self.tolerance = tolerance
    }

    public var current: Double? { index.map { entries[$0] } }
    public var canGoBack: Bool { (index ?? 0) > 0 }
    public var canGoForward: Bool { index.map { $0 < entries.count - 1 } ?? false }

    /// Notes a frequency arrived at. The same as the current one changes
    /// nothing, so arriving where Back or Forward sent you adds no entry.
    public mutating func record(_ frequency: Double) {
        if let current, abs(current - frequency) <= tolerance { return }
        if let index { entries.removeSubrange((index + 1)...) }
        entries.append(frequency)
        if entries.count > limit { entries.removeFirst(entries.count - limit) }
        index = entries.count - 1
    }

    /// Steps back one entry and returns it, or nil at the oldest.
    public mutating func back() -> Double? {
        guard canGoBack, let index else { return nil }
        self.index = index - 1
        return entries[index - 1]
    }

    /// Steps forward one entry and returns it, or nil at the newest.
    public mutating func forward() -> Double? {
        guard canGoForward, let index else { return nil }
        self.index = index + 1
        return entries[index + 1]
    }

    /// Jumps to entry `position` (as in `entries`) and returns it.
    public mutating func go(to position: Int) -> Double? {
        guard entries.indices.contains(position) else { return nil }
        index = position
        return entries[position]
    }
}

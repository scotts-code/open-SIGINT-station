// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// A noise source the user has found and named, such as "LED light",
/// recognized later by the spacing of its lines.
///
/// Strength doesn't count: moving a power cord changes it by tens of
/// decibels. Neither do the frequencies of single lines, which wander. Other
/// devices can share a spacing, so a match only ever "looks like" the source.
public struct NamedNoiseSource: Sendable, Equatable, Codable, Identifiable {
    public var id: UUID
    public var name: String
    /// Smallest and largest spacing seen while it was named, hertz.
    public private(set) var lowestSpacing: Double
    public private(set) var highestSpacing: Double

    /// A supply without a crystal drifts with temperature and load. A comb
    /// may lie this far outside the spacings seen, as a share of them.
    static let drift = 0.002
    /// Widest the spacings seen may spread, so that following a drifting
    /// source can't end up matching everything.
    static let widest = 0.02

    public init(id: UUID = UUID(), name: String, comb: SpectralComb) {
        self.id = id
        self.name = name
        lowestSpacing = comb.spacing.value
        highestSpacing = comb.spacing.value
    }

    /// Middle of the spacings seen, hertz.
    public var spacing: Double { (lowestSpacing + highestSpacing) / 2 }

    /// How far a comb's spacing is from those seen, hertz. Nil when it is too
    /// far to be this source.
    public func distance(to comb: SpectralComb) -> Double? {
        let value = comb.spacing.value
        // A poor measurement must not match everything near it.
        guard comb.spacing.standardUncertainty <= Self.drift * value else { return nil }
        let outside = max(lowestSpacing - value, value - highestSpacing, 0)
        return outside <= Self.drift * spacing + 2 * comb.spacing.standardUncertainty ? outside : nil
    }

    /// Takes in the spacing of a comb known to be this source.
    public mutating func add(_ comb: SpectralComb) {
        let low = min(lowestSpacing, comb.spacing.value), high = max(highestSpacing, comb.spacing.value)
        guard high - low <= Self.widest * low else { return }
        lowestSpacing = low
        highestSpacing = high
    }

    /// Those a comb looks like, nearest spacing first.
    public static func matches(for comb: SpectralComb, among sources: [NamedNoiseSource]) -> [NamedNoiseSource] {
        sources.compactMap { source in source.distance(to: comb).map { (source, $0, abs(source.spacing - comb.spacing.value)) } }
            .sorted { ($0.1, $0.2) < ($1.1, $1.2) }
            .map(\.0)
    }
}

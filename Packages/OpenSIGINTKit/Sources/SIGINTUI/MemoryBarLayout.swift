// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTMemories

/// A memory, or a station on a list, as the Memory bar shows it.
struct BarStation: Equatable, Sendable, Identifiable {
    var id: String
    var memory: Memory
    /// The list it is on; nil for a memory.
    var listID: UUID?

    var hertz: Double { memory.station.frequencyHz }
    var title: String { listID == nil ? memory.label + " " + memory.station.name : memory.station.name }
    /// For when the name has no room.
    var short: String { listID == nil ? memory.label : "List" }
}

/// What is pointed at or clicked on the Memory bar.
struct MemoryPick: Equatable {
    var stations: [BarStation]
    /// Clicked: the details stay until closed.
    var isPinned: Bool
}

/// The flags on the Memory bar for one view: names where there is room,
/// else numbers, else "2 here". Positions are points from the left.
struct MemoryBarLayout: Equatable, Sendable {
    struct Flag: Equatable, Sendable {
        var stations: [BarStation]
        /// Where the first one's frequency lies.
        var x: Double
        var label: String
        var lower: Double
        var upper: Double

        var isFromLists: Bool { stations.allSatisfy { $0.listID != nil } }
    }

    private(set) var flags: [Flag] = []

    /// Two closer than this share a flag: room for "12 here".
    static let closest = 54.0
    static let padding = 10.0

    /// - Parameters:
    ///   - stations: sorted by frequency.
    ///   - measure: the width of a text in the bars' font.
    init(_ stations: some Sequence<BarStation>, lowHz: Double, highHz: Double, width: Double, measure: (String) -> Double) {
        guard highHz > lowHz, width > 0 else { return }
        var groups: [(x: Double, stations: [BarStation])] = []
        for station in stations {
            let x = (station.hertz - lowHz) / (highHz - lowHz) * width
            guard x >= BandBarLayout.tagWidth, x <= width else { continue }
            if let last = groups.last, x - last.x < Self.closest {
                groups[groups.count - 1].stations.append(station)
            } else {
                groups.append((x, [station]))
            }
        }
        for (index, group) in groups.enumerated() {
            let next = index + 1 < groups.count ? groups[index + 1].x : width
            let first = group.stations[0]
            let label: String
            if group.stations.count > 1 {
                label = "\(group.stations.count) here"
            } else {
                label = measure(first.title) + Self.padding <= next - group.x - 2 ? first.title : first.short
            }
            let size = measure(label) + Self.padding
            // At the right edge it ends at the edge.
            let lower = max(min(group.x, width - size), flags.last?.upper ?? 0)
            flags.append(Flag(stations: group.stations, x: group.x, label: label, lower: lower, upper: max(lower + size, group.x + 1)))
        }
    }

    func flag(at x: Double) -> Flag? { flags.last { $0.lower - 3 <= x && x <= $0.upper + 3 } }
}

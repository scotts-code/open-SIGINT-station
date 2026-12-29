// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// The IQ recordings made since the app opened, for the Recordings heading.
/// Kept by name, so moving one to the save folder doesn't count it twice.
/// Automatic event and carrier saves are not in it.
struct SessionRecordings: Equatable {
    struct Entry: Equatable {
        var bytes: Int64
        var scheduled: Bool
    }

    private(set) var entries: [String: Entry] = [:]

    mutating func note(name: String, bytes: Int64, scheduled: Bool) {
        entries[name] = Entry(bytes: bytes, scheduled: scheduled)
    }

    /// "3 this session · 1.2 GB", "2 this session + 1 scheduled · 58 GB",
    /// or nil before the first one.
    var summary: String? {
        guard !entries.isEmpty else { return nil }
        let scheduled = entries.values.filter(\.scheduled).count
        let made = entries.count - scheduled
        var counts: [String] = []
        if made > 0 { counts.append("\(made) this session") }
        if scheduled > 0 { counts.append("\(scheduled) scheduled") }
        let bytes = entries.values.reduce(Int64(0)) { $0 + $1.bytes }
        return counts.joined(separator: " + ") + (bytes > 0 ? " · " + Self.size(bytes) : "")
    }

    /// Decimal units, as Finder shows sizes.
    static func size(_ bytes: Int64) -> String {
        let value = Double(bytes)
        switch value {
        case ..<999.5e3: return String(format: "%.0f KB", max(value / 1e3, 1))
        case ..<999.5e6: return String(format: "%.0f MB", value / 1e6)
        case ..<99.95e9: return String(format: "%.1f GB", value / 1e9)
        default: return String(format: "%.0f GB", value / 1e9)
        }
    }
}

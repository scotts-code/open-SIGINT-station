// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// Writes the times in the Decoders window in UTC and in the Mac's own time
/// zone. Where the two fall on different days, both get their date.
struct DecodeClock: Sendable {
    /// The Mac's time zone, also after it changes while the app runs.
    static let shared = DecodeClock(timeZone: .autoupdatingCurrent)

    private let utcTime: DateFormatter
    private let utcDated: DateFormatter
    private let utcFull: DateFormatter
    private let localTime: DateFormatter
    private let localDated: DateFormatter
    private let localFull: DateFormatter

    init(timeZone: TimeZone) {
        let utc = TimeZone(identifier: "UTC") ?? .gmt
        utcTime = Self.formatter("HH:mm:ss", utc)
        utcDated = Self.formatter("MMM d, HH:mm:ss", utc)
        utcFull = Self.formatter("MMM d, yyyy, HH:mm:ss", utc)
        localTime = Self.formatter("HH:mm:ss", timeZone)
        localDated = Self.formatter("MMM d, HH:mm:ss", timeZone)
        localFull = Self.formatter("MMM d, yyyy, HH:mm:ss", timeZone)
    }

    /// "02:49:12", or "Dec 31, 02:49:12" when the local date is another one.
    func utcText(_ date: Date) -> String {
        (datesDiffer(date) ? utcDated : utcTime).string(from: date)
    }

    /// "14:49:12", or "Dec 30, 21:49:12" when the UTC date is another one.
    func localText(_ date: Date) -> String {
        (datesDiffer(date) ? localDated : localTime).string(from: date)
    }

    /// Both times of day in one phrase, for a status line.
    func both(_ date: Date) -> String {
        "\(utcText(date)) UTC (\(localText(date)) local)"
    }

    /// Both times with their full dates and the local time zone, for a help tag.
    func full(_ date: Date) -> String {
        let zone = localFull.timeZone.map { $0.abbreviation(for: date) ?? $0.identifier } ?? ""
        return "\(utcFull.string(from: date)) UTC\n\(localFull.string(from: date)) local time (\(zone))"
    }

    private func datesDiffer(_ date: Date) -> Bool {
        utcDated.string(from: date).prefix { $0 != "," } != localDated.string(from: date).prefix { $0 != "," }
    }

    private static func formatter(_ format: String, _ zone: TimeZone) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = zone
        f.dateFormat = format
        return f
    }

    /// The local time for a CSV file, with its distance from UTC:
    /// "2026-12-30T21:49:12-05:00".
    static func csvFormatter(_ zone: TimeZone) -> ISO8601DateFormatter {
        let f = ISO8601DateFormatter()
        f.timeZone = zone
        return f
    }
}

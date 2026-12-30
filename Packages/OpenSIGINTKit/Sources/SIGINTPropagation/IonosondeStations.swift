// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// When a station in the latest list last reported, and where the
/// observatory is. Taken from each download and kept in memory only: it is
/// used to flag stations that have gone quiet and to suggest a reporting
/// one close to them. Nothing about the user's own position is involved.
public struct IonosondeStationReport: Sendable, Equatable {
    public var lastReport: Date
    /// Degrees north.
    public var latitude: Double?
    /// Degrees east, either -180...180 or 0...360 as the feed sends it.
    public var longitude: Double?

    public init(lastReport: Date, latitude: Double? = nil, longitude: Double? = nil) {
        self.lastReport = lastReport
        self.latitude = latitude
        self.longitude = longitude
    }

    /// Great-circle distance in kilometers, when both positions are known.
    public func kilometers(to other: IonosondeStationReport) -> Double? {
        guard let lat1 = latitude, let lon1 = longitude, let lat2 = other.latitude, let lon2 = other.longitude else { return nil }
        let r = Double.pi / 180
        let dLat = (lat2 - lat1) * r
        let dLon = (lon2 - lon1) * r
        let a = sin(dLat / 2) * sin(dLat / 2) + cos(lat1 * r) * cos(lat2 * r) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * 6_371 * atan2(sqrt(a), sqrt(max(1 - a, 0)))
    }
}

extension PropagationArchive {
    /// A station is silent when its last report is this much older than the
    /// newest report in the list.
    public static let silentAfter: TimeInterval = 24 * 3600

    /// The newest report in the latest list. Silence is measured from it,
    /// not from the clock, so an old list does not make every station look
    /// silent.
    public var newestStationReport: Date? { stationReports.values.map(\.lastReport).max() }

    /// The last report of a silent station, or nil when it is reporting or
    /// its state is not known (no list downloaded this session).
    public func silentSince(_ code: String) -> Date? {
        guard let report = stationReports[code], let newest = newestStationReport,
              newest.timeIntervalSince(report.lastReport) > Self.silentAfter else { return nil }
        return report.lastReport
    }

    /// The reporting station in the picker list closest to a station.
    public func nearestReporting(to code: String) -> (station: IonosondeStation, kilometers: Double)? {
        guard let origin = stationReports[code] else { return nil }
        var best: (station: IonosondeStation, kilometers: Double)?
        for station in stations where station.code != code && silentSince(station.code) == nil {
            guard let report = stationReports[station.code], let km = origin.kilometers(to: report) else { continue }
            if km < (best?.kilometers ?? .infinity) { best = (station, km) }
        }
        return best
    }
}

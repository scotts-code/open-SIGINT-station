// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// Everything fetched so far, merged by time and trimmed to the days kept.
/// Saved as JSON next to the session in Application Support, so the
/// timeline still has its context after a relaunch or with no network.
public struct PropagationArchive: Codable, Sendable, Equatable {
    public var kp: [KpReading] = []
    /// The 1-minute estimate, thinned to one value per 15 minutes once it is
    /// older than 6 hours.
    public var kpEstimate: [KpReading] = []
    public var solarFlux: [SolarFluxReading] = []
    /// One-minute values for the last day, then the highest per 5 minutes.
    public var xrays: [XRayReading] = []
    public var flares: [FlareEvent] = []
    /// Readings of the followed station (and of any station followed
    /// before, until they age out).
    public var ionosonde: [IonosondeReading] = []
    /// The latest station list, for the picker.
    public var stations: [IonosondeStation] = []
    /// The latest value of every station in the list, not kept on disk
    /// beyond the newest download.
    public var latestByStation: [String: IonosondeReading] = [:]
    /// When each station in the latest list last reported, and where it is.
    /// Not kept on disk; see `IonosondeStationReport`.
    public var stationReports: [String: IonosondeStationReport] = [:]

    public init() {}

    public var isEmpty: Bool {
        kp.isEmpty && kpEstimate.isEmpty && solarFlux.isEmpty && xrays.isEmpty && flares.isEmpty && ionosonde.isEmpty
    }

    // MARK: Merging

    public mutating func merge(kp new: [KpReading]) { kp = Self.merged(kp, new, key: \.time) }
    public mutating func merge(kpEstimate new: [KpReading]) { kpEstimate = Self.merged(kpEstimate, new, key: \.time) }
    public mutating func merge(solarFlux new: [SolarFluxReading]) { solarFlux = Self.merged(solarFlux, new, key: \.time) }
    public mutating func merge(xrays new: [XRayReading]) { xrays = Self.merged(xrays, new, key: \.time) }
    public mutating func merge(flares new: [FlareEvent]) { flares = Self.merged(flares, new, key: \.begin) }

    /// Takes a station-list download: refreshes the picker list and the
    /// latest values, and adds the followed station's reading to its history.
    public mutating func merge(ionosondes new: [(IonosondeStation, IonosondeReading)], following station: String?) {
        guard !new.isEmpty else { return }
        var seen = Set<String>()
        stations = new.map(\.0).filter { seen.insert($0.code).inserted }.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
        latestByStation = [:]
        for (_, reading) in new {
            if let old = latestByStation[reading.station], old.time >= reading.time { continue }
            latestByStation[reading.station] = reading
        }
        if let station, let reading = latestByStation[station] {
            ionosonde = Self.merged(ionosonde, [reading]) { "\($0.station) \($0.time.timeIntervalSinceReferenceDate)" }
        }
    }

    /// Takes the report times and observatory positions from a station-list
    /// download, including stations whose latest record has no values.
    public mutating func merge(stationReports new: [String: IonosondeStationReport]) {
        guard !new.isEmpty else { return }
        stationReports = new
    }

    /// New values replace old ones with the same key; the result is sorted.
    static func merged<T, K: Hashable & Comparable>(_ old: [T], _ new: [T], key: (T) -> K) -> [T] {
        guard !new.isEmpty else { return old }
        var byKey: [K: T] = [:]
        for item in old { byKey[key(item)] = item }
        for item in new { byKey[key(item)] = item }
        return byKey.keys.sorted().compactMap { byKey[$0] }
    }

    // MARK: Trimming

    /// Drops what is older than `days` and thins the dense series.
    public mutating func trim(now: Date, days: Double) {
        let cutoff = now.addingTimeInterval(-max(days, 1) * 86_400)
        kp.removeAll { $0.time < cutoff }
        solarFlux.removeAll { $0.time < cutoff }
        flares.removeAll { $0.begin < cutoff }
        ionosonde.removeAll { $0.time < cutoff }
        kpEstimate = Self.thinned(kpEstimate.filter { $0.time >= cutoff }, before: now.addingTimeInterval(-6 * 3600),
                                  bucket: 900, time: \.time) { group in group.max { $0.kp < $1.kp } }
        xrays = Self.thinned(xrays.filter { $0.time >= cutoff }, before: now.addingTimeInterval(-86_400),
                             bucket: 300, time: \.time) { group in group.max { ($0.long ?? 0) < ($1.long ?? 0) } }
    }

    /// Keeps one item per `bucket` seconds before `before`, chosen by `pick`;
    /// newer items are kept as they are.
    static func thinned<T>(_ items: [T], before: Date, bucket: TimeInterval, time: (T) -> Date,
                           pick: ([T]) -> T?) -> [T] {
        var out: [T] = []
        var group: [T] = []
        var groupIndex: Int?
        for item in items {
            let t = time(item)
            guard t < before else {
                if let chosen = pick(group) { out.append(chosen) }
                group = []
                groupIndex = nil
                out.append(item)
                continue
            }
            let index = Int((t.timeIntervalSinceReferenceDate / bucket).rounded(.down))
            if index != groupIndex, !group.isEmpty {
                if let chosen = pick(group) { out.append(chosen) }
                group = []
            }
            groupIndex = index
            group.append(item)
        }
        if let chosen = pick(group) { out.append(chosen) }
        return out
    }

    // MARK: Queries

    /// Kp at a time: the official 3-hour value covering it, else the newest
    /// estimate at or before it (within 3 hours).
    public func kp(at time: Date) -> KpReading? {
        if let official = Self.last(kp, atOrBefore: time, time: \.time), time.timeIntervalSince(official.time) < 3 * 3600 {
            return official
        }
        if let estimate = Self.last(kpEstimate, atOrBefore: time, time: \.time), time.timeIntervalSince(estimate.time) < 3 * 3600 {
            return estimate
        }
        return nil
    }

    /// The newest Kp: the 1-minute estimate when it is newer than the last
    /// official interval's start.
    public var latestKp: KpReading? {
        switch (kp.last, kpEstimate.last) {
        case let (official?, estimate?): return estimate.time > official.time.addingTimeInterval(3 * 3600) ? estimate : official
        case let (official?, nil): return official
        case let (nil, estimate?): return estimate
        default: return nil
        }
    }

    public func solarFlux(at time: Date) -> SolarFluxReading? { Self.last(solarFlux, atOrBefore: time, time: \.time) }

    /// X-ray reading at a time, within 10 minutes.
    public func xray(at time: Date) -> XRayReading? {
        guard let reading = Self.last(xrays, atOrBefore: time, time: \.time),
              time.timeIntervalSince(reading.time) < 600 else { return nil }
        return reading
    }

    /// Flares under way at a time (between begin and end, or within an hour
    /// of the peak when the end is not known yet).
    public func flares(at time: Date) -> [FlareEvent] {
        flares.filter { flare in
            guard flare.begin <= time else { return false }
            if let end = flare.end { return time <= end }
            return time.timeIntervalSince(flare.peak ?? flare.begin) < 3600
        }
    }

    public func flares(in range: ClosedRange<Date>) -> [FlareEvent] {
        flares.filter { flare in flare.begin <= range.upperBound && (flare.end ?? flare.peak ?? flare.begin) >= range.lowerBound }
    }

    /// The followed station's reading at a time, within 90 minutes.
    public func ionosonde(_ station: String, at time: Date) -> IonosondeReading? {
        guard let reading = Self.last(ionosonde.filter { $0.station == station }, atOrBefore: time, time: \.time),
              time.timeIntervalSince(reading.time) < 5_400 else { return nil }
        return reading
    }

    public func ionosonde(_ station: String, in range: ClosedRange<Date>) -> [IonosondeReading] {
        ionosonde.filter { $0.station == station && range.contains($0.time) }
    }

    /// Binary search for the last item at or before `time` in a sorted array.
    static func last<T>(_ items: [T], atOrBefore time: Date, time key: (T) -> Date) -> T? {
        var low = 0
        var high = items.count
        while low < high {
            let mid = (low + high) / 2
            if key(items[mid]) <= time { low = mid + 1 } else { high = mid }
        }
        return low > 0 ? items[low - 1] : nil
    }

    // MARK: Storage

    enum CodingKeys: String, CodingKey { case kp, kpEstimate, solarFlux, xrays, flares, ionosonde, stations }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kp = try c.decodeIfPresent([KpReading].self, forKey: .kp) ?? []
        kpEstimate = try c.decodeIfPresent([KpReading].self, forKey: .kpEstimate) ?? []
        solarFlux = try c.decodeIfPresent([SolarFluxReading].self, forKey: .solarFlux) ?? []
        xrays = try c.decodeIfPresent([XRayReading].self, forKey: .xrays) ?? []
        flares = try c.decodeIfPresent([FlareEvent].self, forKey: .flares) ?? []
        ionosonde = try c.decodeIfPresent([IonosondeReading].self, forKey: .ionosonde) ?? []
        stations = try c.decodeIfPresent([IonosondeStation].self, forKey: .stations) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(kp, forKey: .kp)
        try c.encode(kpEstimate, forKey: .kpEstimate)
        try c.encode(solarFlux, forKey: .solarFlux)
        try c.encode(xrays, forKey: .xrays)
        try c.encode(flares, forKey: .flares)
        try c.encode(ionosonde, forKey: .ionosonde)
        try c.encode(stations, forKey: .stations)
    }

    public static func load(from url: URL) -> PropagationArchive? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try? decoder.decode(PropagationArchive.self, from: data)
    }

    public func save(to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(self).write(to: url, options: .atomic)
    }
}

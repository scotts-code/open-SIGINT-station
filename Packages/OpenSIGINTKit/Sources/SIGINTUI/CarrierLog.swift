// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTDetect
import SIGINTDisplay

/// One line of the carrier log: a carrier came on or went off, or a sweep
/// was measured. About 200 bytes each, so a year of a busy band is still
/// only megabytes. Holds no serial number or location.
public struct CarrierRecord: Codable, Sendable, Equatable, Identifiable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case on, off, sweep
    }

    public var id: UUID
    public var kind: Kind
    /// Seconds since the reference date (as everywhere in the app).
    public var time: Double
    /// Shared by a transmission's on and off records.
    public var transmission: UUID
    public var slot: Int
    public var user: String?
    public var frequency: Double
    public var bandwidth: Double
    public var snrDB: Double
    public var status: CarrierStatus
    public var modulation: ModulationClass
    public var order: Int
    public var symbolRate: Double?
    /// On the off record: how long it was on.
    public var duration: Double?
    /// The slot's period when it repeats regularly.
    public var period: Double?
    /// Set when a scan was running: where it was. With a scan, on and off
    /// times are bounded by the dwell, and a period may be the revisit time.
    public var scan: CarrierScanContext?

    public init(id: UUID = UUID(), kind: Kind, time: Double, transmission: UUID, slot: Int, user: String? = nil, frequency: Double,
                bandwidth: Double, snrDB: Double, status: CarrierStatus, modulation: ModulationClass = .unknown, order: Int = 0,
                symbolRate: Double? = nil, duration: Double? = nil, period: Double? = nil, scan: CarrierScanContext? = nil) {
        self.id = id
        self.kind = kind
        self.time = time
        self.transmission = transmission
        self.slot = slot
        self.user = user
        self.frequency = frequency
        self.bandwidth = bandwidth
        self.snrDB = snrDB
        self.status = status
        self.modulation = modulation
        self.order = order
        self.symbolRate = symbolRate
        self.duration = duration
        self.period = period
        self.scan = scan
    }
}

/// Where an automatic scan was when a carrier record was made.
public struct CarrierScanContext: Codable, Sendable, Equatable {
    /// The scan (its saved results carry the same id).
    public var scan: UUID
    public var step: Int
    public var pass: Int
    public var revisit: Bool
    /// The carrier left view because the scan moved on, not because it went off.
    public var endedByRetune: Bool

    public init(scan: UUID, step: Int, pass: Int, revisit: Bool, endedByRetune: Bool = false) {
        self.scan = scan
        self.step = step
        self.pass = pass
        self.revisit = revisit
        self.endedByRetune = endedByRetune
    }
}

/// The carrier log on disk: one JSON line per record, one file per UTC day,
/// in Application Support (never in the repository). Always kept; small.
public struct CarrierLogStore: Sendable {
    public let directory: URL?

    public init(directory: URL?) { self.directory = directory }

    static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    func fileURL(day: Date) -> URL? {
        directory?.appendingPathComponent("carriers-\(Self.dayFormatter.string(from: day)).jsonl")
    }

    public func append(_ records: [CarrierRecord]) {
        guard !records.isEmpty else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let byDay = Dictionary(grouping: records) { Self.dayFormatter.string(from: Date(timeIntervalSinceReferenceDate: $0.time)) }
        for (_, group) in byDay {
            guard let first = group.first,
                  let url = fileURL(day: Date(timeIntervalSinceReferenceDate: first.time)) else { continue }
            var data = Data()
            for record in group {
                guard let line = try? encoder.encode(record) else { continue }
                data.append(line)
                data.append(0x0A)
            }
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let handle = try? FileHandle(forWritingTo: url) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
            } else {
                try? data.write(to: url)
            }
        }
    }

    /// Records between two times, oldest first.
    public func load(from start: Double, to end: Double) -> [CarrierRecord] {
        guard end >= start else { return [] }
        let decoder = JSONDecoder()
        var out: [CarrierRecord] = []
        var day = Date(timeIntervalSinceReferenceDate: start)
        let last = Date(timeIntervalSinceReferenceDate: end)
        var seen = Set<String>()
        while day <= last.addingTimeInterval(86_400) {
            let name = Self.dayFormatter.string(from: day)
            defer { day = day.addingTimeInterval(86_400) }
            guard !seen.contains(name), let url = fileURL(day: day), let data = try? Data(contentsOf: url) else { continue }
            seen.insert(name)
            for line in data.split(separator: 0x0A) {
                guard let record = try? decoder.decode(CarrierRecord.self, from: Data(line)),
                      record.time >= start, record.time <= end else { continue }
                out.append(record)
            }
        }
        return out.sorted { $0.time < $1.time }
    }
}

/// A filter over the log.
public struct CarrierQuery: Equatable, Sendable, Codable {
    public var frequency: ClosedRange<Double>?
    /// Empty matches any.
    public var modulations: Set<ModulationClass> = []
    public var statuses: Set<CarrierStatus> = []
    public var minimumBandwidth: Double?
    public var maximumBandwidth: Double?

    public init(frequency: ClosedRange<Double>? = nil, modulations: Set<ModulationClass> = [], statuses: Set<CarrierStatus> = [],
                minimumBandwidth: Double? = nil, maximumBandwidth: Double? = nil) {
        self.frequency = frequency
        self.modulations = modulations
        self.statuses = statuses
        self.minimumBandwidth = minimumBandwidth
        self.maximumBandwidth = maximumBandwidth
    }

    public func matches(_ t: Transmission) -> Bool {
        if let frequency, !frequency.contains(t.frequency) { return false }
        if !modulations.isEmpty && !modulations.contains(t.modulation) { return false }
        if !statuses.isEmpty && !statuses.contains(t.status) { return false }
        if let minimumBandwidth, t.bandwidth < minimumBandwidth { return false }
        if let maximumBandwidth, t.bandwidth > maximumBandwidth { return false }
        return true
    }
}

/// A transmission rebuilt from its on and off records.
public struct Transmission: Sendable, Equatable, Identifiable {
    public var id: UUID
    public var slot: Int
    public var user: String?
    public var start: Double
    /// Nil while still on.
    public var end: Double?
    public var frequency: Double
    public var bandwidth: Double
    public var snrDB: Double
    public var status: CarrierStatus
    public var modulation: ModulationClass
    public var symbolRate: Double?
    public var period: Double?

    /// Pairs on and off records; the later record's measurements win.
    public static func from(_ records: [CarrierRecord]) -> [Transmission] {
        var byID: [UUID: Transmission] = [:]
        var order: [UUID] = []
        for r in records where r.kind != .sweep {
            if var t = byID[r.transmission] {
                if r.kind == .off { t.end = r.time } else { t.start = min(t.start, r.time) }
                if r.modulation != .unknown { t.modulation = r.modulation }
                t.symbolRate = r.symbolRate ?? t.symbolRate
                t.user = r.user ?? t.user
                t.period = r.period ?? t.period
                t.snrDB = max(t.snrDB, r.snrDB)
                t.frequency = r.frequency
                t.bandwidth = r.bandwidth
                byID[r.transmission] = t
            } else {
                let start = r.kind == .off ? r.time - (r.duration ?? 0) : r.time
                byID[r.transmission] = Transmission(id: r.transmission, slot: r.slot, user: r.user, start: start,
                                                    end: r.kind == .off ? r.time : nil, frequency: r.frequency,
                                                    bandwidth: r.bandwidth, snrDB: r.snrDB, status: r.status,
                                                    modulation: r.modulation, symbolRate: r.symbolRate, period: r.period)
                order.append(r.transmission)
            }
        }
        return order.compactMap { byID[$0] }
    }
}

/// Counts in one time window.
public struct CarrierWindowCount: Equatable, Sendable, Identifiable {
    public var start: Double
    public var end: Double
    /// Transmissions on at any time in the window.
    public var active: Int
    public var turnedOn: Int
    public var turnedOff: Int
    /// Sweeps measured in the window.
    public var sweeps: Int
    public var id: Double { start }
}

public enum CarrierStatistics {
    /// Counts per window of `window` seconds from `start` to `end`.
    /// Transmissions still on count as on until `end`.
    public static func counts(records: [CarrierRecord], query: CarrierQuery, from start: Double, to end: Double,
                              window: Double) -> [CarrierWindowCount] {
        guard window > 0, end > start else { return [] }
        let transmissions = Transmission.from(records).filter(query.matches)
        let sweeps = records.filter { $0.kind == .sweep && (query.frequency?.contains($0.frequency) ?? true) }
        var out: [CarrierWindowCount] = []
        var a = start
        while a < end {
            let b = min(a + window, end)
            var count = CarrierWindowCount(start: a, end: b, active: 0, turnedOn: 0, turnedOff: 0, sweeps: 0)
            for t in transmissions {
                let tEnd = t.end ?? end
                if t.start < b && tEnd >= a { count.active += 1 }
                if t.start >= a && t.start < b { count.turnedOn += 1 }
                if let e = t.end, e >= a && e < b { count.turnedOff += 1 }
            }
            count.sweeps = sweeps.filter { $0.time >= a && $0.time < b }.count
            out.append(count)
            a = b
        }
        return out
    }
}

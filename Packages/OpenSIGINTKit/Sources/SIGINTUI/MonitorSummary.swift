// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTDetect
import SIGINTDisplay

/// A summary of a period: what came on and went off, the busiest and most
/// regular slots, the noise floor and occupancy hour by hour, and the alerts.
/// Built from the carrier log, the minute samples and the alert log, so it
/// works for any period those logs still cover. Holds no serial number or
/// location.
public struct MonitorSummary: Sendable, Equatable {
    public struct SlotRow: Sendable, Equatable {
        public var slot: Int
        public var frequency: Double
        public var transmissions: Int
        public var onSeconds: Double
        public var period: Double?
        public var modulation: ModulationClass
    }

    public struct HourRow: Sendable, Equatable {
        public var start: Double
        public var floorDB: Double?
        public var occupancy: Double?
        public var turnedOn: Int
    }

    public var title: String
    public var start: Double
    public var end: Double
    public var transmissions: Int
    public var turnedOn: Int
    public var turnedOff: Int
    /// Most carriers on at once.
    public var peakActive: Int
    public var peakActiveTime: Double?
    public var sweeps: Int
    public var byModulation: [ModulationClass: Int]
    public var byStatus: [CarrierStatus: Int]
    public var busiestSlots: [SlotRow]
    /// Slots that came back at a steady period (beacons, scheduled bursts).
    public var regularSlots: [SlotRow]
    public var longest: [Transmission]
    public var hours: [HourRow]
    public var floorMinimumDB: Double?
    public var floorMedianDB: Double?
    public var floorMaximumDB: Double?
    public var meanOccupancy: Double?
    /// Minutes the station was receiving (minute samples present).
    public var minutesReceived: Int
    public var alerts: [MonitorAlert]
    /// Notes from the session itself (what it did, what failed).
    public var notes: [String]

    /// Builds the summary for `start ... end`. Records should reach back
    /// before `start` so carriers already on count.
    public init(title: String, start: Double, end: Double, records: [CarrierRecord], samples: [MonitorSample],
                alerts: [MonitorAlert], notes: [String] = [], calendar: Calendar = .current) {
        self.title = title
        self.start = start
        self.end = end
        self.notes = notes
        self.alerts = alerts.filter { $0.time >= start && $0.time <= end }.sorted { $0.time < $1.time }

        let all = Transmission.from(records)
        let inPeriod = all.filter { $0.start <= end && ($0.end ?? end) >= start }
        transmissions = inPeriod.count
        turnedOn = inPeriod.filter { $0.start >= start }.count
        turnedOff = inPeriod.filter { ($0.end.map { $0 <= end } ?? false) }.count
        sweeps = records.filter { $0.kind == .sweep && $0.time >= start && $0.time <= end }.count

        var modulations: [ModulationClass: Int] = [:]
        var statuses: [CarrierStatus: Int] = [:]
        for t in inPeriod {
            modulations[t.modulation, default: 0] += 1
            statuses[t.status, default: 0] += 1
        }
        byModulation = modulations
        byStatus = statuses

        // Most on at once: walk the on and off edges in order.
        var edges: [(Double, Int)] = []
        for t in inPeriod {
            edges.append((max(t.start, start), 1))
            edges.append((min(t.end ?? end, end), -1))
        }
        edges.sort { ($0.0, $0.1) < ($1.0, $1.1) }
        var level = 0, peak = 0
        var peakTime: Double?
        for (time, step) in edges {
            level += step
            if level > peak {
                peak = level
                peakTime = time
            }
        }
        peakActive = peak
        peakActiveTime = peakTime

        // Slots.
        var bySlot: [Int: [Transmission]] = [:]
        for t in inPeriod { bySlot[t.slot, default: []].append(t) }
        var rows: [SlotRow] = []
        for (slot, list) in bySlot {
            let on = list.reduce(0.0) { $0 + (min($1.end ?? end, end) - max($1.start, start)) }
            let period = list.compactMap(\.period).last
            let modulation = Self.mostCommon(list.map(\.modulation)) ?? .unknown
            let frequency = list.map(\.frequency).reduce(0, +) / Double(list.count)
            rows.append(SlotRow(slot: slot, frequency: frequency, transmissions: list.count, onSeconds: max(on, 0),
                                period: period, modulation: modulation))
        }
        busiestSlots = Array(rows.sorted { ($0.transmissions, $0.onSeconds) > ($1.transmissions, $1.onSeconds) }.prefix(10))
        regularSlots = Array(rows.filter { $0.period != nil && $0.transmissions >= 3 }
            .sorted { $0.transmissions > $1.transmissions }.prefix(10))
        longest = Array(inPeriod.sorted { (($0.end ?? end) - $0.start) > (($1.end ?? end) - $1.start) }.prefix(5))

        // Floor and occupancy.
        let used = samples.filter { $0.time >= start && $0.time <= end }
        minutesReceived = used.count
        let floors = used.map(\.floorDB).filter(\.isFinite).sorted()
        floorMinimumDB = floors.first
        floorMaximumDB = floors.last
        floorMedianDB = floors.isEmpty ? nil : floors[floors.count / 2]
        meanOccupancy = used.isEmpty ? nil : used.map(\.occupancy).reduce(0, +) / Double(used.count)

        var hourRows: [HourRow] = []
        let firstHour = calendar.dateInterval(of: .hour, for: Date(timeIntervalSinceReferenceDate: start))?.start
            .timeIntervalSinceReferenceDate ?? start
        var h = firstHour
        while h < end {
            let next = h + 3_600
            let inHour = used.filter { $0.time >= h && $0.time < next }
            let hourFloors = inHour.map(\.floorDB).filter(\.isFinite).sorted()
            let occupancy: Double? = inHour.isEmpty ? nil : inHour.map(\.occupancy).reduce(0, +) / Double(inHour.count)
            let ons = inPeriod.filter { $0.start >= max(h, start) && $0.start < min(next, end) }.count
            hourRows.append(HourRow(start: h, floorDB: hourFloors.isEmpty ? nil : hourFloors[hourFloors.count / 2],
                                    occupancy: occupancy, turnedOn: ons))
            h = next
        }
        hours = hourRows
    }

    static func mostCommon(_ values: [ModulationClass]) -> ModulationClass? {
        var counts: [ModulationClass: Int] = [:]
        for v in values where v != .unknown { counts[v, default: 0] += 1 }
        return counts.max { ($0.value, $1.key.rawValue) < ($1.value, $0.key.rawValue) }?.key
    }

    // MARK: Text

    /// The report as Markdown, times in `timeZone`.
    public func markdown(timeZone: TimeZone = .current) -> String {
        let clock = DateFormatter()
        clock.locale = Locale(identifier: "en_US_POSIX")
        clock.timeZone = timeZone
        clock.dateFormat = "yyyy-MM-dd HH:mm zzz"
        let hourClock = DateFormatter()
        hourClock.locale = Locale(identifier: "en_US_POSIX")
        hourClock.timeZone = timeZone
        hourClock.dateFormat = "HH:mm"
        func when(_ t: Double) -> String { clock.string(from: Date(timeIntervalSinceReferenceDate: t)) }
        func kHz(_ f: Double) -> String { String(format: "%.3f kHz", f / 1e3) }
        func dB(_ v: Double?) -> String { v.map { String(format: "%.1f", $0) } ?? "–" }

        var out = "# \(title)\n\n"
        out += "\(when(start)) to \(when(end)) (\(MonitorFormat.duration(end - start)))\n\n"
        out += "Levels are dBFS unless the receiver was calibrated. Generated by open-SIGINT-station.\n\n"

        if !notes.isEmpty {
            out += "## Session\n\n"
            for note in notes { out += "- \(note)\n" }
            out += "\n"
        }

        out += "## Overview\n\n"
        out += "| | |\n|---|---|\n"
        out += "| Time receiving | \(MonitorFormat.duration(Double(minutesReceived) * 60)) |\n"
        out += "| Transmissions | \(transmissions) |\n"
        out += "| Came on / went off | \(turnedOn) / \(turnedOff) |\n"
        out += "| Most on at once | \(peakActive)" + (peakActiveTime.map { " (at \(when($0)))" } ?? "") + " |\n"
        out += "| Sweeps measured | \(sweeps) |\n"
        out += "| Alerts | \(alerts.count) |\n"
        if let floorMedianDB {
            out += "| Noise floor (min / median / max) | \(dB(floorMinimumDB)) / \(dB(floorMedianDB)) / \(dB(floorMaximumDB)) dB |\n"
        }
        if let meanOccupancy { out += String(format: "| Mean occupancy | %.1f %% |\n", meanOccupancy * 100) }
        out += "\n"

        if !byModulation.isEmpty {
            out += "## By modulation\n\n"
            let sorted = byModulation.sorted { ($0.value, $1.key.rawValue) > ($1.value, $0.key.rawValue) }
            out += sorted.map { "\($0.key.name): \($0.value)" }.joined(separator: " · ") + "\n\n"
            let status = CarrierStatus.allCases.compactMap { s in byStatus[s].map { "\(s.name): \($0)" } }
            if !status.isEmpty { out += status.joined(separator: " · ") + "\n\n" }
        }

        if !alerts.isEmpty {
            out += "## Alerts\n\n"
            for alert in alerts.prefix(200) { out += "- \(when(alert.time)) **\(alert.ruleName)**: \(alert.message)\n" }
            if alerts.count > 200 { out += "- … and \(alerts.count - 200) more\n" }
            out += "\n"
        }

        if !busiestSlots.isEmpty {
            out += "## Busiest frequencies\n\n| Frequency | Transmissions | Time on | Modulation | Period |\n|---|---|---|---|---|\n"
            for row in busiestSlots {
                out += "| \(kHz(row.frequency)) | \(row.transmissions) | \(MonitorFormat.duration(row.onSeconds)) | "
                out += "\(row.modulation.name) | \(row.period.map { MonitorFormat.duration($0) } ?? "–") |\n"
            }
            out += "\n"
        }

        if !regularSlots.isEmpty {
            out += "## Regular carriers (beacons, scheduled bursts)\n\n"
            for row in regularSlots {
                out += "- \(kHz(row.frequency)) every \(MonitorFormat.duration(row.period ?? 0)), \(row.transmissions) times\n"
            }
            out += "\n"
        }

        if !longest.isEmpty {
            out += "## Longest transmissions\n\n"
            for t in longest {
                let length = (t.end ?? end) - t.start
                out += "- \(kHz(t.frequency)), \(t.modulation.name), \(MonitorFormat.duration(length)) from \(when(t.start))"
                out += t.end == nil ? " (still on)\n" : "\n"
            }
            out += "\n"
        }

        if hours.contains(where: { $0.floorDB != nil || $0.turnedOn > 0 }) {
            out += "## Hour by hour\n\n| Hour | Floor (dB) | Occupancy | Came on |\n|---|---|---|---|\n"
            for row in hours {
                let occupancy = row.occupancy.map { String(format: "%.1f %%", $0 * 100) } ?? "–"
                out += "| \(hourClock.string(from: Date(timeIntervalSinceReferenceDate: row.start))) | \(dB(row.floorDB)) | "
                out += "\(occupancy) | \(row.turnedOn) |\n"
            }
            out += "\n"
        }

        if transmissions == 0 && minutesReceived == 0 {
            out += "Nothing was received in this period.\n"
        }
        return out
    }
}

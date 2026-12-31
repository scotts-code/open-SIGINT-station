// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTDetect
import SIGINTDisplay

// Unattended monitoring: what to watch for (alert rules), when to run
// (schedules), and the small logs a summary report is built from. This file
// holds only plain values and logic, so it is tested on every platform; the
// station's side is in StationController+Monitoring.

// MARK: Criteria

/// Which carriers something applies to. Shared by the automatic save rules,
/// the alert rules and the carrier log queries, so "PSK between 7.0 and
/// 7.3 MHz" means the same thing everywhere. Empty or nil parts match any.
public struct CarrierCriteria: Codable, Sendable, Equatable {
    public var lowerFrequencyHz: Double?
    public var upperFrequencyHz: Double?
    public var modulations: Set<ModulationClass> = []
    public var statuses: Set<CarrierStatus> = []
    public var minimumBandwidthHz: Double?
    public var maximumBandwidthHz: Double?
    public var minimumSNRdB: Double?

    public init(lowerFrequencyHz: Double? = nil, upperFrequencyHz: Double? = nil, modulations: Set<ModulationClass> = [],
                statuses: Set<CarrierStatus> = [], minimumBandwidthHz: Double? = nil, maximumBandwidthHz: Double? = nil,
                minimumSNRdB: Double? = nil) {
        self.lowerFrequencyHz = lowerFrequencyHz
        self.upperFrequencyHz = upperFrequencyHz
        self.modulations = modulations
        self.statuses = statuses
        self.minimumBandwidthHz = minimumBandwidthHz
        self.maximumBandwidthHz = maximumBandwidthHz
        self.minimumSNRdB = minimumSNRdB
    }

    /// The frequency range, when both ends are set the right way round.
    public var frequencyRange: ClosedRange<Double>? {
        guard let low = lowerFrequencyHz, let high = upperFrequencyHz, high >= low else { return nil }
        return low ... high
    }

    /// Whether the carrier's modulation must be measured before it can match.
    public var needsModulation: Bool { !modulations.isEmpty }

    public func matches(frequency: Double, bandwidth: Double, status: CarrierStatus, modulation: ModulationClass,
                        snrDB: Double) -> Bool {
        if let lowerFrequencyHz, frequency < lowerFrequencyHz { return false }
        if let upperFrequencyHz, frequency > upperFrequencyHz { return false }
        if !modulations.isEmpty && !modulations.contains(modulation) { return false }
        if !statuses.isEmpty && !statuses.contains(status) { return false }
        if let minimumBandwidthHz, bandwidth < minimumBandwidthHz { return false }
        if let maximumBandwidthHz, bandwidth > maximumBandwidthHz { return false }
        if let minimumSNRdB, snrDB < minimumSNRdB { return false }
        return true
    }

    /// Whether a frequency lies inside the criteria's range (any when unset).
    public func contains(frequency: Double) -> Bool {
        if let lowerFrequencyHz, frequency < lowerFrequencyHz { return false }
        if let upperFrequencyHz, frequency > upperFrequencyHz { return false }
        return true
    }

    /// One line for lists: "PSK, 7.000–7.300 MHz, new".
    public var summary: String {
        var parts: [String] = []
        if !modulations.isEmpty {
            parts.append(modulations.map(\.name).sorted().joined(separator: " or "))
        }
        if lowerFrequencyHz != nil || upperFrequencyHz != nil {
            let low = lowerFrequencyHz.map { String(format: "%.3f", $0 / 1e6) } ?? "…"
            let high = upperFrequencyHz.map { String(format: "%.3f", $0 / 1e6) } ?? "…"
            parts.append("\(low)–\(high) MHz")
        }
        if !statuses.isEmpty {
            parts.append(statuses.map { $0.name.lowercased() }.sorted().joined(separator: " or "))
        }
        if let maximumBandwidthHz { parts.append(String(format: "under %.0f Hz wide", maximumBandwidthHz)) }
        if let minimumBandwidthHz { parts.append(String(format: "over %.0f Hz wide", minimumBandwidthHz)) }
        if let minimumSNRdB { parts.append(String(format: "SNR ≥ %.0f dB", minimumSNRdB)) }
        return parts.isEmpty ? "any carrier" : parts.joined(separator: ", ")
    }
}

extension CarrierQuery {
    /// The log query for the same carriers a rule matches.
    public init(criteria: CarrierCriteria) {
        self.init(frequency: criteria.frequencyRange, modulations: criteria.modulations, statuses: criteria.statuses,
                  minimumBandwidth: criteria.minimumBandwidthHz, maximumBandwidth: criteria.maximumBandwidthHz)
        if frequency == nil, criteria.lowerFrequencyHz != nil || criteria.upperFrequencyHz != nil {
            frequency = (criteria.lowerFrequencyHz ?? 0) ... (criteria.upperFrequencyHz ?? .greatestFiniteMagnitude)
        }
    }
}

// MARK: Alert rules

/// What an alert rule watches for.
public enum AlertKind: String, Codable, Sendable, CaseIterable, Identifiable {
    /// A carrier that matches the criteria comes on.
    case carrierAppeared
    /// A regular carrier (a beacon) inside the range misses its expected slot.
    case slotMissed
    /// The noise floor (in the range, or the whole span) rises by some dB.
    case noiseFloorRise

    public var id: String { rawValue }
    public var name: String {
        switch self {
        case .carrierAppeared: return "Carrier comes on"
        case .slotMissed: return "Beacon misses its slot"
        case .noiseFloorRise: return "Noise floor rises"
        }
    }
}

/// One alert rule. Plain fields (not an enum with payloads) so the editor can
/// bind to them and older settings files keep loading.
public struct AlertRule: Codable, Sendable, Equatable, Identifiable {
    public var id = UUID()
    public var name = "New alert"
    public var enabled = true
    public var kind: AlertKind = .carrierAppeared
    /// Which carriers (carrier rules), which beacons (the range, for missed
    /// slots), or which band's floor (the range, for the noise floor).
    public var criteria = CarrierCriteria()
    /// Noise floor: the rise that counts, and how long it must last.
    public var riseDB: Double = 6
    public var holdSeconds: Double = 60
    /// Noise floor: how long the baseline averages over.
    public var baselineSeconds: Double = 600
    /// No second alert from this rule within this many seconds.
    public var cooldownSeconds: Double = 300
    /// Post a macOS notification (always logged either way).
    public var notify = true
    public var playSound = false
    /// Carrier rules: also save the carrier's raw signal and a picture.
    public var saveData = false
    /// Only while a scheduled session runs.
    public var onlyDuringSessions = false

    public init() {}

    public init(name: String, kind: AlertKind, criteria: CarrierCriteria = CarrierCriteria()) {
        self.name = name
        self.kind = kind
        self.criteria = criteria
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, enabled, kind, criteria, riseDB, holdSeconds, baselineSeconds, cooldownSeconds, notify, playSound
        case saveData, onlyDuringSessions
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AlertRule()
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? d.id
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? d.name
        enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? d.enabled
        kind = (try? c.decodeIfPresent(AlertKind.self, forKey: .kind)) ?? d.kind
        criteria = (try? c.decodeIfPresent(CarrierCriteria.self, forKey: .criteria)) ?? d.criteria
        riseDB = (try? c.decodeIfPresent(Double.self, forKey: .riseDB)) ?? d.riseDB
        holdSeconds = (try? c.decodeIfPresent(Double.self, forKey: .holdSeconds)) ?? d.holdSeconds
        baselineSeconds = (try? c.decodeIfPresent(Double.self, forKey: .baselineSeconds)) ?? d.baselineSeconds
        cooldownSeconds = (try? c.decodeIfPresent(Double.self, forKey: .cooldownSeconds)) ?? d.cooldownSeconds
        notify = (try? c.decodeIfPresent(Bool.self, forKey: .notify)) ?? d.notify
        playSound = (try? c.decodeIfPresent(Bool.self, forKey: .playSound)) ?? d.playSound
        saveData = (try? c.decodeIfPresent(Bool.self, forKey: .saveData)) ?? d.saveData
        onlyDuringSessions = (try? c.decodeIfPresent(Bool.self, forKey: .onlyDuringSessions)) ?? d.onlyDuringSessions
    }

    /// One line for lists.
    public var summary: String {
        switch kind {
        case .carrierAppeared:
            return "When \(criteria.summary) comes on"
        case .slotMissed:
            let range = criteria.lowerFrequencyHz == nil && criteria.upperFrequencyHz == nil ? "anywhere" : "in \(criteria.summary)"
            return "When a regular carrier \(range) misses its slot"
        case .noiseFloorRise:
            let band = criteria.frequencyRange == nil ? "the span" : criteria.summary
            return String(format: "When the floor of %@ rises %.0f dB for %.0f s", band, riseDB, holdSeconds)
        }
    }

    /// Starting points offered in the editor.
    public static var examples: [AlertRule] {
        var psk = AlertRule(name: "New PSK on 40 m", kind: .carrierAppeared,
                            criteria: CarrierCriteria(lowerFrequencyHz: 7_000_000, upperFrequencyHz: 7_300_000,
                                                      modulations: [.psk], statuses: [.new]))
        psk.cooldownSeconds = 60
        let beacon = AlertRule(name: "Beacon missed", kind: .slotMissed)
        var floor = AlertRule(name: "Noise floor up 6 dB", kind: .noiseFloorRise)
        floor.riseDB = 6
        return [psk, beacon, floor]
    }
}

/// A carrier as the alert rules see it.
public struct CarrierSnapshot: Sendable, Equatable {
    public var transmission: UUID
    public var slot: Int
    public var frequency: Double
    public var bandwidth: Double
    public var snrDB: Double
    public var status: CarrierStatus
    public var modulation: ModulationClass
    public var user: String?

    public init(transmission: UUID, slot: Int, frequency: Double, bandwidth: Double, snrDB: Double, status: CarrierStatus,
                modulation: ModulationClass, user: String? = nil) {
        self.transmission = transmission
        self.slot = slot
        self.frequency = frequency
        self.bandwidth = bandwidth
        self.snrDB = snrDB
        self.status = status
        self.modulation = modulation
        self.user = user
    }
}

/// One alert that fired: logged, listed and (optionally) posted.
public struct MonitorAlert: Codable, Sendable, Equatable, Identifiable, TimedRecord {
    public var id = UUID()
    public var time: Double
    public var ruleID: UUID
    public var ruleName: String
    public var kind: AlertKind
    public var message: String
    public var frequency: Double?
    /// The carrier's slot, for carrier and beacon alerts.
    public var slot: Int?

    public init(time: Double, ruleID: UUID, ruleName: String, kind: AlertKind, message: String, frequency: Double? = nil,
                slot: Int? = nil) {
        self.time = time
        self.ruleID = ruleID
        self.ruleName = ruleName
        self.kind = kind
        self.message = message
        self.frequency = frequency
        self.slot = slot
    }
}

/// Follows the noise floor of one band: a slow baseline and a short average.
/// It fires once when the short average stays `riseDB` above the baseline
/// for `holdSeconds`, and re-arms when it falls back below half the rise.
public struct NoiseFloorTracker: Sendable, Equatable {
    public var riseDB: Double
    public var holdSeconds: Double
    public var baselineSeconds: Double
    public private(set) var baseline: Double?
    public private(set) var short: Double?
    public private(set) var lastTime: Double?
    /// Seconds of data so far (no alerts before the baseline settles).
    public private(set) var warmedSeconds: Double = 0
    public private(set) var aboveSince: Double?
    /// Since when the floor has been more than half the rise up.
    public private(set) var elevatedSince: Double?
    public private(set) var latched = false
    /// Settings segment: a gain or span change steps the floor, so the
    /// baseline starts over instead of calling the step a rise.
    public private(set) var segment: Int?

    /// Time constant of the short average.
    public static let shortSeconds = 10.0

    public init(riseDB: Double, holdSeconds: Double, baselineSeconds: Double) {
        self.riseDB = riseDB
        self.holdSeconds = holdSeconds
        self.baselineSeconds = max(baselineSeconds, 30)
    }

    /// Seconds before alerts are possible.
    public var warmUpSeconds: Double { max(60, baselineSeconds / 5) }

    public mutating func reset() {
        baseline = nil
        short = nil
        lastTime = nil
        warmedSeconds = 0
        aboveSince = nil
        elevatedSince = nil
        latched = false
    }

    /// Adds one floor value; returns the rise (dB) when it should alert.
    public mutating func add(floorDB: Double, time: Double, segment: Int = 0) -> Double? {
        if self.segment != segment {
            reset()
            self.segment = segment
        }
        guard floorDB.isFinite else { return nil }
        guard let last = lastTime, let base = baseline, let s = short, time > last else {
            if lastTime == nil {
                baseline = floorDB
                short = floorDB
                lastTime = time
            }
            return nil
        }
        let dt = min(time - last, 60)
        lastTime = time
        warmedSeconds += dt
        let shortWeight = 1 - exp(-dt / Self.shortSeconds)
        let newShort = s + (floorDB - s) * shortWeight
        short = newShort
        let rise = newShort - base
        // The baseline follows only while the floor is clearly normal, so a
        // rise cannot drag it along and hide itself.
        if rise >= riseDB / 2 {
            if elevatedSince == nil { elevatedSince = time }
        } else {
            elevatedSince = nil
            let baseWeight = 1 - exp(-dt / baselineSeconds)
            baseline = base + (floorDB - base) * baseWeight
            latched = false
        }
        if rise >= riseDB {
            if aboveSince == nil { aboveSince = time }
        } else {
            aboveSince = nil
        }
        // A level that stays up a whole baseline period is the new normal.
        if let since = elevatedSince, time - since > baselineSeconds + holdSeconds {
            baseline = newShort
            elevatedSince = nil
            aboveSince = nil
            latched = false
            return nil
        }
        guard !latched, warmedSeconds >= warmUpSeconds, let since = aboveSince, time - since >= holdSeconds else { return nil }
        latched = true
        return rise
    }
}

/// Turns what the station sees into alerts, applying each rule's switch,
/// session limit and cool-down.
public struct AlertEngine: Sendable {
    public private(set) var lastFired: [UUID: Double] = [:]
    /// Transmissions already alerted on, per rule, so a carrier alerts once.
    private var alerted: [UUID: Set<UUID>] = [:]
    /// The last start of each slot already reported missed, per rule.
    private var missed: [UUID: [Int: Double]] = [:]
    public private(set) var floors: [UUID: NoiseFloorTracker] = [:]

    public init() {}

    func applies(_ rule: AlertRule, kind: AlertKind, sessionActive: Bool) -> Bool {
        rule.enabled && rule.kind == kind && (!rule.onlyDuringSessions || sessionActive)
    }

    mutating func fire(_ rule: AlertRule, time: Double, message: String, frequency: Double?, slot: Int?) -> MonitorAlert? {
        if let last = lastFired[rule.id], time - last < rule.cooldownSeconds { return nil }
        lastFired[rule.id] = time
        return MonitorAlert(time: time, ruleID: rule.id, ruleName: rule.name, kind: rule.kind, message: message,
                            frequency: frequency, slot: slot)
    }

    /// A carrier came on (`measured` false) or its modulation was measured
    /// (`measured` true). Rules that need the modulation wait for the
    /// measurement; the rest answer when it comes on.
    public mutating func carrier(_ carrier: CarrierSnapshot, measured: Bool, time: Double, rules: [AlertRule],
                                 sessionActive: Bool) -> [(AlertRule, MonitorAlert)] {
        var out: [(AlertRule, MonitorAlert)] = []
        for rule in rules where applies(rule, kind: .carrierAppeared, sessionActive: sessionActive) {
            guard rule.criteria.needsModulation == measured else { continue }
            guard !(alerted[rule.id]?.contains(carrier.transmission) ?? false) else { continue }
            guard rule.criteria.matches(frequency: carrier.frequency, bandwidth: carrier.bandwidth, status: carrier.status,
                                        modulation: carrier.modulation, snrDB: carrier.snrDB) else { continue }
            alerted[rule.id, default: []].insert(carrier.transmission)
            if alerted[rule.id]!.count > 2_000 { alerted[rule.id] = [carrier.transmission] }
            var text = "\(carrier.status.name) "
            text += carrier.modulation == .unknown ? "carrier" : carrier.modulation.name
            text += String(format: " at %.3f kHz, %.0f Hz wide, SNR %.0f dB", carrier.frequency / 1e3, carrier.bandwidth,
                           carrier.snrDB)
            if let user = carrier.user { text += " (\(user))" }
            if let alert = fire(rule, time: time, message: text, frequency: carrier.frequency, slot: carrier.slot) {
                out.append((rule, alert))
            }
        }
        return out
    }

    /// Checks the remembered slots for regular carriers that are overdue.
    public mutating func slots(_ slots: [CarrierSlot], onSlots: Set<Int>, time: Double, rules: [AlertRule],
                               sessionActive: Bool) -> [MonitorAlert] {
        var out: [MonitorAlert] = []
        for rule in rules where applies(rule, kind: .slotMissed, sessionActive: sessionActive) {
            for slot in slots.sorted(by: { $0.id < $1.id }) {
                guard rule.criteria.contains(frequency: slot.centerFrequency), !onSlots.contains(slot.id),
                      slot.isOverdue(at: time), let last = slot.starts.last, let period = slot.period else { continue }
                guard missed[rule.id]?[slot.id] != last else { continue }
                missed[rule.id, default: [:]][slot.id] = last
                let late = time - last
                let text = String(format: "Carrier at %.3f kHz (every %@) has not come back for %@", slot.centerFrequency / 1e3,
                                  MonitorFormat.duration(period), MonitorFormat.duration(late))
                // Each slot is its own alert: the cool-down is per rule and slot.
                var keyed = rule
                keyed.id = Self.slotKey(rule: rule.id, slot: slot.id)
                if var alert = fire(keyed, time: time, message: text, frequency: slot.centerFrequency, slot: slot.id) {
                    alert.ruleID = rule.id
                    out.append(alert)
                }
            }
        }
        return out
    }

    /// A stable id for one rule and slot.
    static func slotKey(rule: UUID, slot: Int) -> UUID {
        var bytes = rule.uuid
        withUnsafeMutableBytes(of: &bytes) { raw in
            var s = UInt32(truncatingIfNeeded: slot)
            for i in 0 ..< 4 {
                raw[12 + i] ^= UInt8(truncatingIfNeeded: s)
                s >>= 8
            }
        }
        return UUID(uuid: bytes)
    }

    /// Feeds the floor rules. `floor` gives a rule's floor now (nil when
    /// its band is out of view, which leaves its tracker as it was).
    public mutating func noiseFloor(time: Double, segment: Int, rules: [AlertRule], sessionActive: Bool,
                                    floor: (AlertRule) -> Double?) -> [MonitorAlert] {
        var out: [MonitorAlert] = []
        let ids = Set(rules.map(\.id))
        floors = floors.filter { ids.contains($0.key) }
        for rule in rules where applies(rule, kind: .noiseFloorRise, sessionActive: sessionActive) {
            guard let value = floor(rule) else { continue }
            var tracker = floors[rule.id] ?? NoiseFloorTracker(riseDB: rule.riseDB, holdSeconds: rule.holdSeconds,
                                                               baselineSeconds: rule.baselineSeconds)
            if tracker.riseDB != rule.riseDB || tracker.holdSeconds != rule.holdSeconds
                || tracker.baselineSeconds != max(rule.baselineSeconds, 30) {
                tracker = NoiseFloorTracker(riseDB: rule.riseDB, holdSeconds: rule.holdSeconds,
                                            baselineSeconds: rule.baselineSeconds)
            }
            let rise = tracker.add(floorDB: value, time: time, segment: segment)
            floors[rule.id] = tracker
            if let rise {
                let band = rule.criteria.frequencyRange.map { r in
                    String(format: "%.3f–%.3f MHz", r.lowerBound / 1e6, r.upperBound / 1e6)
                } ?? "the span"
                let text = String(format: "Noise floor of %@ up %.1f dB for %.0f s (now %.1f dB)", band, rise, rule.holdSeconds,
                                  value)
                if let alert = fire(rule, time: time, message: text, frequency: rule.criteria.frequencyRange.map {
                    ($0.lowerBound + $0.upperBound) / 2
                }, slot: nil) {
                    out.append(alert)
                }
            }
        }
        return out
    }

    /// Forgets the floor baselines (after a retune, a gain change, a restart).
    public mutating func resetFloors() { floors = [:] }
}

// MARK: Schedules

/// What a scheduled session does.
public enum MonitorAction: String, Codable, Sendable, CaseIterable, Identifiable {
    /// Keep the receiver running so the inventory, alerts and summary see it.
    case watch
    /// Record the raw signal for the whole session.
    case record
    /// Save a background survey of the session at its end.
    case survey
    /// Scan a frequency range (uses the automatic scanner when the app has one).
    case scan

    public var id: String { rawValue }
    public var name: String {
        switch self {
        case .watch: return "Watch"
        case .record: return "Record I/Q"
        case .survey: return "Survey"
        case .scan: return "Scan"
        }
    }

    public var help: String {
        switch self {
        case .watch: return "Keeps the receiver running: the carrier log, alerts and summary cover the session. Stores no raw signal."
        case .record: return "Records the raw I/Q of the displayed channel, its whole captured span, for the whole session. Recordings get large quickly."
        case .survey: return "At the end, saves a background survey (floor, percentiles, occupancy) of the session for comparing later."
        case .scan: return "Runs the automatic scanner over the range, or over the Scan window's plan when no range is set. Stops it at the end."
        }
    }
}

/// A recurring or one-off monitoring session.
public struct MonitorSchedule: Codable, Sendable, Equatable, Identifiable {
    public var id = UUID()
    public var name = "New session"
    public var enabled = true
    public var action: MonitorAction = .watch
    /// Local start time.
    public var hour = 6
    public var minute = 0
    public var durationMinutes: Double = 60
    /// Calendar weekdays (1 Sunday ... 7 Saturday); empty means every day.
    public var weekdays: Set<Int> = []
    /// A one-off session at this date and time instead of the daily time.
    public var date: Date?
    /// Tune here first (nil keeps the current tuning).
    public var centerFrequencyHz: Double?
    /// Retune to where the receiver was when the session ends.
    public var returnAfter = true
    /// Scan sessions: the range to scan (nil: the Scan window's plan).
    public var scanLowerHz: Double?
    public var scanUpperHz: Double?
    /// Write a summary report when the session ends.
    public var summaryAtEnd = true

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case id, name, enabled, action, hour, minute, durationMinutes, weekdays, date, centerFrequencyHz, returnAfter
        case scanLowerHz, scanUpperHz, summaryAtEnd
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = MonitorSchedule()
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? d.id
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? d.name
        enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? d.enabled
        action = (try? c.decodeIfPresent(MonitorAction.self, forKey: .action)) ?? d.action
        hour = (try? c.decodeIfPresent(Int.self, forKey: .hour)) ?? d.hour
        minute = (try? c.decodeIfPresent(Int.self, forKey: .minute)) ?? d.minute
        durationMinutes = (try? c.decodeIfPresent(Double.self, forKey: .durationMinutes)) ?? d.durationMinutes
        weekdays = (try? c.decodeIfPresent(Set<Int>.self, forKey: .weekdays)) ?? d.weekdays
        date = try? c.decodeIfPresent(Date.self, forKey: .date)
        centerFrequencyHz = try? c.decodeIfPresent(Double.self, forKey: .centerFrequencyHz)
        returnAfter = (try? c.decodeIfPresent(Bool.self, forKey: .returnAfter)) ?? d.returnAfter
        scanLowerHz = try? c.decodeIfPresent(Double.self, forKey: .scanLowerHz)
        scanUpperHz = try? c.decodeIfPresent(Double.self, forKey: .scanUpperHz)
        summaryAtEnd = (try? c.decodeIfPresent(Bool.self, forKey: .summaryAtEnd)) ?? d.summaryAtEnd
    }

    public var duration: Double { max(durationMinutes, 1) * 60 }

    /// One line for lists: "Weekdays 06:00 for 1 h: Record at 7.074 MHz".
    public var summary: String {
        var text: String
        if let date {
            let f = DateFormatter()
            f.dateStyle = .medium
            f.timeStyle = .short
            text = f.string(from: date)
        } else {
            text = "\(MonitorFormat.weekdays(weekdays)) " + String(format: "%02d:%02d", hour, minute)
        }
        text += " for \(MonitorFormat.duration(duration)): \(action.name)"
        if action == .scan {
            if let low = scanLowerHz, let high = scanUpperHz {
                text += String(format: " %.3f–%.3f MHz", low / 1e6, high / 1e6)
            } else {
                text += " (Scan window's plan)"
            }
        } else if let centerFrequencyHz {
            text += String(format: " at %.3f MHz", centerFrequencyHz / 1e6)
        }
        return text
    }
}

/// One run of a schedule.
public struct ScheduleOccurrence: Sendable, Equatable, Hashable, Codable {
    public var scheduleID: UUID
    public var start: Date
    public var end: Date

    public init(scheduleID: UUID, start: Date, end: Date) {
        self.scheduleID = scheduleID
        self.start = start
        self.end = end
    }

    public func contains(_ date: Date) -> Bool { date >= start && date < end }
}

/// Works out when schedules run, in the calendar's time zone.
public struct MonitorScheduler: Sendable {
    public var calendar: Calendar

    public init(calendar: Calendar = .current) { self.calendar = calendar }

    /// The schedule's start on the day of `day`, if it runs that day.
    func start(of schedule: MonitorSchedule, onDayOf day: Date) -> Date? {
        let weekday = calendar.component(.weekday, from: day)
        guard schedule.weekdays.isEmpty || schedule.weekdays.contains(weekday) else { return nil }
        let midnight = calendar.startOfDay(for: day)
        return calendar.date(bySettingHour: min(max(schedule.hour, 0), 23), minute: min(max(schedule.minute, 0), 59), second: 0,
                             of: midnight)
    }

    /// The run in progress at `now`, if any (a run may cross midnight).
    public func current(_ schedule: MonitorSchedule, at now: Date) -> ScheduleOccurrence? {
        guard schedule.enabled else { return nil }
        if let date = schedule.date {
            let run = ScheduleOccurrence(scheduleID: schedule.id, start: date, end: date.addingTimeInterval(schedule.duration))
            return run.contains(now) ? run : nil
        }
        // Runs longer than a day are cut to a day; look back far enough.
        for back in 0 ... 1 {
            guard let day = calendar.date(byAdding: .day, value: -back, to: now),
                  let start = start(of: schedule, onDayOf: day) else { continue }
            let run = ScheduleOccurrence(scheduleID: schedule.id, start: start,
                                         end: start.addingTimeInterval(min(schedule.duration, 86_400)))
            if run.contains(now) { return run }
        }
        return nil
    }

    /// The next run that starts after `now`.
    public func next(_ schedule: MonitorSchedule, after now: Date) -> ScheduleOccurrence? {
        guard schedule.enabled else { return nil }
        if let date = schedule.date {
            return date > now ? ScheduleOccurrence(scheduleID: schedule.id, start: date,
                                                   end: date.addingTimeInterval(schedule.duration)) : nil
        }
        for ahead in 0 ... 8 {
            guard let day = calendar.date(byAdding: .day, value: ahead, to: now),
                  let start = start(of: schedule, onDayOf: day), start > now else { continue }
            return ScheduleOccurrence(scheduleID: schedule.id, start: start,
                                      end: start.addingTimeInterval(min(schedule.duration, 86_400)))
        }
        return nil
    }

    /// Runs in progress at `now`, earliest start first.
    public func active(_ schedules: [MonitorSchedule], at now: Date) -> [ScheduleOccurrence] {
        schedules.compactMap { current($0, at: now) }.sorted { $0.start < $1.start }
    }

    /// The soonest run starting after `now`.
    public func upcoming(_ schedules: [MonitorSchedule], after now: Date) -> ScheduleOccurrence? {
        schedules.compactMap { next($0, after: now) }.min { $0.start < $1.start }
    }

    /// When the daily summary for the day of `now` is due, and the period it
    /// covers (the 24 hours before that time).
    public func dailySummary(hour: Int, at now: Date) -> (due: Date, period: ClosedRange<Date>)? {
        let midnight = calendar.startOfDay(for: now)
        guard let due = calendar.date(bySettingHour: min(max(hour, 0), 23), minute: 5, second: 0, of: midnight),
              let from = calendar.date(byAdding: .day, value: -1, to: due) else { return nil }
        return (due, from ... due.addingTimeInterval(-300))
    }
}

/// When to keep the Mac from idle-sleeping for monitoring.
public enum MonitorWakePolicy: String, Codable, Sendable, CaseIterable, Identifiable {
    case never, duringSessions, whileMonitoring
    public var id: String { rawValue }
    public var name: String {
        switch self {
        case .never: return "Never"
        case .duringSessions: return "During scheduled sessions"
        case .whileMonitoring: return "Whenever monitoring is on"
        }
    }
}

/// Monitoring settings, kept in their own file next to the session.
public struct MonitorSettings: Codable, Sendable, Equatable {
    /// Master switch: schedules run and alerts fire only while it is on.
    public var enabled = false
    public var alertsEnabled = true
    public var rules: [AlertRule] = []
    public var schedules: [MonitorSchedule] = []
    public var dailySummary = true
    /// Local hour the daily summary is written (5 minutes past).
    public var dailySummaryHour = 0
    public var wakePolicy: MonitorWakePolicy = .duringSessions
    /// Reopen the last receiver when a session starts and none is open.
    public var openReceiverForSessions = true
    /// The last day (yyyy-MM-dd, local) a daily summary was written.
    public var lastDailySummary: String?

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case enabled, alertsEnabled, rules, schedules, dailySummary, dailySummaryHour, wakePolicy, openReceiverForSessions
        case lastDailySummary
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = MonitorSettings()
        enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? d.enabled
        alertsEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .alertsEnabled)) ?? d.alertsEnabled
        rules = (try? c.decodeIfPresent([AlertRule].self, forKey: .rules)) ?? d.rules
        schedules = (try? c.decodeIfPresent([MonitorSchedule].self, forKey: .schedules)) ?? d.schedules
        dailySummary = (try? c.decodeIfPresent(Bool.self, forKey: .dailySummary)) ?? d.dailySummary
        dailySummaryHour = (try? c.decodeIfPresent(Int.self, forKey: .dailySummaryHour)) ?? d.dailySummaryHour
        wakePolicy = (try? c.decodeIfPresent(MonitorWakePolicy.self, forKey: .wakePolicy)) ?? d.wakePolicy
        openReceiverForSessions = (try? c.decodeIfPresent(Bool.self, forKey: .openReceiverForSessions))
            ?? d.openReceiverForSessions
        lastDailySummary = try? c.decodeIfPresent(String.self, forKey: .lastDailySummary)
    }
}

// MARK: Logs

/// A record with a time (seconds since the reference date).
public protocol TimedRecord: Codable, Sendable {
    var time: Double { get }
}

/// The noise floor and occupancy, one line a minute, for the summary.
public struct MonitorSample: Codable, Sendable, Equatable, TimedRecord {
    public var time: Double
    public var centerFrequency: Double?
    public var sampleRate: Double
    /// Lower-quintile level across the usable span (dBFS), averaged over the minute.
    public var floorDB: Double
    /// Fraction of the span above the floor by the occupancy threshold.
    public var occupancy: Double
    /// Carriers on at the end of the minute.
    public var carriersOn: Int

    public init(time: Double, centerFrequency: Double?, sampleRate: Double, floorDB: Double, occupancy: Double, carriersOn: Int) {
        self.time = time
        self.centerFrequency = centerFrequency
        self.sampleRate = sampleRate
        self.floorDB = floorDB
        self.occupancy = occupancy
        self.carriersOn = carriersOn
    }
}

/// JSON lines, one file per UTC day, like the carrier log.
public struct DailyJSONLStore<Record: TimedRecord>: Sendable {
    public let directory: URL?
    public let prefix: String

    public init(directory: URL?, prefix: String) {
        self.directory = directory
        self.prefix = prefix
    }

    func fileURL(day: Date) -> URL? {
        directory?.appendingPathComponent("\(prefix)-\(CarrierLogStore.dayFormatter.string(from: day)).jsonl")
    }

    public func append(_ records: [Record]) {
        guard !records.isEmpty, let directory else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let byDay = Dictionary(grouping: records) { CarrierLogStore.dayFormatter.string(from: Date(timeIntervalSinceReferenceDate: $0.time)) }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for (_, group) in byDay {
            guard let first = group.first, let url = fileURL(day: Date(timeIntervalSinceReferenceDate: first.time)) else { continue }
            var data = Data()
            for record in group {
                guard let line = try? encoder.encode(record) else { continue }
                data.append(line)
                data.append(0x0A)
            }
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
    public func load(from start: Double, to end: Double) -> [Record] {
        guard end >= start else { return [] }
        let decoder = JSONDecoder()
        var out: [Record] = []
        var day = Date(timeIntervalSinceReferenceDate: start)
        let last = Date(timeIntervalSinceReferenceDate: end)
        var seen = Set<String>()
        while day <= last.addingTimeInterval(86_400) {
            let name = CarrierLogStore.dayFormatter.string(from: day)
            defer { day = day.addingTimeInterval(86_400) }
            guard !seen.contains(name), let url = fileURL(day: day), let data = try? Data(contentsOf: url) else { continue }
            seen.insert(name)
            for line in data.split(separator: 0x0A) {
                guard let record = try? decoder.decode(Record.self, from: Data(line)),
                      record.time >= start, record.time <= end else { continue }
                out.append(record)
            }
        }
        return out.sorted { $0.time < $1.time }
    }
}

/// Floor and occupancy of one line, from its power in dB.
public enum LineFloor {
    /// The lower-quintile level of the bins in `bins` (all when nil).
    public static func floor(_ powerDB: [Float], bins: Range<Int>? = nil) -> Double? {
        let range = (bins ?? 0 ..< powerDB.count).clamped(to: 0 ..< powerDB.count)
        guard range.count >= 4 else { return nil }
        var values = Array(powerDB[range])
        values.sort()
        return Double(values[values.count / 5])
    }

    /// Fraction of bins more than `thresholdDB` above `floorDB`.
    public static func occupancy(_ powerDB: [Float], floorDB: Double, thresholdDB: Double, bins: Range<Int>? = nil) -> Double {
        let range = (bins ?? 0 ..< powerDB.count).clamped(to: 0 ..< powerDB.count)
        guard !range.isEmpty else { return 0 }
        let level = Float(floorDB + thresholdDB)
        var count = 0
        for i in range where powerDB[i] > level { count += 1 }
        return Double(count) / Double(range.count)
    }

    /// The bins of a line that cover `frequency`, or nil when none do.
    public static func bins(for frequency: ClosedRange<Double>, centerFrequency: Double, sampleRate: Double,
                            count: Int) -> Range<Int>? {
        guard sampleRate > 0, count > 0 else { return nil }
        let low = centerFrequency - sampleRate / 2
        let a = Int(((frequency.lowerBound - low) / sampleRate * Double(count)).rounded(.down))
        let b = Int(((frequency.upperBound - low) / sampleRate * Double(count)).rounded(.up))
        let lower = max(a, 0), upper = min(b, count)
        return upper > lower ? lower ..< upper : nil
    }
}

/// Text helpers shared by the monitoring views and reports.
public enum MonitorFormat {
    /// "45 s", "12 min", "1 h 30 min", "2 d 3 h".
    public static func duration(_ seconds: Double) -> String {
        let s = max(seconds, 0)
        if s < 90 { return String(format: "%.0f s", s) }
        if s < 3_600 { return String(format: "%.0f min", s / 60) }
        if s < 86_400 {
            let h = Int(s / 3_600), m = Int((s - Double(h) * 3_600) / 60)
            return m == 0 ? "\(h) h" : "\(h) h \(m) min"
        }
        let d = Int(s / 86_400), h = Int((s - Double(d) * 86_400) / 3_600)
        return h == 0 ? "\(d) d" : "\(d) d \(h) h"
    }

    /// "Every day", "Weekdays", "Weekends", or "Mon, Wed, Fri".
    public static func weekdays(_ days: Set<Int>) -> String {
        if days.isEmpty || days.count == 7 { return "Every day" }
        if days == [2, 3, 4, 5, 6] { return "Weekdays" }
        if days == [1, 7] { return "Weekends" }
        let names = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
        return days.sorted().compactMap { (1 ... 7).contains($0) ? names[$0 - 1] : nil }.joined(separator: ", ")
    }
}

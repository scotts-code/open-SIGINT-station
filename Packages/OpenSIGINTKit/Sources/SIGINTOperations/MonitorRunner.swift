// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import Observation
import SIGINTCore
import SIGINTDisplay

/// Unattended monitoring at work: starts and ends scheduled sessions, fires
/// the alert rules, and writes the summaries. It needs no window: what it
/// wants done to the receiver, it asks of a `MonitorStation`.
@MainActor
@Observable
public final class MonitorRunner {
    /// How often schedules and beacons are checked.
    private static let tickSeconds = 5.0
    /// Alerts kept in memory for the window.
    private static let alertLimit = 500

    /// Schedules, alert rules and the daily summary, saved in their own file.
    public var settings = MonitorSettings() {
        didSet { settingsChanged(from: oldValue) }
    }
    /// Alerts fired since launch, newest last (all are in the alert log).
    public private(set) var alerts: [MonitorAlert] = []
    /// Scheduled sessions running now.
    public private(set) var sessions: [MonitorSessionState] = []
    /// The newest summary report written.
    public package(set) var lastSummaryURL: URL?

    @ObservationIgnored package weak var station: (any MonitorStation)?

    @ObservationIgnored private var engine = AlertEngine()
    @ObservationIgnored private var loop: Task<Void, Never>?
    /// Runs already started or skipped, so a run stopped by hand stays stopped.
    @ObservationIgnored private var handled: Set<ScheduleOccurrence> = []
    /// Runs started by hand, which end at their own time, not the schedule's.
    @ObservationIgnored private var manual: [UUID: ScheduleOccurrence] = [:]
    @ObservationIgnored private var settingsURL: URL?
    @ObservationIgnored private var restoring = false
    @ObservationIgnored private var alertStore = DailyJSONLStore<MonitorAlert>(directory: nil, prefix: "alerts")
    @ObservationIgnored private var sampleStore = DailyJSONLStore<MonitorSample>(directory: nil, prefix: "samples")
    // The minute sample being added up.
    @ObservationIgnored private var lastLineCheck: Double = 0
    @ObservationIgnored private var minuteStart: Double?
    @ObservationIgnored private var floorSum = 0.0
    @ObservationIgnored private var occupancySum = 0.0
    @ObservationIgnored private var count = 0
    @ObservationIgnored private var lastCenter: Double?
    @ObservationIgnored private var lastRate: Double = 0

    package init() {}

    // MARK: Settings

    /// Loads the settings, and keeps the logs in `directory`. Without
    /// places, nothing is saved.
    package func restore(settingsURL: URL?, directory: URL?) {
        self.settingsURL = settingsURL
        alertStore = DailyJSONLStore(directory: directory, prefix: "alerts")
        sampleStore = DailyJSONLStore(directory: directory, prefix: "samples")
        guard let url = settingsURL, let data = try? Data(contentsOf: url),
              let saved = try? JSONDecoder().decode(MonitorSettings.self, from: data) else { return }
        restoring = true
        settings = saved
        restoring = false
        updateLoop()
    }

    private func settingsChanged(from old: MonitorSettings) {
        guard settings != old else { return }
        if !restoring {
            if settings.enabled != old.enabled {
                station?.log(settings.enabled ? "Unattended monitoring: on" : "Unattended monitoring: off")
            }
            if settings.alertsEnabled != old.alertsEnabled {
                station?.log(settings.alertsEnabled ? "Alerts: on" : "Alerts: off")
            }
            saveSettings()
        }
        updateLoop()
        station?.monitorWakeChanged()
    }

    private func saveSettings() {
        guard let url = settingsURL else { return }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(settings).write(to: url, options: .atomic)
        } catch {
            // The next change tries again.
        }
    }

    /// Runs the schedule check while monitoring is on.
    private func updateLoop() {
        if settings.enabled {
            guard loop == nil else { return }
            loop = Task { [weak self] in
                while !Task.isCancelled {
                    self?.tick(now: Date())
                    try? await Task.sleep(for: .seconds(Self.tickSeconds))
                }
            }
        } else {
            loop?.cancel()
            loop = nil
            let now = Date()
            for session in sessions { endSession(session, at: now, reason: "monitoring turned off") }
        }
    }

    /// Whether monitoring wants the Mac kept from idle sleep.
    package var wantsAwake: Bool {
        guard settings.enabled else { return false }
        switch settings.wakePolicy {
        case .never: return false
        case .duringSessions: return !sessions.isEmpty
        case .whileMonitoring: return true
        }
    }

    // MARK: Schedules

    /// The next scheduled run, for the status line.
    public var nextScheduledRun: (schedule: MonitorSchedule, occurrence: ScheduleOccurrence)? {
        guard settings.enabled else { return nil }
        let scheduler = MonitorScheduler()
        guard let next = scheduler.upcoming(settings.schedules, after: Date()),
              let schedule = settings.schedules.first(where: { $0.id == next.scheduleID }) else { return nil }
        return (schedule, next)
    }

    /// Checks schedules, beacons, pending recordings and the daily summary.
    public func tick(now: Date) {
        guard settings.enabled else { return }
        let scheduler = MonitorScheduler()
        let active = scheduler.active(settings.schedules, at: now)
        // End runs that are over (or whose schedule was removed or changed).
        for session in sessions {
            let byHand = manual[session.id] == session.occurrence
            if now >= session.occurrence.end || (!byHand && !active.contains(session.occurrence)) {
                endSession(session, at: now, reason: nil)
            }
        }
        // Start runs that are due.
        for occurrence in active where !handled.contains(occurrence) {
            guard !sessions.contains(where: { $0.id == occurrence.scheduleID }) else { continue }
            handled.insert(occurrence)
            guard let schedule = settings.schedules.first(where: { $0.id == occurrence.scheduleID }) else { continue }
            startSession(schedule, occurrence: occurrence, at: now)
        }
        handled = handled.filter { $0.end > now.addingTimeInterval(-86_400) }
        startPendingRecordings()
        checkSlots(now: now)
        checkDailySummary(now: now)
        station?.monitorWakeChanged()
    }

    private func startSession(_ schedule: MonitorSchedule, occurrence: ScheduleOccurrence, at now: Date) {
        guard let station else { return }
        station.prepareForScheduledSession()
        var state = MonitorSessionState(occurrence: occurrence, name: schedule.name, action: schedule.action, startedAt: now)
        state.returnAfter = schedule.returnAfter
        state.summaryAtEnd = schedule.summaryAtEnd
        station.log("Scheduled session started: \(schedule.name) (\(schedule.action.name), until \(Self.clock(occurrence.end)))")
        if !station.monitorReceiver.isOpen {
            if settings.openReceiverForSessions, station.openReceiverForScheduledSession() {
                state.openedReceiver = true
                state.notes.append("Opened \(station.monitorReceiver.name ?? "the receiver") for the session.")
            } else {
                state.notes.append("No receiver was open, and the last one could not be opened. Nothing was received.")
                station.log("Scheduled session \(schedule.name): no receiver")
            }
        }
        if let frequency = schedule.centerFrequencyHz, station.monitorReceiver.isOpen {
            let before = station.monitorReceiver
            state.previousCenterHz = before.centerFrequencyHz
            state.previousVFOHz = before.vfoHz
            station.tune(to: frequency)
            state.notes.append("Tuned to \(FrequencyFormatting.string(hertz: frequency)).")
        }
        switch schedule.action {
        case .watch:
            break
        case .record:
            state.wantsRecording = true
        case .survey:
            state.notes.append("A background survey is saved at the end.")
        case .scan:
            var request = MonitorScanRequest(sessionID: occurrence.scheduleID, end: occurrence.end)
            var what = "the Scan window's plan"
            if let low = schedule.scanLowerHz, let high = schedule.scanUpperHz, high > low {
                request.lowerHz = low
                request.upperHz = high
                what = String(format: "%.3f–%.3f MHz", low / 1e6, high / 1e6)
            }
            switch station.startScheduledScan(request) {
            case .started:
                state.scan = request
                state.notes.append("Scanning \(what).")
            case .failed(let reason):
                let why = reason.map { " (\($0))" } ?? ""
                state.notes.append("The scan could not start\(why), so the session watched instead.")
            }
        }
        sessions.append(state)
        startPendingRecordings()
    }

    /// Starts recordings for Record sessions once the stream is running.
    private func startPendingRecordings() {
        guard let station else { return }
        for i in sessions.indices where sessions[i].wantsRecording && sessions[i].recording == nil {
            guard station.monitorReceiver.isReceiving else { continue }
            switch station.startScheduledRecording() {
            case .alreadyRunning:
                sessions[i].notes.append("A recording was already running, so the session kept it instead of starting another.")
                sessions[i].wantsRecording = false
            case .started(let url, let folderProblem):
                sessions[i].recording = url
                if let folderProblem {
                    sessions[i].notes.append(folderProblem + " The recording went to the app's folder in Library.")
                }
                sessions[i].notes.append("Recording to \(url.lastPathComponent).")
            case .failed(let reason):
                sessions[i].wantsRecording = false
                sessions[i].notes.append("The recording could not start: \(reason).")
            }
        }
    }

    // MARK: A session's recording

    private func index(recording url: URL?) -> Int? {
        sessions.firstIndex { $0.recording != nil && $0.recording == url }
    }

    /// Whether a session running now made this recording.
    package func hasSession(recording url: URL?) -> Bool { index(recording: url) != nil }

    /// Adds to the report of the session that made this recording, if any.
    package func note(_ text: String, recording url: URL?) {
        guard let index = index(recording: url) else { return }
        sessions[index].notes.append(text)
    }

    /// The recording ended early, and its session doesn't start another.
    package func recordingEnded(_ url: URL?, note text: String) {
        guard let index = index(recording: url) else { return }
        sessions[index].wantsRecording = false
        sessions[index].notes.append(text)
    }

    /// The recording ended early, and its session goes on in a new file.
    package func recordAgain(after url: URL?, note text: String) {
        guard let index = index(recording: url) else { return }
        sessions[index].notes.append(text)
        sessions[index].recording = nil
        startPendingRecordings()
    }

    // MARK: Ending and starting by hand

    /// Ends a session now (by schedule, by hand, or monitoring off).
    public func endSession(_ session: MonitorSessionState, at now: Date = Date(), reason: String? = nil) {
        guard let index = sessions.firstIndex(where: { $0.occurrence == session.occurrence }) else { return }
        var state = sessions.remove(at: index)
        handled.insert(state.occurrence)
        if manual[state.id] == state.occurrence { manual[state.id] = nil }
        if let reason { state.notes.append("Ended early: \(reason).") }
        if let recording = state.recording { station?.stopScheduledRecording(recording) }
        if let scan = state.scan { station?.stopScheduledScan(scan) }
        if state.action == .survey {
            station?.saveScheduledSurvey(name: "\(state.name) \(Self.clock(state.startedAt))",
                                         seconds: now.timeIntervalSince(state.startedAt))
        }
        if state.returnAfter, let previous = state.previousCenterHz, let station, station.monitorReceiver.isOpen {
            station.tune(to: previous)
            if let vfo = state.previousVFOHz { station.returnVFO(to: vfo) }
        }
        let start = state.startedAt.timeIntervalSinceReferenceDate
        if state.summaryAtEnd {
            writeSummary(title: "Session: \(state.name)", start: start, end: now.timeIntervalSinceReferenceDate,
                         notes: state.notes, prefix: "session")
        }
        if state.openedReceiver, sessions.isEmpty, let station, station.monitorReceiver.isOpen {
            station.closeAfterScheduledSession()
        }
        station?.log("Scheduled session ended: \(state.name)")
        station?.monitorWakeChanged()
    }

    /// Ends every running session by hand.
    public func endAllSessions() {
        for session in sessions { endSession(session, reason: "stopped by hand") }
    }

    /// Starts a schedule's session now, for its usual length (to try one out).
    public func runScheduleNow(_ schedule: MonitorSchedule) {
        let now = Date()
        let occurrence = ScheduleOccurrence(scheduleID: schedule.id, start: now, end: now.addingTimeInterval(schedule.duration))
        // Ends any run of it already going, then runs this one by hand.
        for session in sessions where session.id == schedule.id { endSession(session, reason: "restarted by hand") }
        handled.insert(occurrence)
        startSession(schedule, occurrence: occurrence, at: now)
        manual[schedule.id] = occurrence
    }

    // MARK: Lines and carriers

    /// Takes each waterfall line: the floor and occupancy once a second for
    /// the minute samples and the floor alerts. `segment` changes when lines
    /// stop being comparable, as after a gain change.
    package func line(_ row: WaterfallRow, usableFraction: Double, occupancyThresholdDB: Double, segment: Int) {
        guard settings.enabled else { return }
        let now = Date().timeIntervalSinceReferenceDate
        guard now - lastLineCheck >= 1 else { return }
        lastLineCheck = now
        let power = row.powerDB
        let trim = Int(Double(power.count) * (1 - usableFraction) / 2)
        let usable = trim ..< max(power.count - trim, trim)
        guard let floor = LineFloor.floor(power, bins: usable) else { return }
        let occupancy = LineFloor.occupancy(power, floorDB: floor, thresholdDB: occupancyThresholdDB, bins: usable)
        addMinuteSample(floor: floor, occupancy: occupancy, time: now, center: row.centerFrequency, rate: row.sampleRate)

        guard settings.alertsEnabled, settings.rules.contains(where: { $0.kind == .noiseFloorRise && $0.enabled }) else { return }
        let center = row.centerFrequency ?? 0
        let raised = engine.noiseFloor(time: now, segment: segment, rules: settings.rules, sessionActive: !sessions.isEmpty) { rule in
            guard let band = rule.criteria.frequencyRange else { return floor }
            guard let bins = LineFloor.bins(for: band, centerFrequency: center, sampleRate: row.sampleRate, count: power.count)
            else { return nil }
            return LineFloor.floor(power, bins: bins)
        }
        for alert in raised { raise(alert, rule: settings.rules.first { $0.id == alert.ruleID }) }
    }

    private func addMinuteSample(floor: Double, occupancy: Double, time: Double, center: Double?, rate: Double) {
        if minuteStart == nil || lastCenter != center || lastRate != rate {
            flushMinuteSample(time: time)
            minuteStart = time
            lastCenter = center
            lastRate = rate
        }
        floorSum += floor
        occupancySum += occupancy
        count += 1
        if let start = minuteStart, time - start >= 60 {
            flushMinuteSample(time: time)
            minuteStart = time
        }
    }

    private func flushMinuteSample(time: Double) {
        defer {
            floorSum = 0
            occupancySum = 0
            count = 0
        }
        guard count >= 10 else { return }
        let n = Double(count)
        let sample = MonitorSample(time: time, centerFrequency: lastCenter, sampleRate: lastRate,
                                   floorDB: floorSum / n, occupancy: occupancySum / n, carriersOn: station?.carriersOn ?? 0)
        sampleStore.append([sample])
    }

    /// A carrier came on or was measured: the carrier rules. Calls `save`
    /// for each rule that fired and wants the signal saved.
    package func carrier(_ snapshot: @autoclosure () -> CarrierSnapshot, measured: Bool, save: (AlertRule) -> Void) {
        guard settings.enabled, settings.alertsEnabled,
              settings.rules.contains(where: { $0.kind == .carrierAppeared && $0.enabled }) else { return }
        let time = Date().timeIntervalSinceReferenceDate
        let fired = engine.carrier(snapshot(), measured: measured, time: time, rules: settings.rules, sessionActive: !sessions.isEmpty)
        for (rule, alert) in fired {
            raise(alert, rule: rule)
            if rule.saveData { save(rule) }
        }
    }

    private func checkSlots(now: Date) {
        guard settings.alertsEnabled, settings.rules.contains(where: { $0.kind == .slotMissed && $0.enabled }),
              let heard = station?.monitorSlots else { return }
        // Time on the display clock (file playback runs on its own clock).
        let time = heard.time ?? now.timeIntervalSinceReferenceDate
        let missed = engine.slots(heard.slots, onSlots: heard.on, time: time, rules: settings.rules, sessionActive: !sessions.isEmpty)
        for alert in missed { raise(alert, rule: settings.rules.first { $0.id == alert.ruleID }) }
    }

    /// Logs, lists and (if the rule says so) posts an alert.
    private func raise(_ alert: MonitorAlert, rule: AlertRule?) {
        alerts.append(alert)
        if alerts.count > Self.alertLimit { alerts.removeFirst(alerts.count - Self.alertLimit) }
        alertStore.append([alert])
        station?.log("Alert, \(alert.ruleName): \(alert.message)")
        guard let rule, rule.notify else { return }
        station?.notify(alert, sound: rule.playSound)
    }

    public func clearAlertList() { alerts.removeAll() }

    // MARK: Summaries

    private func checkDailySummary(now: Date) {
        guard settings.dailySummary,
              let plan = MonitorScheduler().dailySummary(hour: settings.dailySummaryHour, at: now), now >= plan.due else { return }
        let day = Self.localDay(plan.due)
        guard settings.lastDailySummary != day else { return }
        settings.lastDailySummary = day
        writeSummary(title: "Daily summary \(Self.localDay(plan.period.lowerBound))",
                     start: plan.period.lowerBound.timeIntervalSinceReferenceDate,
                     end: plan.period.upperBound.timeIntervalSinceReferenceDate, notes: [], prefix: "daily")
    }

    /// Builds the summary for a period from the logs.
    public func makeSummary(title: String, start: Double, end: Double, notes: [String] = []) -> MonitorSummary {
        // Reach back so carriers already on at the start count.
        let records = station?.carrierRecords(from: start - 3_600, to: end) ?? []
        let samples = sampleStore.load(from: start, to: end)
        let alerts = alertStore.load(from: start, to: end)
        return MonitorSummary(title: title, start: start, end: end, records: records, samples: samples, alerts: alerts, notes: notes)
    }

    /// Writes a summary as Markdown into the reports folder; returns its URL.
    @discardableResult
    public func writeSummary(title: String, start: Double, end: Double, notes: [String] = [], prefix: String = "summary") -> URL? {
        guard let station else { return nil }
        flushMinuteSample(time: Date().timeIntervalSinceReferenceDate)
        minuteStart = nil
        let summary = makeSummary(title: title, start: start, end: end, notes: notes)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd'T'HHmm"
        let name = "\(prefix)_\(formatter.string(from: Date(timeIntervalSinceReferenceDate: end))).md"
        let folder = station.checkedReportsDirectory()
        let url = folder.appendingPathComponent(name)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try summary.markdown().write(to: url, atomically: true, encoding: .utf8)
            lastSummaryURL = url
            station.log("Summary written: \(name)")
            return url
        } catch {
            station.showMonitorProblem("Could not write the summary: \(error.localizedDescription)")
            return nil
        }
    }

    /// A summary of the last `hours` hours, written now.
    @discardableResult
    public func writeSummaryNow(hours: Double = 24) -> URL? {
        let end = Date().timeIntervalSinceReferenceDate
        return writeSummary(title: String(format: "Summary of the last %.0f h", hours), start: end - hours * 3_600, end: end)
    }

    private static func localDay(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }

    private static func clock(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm"
        return f.string(from: date)
    }
}
#endif

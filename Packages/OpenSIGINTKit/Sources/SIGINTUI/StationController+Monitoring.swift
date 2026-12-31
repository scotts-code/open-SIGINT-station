// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import SIGINTCore
import SIGINTDetect
import SIGINTDisplay
import SIGINTOperations
import SIGINTScan

/// What a scheduled Scan session asks the scanner for.
public struct MonitorScanRequest: Sendable, Equatable {
    public var sessionID: UUID
    /// The range to scan; nil scans the plan set up in the Scan window.
    public var lowerHz: Double?
    public var upperHz: Double?
    public var end: Date
}

/// A scheduled session running now.
public struct MonitorSessionState: Sendable, Equatable, Identifiable {
    public var occurrence: ScheduleOccurrence
    public var name: String
    public var action: MonitorAction
    public var startedAt: Date
    public var notes: [String] = []
    /// Where the receiver was tuned before the session retuned it.
    var previousCenterHz: Double?
    /// The VFO then: the retune can move it.
    var previousVFOHz: Double?
    var returnAfter = true
    var summaryAtEnd = true
    /// Record sessions: waiting for the stream, recording, or done.
    var wantsRecording = false
    public internal(set) var recording: URL?
    var scan: MonitorScanRequest?
    /// The session opened the receiver, so it closes it at the end.
    var openedReceiver = false

    public var id: UUID { occurrence.scheduleID }
}

/// The monitor's working state (not saved).
struct MonitorRuntime {
    var engine = AlertEngine()
    var loop: Task<Void, Never>?
    /// Runs already started or skipped, so a run stopped by hand stays stopped.
    var handled: Set<ScheduleOccurrence> = []
    var settingsURL: URL?
    var alertStore = DailyJSONLStore<MonitorAlert>(directory: nil, prefix: "alerts")
    var sampleStore = DailyJSONLStore<MonitorSample>(directory: nil, prefix: "samples")
    var lastLineCheck: Double = 0
    var minuteStart: Double?
    var floorSum = 0.0
    var occupancySum = 0.0
    var count = 0
    var lastCenter: Double?
    var lastRate: Double = 0
    var restoring = false
    var notifier: MonitorNotifier?
    /// Runs started by hand, which end at their own time.
    var manual: [UUID: ScheduleOccurrence] = [:]
    /// When the scan a session started began, so ending the session stops
    /// that scan and not one started later by hand.
    var scheduledScanStart: Date?
}

extension StationController {
    /// How often schedules and beacons are checked.
    static let monitorTickSeconds = 5.0
    /// Alerts kept in memory for the window.
    static let monitorAlertLimit = 500

    /// The folder for summary reports (inside the recordings folder).
    public var reportsDirectory: URL { recordingsDirectory.appendingPathComponent("Reports", isDirectory: true) }

    var monitoringDirectory: URL? { sessionURL?.deletingLastPathComponent().appendingPathComponent("Monitoring", isDirectory: true) }

    // MARK: Settings

    func restoreMonitoring() {
        let directory = monitoringDirectory
        monitor.settingsURL = sessionURL?.deletingLastPathComponent().appendingPathComponent("monitoring.json")
        monitor.alertStore = DailyJSONLStore(directory: directory, prefix: "alerts")
        monitor.sampleStore = DailyJSONLStore(directory: directory, prefix: "samples")
        connectScanner()
        guard let url = monitor.settingsURL, let data = try? Data(contentsOf: url),
              let saved = try? JSONDecoder().decode(MonitorSettings.self, from: data) else { return }
        monitor.restoring = true
        monitorSettings = saved
        monitor.restoring = false
        updateMonitorLoop()
    }

    func monitorSettingsChanged(from old: MonitorSettings) {
        guard monitorSettings != old else { return }
        if !monitor.restoring {
            if monitorSettings.enabled != old.enabled {
                log(monitorSettings.enabled ? "Unattended monitoring: on" : "Unattended monitoring: off")
            }
            if monitorSettings.alertsEnabled != old.alertsEnabled {
                log(monitorSettings.alertsEnabled ? "Alerts: on" : "Alerts: off")
            }
            saveMonitorSettings()
        }
        updateMonitorLoop()
        updateSleepBlocker()
    }

    func saveMonitorSettings() {
        guard let url = monitor.settingsURL else { return }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(monitorSettings).write(to: url, options: .atomic)
        } catch {
            // The next change tries again.
        }
    }

    /// Runs the schedule check while monitoring is on.
    func updateMonitorLoop() {
        if monitorSettings.enabled {
            guard monitor.loop == nil else { return }
            monitor.loop = Task { [weak self] in
                while !Task.isCancelled {
                    self?.monitorTick(now: Date())
                    try? await Task.sleep(for: .seconds(StationController.monitorTickSeconds))
                }
            }
        } else {
            monitor.loop?.cancel()
            monitor.loop = nil
            let now = Date()
            for session in monitorSessions { endSession(session, at: now, reason: "monitoring turned off") }
        }
    }

    /// Whether monitoring wants the Mac kept from idle sleep.
    var monitorWantsAwake: Bool {
        guard monitorSettings.enabled else { return false }
        switch monitorSettings.wakePolicy {
        case .never: return false
        case .duringSessions: return !monitorSessions.isEmpty
        case .whileMonitoring: return true
        }
    }

    // MARK: Schedules

    /// The next scheduled run, for the status line.
    public var nextScheduledRun: (schedule: MonitorSchedule, occurrence: ScheduleOccurrence)? {
        guard monitorSettings.enabled else { return nil }
        let scheduler = MonitorScheduler()
        guard let next = scheduler.upcoming(monitorSettings.schedules, after: Date()),
              let schedule = monitorSettings.schedules.first(where: { $0.id == next.scheduleID }) else { return nil }
        return (schedule, next)
    }

    /// Checks schedules, beacons, pending recordings and the daily summary.
    public func monitorTick(now: Date) {
        guard monitorSettings.enabled else { return }
        let scheduler = MonitorScheduler()
        let active = scheduler.active(monitorSettings.schedules, at: now)
        // End runs that are over (or whose schedule was removed or changed).
        for session in monitorSessions {
            let byHand = manualRuns[session.id] == session.occurrence
            if now >= session.occurrence.end || (!byHand && !active.contains(session.occurrence)) {
                endSession(session, at: now, reason: nil)
            }
        }
        // Start runs that are due.
        for occurrence in active where !monitor.handled.contains(occurrence) {
            guard !monitorSessions.contains(where: { $0.id == occurrence.scheduleID }) else { continue }
            monitor.handled.insert(occurrence)
            guard let schedule = monitorSettings.schedules.first(where: { $0.id == occurrence.scheduleID }) else { continue }
            startSession(schedule, occurrence: occurrence, at: now)
        }
        monitor.handled = monitor.handled.filter { $0.end > now.addingTimeInterval(-86_400) }
        startPendingRecordings()
        checkSlots(now: now)
        checkDailySummary(now: now)
        updateSleepBlocker()
    }

    func startSession(_ schedule: MonitorSchedule, occurrence: ScheduleOccurrence, at now: Date) {
        selfTest.stop(reason: "a scheduled session started.")
        signalCheck.cancel()
        var state = MonitorSessionState(occurrence: occurrence, name: schedule.name, action: schedule.action, startedAt: now)
        state.returnAfter = schedule.returnAfter
        state.summaryAtEnd = schedule.summaryAtEnd
        log("Scheduled session started: \(schedule.name) (\(schedule.action.name), until \(Self.clock(occurrence.end)))")
        if receiver == nil {
            if monitorSettings.openReceiverForSessions, openLastReceiverForSession() {
                state.openedReceiver = true
                state.notes.append("Opened \(sourceName ?? "the receiver") for the session.")
            } else {
                state.notes.append("No receiver was open, and the last one could not be opened. Nothing was received.")
                log("Scheduled session \(schedule.name): no receiver")
            }
        }
        if let frequency = schedule.centerFrequencyHz, receiver != nil {
            state.previousCenterHz = displayedSettings?.centerFrequencyHz
            state.previousVFOHz = audio.demod.vfoFrequency
            tune(to: frequency)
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
            if let handler = scheduledScanHandler, handler(request) {
                state.scan = request
                state.notes.append("Scanning \(what).")
            } else {
                let why = scanStatus.message.map { " (\($0))" } ?? ""
                state.notes.append("The scan could not start\(why), so the session watched instead.")
            }
        }
        monitorSessions.append(state)
        startPendingRecordings()
    }

    /// Starts recordings for Record sessions once the stream is running.
    func startPendingRecordings() {
        for i in monitorSessions.indices where monitorSessions[i].wantsRecording && monitorSessions[i].recording == nil {
            guard receiver != nil, isRunning, displayHistory.newest != nil else { continue }
            if isRecording {
                monitorSessions[i].notes.append("A recording was already running, so the session kept it instead of starting another.")
                monitorSessions[i].wantsRecording = false
                continue
            }
            startRecording()
            if isRecording, let url = lastRecording {
                monitorSessions[i].recording = url
                saveFolder.unattended.insert(url)
                if let problem = saveFolder.problemMessage {
                    monitorSessions[i].notes.append(problem + " The recording went to the app's folder in Library.")
                }
                monitorSessions[i].notes.append("Recording to \(url.lastPathComponent).")
            } else {
                monitorSessions[i].wantsRecording = false
                monitorSessions[i].notes.append("The recording could not start: \(errorMessage ?? "unknown reason").")
            }
        }
    }

    /// After a recording stopped with an error: when the save folder went
    /// away, a session's recording goes on in Library, in a new file.
    func resumeSessionRecording() {
        guard let index = monitorSessions.firstIndex(where: { $0.recording != nil && $0.recording == lastRecording }) else { return }
        checkSaveFolder()
        guard let problem = saveFolder.problemMessage, let chosen = saveFolder.chosen, let stopped = lastRecording,
              SaveFolder.destination(of: stopped, from: chosen, to: chosen) != nil else { return }
        monitorSessions[index].notes.append(problem + " \(stopped.lastPathComponent) stops there.")
        monitorSessions[index].recording = nil
        startPendingRecordings()
    }

    /// Ends a session now (by schedule, by hand, or monitoring off).
    public func endSession(_ session: MonitorSessionState, at now: Date = Date(), reason: String? = nil) {
        guard let index = monitorSessions.firstIndex(where: { $0.occurrence == session.occurrence }) else { return }
        var state = monitorSessions.remove(at: index)
        monitor.handled.insert(state.occurrence)
        if manualRuns[state.id] == state.occurrence { manualRuns[state.id] = nil }
        if let reason { state.notes.append("Ended early: \(reason).") }
        if state.recording != nil, isRecording, lastRecording == state.recording {
            stopRecording()
        }
        if let scan = state.scan { scheduledScanStopHandler?(scan) }
        if state.action == .survey { saveSessionSurvey(state, now: now) }
        if state.returnAfter, let previous = state.previousCenterHz, receiver != nil {
            tune(to: previous)
            if let vfo = state.previousVFOHz { setVFOInTunedSpan(vfo) }
        }
        let start = state.startedAt.timeIntervalSinceReferenceDate
        if state.summaryAtEnd {
            writeSummary(title: "Session: \(state.name)", start: start, end: now.timeIntervalSinceReferenceDate,
                         notes: state.notes, prefix: "session")
        }
        if state.openedReceiver, monitorSessions.isEmpty, receiver != nil {
            close()
        }
        log("Scheduled session ended: \(state.name)")
        updateSleepBlocker()
    }

    /// Ends every running session by hand.
    public func endAllSessions() {
        for session in monitorSessions { endSession(session, reason: "stopped by hand") }
    }

    /// Starts a schedule's session now, for its usual length (to try one out).
    public func runScheduleNow(_ schedule: MonitorSchedule) {
        let now = Date()
        let occurrence = ScheduleOccurrence(scheduleID: schedule.id, start: now, end: now.addingTimeInterval(schedule.duration))
        // Ends any run of it already going, then runs this one by hand.
        for session in monitorSessions where session.id == schedule.id { endSession(session, reason: "restarted by hand") }
        monitor.handled.insert(occurrence)
        startSession(schedule, occurrence: occurrence, at: now)
        manualRuns[schedule.id] = occurrence
    }

    /// Runs started by hand end at their own time, not the schedule's.
    var manualRuns: [UUID: ScheduleOccurrence] {
        get { monitor.manual }
        set { monitor.manual = newValue }
    }

    // MARK: Scanner

    /// Points the scan hooks at the automatic scanner.
    func connectScanner() {
        if scheduledScanHandler == nil {
            scheduledScanHandler = { [weak self] request in self?.startScheduledScan(request) ?? false }
        }
        if scheduledScanStopHandler == nil {
            scheduledScanStopHandler = { [weak self] request in self?.stopScheduledScan(request) }
        }
    }

    /// Starts a scan for a session: of its range when it has one (the saved
    /// plan's other settings are used, and its ranges are left as they were),
    /// otherwise of the saved plan. Returns false when it could not start.
    func startScheduledScan(_ request: MonitorScanRequest) -> Bool {
        let saved = scans.plan
        if let low = request.lowerHz, let high = request.upperHz, high > low {
            var plan = saved
            plan.ranges = [ScanRange(name: "Scheduled session", lowerHz: low, upperHz: high)]
            plan.passes = 0
            scans.plan = plan
        }
        startScan()
        if scans.plan != saved { scans.plan = saved }
        guard scanStatus.isRunning else { return false }
        monitor.scheduledScanStart = scanStatus.started
        return true
    }

    func stopScheduledScan(_ request: MonitorScanRequest) {
        defer { monitor.scheduledScanStart = nil }
        guard scanStatus.isRunning, let started = monitor.scheduledScanStart, scanStatus.started == started else { return }
        stopScan(reason: "The scheduled session ended.")
    }

    func saveSessionSurvey(_ state: MonitorSessionState, now: Date) {
        let seconds = now.timeIntervalSince(state.startedAt)
        let name = "\(state.name) \(Self.clock(state.startedAt))"
        let reach = historySettings.depth.seconds
        Task { [weak self] in
            guard let self, let statistics = await self.backgroundStatistics(seconds: min(seconds, reach)) else { return }
            self.backgroundSurveys.add(self.makeSurvey(name: name, statistics: statistics))
            self.log("Survey saved: \(name)")
        }
    }

    // MARK: Lines and carriers

    /// Takes each waterfall line: the floor and occupancy once a second for
    /// the minute samples and the floor alerts.
    func monitorLine(_ row: WaterfallRow) {
        guard monitorSettings.enabled, !selfTest.isRunning, !signalCheck.isRunning else { return }
        let now = Date().timeIntervalSinceReferenceDate
        guard now - monitor.lastLineCheck >= 1 else { return }
        monitor.lastLineCheck = now
        let power = row.powerDB
        let trim = Int(Double(power.count) * (1 - carrierUsableFraction) / 2)
        let usable = trim ..< max(power.count - trim, trim)
        guard let floor = LineFloor.floor(power, bins: usable) else { return }
        let occupancy = LineFloor.occupancy(power, floorDB: floor, thresholdDB: Double(historySettings.occupancyThresholdDB),
                                            bins: usable)
        addMinuteSample(floor: floor, occupancy: occupancy, time: now, center: row.centerFrequency, rate: row.sampleRate)

        guard monitorSettings.alertsEnabled, monitorSettings.rules.contains(where: { $0.kind == .noiseFloorRise && $0.enabled })
        else { return }
        let center = row.centerFrequency ?? 0
        let alerts = monitor.engine.noiseFloor(time: now, segment: historySegment, rules: monitorSettings.rules,
                                               sessionActive: !monitorSessions.isEmpty) { rule in
            guard let band = rule.criteria.frequencyRange else { return floor }
            guard let bins = LineFloor.bins(for: band, centerFrequency: center, sampleRate: row.sampleRate, count: power.count)
            else { return nil }
            return LineFloor.floor(power, bins: bins)
        }
        for alert in alerts { raise(alert, rule: monitorSettings.rules.first { $0.id == alert.ruleID }) }
    }

    func addMinuteSample(floor: Double, occupancy: Double, time: Double, center: Double?, rate: Double) {
        if monitor.minuteStart == nil || monitor.lastCenter != center || monitor.lastRate != rate {
            flushMinuteSample(time: time)
            monitor.minuteStart = time
            monitor.lastCenter = center
            monitor.lastRate = rate
        }
        monitor.floorSum += floor
        monitor.occupancySum += occupancy
        monitor.count += 1
        if let start = monitor.minuteStart, time - start >= 60 {
            flushMinuteSample(time: time)
            monitor.minuteStart = time
        }
    }

    func flushMinuteSample(time: Double) {
        defer {
            monitor.floorSum = 0
            monitor.occupancySum = 0
            monitor.count = 0
        }
        guard monitor.count >= 10 else { return }
        let n = Double(monitor.count)
        let sample = MonitorSample(time: time, centerFrequency: monitor.lastCenter, sampleRate: monitor.lastRate,
                                   floorDB: monitor.floorSum / n, occupancy: monitor.occupancySum / n, carriersOn: carriers.count)
        monitor.sampleStore.append([sample])
    }

    /// A carrier came on or was measured: the carrier rules.
    func monitorCarrier(_ carrier: TrackedCarrier, measured: Bool) {
        guard monitorSettings.enabled, monitorSettings.alertsEnabled,
              monitorSettings.rules.contains(where: { $0.kind == .carrierAppeared && $0.enabled }) else { return }
        let info = carrierInfo[carrier.id]
        let snapshot = CarrierSnapshot(transmission: info?.transmission ?? UUID(), slot: carrier.slotID,
                                       frequency: carrier.centerFrequency, bandwidth: carrier.bandwidth,
                                       snrDB: Double(carrier.snrDB), status: carrier.status,
                                       modulation: info?.estimate?.modulation ?? .unknown, user: info?.user)
        let time = Date().timeIntervalSinceReferenceDate
        let fired = monitor.engine.carrier(snapshot, measured: measured, time: time, rules: monitorSettings.rules,
                                           sessionActive: !monitorSessions.isEmpty)
        for (rule, alert) in fired {
            raise(alert, rule: rule)
            if rule.saveData { requestCarrierSave(carrier, iq: true, image: true, label: rule.name) }
        }
    }

    func checkSlots(now: Date) {
        guard monitorSettings.alertsEnabled, receiver != nil || isPlayingFile,
              monitorSettings.rules.contains(where: { $0.kind == .slotMissed && $0.enabled }) else { return }
        // Time on the display clock (file playback runs on its own clock).
        let time = displayHistory.newest?.time ?? now.timeIntervalSinceReferenceDate
        let on = Set(carriers.map(\.slotID))
        let alerts = monitor.engine.slots(Array(carrierSlots.values), onSlots: on, time: time,
                                          rules: monitorSettings.rules, sessionActive: !monitorSessions.isEmpty)
        for alert in alerts { raise(alert, rule: monitorSettings.rules.first { $0.id == alert.ruleID }) }
    }

    /// Logs, lists and (if the rule says so) posts an alert.
    func raise(_ alert: MonitorAlert, rule: AlertRule?) {
        monitorAlerts.append(alert)
        if monitorAlerts.count > Self.monitorAlertLimit { monitorAlerts.removeFirst(monitorAlerts.count - Self.monitorAlertLimit) }
        monitor.alertStore.append([alert])
        log("Alert, \(alert.ruleName): \(alert.message)")
        guard let rule, rule.notify else { return }
        makeNotifier()
        monitor.notifier?.post(title: alert.ruleName, body: alert.message, sound: rule.playSound, id: alert.id.uuidString)
    }

    private func makeNotifier() {
        guard monitor.notifier == nil else { return }
        let notifier = MonitorNotifier()
        notifier.onPermission = { [weak self] permission in self?.notificationPermission = permission }
        monitor.notifier = notifier
    }

    public func clearAlertList() { monitorAlerts.removeAll() }

    /// Sends a test notification so permission can be granted up front.
    public func sendTestNotification() {
        makeNotifier()
        guard monitor.notifier?.available == true else {
            notificationPermission = .unavailable
            errorMessage = NotificationPermission.unavailable.problem
            return
        }
        monitor.notifier?.post(title: "open-SIGINT-station", body: "Alerts will look like this.", sound: true,
                               id: UUID().uuidString)
    }

    // MARK: Summaries

    func checkDailySummary(now: Date) {
        guard monitorSettings.dailySummary,
              let plan = MonitorScheduler().dailySummary(hour: monitorSettings.dailySummaryHour, at: now), now >= plan.due else { return }
        let day = Self.localDay(plan.due)
        guard monitorSettings.lastDailySummary != day else { return }
        monitorSettings.lastDailySummary = day
        writeSummary(title: "Daily summary \(Self.localDay(plan.period.lowerBound))",
                     start: plan.period.lowerBound.timeIntervalSinceReferenceDate,
                     end: plan.period.upperBound.timeIntervalSinceReferenceDate, notes: [], prefix: "daily")
    }

    /// Builds the summary for a period from the logs.
    public func makeSummary(title: String, start: Double, end: Double, notes: [String] = []) -> MonitorSummary {
        // Reach back so carriers already on at the start count.
        let records = carrierRecords(from: start - 3_600, to: end)
        let samples = monitor.sampleStore.load(from: start, to: end)
        let alerts = monitor.alertStore.load(from: start, to: end)
        return MonitorSummary(title: title, start: start, end: end, records: records, samples: samples, alerts: alerts, notes: notes)
    }

    /// Writes a summary as Markdown into Recordings/Reports; returns its URL.
    @discardableResult
    public func writeSummary(title: String, start: Double, end: Double, notes: [String] = [], prefix: String = "summary") -> URL? {
        flushMinuteSample(time: Date().timeIntervalSinceReferenceDate)
        monitor.minuteStart = nil
        let summary = makeSummary(title: title, start: start, end: end, notes: notes)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd'T'HHmm"
        let name = "\(prefix)_\(formatter.string(from: Date(timeIntervalSinceReferenceDate: end))).md"
        checkSaveFolder()
        let url = reportsDirectory.appendingPathComponent(name)
        do {
            try FileManager.default.createDirectory(at: reportsDirectory, withIntermediateDirectories: true)
            try summary.markdown().write(to: url, atomically: true, encoding: .utf8)
            lastSummaryURL = url
            log("Summary written: \(name)")
            return url
        } catch {
            errorMessage = "Could not write the summary: \(error.localizedDescription)"
            return nil
        }
    }

    /// A summary of the last `hours` hours, written now.
    @discardableResult
    public func writeSummaryNow(hours: Double = 24) -> URL? {
        let end = Date().timeIntervalSinceReferenceDate
        let url = writeSummary(title: String(format: "Summary of the last %.0f h", hours), start: end - hours * 3_600, end: end)
        if let url { offerSaveFolder(for: url) }
        return url
    }

    static func localDay(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }

    static func clock(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm"
        return f.string(from: date)
    }
}
#endif

// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import SIGINTCore
import SIGINTDetect
import SIGINTDisplay
import SIGINTOperations
import SIGINTScan

// Unattended monitoring runs in `MonitorRunner` (SIGINTOperations). Here is
// what the views use of it, what it is told, and what it asks for.

extension StationController {
    // MARK: For the views

    /// Schedules, alert rules and the daily summary, saved in their own file.
    public var monitorSettings: MonitorSettings {
        get { monitoring.settings }
        set { monitoring.settings = newValue }
    }
    /// Alerts fired since launch, newest last (all are in the alert log).
    public var monitorAlerts: [MonitorAlert] { monitoring.alerts }
    /// Scheduled sessions running now.
    public var monitorSessions: [MonitorSessionState] { monitoring.sessions }
    /// The newest summary report written.
    public var lastSummaryURL: URL? { monitoring.lastSummaryURL }

    /// The folder for summary reports (inside the recordings folder).
    public var reportsDirectory: URL { recordingsDirectory.appendingPathComponent("Reports", isDirectory: true) }

    /// A summary of the last `hours` hours, written now because the user asked.
    @discardableResult
    public func writeSummaryNow(hours: Double = 24) -> URL? {
        let url = monitoring.writeSummaryNow(hours: hours)
        if let url { offerSaveFolder(for: url) }
        return url
    }

    /// Sends a test notification so permission can be granted up front.
    public func sendTestNotification() {
        let notifier = madeNotifier()
        guard notifier.available else {
            notificationPermission = .unavailable
            errorMessage = NotificationPermission.unavailable.problem
            return
        }
        notifier.post(title: "open-SIGINT-station", body: "Alerts will look like this.", sound: true, id: UUID().uuidString)
    }

    private func madeNotifier() -> MonitorNotifier {
        if let monitorNotifier { return monitorNotifier }
        let notifier = MonitorNotifier()
        notifier.onPermission = { [weak self] permission in self?.notificationPermission = permission }
        monitorNotifier = notifier
        return notifier
    }

    // MARK: What it is told

    func restoreMonitoring() {
        monitoring.station = self
        let folder = sessionURL?.deletingLastPathComponent()
        monitoring.restore(settingsURL: folder?.appendingPathComponent("monitoring.json"),
                           directory: folder?.appendingPathComponent("Monitoring", isDirectory: true))
    }

    /// Takes each waterfall line.
    func monitorLine(_ row: WaterfallRow) {
        guard !selfTest.isRunning, !signalCheck.isRunning else { return }
        monitoring.line(row, usableFraction: carrierUsableFraction,
                        occupancyThresholdDB: Double(historySettings.occupancyThresholdDB), segment: historySegment)
    }

    /// A carrier came on or was measured.
    func monitorCarrier(_ carrier: TrackedCarrier, measured: Bool) {
        monitoring.carrier(snapshot(of: carrier), measured: measured) { rule in
            detections.requestSave(of: carrier, iq: true, image: true, label: rule.name)
        }
    }

    private func snapshot(of carrier: TrackedCarrier) -> CarrierSnapshot {
        let info = carrierInfo[carrier.id]
        return CarrierSnapshot(transmission: info?.transmission ?? UUID(), slot: carrier.slotID,
                               frequency: carrier.centerFrequency, bandwidth: carrier.bandwidth,
                               snrDB: Double(carrier.snrDB), status: carrier.status,
                               modulation: info?.estimate?.modulation ?? .unknown, user: info?.user)
    }

    /// After a recording stopped with an error: when the save folder went
    /// away, a session's recording goes on in Library, in a new file.
    func resumeSessionRecording() {
        guard monitoring.hasSession(recording: lastRecording) else { return }
        checkSaveFolder()
        guard let problem = saveFolder.problemMessage, let chosen = saveFolder.chosen, let stopped = lastRecording,
              SaveFolder.destination(of: stopped, from: chosen, to: chosen) != nil else { return }
        monitoring.recordAgain(after: stopped, note: problem + " \(stopped.lastPathComponent) stops there.")
    }
}

// MARK: - What it asks for

extension StationController: MonitorStation {
    package var monitorReceiver: MonitorReceiverState {
        MonitorReceiverState(isOpen: receiver != nil,
                             isReceiving: receiver != nil && isRunning && displayHistory.newest != nil,
                             name: sourceName, centerFrequencyHz: displayedSettings?.centerFrequencyHz,
                             vfoHz: audio.demod.vfoFrequency)
    }

    package func prepareForScheduledSession() {
        selfTest.stop(reason: "a scheduled session started.")
        signalCheck.cancel()
    }

    package func openReceiverForScheduledSession() -> Bool { openLastReceiverForSession() }

    package func closeAfterScheduledSession() { close() }

    package func returnVFO(to frequency: Double) { setVFOInTunedSpan(frequency) }

    package func startScheduledRecording() -> MonitorRecordingStart {
        if isRecording { return .alreadyRunning }
        startRecording()
        guard isRecording, let url = lastRecording else { return .failed(errorMessage ?? "unknown reason") }
        saveFolder.unattended.insert(url)
        return .started(url, folderProblem: saveFolder.problemMessage)
    }

    package func stopScheduledRecording(_ url: URL) {
        if isRecording, lastRecording == url { stopRecording() }
    }

    /// Scans the session's range when it has one (the saved plan's other
    /// settings are used, and its ranges are left as they were), otherwise
    /// the saved plan.
    package func startScheduledScan(_ request: MonitorScanRequest) -> MonitorScanStart {
        let saved = scans.plan
        if let low = request.lowerHz, let high = request.upperHz, high > low {
            var plan = saved
            plan.ranges = [ScanRange(name: "Scheduled session", lowerHz: low, upperHz: high)]
            plan.passes = 0
            scans.plan = plan
        }
        scanning.start()
        if scans.plan != saved { scans.plan = saved }
        guard scanStatus.isRunning else { return .failed(scanStatus.message) }
        scheduledScanStart = scanStatus.started
        return .started
    }

    package func stopScheduledScan(_ request: MonitorScanRequest) {
        defer { scheduledScanStart = nil }
        guard scanStatus.isRunning, let started = scheduledScanStart, scanStatus.started == started else { return }
        scanning.stop(reason: "The scheduled session ended.")
    }

    package func saveScheduledSurvey(name: String, seconds: Double) {
        let reach = historySettings.depth.seconds
        Task { [weak self] in
            guard let self, let statistics = await self.backgroundStatistics(seconds: min(seconds, reach)) else { return }
            self.backgroundSurveys.add(self.makeSurvey(name: name, statistics: statistics))
            self.log("Survey saved: \(name)")
        }
    }

    package var carriersOn: Int { carriers.count }

    package var monitorSlots: MonitorSlots? {
        guard receiver != nil || isPlayingFile else { return nil }
        return MonitorSlots(time: displayHistory.newest?.time, slots: Array(carrierSlots.values), on: Set(carriers.map(\.slotID)))
    }

    package func showMonitorProblem(_ text: String) { errorMessage = text }

    package func notify(_ alert: MonitorAlert, sound: Bool) {
        madeNotifier().post(title: alert.ruleName, body: alert.message, sound: sound, id: alert.id.uuidString)
    }

    package func checkedReportsDirectory() -> URL {
        checkSaveFolder()
        return reportsDirectory
    }

    package func monitorWakeChanged() { updateSleepBlocker() }
}
#endif

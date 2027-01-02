// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
@testable import SIGINTDisplay
@testable import SIGINTOperations
import XCTest

/// Monitoring on a stand-in station: no receiver, no window, no waiting.
@MainActor
final class MonitorRunnerTests: XCTestCase {
    private final class Station: MonitorStation {
        var monitorReceiver = MonitorReceiverState(isOpen: true, isReceiving: true, name: "Stand-in", centerFrequencyHz: 10e6, vfoHz: 10.1e6)
        var canOpen = true
        var recording: URL?
        var recordings = 0
        var recordingStart: MonitorRecordingStart?
        var scanStart = MonitorScanStart.started
        var carriersOn = 0
        var monitorSlots: MonitorSlots?
        var reports = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        /// Everything asked for, in order.
        var asked: [String] = []
        var logged: [String] = []

        func prepareForScheduledSession() { asked.append("prepare") }
        func openReceiverForScheduledSession() -> Bool {
            asked.append("open")
            monitorReceiver.isOpen = canOpen
            return canOpen
        }
        func closeAfterScheduledSession() {
            asked.append("close")
            monitorReceiver.isOpen = false
        }
        func tune(to frequency: Double) {
            asked.append("tune \(Int(frequency))")
            monitorReceiver.centerFrequencyHz = frequency
            monitorReceiver.vfoHz = frequency
        }
        func returnVFO(to frequency: Double) { asked.append("vfo \(Int(frequency))") }
        func startScheduledRecording() -> MonitorRecordingStart {
            if let recordingStart { return recordingStart }
            recordings += 1
            let url = URL(fileURLWithPath: "/recording\(recordings)")
            recording = url
            return .started(url, folderProblem: nil)
        }
        func stopScheduledRecording(_ url: URL) {
            asked.append("stop \(url.lastPathComponent)")
            if recording == url { recording = nil }
        }
        func startScheduledScan(_ request: MonitorScanRequest) -> MonitorScanStart {
            asked.append("scan")
            return scanStart
        }
        func stopScheduledScan(_ request: MonitorScanRequest) { asked.append("stop scan") }
        func saveScheduledSurvey(name: String, seconds: Double) { asked.append("survey \(Int(seconds))") }
        func carrierRecords(from start: Double, to end: Double) -> [CarrierRecord] { [] }
        func log(_ text: String) { logged.append(text) }
        func showMonitorProblem(_ text: String) { asked.append("problem") }
        func notify(_ alert: MonitorAlert, sound: Bool) { asked.append("notify \(alert.ruleName)") }
        func checkedReportsDirectory() -> URL { reports }
        func monitorWakeChanged() {}
    }

    private let station = Station()
    private let runner = MonitorRunner()
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUp() async throws { runner.station = station }

    override func tearDown() async throws {
        runner.settings.enabled = false
        try? FileManager.default.removeItem(at: station.reports)
    }

    /// Turns monitoring on with one session of ten minutes from `start`.
    private func schedule(_ action: MonitorAction, change: (inout MonitorSchedule) -> Void = { _ in }) {
        var schedule = MonitorSchedule()
        schedule.name = "Night"
        schedule.action = action
        schedule.date = start
        schedule.durationMinutes = 10
        schedule.summaryAtEnd = false
        change(&schedule)
        var settings = MonitorSettings()
        settings.schedules = [schedule]
        settings.dailySummary = false
        settings.enabled = true
        runner.settings = settings
    }

    func testASessionOpensTunesAndPutsEverythingBack() async throws {
        station.monitorReceiver.isOpen = false
        schedule(.survey) { $0.centerFrequencyHz = 7e6; $0.summaryAtEnd = true }
        runner.tick(now: start.addingTimeInterval(-1))
        XCTAssertTrue(runner.sessions.isEmpty)
        XCTAssertFalse(runner.wantsAwake)
        runner.tick(now: start)
        XCTAssertEqual(station.asked, ["prepare", "open", "tune 7000000"])
        XCTAssertTrue(runner.wantsAwake)
        runner.tick(now: start.addingTimeInterval(300))
        XCTAssertEqual(runner.sessions.count, 1)
        runner.tick(now: start.addingTimeInterval(600))
        XCTAssertTrue(runner.sessions.isEmpty)
        XCTAssertEqual(station.asked.dropFirst(3), ["survey 600", "tune 10000000", "vfo 10100000", "close"])
        let text = try String(contentsOf: XCTUnwrap(runner.lastSummaryURL), encoding: .utf8)
        XCTAssertTrue(text.contains("Opened Stand-in for the session."), text)
    }

    func testWithNoReceiverNothingIsTuned() async {
        station.monitorReceiver.isOpen = false
        station.canOpen = false
        schedule(.watch) { $0.centerFrequencyHz = 7e6 }
        runner.tick(now: start)
        runner.tick(now: start.addingTimeInterval(600))
        XCTAssertEqual(station.asked, ["prepare", "open"])
        XCTAssertTrue(station.logged.contains("Scheduled session Night: no receiver"))
    }

    func testASessionEndedByHandStaysEnded() async {
        schedule(.watch)
        runner.tick(now: start)
        runner.endAllSessions()
        runner.tick(now: start.addingTimeInterval(5))
        XCTAssertTrue(runner.sessions.isEmpty)
    }

    func testARecordingWaitsForTheSignalAndGoesOnAfterAStop() async throws {
        station.monitorReceiver.isReceiving = false
        schedule(.record)
        runner.tick(now: start)
        XCTAssertNil(runner.sessions.first?.recording)
        station.monitorReceiver.isReceiving = true
        runner.tick(now: start.addingTimeInterval(5))
        let first = try XCTUnwrap(runner.sessions.first?.recording)
        XCTAssertTrue(runner.hasSession(recording: first))
        runner.recordAgain(after: first, note: "The drive went away.")
        XCTAssertEqual(runner.sessions.first?.recording?.lastPathComponent, "recording2")
        runner.recordingEnded(runner.sessions.first?.recording, note: "The drive is full.")
        runner.tick(now: start.addingTimeInterval(10))
        XCTAssertEqual(station.recordings, 2, "ended for good")
        XCTAssertEqual(runner.sessions.first?.notes, ["Recording to recording1.", "The drive went away.", "Recording to recording2.",
                                                      "The drive is full."])
        runner.tick(now: start.addingTimeInterval(600))
        XCTAssertEqual(station.asked.last, "stop recording2")
    }

    func testARecordingAlreadyRunningIsLeftAlone() async {
        station.recordingStart = .alreadyRunning
        schedule(.record)
        runner.tick(now: start)
        runner.tick(now: start.addingTimeInterval(600))
        XCTAssertEqual(station.asked, ["prepare"], "not stopped at the end")
    }

    func testAScanThatCannotStartIsNotStopped() async {
        station.scanStart = .failed("No range")
        schedule(.scan)
        runner.tick(now: start)
        XCTAssertEqual(runner.sessions.first?.notes, ["The scan could not start (No range), so the session watched instead."])
        runner.tick(now: start.addingTimeInterval(600))
        XCTAssertEqual(station.asked, ["prepare", "scan"])
    }

    func testAlertsAreListedPostedAndSaved() async {
        var carrier = AlertRule(name: "Carrier", kind: .carrierAppeared)
        carrier.saveData = true
        carrier.notify = true
        var quiet = AlertRule(name: "Quiet", kind: .carrierAppeared)
        quiet.notify = false
        quiet.saveData = false
        var beacon = AlertRule(name: "Beacon", kind: .slotMissed)
        beacon.notify = true
        runner.settings.dailySummary = false
        runner.settings.rules = [carrier, quiet, beacon]
        func appear() -> [String] {
            var saved: [String] = []
            runner.carrier(CarrierSnapshot(transmission: UUID(), slot: 1, frequency: 7e6, bandwidth: 300, snrDB: 15, status: .new,
                                           modulation: .psk), measured: false) { saved.append($0.name) }
            return saved
        }
        XCTAssertEqual(appear(), [], "monitoring is off")
        runner.settings.enabled = true
        XCTAssertEqual(appear(), ["Carrier"])
        XCTAssertEqual(runner.alerts.map(\.ruleName), ["Carrier", "Quiet"])
        // A beacon every minute that did not come at 240 s.
        let slot = CarrierSlot(id: 4, centerFrequency: 10e6, bandwidth: 100, firstSeen: 0, lastSeen: 182, starts: [0, 60, 120, 180], appearances: 4)
        runner.tick(now: start)
        station.monitorSlots = MonitorSlots(time: 300, slots: [slot], on: [])
        runner.tick(now: start)
        XCTAssertEqual(station.asked, ["notify Carrier", "notify Beacon"])
        runner.clearAlertList()
        XCTAssertTrue(runner.alerts.isEmpty)
    }

    func testTheDailySummaryIsWrittenOnce() async {
        runner.settings.enabled = true
        runner.tick(now: start)
        runner.tick(now: start.addingTimeInterval(5))
        XCTAssertEqual(station.logged.filter { $0.hasPrefix("Summary written: daily_") }.count, 1)
    }
}
#endif

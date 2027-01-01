// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTDetect
import SIGINTDisplay
import SIGINTOperations
import SIGINTSources
@testable import SIGINTUI
import XCTest

@MainActor
final class MonitoringControllerTests: XCTestCase {
    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func makeController() -> StationController {
        StationController(drivers: [SimulatedReceiverDriver()],
                          profileDirectory: directory.appendingPathComponent("Profiles"),
                          recordingsDirectory: directory.appendingPathComponent("Recordings"),
                          historyRows: 64,
                          sessionURL: directory.appendingPathComponent("session.json"))
    }

    private func wait(_ timeout: Double = 10, until condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else { return XCTFail("timed out") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    func testSaveRulesShareTheCriteria() {
        var rule = CarrierSaveRule()
        rule.criteria = CarrierCriteria(lowerFrequencyHz: 1e6, upperFrequencyHz: 2e6, modulations: [.am], maximumBandwidthHz: 9e3)
        XCTAssertEqual(rule.lowerFrequencyHz, 1e6)
        XCTAssertEqual(rule.modulations, [.am])
        XCTAssertEqual(rule.criteria.maximumBandwidthHz, 9e3)
    }

    func testSettingsAreSavedAndRestored() async throws {
        let first = makeController()
        var settings = MonitorSettings()
        settings.rules = AlertRule.examples
        var schedule = MonitorSchedule()
        schedule.name = "Morning 40 m"
        settings.schedules = [schedule]
        first.monitorSettings = settings
        let second = makeController()
        XCTAssertEqual(second.monitorSettings.rules.map(\.name), AlertRule.examples.map(\.name))
        XCTAssertEqual(second.monitorSettings.schedules.first?.name, "Morning 40 m")
        XCTAssertFalse(second.monitorSettings.enabled)
    }

    func testCarrierAlertSessionAndSummary() async throws {
        let controller = makeController()
        var rule = AlertRule(name: "Standard frequency", kind: .carrierAppeared,
                             criteria: CarrierCriteria(lowerFrequencyHz: 9.99e6, upperFrequencyHz: 10.01e6, modulations: [.carrier]))
        rule.notify = false
        controller.monitorSettings.rules = [rule]
        controller.monitorSettings.enabled = true
        controller.scanReceivers()
        let device = try XCTUnwrap(controller.catalog.first?.devices.first)
        controller.open(device)
        defer {
            controller.monitorSettings.enabled = false
            controller.close()
        }
        // The simulated 10 MHz carrier comes on, is measured as a carrier, and alerts.
        try await wait(15) { !controller.monitorAlerts.isEmpty }
        let alert = try XCTUnwrap(controller.monitorAlerts.first)
        XCTAssertEqual(alert.ruleName, "Standard frequency")
        XCTAssertTrue(alert.message.contains("Carrier at 100"), alert.message)

        // A session run by hand, ended by hand, writes its summary.
        var schedule = MonitorSchedule()
        schedule.name = "Try it"
        schedule.durationMinutes = 5
        controller.monitoring.runScheduleNow(schedule)
        XCTAssertEqual(controller.monitorSessions.count, 1)
        controller.monitoring.tick(now: Date())
        XCTAssertEqual(controller.monitorSessions.count, 1, "a run started by hand is not ended by its schedule")
        controller.monitoring.endAllSessions()
        XCTAssertTrue(controller.monitorSessions.isEmpty)
        let url = try XCTUnwrap(controller.lastSummaryURL)
        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(text.hasPrefix("# Session: Try it"), text)
        XCTAssertTrue(text.contains("Ended early: stopped by hand."), text)
        XCTAssertTrue(url.path.contains("Recordings/Reports/session_"), url.path)

        // The alert is in the log on disk too.
        let summary = controller.monitoring.makeSummary(title: "x", start: alert.time - 1, end: alert.time + 1)
        XCTAssertEqual(summary.alerts.first?.id, alert.id)
    }

    func testScanSessionRunsTheScannerOverItsRangeAndStopsIt() async throws {
        let controller = makeController()
        controller.scanReceivers()
        let device = try XCTUnwrap(controller.catalog.first?.devices.first)
        controller.open(device)
        defer { controller.close() }
        try await wait { controller.displayHistory.newest != nil }
        controller.monitorSettings.enabled = true
        defer { controller.monitorSettings.enabled = false }
        let savedRanges = controller.scans.plan.ranges
        var schedule = MonitorSchedule()
        schedule.name = "Scan"
        schedule.action = .scan
        schedule.scanLowerHz = 9e6
        schedule.scanUpperHz = 12e6
        schedule.summaryAtEnd = false
        controller.monitoring.runScheduleNow(schedule)
        XCTAssertTrue(controller.scanStatus.isRunning, controller.scanStatus.message ?? "")
        XCTAssertEqual(controller.scans.plan.ranges, savedRanges, "the saved plan is left as it was")
        let notes = try XCTUnwrap(controller.monitorSessions.first?.notes)
        XCTAssertTrue(notes.contains("Scanning 9.000–12.000 MHz."), "\(notes)")
        controller.monitoring.endAllSessions()
        XCTAssertFalse(controller.scanStatus.isRunning)
        XCTAssertEqual(controller.scanStatus.message, "The scheduled session ended.")
    }

    func testRecordSessionRecordsAndStops() async throws {
        let controller = makeController()
        controller.scanReceivers()
        let device = try XCTUnwrap(controller.catalog.first?.devices.first)
        controller.open(device)
        defer { controller.close() }
        try await wait { controller.displayHistory.newest != nil }
        controller.monitorSettings.enabled = true
        defer { controller.monitorSettings.enabled = false }
        var schedule = MonitorSchedule()
        schedule.name = "Record"
        schedule.action = .record
        schedule.summaryAtEnd = false
        controller.monitoring.runScheduleNow(schedule)
        XCTAssertTrue(controller.isRecording)
        let recording = try XCTUnwrap(controller.monitorSessions.first?.recording)
        try await Task.sleep(for: .milliseconds(300))
        controller.monitoring.endAllSessions()
        XCTAssertFalse(controller.isRecording)
        XCTAssertTrue(FileManager.default.fileExists(atPath: recording.appendingPathExtension("sigmf-meta").path)
            || FileManager.default.fileExists(atPath: recording.path + ".sigmf-meta"))
    }
}

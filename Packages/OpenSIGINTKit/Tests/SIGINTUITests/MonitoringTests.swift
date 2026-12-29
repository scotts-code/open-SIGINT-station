// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTDetect
@testable import SIGINTDisplay
import SIGINTSources
@testable import SIGINTUI
import XCTest

final class MonitoringTests: XCTestCase {
    private let utc: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    private func date(_ text: String) -> Date {
        let f = ISO8601DateFormatter()
        return f.date(from: text)!
    }

    private func psk(_ id: UUID = UUID(), frequency: Double = 7_074_000, status: CarrierStatus = .new,
                     modulation: ModulationClass = .psk) -> CarrierSnapshot {
        CarrierSnapshot(transmission: id, slot: 1, frequency: frequency, bandwidth: 300, snrDB: 15, status: status,
                        modulation: modulation)
    }

    // MARK: Criteria

    func testCriteriaMatchAndDescribe() {
        let c = CarrierCriteria(lowerFrequencyHz: 7e6, upperFrequencyHz: 7.3e6, modulations: [.psk], statuses: [.new],
                                maximumBandwidthHz: 3_000)
        XCTAssertTrue(c.matches(frequency: 7.074e6, bandwidth: 300, status: .new, modulation: .psk, snrDB: 10))
        XCTAssertFalse(c.matches(frequency: 7.4e6, bandwidth: 300, status: .new, modulation: .psk, snrDB: 10))
        XCTAssertFalse(c.matches(frequency: 7.074e6, bandwidth: 300, status: .returning, modulation: .psk, snrDB: 10))
        XCTAssertFalse(c.matches(frequency: 7.074e6, bandwidth: 300, status: .new, modulation: .fsk, snrDB: 10))
        XCTAssertFalse(c.matches(frequency: 7.074e6, bandwidth: 5_000, status: .new, modulation: .psk, snrDB: 10))
        XCTAssertTrue(c.needsModulation)
        XCTAssertEqual(c.summary, "PSK, 7.000–7.300 MHz, new, under 3000 Hz wide")
        XCTAssertEqual(CarrierCriteria().summary, "any carrier")
        let query = CarrierQuery(criteria: c)
        XCTAssertEqual(query.frequency, 7e6 ... 7.3e6)
        XCTAssertEqual(query.modulations, [.psk])
        XCTAssertEqual(CarrierQuery(criteria: CarrierCriteria(lowerFrequencyHz: 5e6)).frequency?.lowerBound, 5e6)
    }

    func testSaveRulesShareTheCriteria() {
        var rule = CarrierSaveRule()
        rule.criteria = CarrierCriteria(lowerFrequencyHz: 1e6, upperFrequencyHz: 2e6, modulations: [.am], maximumBandwidthHz: 9e3)
        XCTAssertEqual(rule.lowerFrequencyHz, 1e6)
        XCTAssertEqual(rule.modulations, [.am])
        XCTAssertEqual(rule.criteria.maximumBandwidthHz, 9e3)
    }

    // MARK: Alerts

    func testCarrierRuleWaitsForModulationAndAlertsOncePerTransmission() {
        var rule = AlertRule.examples[0]
        rule.cooldownSeconds = 60
        var engine = AlertEngine()
        let first = UUID()
        XCTAssertTrue(engine.carrier(psk(first), measured: false, time: 0, rules: [rule], sessionActive: false).isEmpty,
                      "needs the measured modulation")
        let fired = engine.carrier(psk(first), measured: true, time: 1, rules: [rule], sessionActive: false)
        XCTAssertEqual(fired.count, 1)
        XCTAssertTrue(fired[0].1.message.contains("PSK at 7074.000 kHz"), fired[0].1.message)
        XCTAssertTrue(engine.carrier(psk(first), measured: true, time: 100, rules: [rule], sessionActive: false).isEmpty)
        XCTAssertTrue(engine.carrier(psk(), measured: true, time: 30, rules: [rule], sessionActive: false).isEmpty, "cool-down")
        XCTAssertEqual(engine.carrier(psk(), measured: true, time: 70, rules: [rule], sessionActive: false).count, 1)
        XCTAssertTrue(engine.carrier(psk(modulation: .fsk), measured: true, time: 500, rules: [rule], sessionActive: false).isEmpty)
        XCTAssertTrue(engine.carrier(psk(frequency: 14.074e6), measured: true, time: 600, rules: [rule], sessionActive: false).isEmpty)
    }

    func testRulesWithoutModulationAnswerAtOnceAndRespectSwitches() {
        var any = AlertRule(name: "anything", kind: .carrierAppeared)
        any.cooldownSeconds = 0
        var engine = AlertEngine()
        XCTAssertEqual(engine.carrier(psk(), measured: false, time: 0, rules: [any], sessionActive: false).count, 1)
        XCTAssertTrue(engine.carrier(psk(), measured: true, time: 1, rules: [any], sessionActive: false).isEmpty)
        any.onlyDuringSessions = true
        XCTAssertTrue(engine.carrier(psk(), measured: false, time: 2, rules: [any], sessionActive: false).isEmpty)
        XCTAssertEqual(engine.carrier(psk(), measured: false, time: 3, rules: [any], sessionActive: true).count, 1)
        any.enabled = false
        XCTAssertTrue(engine.carrier(psk(), measured: false, time: 4, rules: [any], sessionActive: true).isEmpty)
    }

    func testMissedBeaconAlertsOncePerMissedSlot() {
        var rule = AlertRule(name: "beacon", kind: .slotMissed,
                             criteria: CarrierCriteria(lowerFrequencyHz: 9e6, upperFrequencyHz: 11e6))
        rule.cooldownSeconds = 0
        var slot = CarrierSlot(id: 4, centerFrequency: 10e6, bandwidth: 100, firstSeen: 0, lastSeen: 182,
                               starts: [0, 60, 120, 180], appearances: 4)
        let outside = CarrierSlot(id: 5, centerFrequency: 20e6, bandwidth: 100, firstSeen: 0, lastSeen: 182,
                                  starts: [0, 60, 120, 180], appearances: 4)
        var engine = AlertEngine()
        XCTAssertTrue(engine.slots([slot, outside], onSlots: [], time: 250, rules: [rule], sessionActive: false).isEmpty,
                      "not overdue yet")
        let late = engine.slots([slot, outside], onSlots: [], time: 300, rules: [rule], sessionActive: false)
        XCTAssertEqual(late.count, 1)
        XCTAssertEqual(late.first?.slot, 4)
        XCTAssertEqual(late.first?.ruleID, rule.id)
        XCTAssertTrue(late.first?.message.contains("every 60 s") ?? false, late.first?.message ?? "")
        XCTAssertTrue(engine.slots([slot], onSlots: [], time: 320, rules: [rule], sessionActive: false).isEmpty, "once per miss")
        slot.starts.append(360)
        XCTAssertTrue(engine.slots([slot], onSlots: [4], time: 460, rules: [rule], sessionActive: false).isEmpty, "on now")
        XCTAssertEqual(engine.slots([slot], onSlots: [], time: 460, rules: [rule], sessionActive: false).count, 1)
        // Irregular slots never count as missed.
        let irregular = CarrierSlot(id: 6, centerFrequency: 10e6, bandwidth: 100, firstSeen: 0, lastSeen: 0,
                                    starts: [0, 10, 100, 130], appearances: 4)
        XCTAssertTrue(engine.slots([irregular], onSlots: [], time: 1_000, rules: [rule], sessionActive: false).isEmpty)
    }

    func testNoiseFloorRiseFiresAfterHoldAndRearms() {
        var tracker = NoiseFloorTracker(riseDB: 6, holdSeconds: 60, baselineSeconds: 600)
        var fired: [Double] = []
        var t = 0.0
        func run(_ level: Double, seconds: Int, segment: Int = 0) {
            for _ in 0 ..< seconds {
                if tracker.add(floorDB: level, time: t, segment: segment) != nil { fired.append(t) }
                t += 1
            }
        }
        run(-100, seconds: 300)
        XCTAssertTrue(fired.isEmpty)
        run(-90, seconds: 200)
        XCTAssertEqual(fired.count, 1)
        XCTAssertEqual(fired.first ?? 0, 300 + 9 + 60, accuracy: 3)
        run(-100, seconds: 120)
        run(-90, seconds: 120)
        XCTAssertEqual(fired.count, 2, "re-armed after falling back")
        // A settings change starts over (no alert for the step itself).
        run(-80, seconds: 200, segment: 1)
        XCTAssertEqual(fired.count, 2)
    }

    func testNoiseFloorLevelThatStaysUpBecomesTheBaseline() {
        var tracker = NoiseFloorTracker(riseDB: 6, holdSeconds: 10, baselineSeconds: 60)
        var count = 0
        for i in 0 ..< 2_000 {
            let level = i < 200 ? -100.0 : -90
            if tracker.add(floorDB: level, time: Double(i)) != nil { count += 1 }
        }
        XCTAssertEqual(count, 1)
        XCTAssertEqual(tracker.baseline ?? 0, -90, accuracy: 1)
    }

    func testEngineFloorRulesUseTheirBand() {
        var rule = AlertRule(name: "floor", kind: .noiseFloorRise)
        rule.holdSeconds = 5
        rule.baselineSeconds = 60
        rule.cooldownSeconds = 0
        var engine = AlertEngine()
        var alerts: [MonitorAlert] = []
        for i in 0 ..< 400 {
            let level = i < 200 ? -100.0 : -85
            alerts += engine.noiseFloor(time: Double(i), segment: 0, rules: [rule], sessionActive: false) { _ in level }
        }
        XCTAssertEqual(alerts.count, 1)
        XCTAssertTrue(alerts[0].message.contains("the span"), alerts[0].message)
        // Out of view: the tracker is left alone, no alert.
        XCTAssertTrue(engine.noiseFloor(time: 500, segment: 0, rules: [rule], sessionActive: false) { _ in nil }.isEmpty)
    }

    func testLineFloorAndOccupancy() {
        var power = [Float](repeating: -100, count: 100)
        for i in 40 ..< 50 { power[i] = -60 }
        XCTAssertEqual(LineFloor.floor(power) ?? 0, -100, accuracy: 0.01)
        XCTAssertEqual(LineFloor.occupancy(power, floorDB: -100, thresholdDB: 6), 0.1, accuracy: 1e-9)
        let bins = LineFloor.bins(for: 9.9e6 ... 10e6, centerFrequency: 10e6, sampleRate: 1e6, count: 100)
        XCTAssertEqual(bins, 40 ..< 50)
        XCTAssertEqual(LineFloor.floor(power, bins: bins) ?? 0, -60, accuracy: 0.01)
        XCTAssertNil(LineFloor.bins(for: 20e6 ... 21e6, centerFrequency: 10e6, sampleRate: 1e6, count: 100))
    }

    // MARK: Schedules

    func testScheduleRunsAcrossMidnightAndOnSetDays() {
        let scheduler = MonitorScheduler(calendar: utc)
        var s = MonitorSchedule()
        s.hour = 23
        s.minute = 30
        s.durationMinutes = 60
        let run = scheduler.current(s, at: date("2026-12-14T00:15:00Z"))
        XCTAssertEqual(run?.start, date("2026-12-13T23:30:00Z"))
        XCTAssertEqual(run?.end, date("2026-12-14T00:30:00Z"))
        XCTAssertNil(scheduler.current(s, at: date("2026-12-14T00:31:00Z")))
        XCTAssertEqual(scheduler.next(s, after: date("2026-12-14T00:31:00Z"))?.start, date("2026-12-14T23:30:00Z"))
        // 2026-12-14 is a Monday (weekday 2); weekends only skips to Saturday.
        s.weekdays = [1, 7]
        XCTAssertNil(scheduler.current(s, at: date("2026-12-14T23:45:00Z")))
        XCTAssertEqual(scheduler.next(s, after: date("2026-12-14T00:00:00Z"))?.start, date("2026-12-19T23:30:00Z"))
        s.enabled = false
        XCTAssertNil(scheduler.next(s, after: date("2026-12-14T00:00:00Z")))
    }

    func testOneOffScheduleAndUpcoming() {
        let scheduler = MonitorScheduler(calendar: utc)
        var once = MonitorSchedule()
        once.date = date("2026-12-20T12:00:00Z")
        once.durationMinutes = 30
        var daily = MonitorSchedule()
        daily.hour = 6
        XCTAssertNotNil(scheduler.current(once, at: date("2026-12-20T12:10:00Z")))
        XCTAssertNil(scheduler.current(once, at: date("2026-12-20T12:31:00Z")))
        XCTAssertNil(scheduler.next(once, after: date("2026-12-21T00:00:00Z")))
        let soonest = scheduler.upcoming([once, daily], after: date("2026-12-20T07:00:00Z"))
        XCTAssertEqual(soonest?.scheduleID, once.id)
        XCTAssertEqual(scheduler.active([once, daily], at: date("2026-12-20T06:10:00Z")).map(\.scheduleID), [daily.id])
        XCTAssertTrue(daily.summary.hasPrefix("Every day 06:00 for 1 h: Watch"), daily.summary)
    }

    func testDailySummaryCoversTheDayBefore() throws {
        let scheduler = MonitorScheduler(calendar: utc)
        let plan = try XCTUnwrap(scheduler.dailySummary(hour: 0, at: date("2026-12-14T10:00:00Z")))
        XCTAssertEqual(plan.due, date("2026-12-14T00:05:00Z"))
        XCTAssertEqual(plan.period.lowerBound, date("2026-12-13T00:05:00Z"))
        XCTAssertEqual(plan.period.upperBound, date("2026-12-14T00:00:00Z"))
    }

    // MARK: Settings and logs

    func testSettingsLoadFromPartialFiles() throws {
        let json = #"{"enabled": true, "rules": [{"name": "x", "kind": "slotMissed"}], "schedules": [{"hour": 7, "action": "nope"}]}"#
        let settings = try JSONDecoder().decode(MonitorSettings.self, from: Data(json.utf8))
        XCTAssertTrue(settings.enabled)
        XCTAssertEqual(settings.rules.first?.name, "x")
        XCTAssertEqual(settings.rules.first?.kind, .slotMissed)
        XCTAssertEqual(settings.rules.first?.cooldownSeconds, 300)
        XCTAssertEqual(settings.schedules.first?.hour, 7)
        XCTAssertEqual(settings.schedules.first?.action, .watch)
        XCTAssertEqual(settings.wakePolicy, .duringSessions)
        let again = try JSONDecoder().decode(MonitorSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(again, settings)
    }

    func testDailyStoreRoundTrip() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = DailyJSONLStore<MonitorAlert>(directory: directory, prefix: "alerts")
        let day = 86_400.0
        let alerts = (0 ..< 3).map { i in
            MonitorAlert(time: 800_000_000 + Double(i) * day, ruleID: UUID(), ruleName: "r", kind: .carrierAppeared, message: "m\(i)")
        }
        store.append(alerts)
        let files = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        XCTAssertEqual(files.count, 3)
        XCTAssertEqual(store.load(from: 800_000_000, to: 800_000_000 + 2 * day).map(\.message), ["m0", "m1", "m2"])
        XCTAssertEqual(store.load(from: 800_000_000 + 1, to: 800_000_000 + day).map(\.message), ["m1"])
    }

    // MARK: Summary

    func testSummaryCountsAndText() {
        let t0 = 799_999_200.0 // on the hour
        let a = UUID(), b = UUID(), c = UUID()
        func rec(_ kind: CarrierRecord.Kind, _ time: Double, _ id: UUID, slot: Int, f: Double, m: ModulationClass,
                 status: CarrierStatus = .new, period: Double? = nil) -> CarrierRecord {
            CarrierRecord(kind: kind, time: time, transmission: id, slot: slot, frequency: f, bandwidth: 300, snrDB: 12,
                          status: status, modulation: m, period: period)
        }
        let records = [
            rec(.on, t0 - 100, a, slot: 1, f: 7.074e6, m: .psk),
            rec(.on, t0 + 600, b, slot: 2, f: 10e6, m: .carrier, status: .returning, period: 900),
            rec(.off, t0 + 1_200, a, slot: 1, f: 7.074e6, m: .psk),
            rec(.on, t0 + 1_800, c, slot: 2, f: 10e6, m: .carrier, status: .returning, period: 900),
            rec(.off, t0 + 1_900, b, slot: 2, f: 10e6, m: .carrier, status: .returning, period: 900),
            CarrierRecord(kind: .sweep, time: t0 + 50, transmission: UUID(), slot: 0, frequency: 9e6, bandwidth: 0, snrDB: 0,
                          status: .new),
        ]
        let samples = (0 ..< 60).map { i in
            MonitorSample(time: t0 + Double(i) * 60, centerFrequency: 8e6, sampleRate: 2e6, floorDB: i < 30 ? -100 : -94,
                          occupancy: 0.1, carriersOn: 1)
        }
        let alert = MonitorAlert(time: t0 + 700, ruleID: UUID(), ruleName: "New PSK", kind: .carrierAppeared, message: "PSK at 7074")
        let summary = MonitorSummary(title: "Test", start: t0, end: t0 + 3_600, records: records, samples: samples,
                                     alerts: [alert], calendar: utc)
        XCTAssertEqual(summary.transmissions, 3)
        XCTAssertEqual(summary.turnedOn, 2)
        XCTAssertEqual(summary.turnedOff, 2)
        XCTAssertEqual(summary.peakActive, 2)
        XCTAssertEqual(summary.sweeps, 1)
        XCTAssertEqual(summary.byModulation[.carrier], 2)
        XCTAssertEqual(summary.busiestSlots.first?.slot, 2)
        XCTAssertEqual(summary.minutesReceived, 60)
        XCTAssertEqual(summary.floorMinimumDB, -100)
        XCTAssertEqual(summary.floorMaximumDB, -94)
        XCTAssertEqual(summary.meanOccupancy ?? 0, 0.1, accuracy: 1e-9)
        XCTAssertEqual(summary.alerts.count, 1)
        XCTAssertEqual(summary.hours.count, 1)
        let text = summary.markdown(timeZone: TimeZone(identifier: "UTC")!)
        XCTAssertTrue(text.hasPrefix("# Test\n"))
        XCTAssertTrue(text.contains("| Transmissions | 3 |"), text)
        XCTAssertTrue(text.contains("**New PSK**: PSK at 7074"), text)
        XCTAssertTrue(text.contains("## Busiest frequencies"), text)
        XCTAssertTrue(text.contains("10000.000 kHz"), text)
        XCTAssertTrue(text.contains("## Hour by hour"), text)
    }

    func testEmptySummarySaysSo() {
        let summary = MonitorSummary(title: "Empty", start: 0, end: 3_600, records: [], samples: [], alerts: [], calendar: utc)
        XCTAssertTrue(summary.markdown().contains("Nothing was received"))
    }

    func testFormatting() {
        XCTAssertEqual(MonitorFormat.duration(45), "45 s")
        XCTAssertEqual(MonitorFormat.duration(600), "10 min")
        XCTAssertEqual(MonitorFormat.duration(5_400), "1 h 30 min")
        XCTAssertEqual(MonitorFormat.duration(2 * 86_400 + 3 * 3_600), "2 d 3 h")
        XCTAssertEqual(MonitorFormat.weekdays([2, 3, 4, 5, 6]), "Weekdays")
        XCTAssertEqual(MonitorFormat.weekdays([2, 4]), "Mon, Wed")
    }
}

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
        controller.runScheduleNow(schedule)
        XCTAssertEqual(controller.monitorSessions.count, 1)
        controller.monitorTick(now: Date())
        XCTAssertEqual(controller.monitorSessions.count, 1, "a run started by hand is not ended by its schedule")
        controller.endAllSessions()
        XCTAssertTrue(controller.monitorSessions.isEmpty)
        let url = try XCTUnwrap(controller.lastSummaryURL)
        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(text.hasPrefix("# Session: Try it"), text)
        XCTAssertTrue(text.contains("Ended early: stopped by hand."), text)
        XCTAssertTrue(url.path.contains("Recordings/Reports/session_"), url.path)

        // The alert is in the log on disk too.
        let summary = controller.makeSummary(title: "x", start: alert.time - 1, end: alert.time + 1)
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
        controller.runScheduleNow(schedule)
        XCTAssertTrue(controller.scanStatus.isRunning, controller.scanStatus.message ?? "")
        XCTAssertEqual(controller.scans.plan.ranges, savedRanges, "the saved plan is left as it was")
        let notes = try XCTUnwrap(controller.monitorSessions.first?.notes)
        XCTAssertTrue(notes.contains("Scanning 9.000–12.000 MHz."), "\(notes)")
        controller.endAllSessions()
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
        controller.runScheduleNow(schedule)
        XCTAssertTrue(controller.isRecording)
        let recording = try XCTUnwrap(controller.monitorSessions.first?.recording)
        try await Task.sleep(for: .milliseconds(300))
        controller.endAllSessions()
        XCTAssertFalse(controller.isRecording)
        XCTAssertTrue(FileManager.default.fileExists(atPath: recording.appendingPathExtension("sigmf-meta").path)
            || FileManager.default.fileExists(atPath: recording.path + ".sigmf-meta"))
    }
}

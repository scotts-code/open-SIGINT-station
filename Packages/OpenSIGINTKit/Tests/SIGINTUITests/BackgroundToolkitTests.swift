// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
@testable import SIGINTDisplay
import SIGINTSources
@testable import SIGINTUI
import XCTest

/// Background zones, statistics and surveys, driven with the simulated
/// receiver and no UI.
@MainActor
final class BackgroundToolkitTests: XCTestCase {
    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("oss-bg-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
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

    private func wait(_ timeout: Double = 8, until condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else { return XCTFail("timed out") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    func testTuningStepIsRoundAndSnapsToTheGrid() {
        XCTAssertEqual(TuningStep.size(sampleRate: 2e6), 200e3)
        XCTAssertEqual(TuningStep.size(sampleRate: 8e6), 1e6)
        XCTAssertEqual(TuningStep.size(sampleRate: 6e6), 500e3)
        XCTAssertEqual(TuningStep.size(sampleRate: 250e3), 20e3)
        XCTAssertEqual(TuningStep.stepped(10e6, by: 200e3), 10.2e6, accuracy: 1e-3)
        XCTAssertEqual(TuningStep.stepped(10e6, by: -200e3), 9.8e6, accuracy: 1e-3)
        // An odd frequency snaps onto the grid.
        XCTAssertEqual(TuningStep.stepped(9_126_753, by: 200e3), 9.2e6, accuracy: 1e-3)
        XCTAssertEqual(TuningStep.stepped(9_126_753, by: -200e3), 9.0e6, accuracy: 1e-3)
        XCTAssertEqual(TuningStep.stepped(100e3, by: -200e3), 0)
    }

    func testRetuneIsNotedAndKeepsHistory() async throws {
        let controller = makeController()
        controller.scanReceivers()
        let device = try XCTUnwrap(controller.catalog.first?.devices.first)
        controller.open(device)
        defer { controller.close() }
        try await wait { controller.displayHistory.count >= 10 }
        let before = controller.displayHistory.count
        // A slow machine can see a settings change of its own right after
        // open (settings arriving); look for the retune among the changes.
        let earlier = Set(controller.settingsChanges)
        controller.tune(to: 10.2e6)
        func retune() -> Int? {
            controller.settingsChanges.first { !earlier.contains($0)
                && (controller.settingsChangeNotes[$0]?.contains("retuned to") ?? false) }
        }
        try await wait { retune() != nil }
        let change = try XCTUnwrap(retune())
        // Older lines are kept, with their own center frequency.
        XCTAssertGreaterThanOrEqual(controller.displayHistory.count, before)
        XCTAssertEqual(controller.displayHistory.line(number: change - 1)?.centerFrequency, 10e6)
    }

    func testDetectionSettingsReachTheDetectorAndOffStopsIt() async throws {
        let controller = makeController()
        controller.historySettings.impulseThresholdDB = 6
        controller.historySettings.carrierMinimumBandwidthHz = 5e3
        controller.toggleDetector(.newCarrier)
        XCTAssertEqual(controller.eventDetector.impulseThresholdDB, 6)
        XCTAssertEqual(controller.eventDetector.carrierMinimumBandwidthHz, 5e3)
        XCTAssertFalse(controller.eventDetector.detectCarriers)
        XCTAssertFalse(controller.isDetecting(.newCarrier))
        controller.toggleHistoryTicks()
        XCTAssertTrue(controller.barEvents.isEmpty)
        // Saved and loaded with the rest of the history settings.
        let data = try JSONEncoder().encode(controller.historySettings)
        let loaded = try JSONDecoder().decode(HistorySettings.self, from: data)
        XCTAssertEqual(loaded, controller.historySettings)
        // An older file without these keys gets the defaults.
        let old = try JSONDecoder().decode(HistorySettings.self, from: Data("{}".utf8))
        XCTAssertTrue(old.detectionEnabled && old.detectImpulses && old.detectCarriers && old.showHistoryTicks)
        // Off: lines still arrive, but nothing is marked.
        controller.toggleDetection()
        XCTAssertFalse(controller.historySettings.detectionEnabled)
        controller.scanReceivers()
        let device = try XCTUnwrap(controller.catalog.first?.devices.first)
        controller.open(device)
        defer { controller.close() }
        try await wait { controller.displayHistory.count >= 20 }
        XCTAssertTrue(controller.spectrumEvents.events.isEmpty)
    }

    func testEventSortOrdersAndIsSaved() throws {
        func event(_ id: Int, start: Double, center: Double, excess: Float, duration: Double, width: Double) -> SpectrumEvent {
            SpectrumEvent(id: id, kind: .newCarrier, channel: 0, startTime: start, endTime: start + duration, firstLine: 0,
                          lastLine: 1, firstSample: 0, lastSample: 0, sampleRate: 2e6,
                          frequency: (center - width / 2) ... (center + width / 2), peakExcessDB: excess, peakLevelDB: -60,
                          isOpen: false)
        }
        let events = [event(1, start: 10, center: 7e6, excess: 12, duration: 3, width: 2e3),
                      event(2, start: 20, center: 6e6, excess: 20, duration: 1, width: 4e3),
                      event(3, start: 30, center: 8e6, excess: 15, duration: 9, width: 1e3)]
        XCTAssertEqual(EventSort.newest.sorted(events).map(\.id), [3, 2, 1])
        XCTAssertEqual(EventSort.oldest.sorted(events).map(\.id), [1, 2, 3])
        XCTAssertEqual(EventSort.frequency.sorted(events).map(\.id), [2, 1, 3])
        XCTAssertEqual(EventSort.strongest.sorted(events).map(\.id), [2, 3, 1])
        XCTAssertEqual(EventSort.longest.sorted(events).map(\.id), [3, 1, 2])
        XCTAssertEqual(EventSort.widest.sorted(events).map(\.id), [2, 1, 3])
        var settings = HistorySettings()
        settings.eventSort = .strongest
        let loaded = try JSONDecoder().decode(HistorySettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(loaded.eventSort, .strongest)
    }

    func testZonesMergeFeedTheDetectorAndAreSaved() throws {
        let first = makeController()
        first.addBackgroundZone(9.2e6 ... 9.3e6)
        first.addBackgroundZone(9.25e6 ... 9.4e6)
        first.addBackgroundZone(10.5e6 ... 10.6e6)
        XCTAssertEqual(first.historySettings.backgroundZones, [9.2e6 ... 9.4e6, 10.5e6 ... 10.6e6])
        XCTAssertEqual(first.eventDetector.zones, first.historySettings.backgroundZones)
        first.historySettings.useBackgroundZones = false
        XCTAssertEqual(first.eventDetector.zones, [])
        first.historySettings.useBackgroundZones = true
        first.removeBackgroundZone(10.5e6 ... 10.6e6)
        // Zones belong to analyses: not restored at launch, but by the quit
        // snapshot (or a saved analysis).
        first.saveSession()
        first.saveQuitSnapshot()
        let second = makeController()
        XCTAssertEqual(second.historySettings.backgroundZones, [])
        second.restoreLastAnalysis()
        XCTAssertEqual(second.historySettings.backgroundZones, [9.2e6 ... 9.4e6])
        XCTAssertEqual(second.eventDetector.zones, [9.2e6 ... 9.4e6])
    }

    func testAnFFTChangeStartsASegmentAndIsNotAnImpulse() async throws {
        let controller = makeController()
        controller.scanReceivers()
        let device = try XCTUnwrap(controller.catalog.first?.devices.first)
        // Lines follow the samples, and a busy CI runner simulates slower
        // than real time: more lines per second and more time to wait.
        controller.waterfall.rowsPerSecond = 60
        controller.open(device)
        defer { controller.close() }
        // Past the detector's warm-up.
        try await wait(30) { controller.displayHistory.count >= 90 }
        let impulsesBefore = controller.spectrumEvents.events.filter { $0.kind == .impulse }.count
        controller.waterfall.fftSize = controller.waterfall.fftSize / 4
        try await wait(30) { controller.settingsChanges.count == 1 }
        let change = try XCTUnwrap(controller.settingsChanges.first)
        try await wait(30) { (controller.displayHistory.newestNumber ?? 0) >= change + 20 }
        XCTAssertEqual(controller.spectrumEvents.events.filter { $0.kind == .impulse }.count, impulsesBefore)
        XCTAssertEqual(controller.displayHistory.newest?.segment, 1)
        // The per-line trace holds the new lines, in the new segment.
        controller.historySettings.traceSide = .right
        controller.updateIntensityTrace()
        XCTAssertEqual(controller.traceRing.value(line: change + 5)?.segment, 1)
    }

    func testStatisticsSurveyAndComparisonFromALiveRun() async throws {
        let controller = makeController()
        controller.scanReceivers()
        let device = try XCTUnwrap(controller.catalog.first?.devices.first)
        controller.open(device)
        defer { controller.close() }
        try await wait { controller.displayHistory.count >= 20 }

        let span = try XCTUnwrap(controller.displayHistory.newest?.span)
        controller.addBackgroundZone(span.lowerBound + 0.2e6 ... span.lowerBound + 0.3e6)
        XCTAssertEqual(controller.activeBackgroundZones.count, 1)
        XCTAssertEqual(controller.traceBands, controller.activeBackgroundZones)

        let inspector = try XCTUnwrap(controller.inspector(id: controller.openLiveInspector()))
        inspector.amplitudeSeconds = 0.2
        await inspector.computeBackground()
        let stats = try XCTUnwrap(inspector.background)
        XCTAssertGreaterThanOrEqual(stats.lineCount, 20)
        XCTAssertNotNil(inspector.amplitude)

        let survey = try XCTUnwrap(inspector.saveSurvey(name: "Bench"))
        XCTAssertEqual(survey.unit, "dBFS")
        XCTAssertLessThanOrEqual(survey.frequencies.count, BackgroundSurvey.maximumColumns)
        XCTAssertNotNil(survey.amplitude)
        // Saved to Application Support, with no serial number in it.
        let file = directory.appendingPathComponent("background-surveys.json")
        let text = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(text.contains("Bench"))
        XCTAssertFalse(text.lowercased().contains("serial"))
        let reloaded = BackgroundSurveyStore(url: file)
        XCTAssertEqual(reloaded.surveys.first?.name, "Bench")
        XCTAssertEqual(reloaded.surveys.first?.median, survey.median)

        // A survey 3 dB higher everywhere compares as +3 dB.
        var louder = survey
        louder.median = survey.median.map { $0 + 3 }
        louder.noiseFloorDB += 3
        let comparison = try XCTUnwrap(SurveyComparison(survey: louder, reference: survey))
        XCTAssertEqual(comparison.medianDeltaDB, 3, accuracy: 0.001)
        XCTAssertEqual(comparison.floorDeltaDB, 3, accuracy: 0.001)
        XCTAssertTrue(comparison.sameUnits)
        var elsewhere = survey
        elsewhere.spanLow += 100e6
        elsewhere.spanHigh += 100e6
        elsewhere.frequencies = survey.frequencies.map { $0 + 100e6 }
        XCTAssertNil(SurveyComparison(survey: elsewhere, reference: survey))
    }
}
#endif

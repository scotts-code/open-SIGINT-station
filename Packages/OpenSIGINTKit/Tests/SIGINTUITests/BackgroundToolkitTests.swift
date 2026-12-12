// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(Observation)
import Foundation
import SIGINTDisplay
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
        first.saveSession()
        let second = makeController()
        XCTAssertEqual(second.historySettings.backgroundZones, [9.2e6 ... 9.4e6])
        XCTAssertEqual(second.eventDetector.zones, [9.2e6 ... 9.4e6])
    }

    func testAnFFTChangeStartsASegmentAndIsNotAnImpulse() async throws {
        let controller = makeController()
        controller.scanReceivers()
        let device = try XCTUnwrap(controller.catalog.first?.devices.first)
        controller.open(device)
        defer { controller.close() }
        // Past the detector's warm-up.
        try await wait { controller.displayHistory.count >= 90 }
        let impulsesBefore = controller.spectrumEvents.events.filter { $0.kind == .impulse }.count
        controller.waterfall.fftSize = controller.waterfall.fftSize / 4
        try await wait { controller.settingsChanges.count == 1 }
        let change = controller.settingsChanges[0]
        try await wait { (controller.displayHistory.newestNumber ?? 0) >= change + 20 }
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

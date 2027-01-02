// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTOperations
import SIGINTScan
import SIGINTSources
@testable import SIGINTUI
import XCTest

@MainActor
final class ScanControllerTests: XCTestCase {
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

    private func wait(_ timeout: Double = 20, until condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else { return XCTFail("timed out") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private func quickPlan() -> ScanPlan {
        var plan = ScanPlan()
        plan.ranges = [ScanRange("test", lowerMHz: 8.5, upperMHz: 11.5)]
        plan.settleSeconds = 0.05
        plan.surveyDwellSeconds = 0.2
        plan.maximumDwellSeconds = 4
        plan.revisitSeconds = 0
        plan.passes = 1
        return plan
    }

    func testScanVisitsEveryStepLogsCarriersAndSavesResults() async throws {
        let controller = makeController()
        controller.scans.plan = quickPlan()
        controller.scanReceivers()
        let device = try XCTUnwrap(controller.catalog.first?.devices.first)
        controller.open(device)
        defer { controller.close() }
        try await wait { controller.captureRate > 0 }
        let start = try XCTUnwrap(controller.displayedSettings?.centerFrequencyHz)
        let steps = controller.scanning.plannedSteps()
        XCTAssertGreaterThan(steps.count, 1)
        controller.scanning.start()
        XCTAssertTrue(controller.scanStatus.isRunning, controller.scanStatus.message ?? "")
        try await wait(40) { controller.scanStatus.phase == .finished }
        XCTAssertEqual(controller.scanStatus.message, "Finished the planned passes.")
        XCTAssertEqual(controller.displayedSettings?.centerFrequencyHz, start, "the receiver goes back where it was")
        let display = try XCTUnwrap(controller.scanDisplay)
        XCTAssertTrue(display.hits.contains { abs($0.centerHz - 10e6) < 5e3 }, "the 10 MHz carrier is found")
        XCTAssertEqual(display.bands.count, 1)
        XCTAssertEqual(controller.scans.records.count, 1)
        // The inventory logged carriers with where the scan was.
        let tagged = controller.detections.recentRecords.filter { $0.scan != nil }
        XCTAssertTrue(tagged.contains { $0.kind == .on && abs($0.frequency - 10e6) < 5e3 })
        XCTAssertTrue(tagged.contains { $0.kind == .off && $0.scan?.endedByRetune == true })
        // The results reload with the store.
        let reloaded = ScanStore(directory: directory)
        XCTAssertEqual(reloaded.records.first?.hits.count, display.hits.count)
        XCTAssertEqual(reloaded.plan, controller.scans.plan, "the plan is kept between launches")
    }

    func testRetuningByHandStopsTheScan() async throws {
        let controller = makeController()
        var plan = quickPlan()
        plan.passes = 0
        controller.scans.plan = plan
        controller.scanReceivers()
        let device = try XCTUnwrap(controller.catalog.first?.devices.first)
        controller.open(device)
        defer { controller.close() }
        try await wait { controller.captureRate > 0 }
        controller.scanning.start()
        try await wait { controller.scanStatus.visits >= 2 }
        controller.scanning.pause()
        XCTAssertTrue(controller.scanStatus.isPaused)
        controller.scanning.resume()
        XCTAssertFalse(controller.scanStatus.isPaused)
        controller.tune(to: 14.2e6)
        XCTAssertEqual(controller.scanStatus.phase, .finished)
        XCTAssertEqual(controller.displayedSettings?.centerFrequencyHz, 14.2e6, "the user's frequency wins")
        XCTAssertTrue(controller.scanStatus.message?.contains("by hand") == true)
    }

    func testRecordingsCannotBeScanned() {
        let controller = makeController()
        controller.scanning.start()
        XCTAssertFalse(controller.scanStatus.isRunning)
        XCTAssertNotNil(controller.scanStatus.message)
    }
}

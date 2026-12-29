// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import SIGINTDisplay
import SIGINTSources
@testable import SIGINTUI
import XCTest

@MainActor
final class ZoomDetailControllerTests: XCTestCase {
    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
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

    /// 1 kHz bins around 7 MHz at -100 dBFS with a carrier; the fine part
    /// (10 Hz bins, 7.000 to 7.010 MHz, noise at -120) splits it in two.
    private func row(_ index: Int, detail: Bool) -> WaterfallRow {
        var bins = [Float](repeating: -100, count: 1_000)
        bins[505] = -50
        var fine = [Float](repeating: -120, count: 1_000)
        fine[520] = -50
        fine[560] = -53
        return WaterfallRow(powerDB: bins, centerFrequency: 7e6, sampleRate: 1e6, sampleIndex: index * 33_000,
                            detail: detail ? WaterfallDetail(powerDB: fine, span: 7.000e6 ... 7.010e6) : nil)
    }

    func testPeaksAndReadoutsUseTheFineSpectrumWhileZoomed() async throws {
        let controller = makeController()
        controller.receive(row(1, detail: false))
        XCTAssertEqual(controller.shownBinWidth, 1e6 / 4_096, accuracy: 0.01)
        controller.zoom(to: 7.001e6 ... 7.009e6)
        controller.receive(row(2, detail: true))
        XCTAssertEqual(controller.shownBinWidth, 10, accuracy: 0.001)
        XCTAssertTrue(controller.markerToHighestPeak())
        XCTAssertEqual(controller.markers[0].frequency, 7.005205e6, accuracy: 5)
        XCTAssertTrue(controller.addMarkerAtNextPeak())
        XCTAssertEqual(controller.markers[1].frequency, 7.005605e6, accuracy: 5)
        XCTAssertEqual(controller.spectrumLevel(at: 7.0054e6), -120)
        XCTAssertEqual(controller.spectrumLevel(at: 6.9e6), -100, "outside the fine part")
        controller.receive(row(3, detail: false))
        XCTAssertEqual(controller.spectrumLevel(at: 7.0054e6), -50)
    }

    /// The fine part's lower noise gets its own scale at once, the lines'
    /// own scale carries on, and it is not a settings change.
    func testAutoRangeAndHistoryKeepBothScales() async throws {
        let controller = makeController()
        for i in 1 ... 5 { controller.receive(row(i, detail: false)) }
        let coarse = controller.coarseScale
        let changes = controller.settingsChanges.count
        controller.zoom(to: 7.001e6 ... 7.009e6)
        controller.receive(row(6, detail: true))
        let line = try XCTUnwrap(controller.displayHistory.newest)
        XCTAssertEqual(line.floorDB, coarse.floorDB, accuracy: 2)
        XCTAssertEqual(try XCTUnwrap(line.detail).floorDB, -126, accuracy: 0.01)
        XCTAssertEqual(controller.waterfall.scale.floorDB, -126, accuracy: 0.1)
        XCTAssertEqual(controller.settingsChanges.count, changes)
        controller.receive(row(7, detail: false))
        XCTAssertEqual(controller.waterfall.scale.floorDB, controller.coarseScale.floorDB, accuracy: 0.1)
        XCTAssertNil(controller.displayHistory.newest?.detail)
        controller.waterfall.autoScale = false
        XCTAssertEqual(controller.coarseScale, controller.waterfall.scale)
    }

    /// End to end with the simulated receiver: zooming in brings fine lines.
    func testZoomingALiveReceiverBringsFineLines() async throws {
        let controller = makeController()
        controller.scanReceivers()
        controller.open(try XCTUnwrap(controller.catalog.first?.devices.first))
        defer { controller.close() }
        func wait(_ condition: () -> Bool) async throws {
            for _ in 0 ..< 600 where !condition() { try await Task.sleep(for: .milliseconds(50)) }
            XCTAssertTrue(condition())
        }
        try await wait { controller.captureRate > 0 && !controller.spectrum.isEmpty }
        let middle = controller.viewport.frequency(atFraction: 0.5)
        controller.zoom(to: (middle - 5_000) ... (middle + 5_000))
        try await wait { controller.spectrumDetail != nil }
        XCTAssertLessThan(controller.shownBinWidth, 15)
        controller.waterfall.zoomDetail = false
        try await wait { controller.spectrumDetail == nil }
    }

    /// Dragging or scrolling a zoomed view leaves the receiver alone until
    /// the edge of the clean capture, then takes it along.
    func testSlidingAZoomedViewRetunesOnlyPastTheEdge() async throws {
        let controller = makeController()
        controller.scanReceivers()
        controller.open(try XCTUnwrap(controller.catalog.first?.devices.first))
        defer { controller.close() }
        func wait(_ condition: () -> Bool) async throws {
            for _ in 0 ..< 600 where !condition() { try await Task.sleep(for: .milliseconds(50)) }
            XCTAssertTrue(condition())
        }
        try await wait { controller.captureRate > 0 && !controller.spectrum.isEmpty }
        let center = try XCTUnwrap(controller.displayedSettings?.centerFrequencyHz)
        XCTAssertTrue(controller.slideRetunes(to: center + 1_000), "at full span")

        controller.zoom(to: (center - 5_000) ... (center + 5_000))
        XCTAssertFalse(controller.slideRetunes(to: center + 100_000))
        controller.slideView(to: center + 100_000)
        XCTAssertEqual(controller.displayedSettings?.centerFrequencyHz, center)
        XCTAssertEqual(controller.viewport.frequency(atFraction: 0.5), center + 100_000, accuracy: 1)

        let edge = controller.usableWidth / 2 - 5_000
        let target = center + edge + 20_000
        XCTAssertTrue(controller.slideRetunes(to: target))
        controller.slideView(to: target)
        XCTAssertEqual(try XCTUnwrap(controller.displayedSettings?.centerFrequencyHz), center + 20_000, accuracy: 1)
        XCTAssertEqual(controller.slideCenter, target, accuracy: 1, "before the display has followed")
        try await wait { abs(controller.viewport.frequency(atFraction: 0.5) - target) < 1 }
        // Back the other way: the view moves, the receiver stays.
        controller.slideView(to: center)
        XCTAssertEqual(try XCTUnwrap(controller.displayedSettings?.centerFrequencyHz), center + 20_000, accuracy: 1)
        XCTAssertEqual(controller.viewport.visibleWidth, 10_000, accuracy: 1)
    }

    /// Without a receiver (a recording) the view stops at the edge.
    func testSlidingARecordingsViewStopsAtTheEdge() async {
        let controller = makeController()
        controller.receive(row(1, detail: false))
        controller.zoom(to: 7.001e6 ... 7.009e6)
        controller.slideView(to: 7.2e6)
        XCTAssertEqual(controller.viewport.frequency(atFraction: 0.5), 7.2e6, accuracy: 1)
        controller.slideView(to: 9e6)
        XCTAssertEqual(controller.viewport.visible.upperBound, 7.5e6, accuracy: 1)
    }

    func testSettingIsOnByDefaultAndSurvivesOldFiles() async throws {
        XCTAssertTrue(try JSONDecoder().decode(WaterfallSettings.self, from: Data("{}".utf8)).zoomDetail)
        var settings = WaterfallSettings()
        settings.zoomDetail = false
        XCTAssertFalse(try JSONDecoder().decode(WaterfallSettings.self, from: JSONEncoder().encode(settings)).zoomDetail)
    }
}
#endif

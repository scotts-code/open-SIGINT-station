// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(Observation)
import Foundation
import SIGINTCore
import SIGINTRadar
import SIGINTSources
@testable import SIGINTUI
import XCTest

/// The Radar Analysis window's controller, driven with the simulated
/// receiver (its pulsed signal at 10.45 MHz: 1 ms pulses every 20 ms).
@MainActor
final class RadarWorkspaceTests: XCTestCase {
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

    func testWithoutSignalItSaysWhy() async {
        let controller = makeController()
        XCTAssertFalse(controller.canAnalyzeSelectionAsRadar)
        XCTAssertFalse(controller.canAnalyzeRecentAsRadar)
        await controller.analyzeSelectionAsRadar()
        XCTAssertEqual(controller.radar.problem, "Draw a box on the waterfall first.")
        await controller.analyzeRecentAsRadar()
        XCTAssertTrue(controller.radar.problem?.contains("No raw signal") ?? false)
        XCTAssertNil(controller.radar.analysis)
        XCTAssertNil(controller.exportRadarAnalysis())
    }

    func testAnalyzesTheNewestSignalInTheBandAndSavesThePulseTable() async throws {
        let controller = makeController()
        controller.scanReceivers()
        let device = try XCTUnwrap(controller.catalog.first?.devices.first)
        controller.open(device)
        defer { controller.close() }
        // Wait for a second of raw signal with (almost) nothing dropped.
        // The buffer's range spans gaps, so its length alone isn't enough:
        // a slow runner can drop a third of the first second, which leaves
        // too few pulses to find (seen on Linux CI).
        let second = 2_000_000
        var missing = second
        let deadline = Date().addingTimeInterval(60)
        while true {
            if let range = controller.bufferedSamples, range.count >= second,
               let slice = controller.capture.slice(channel: controller.displayedChannel,
                                                    range: (range.upperBound - second) ..< range.upperBound) {
                missing = slice.missingSamples
                if missing <= second / 100 { break }
            }
            guard Date() < deadline else {
                return XCTFail("no second of raw signal arrived without drops (\(missing) samples missing in the newest second)")
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        controller.analysisBand.mode = .manual(lower: 10.40e6, upper: 10.50e6)
        controller.radar.recentSeconds = 1
        await controller.analyzeRecentAsRadar()
        controller.close()
        let analysis = try XCTUnwrap(controller.radar.analysis, controller.radar.problem ?? "")
        XCTAssertTrue(controller.radar.sourceDescription.hasPrefix("Last 1.0 s"), controller.radar.sourceDescription)
        let pulsed = try XCTUnwrap(analysis.emitters.first { $0.kind == .pulsed }, analysis.notes.joined(separator: "; "))
        XCTAssertEqual(pulsed.frequency ?? 0, 10.45e6, accuracy: 5e3)
        let pri = try XCTUnwrap(pulsed.report.pulses?.pri.meanPRI.value)
        XCTAssertEqual(pri.value, 0.02, accuracy: 0.0005)
        XCTAssertEqual(controller.radar.selectedEmitter?.id, analysis.emitters.first?.id)

        let csv = try XCTUnwrap(controller.exportRadarAnalysis())
        let text = try String(contentsOf: csv, encoding: .utf8)
        XCTAssertTrue(text.hasPrefix("emitter,toa_s,pw_s"))
        XCTAssertGreaterThan(text.split(separator: "\n").count, 10)
        XCTAssertTrue(FileManager.default.fileExists(atPath: csv.deletingPathExtension().appendingPathExtension("json").path))
        XCTAssertEqual(controller.radar.lastExport, csv)

        controller.radar.clear()
        XCTAssertNil(controller.radar.analysis)
    }
}
#endif

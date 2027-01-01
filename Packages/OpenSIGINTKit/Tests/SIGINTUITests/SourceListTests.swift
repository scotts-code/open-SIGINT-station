// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import SIGINTDisplay
import SIGINTProfiles
import SIGINTSources
@testable import SIGINTUI
import XCTest

/// The Sources list's rows and switching the main waterfall between tuners.
@MainActor
final class SourceListTests: XCTestCase {
    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testRowsDescribeEachTuner() async {
        var first = ReceiverSettings(sampleRate: 2e6, centerFrequencyHz: 14.074e6, inputName: "Tuner 1 Hi-Z")
        first.modeName = "dual tuner"
        let second = ReceiverSettings(sampleRate: 2e6, centerFrequencyHz: 433.92e6, inputName: "Tuner 2 50 ohm")
        let rows = SourceList.rows(settings: [first, second], displayed: 0)
        XCTAssertEqual(rows.map(\.title), ["Tuner 1", "Tuner 2"])
        XCTAssertEqual(rows.map(\.frequency), ["14.074 MHz", "433.92 MHz"])
        XCTAssertEqual(rows[0].detail, "2.000 MS/s · Hi-Z")
        XCTAssertEqual(rows[1].detail, "2.000 MS/s · 50 Ω")
        XCTAssertEqual(rows.map(\.isShownInMain), [true, false])
        let single = SourceList.rows(settings: [first], displayed: 0)
        XCTAssertEqual(single.map(\.title), ["Receiver"])
        XCTAssertEqual(SourceList.deviceTitle(profile: .rspduo, channels: 2), "SDRplay RSPduo · Dual tuner")
        XCTAssertEqual(SourceList.deviceTitle(profile: .hackrfOne, channels: 1), ReceiverProfile.hackrfOne.name)
    }

    func testRowsFollowDualTunerAndSelection() async throws {
        let controller = StationController(drivers: [SimulatedReceiverDriver()],
                                           profileDirectory: directory.appendingPathComponent("Profiles"),
                                           recordingsDirectory: directory.appendingPathComponent("Recordings"),
                                           historyRows: 64,
                                           sessionURL: directory.appendingPathComponent("session.json"))
        controller.scanReceivers()
        let device = try XCTUnwrap(controller.catalog.first?.devices.first)
        controller.open(device)
        defer { controller.close() }
        XCTAssertEqual(controller.sourceRows.map(\.title), ["Receiver"])
        controller.setDualTuner(true)
        XCTAssertEqual(controller.sourceRows.map(\.title), ["Tuner 1", "Tuner 2"])
        XCTAssertEqual(controller.sourceRows.map(\.isShownInMain), [true, false])
        controller.showInMain(1)
        XCTAssertEqual(controller.displayedChannel, 1)
        XCTAssertEqual(controller.sourceRows.map(\.isShownInMain), [false, true])
        controller.showInMain(5)
        XCTAssertEqual(controller.displayedChannel, 1)
        controller.setDualTuner(false)
        XCTAssertEqual(controller.sourceRows.map(\.title), ["Receiver"])
    }
}
#endif

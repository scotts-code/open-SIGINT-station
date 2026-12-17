// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(Observation)
import Foundation
import SIGINTDisplay
import SIGINTProfiles
import SIGINTSources
@testable import SIGINTUI
import XCTest

/// The Sources list and the lanes for sources the main waterfall isn't showing.
@MainActor
final class SourceLanesTests: XCTestCase {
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

    private func wait(_ timeout: Double = 5, until condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else { return XCTFail("timed out") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    func testRowsDescribeEachTuner() async {
        var first = ReceiverSettings(sampleRate: 2e6, centerFrequencyHz: 14.074e6, inputName: "Tuner 1 Hi-Z")
        first.modeName = "dual tuner"
        let second = ReceiverSettings(sampleRate: 2e6, centerFrequencyHz: 433.92e6, inputName: "Tuner 2 50 ohm")
        let rows = SourceList.rows(settings: [first, second], displayed: 0, poppedOut: [1])
        XCTAssertEqual(rows.map(\.title), ["Tuner 1", "Tuner 2"])
        XCTAssertEqual(rows[0].detail, "14.074 MHz · 2.000 MS/s · Hi-Z")
        XCTAssertEqual(rows[1].detail, "433.92 MHz · 2.000 MS/s · 50 Ω")
        XCTAssertEqual(rows.map(\.isShownInMain), [true, false])
        XCTAssertEqual(rows.map(\.isPoppedOut), [false, true])
        let single = SourceList.rows(settings: [first], displayed: 0, poppedOut: [])
        XCTAssertEqual(single.map(\.title), ["Receiver"])
        XCTAssertEqual(SourceList.deviceTitle(profile: .rspduo, channels: 2), "SDRplay RSPduo · Dual tuner")
        XCTAssertEqual(SourceList.deviceTitle(profile: .hackrfOne, channels: 1), ReceiverProfile.hackrfOne.name)
    }

    func testLaneKeepsNewestFirstAndClearsOnRetune() async {
        var lane = SourceLane(channel: 1)
        for i in 0 ..< SourceLanes.lineLimit + 5 {
            lane.append(WaterfallRow(powerDB: [Float(-100 + i % 10), -60], centerFrequency: 10e6, sampleRate: 2e6, sampleIndex: i))
        }
        XCTAssertEqual(lane.lines.count, SourceLanes.lineLimit)
        XCTAssertEqual(lane.lines[0][0], Float(-100 + (SourceLanes.lineLimit + 4) % 10))
        lane.append(WaterfallRow(powerDB: [-90, -50], centerFrequency: 11e6, sampleRate: 2e6, sampleIndex: 0))
        XCTAssertEqual(lane.lines.count, 1)
        XCTAssertEqual(lane.centerFrequency, 11e6)
    }

    func testOtherTunerFillsItsLaneAndPopsOut() async throws {
        let controller = makeController()
        controller.scanReceivers()
        let device = try XCTUnwrap(controller.catalog.first?.devices.first)
        controller.open(device)
        defer { controller.close() }
        controller.setDualTuner(true)
        XCTAssertEqual(controller.sourceRows.count, 2)
        XCTAssertEqual(controller.laneChannels, [1])
        try await wait { (controller.lanes[1]?.lines.count ?? 0) >= 3 }
        XCTAssertEqual(controller.lanes[1]?.lines.first?.count, SourceLanes.fftSize)
        XCTAssertNil(controller.lanes[0])

        // Popping out the tuner on screen moves the main waterfall to the other one.
        XCTAssertTrue(controller.canPopOut(0))
        controller.popOut(0)
        XCTAssertEqual(controller.displayedChannel, 1)
        XCTAssertEqual(controller.poppedOutSources, [0])
        XCTAssertEqual(controller.laneChannels, [])
        XCTAssertFalse(controller.canPopOut(1) && controller.canPopOut(0))
        try await wait { (controller.lanes[0]?.lines.count ?? 0) >= 2 }
        XCTAssertNil(controller.lanes[1])

        controller.bringBack(0)
        XCTAssertEqual(controller.laneChannels, [0])
        controller.showInMain(0)
        XCTAssertEqual(controller.displayedChannel, 0)

        controller.popOut(1)
        controller.setDualTuner(false)
        XCTAssertEqual(controller.poppedOutSources, [])
        XCTAssertEqual(controller.sourceRows.map(\.title), ["Receiver"])
        XCTAssertFalse(controller.canPopOut(0))
    }

    func testLanesOffStopsThem() async throws {
        let controller = makeController()
        controller.scanReceivers()
        let device = try XCTUnwrap(controller.catalog.first?.devices.first)
        controller.open(device)
        defer { controller.close() }
        controller.setDualTuner(true)
        controller.showSourceLanes = false
        XCTAssertEqual(controller.laneChannels, [])
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertNil(controller.lanes[1])
    }
}
#endif

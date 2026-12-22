// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(Observation)
@testable import SIGINTUI
import SIGINTProfiles
import SIGINTSDRplay
import SIGINTSources
import XCTest

@MainActor
final class ReceiverCenterControllerTests: XCTestCase {
    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testSimulatedReceiverHasNoMarkAndMoveAwayKeepsTheVFO() async throws {
        let controller = StationController(drivers: [SimulatedReceiverDriver()],
                                           profileDirectory: directory.appendingPathComponent("Profiles"),
                                           recordingsDirectory: directory.appendingPathComponent("Recordings"),
                                           historyRows: 64,
                                           sessionURL: directory.appendingPathComponent("session.json"))
        defer { controller.close() }
        controller.scanReceivers()
        let device = try XCTUnwrap(controller.catalog.first?.devices.first)
        controller.open(device)
        controller.audio.output = .fileOnly
        controller.setAudioEnabled(true)
        XCTAssertNil(controller.receiverCenterZone, "the simulated receiver makes no spike")
        XCTAssertFalse(controller.listeningOnReceiverCenter)
        let center = try XCTUnwrap(controller.displayedSettings?.centerFrequencyHz)
        controller.setVFO(center)
        controller.moveReceiverAwayFromVFO()
        XCTAssertEqual(controller.audio.demod.vfoFrequency, center, accuracy: 1)
        let offset = StationController.receiverCenterOffset(sampleRate: try XCTUnwrap(controller.displayedSettings?.sampleRate))
        XCTAssertEqual(try XCTUnwrap(controller.displayedSettings?.centerFrequencyHz), center - offset, accuracy: 1)
    }

    func testOnlyZeroIFHardwareHasACenterSpike() async {
        let rspduo = ReceiverProfile.rspduo.id
        XCTAssertTrue(StationController.hasCenterSpike(profileID: rspduo, modeName: "single tuner", isHardware: true))
        XCTAssertTrue(StationController.hasCenterSpike(profileID: rspduo, modeName: nil, isHardware: true))
        XCTAssertFalse(StationController.hasCenterSpike(profileID: rspduo, modeName: SDRplayConfiguration.dualTunerMode, isHardware: true))
        XCTAssertTrue(StationController.hasCenterSpike(profileID: ReceiverProfile.hackrfOne.id, modeName: nil, isHardware: true))
        // The simulated receiver plays an RSPduo but has no spike.
        XCTAssertFalse(StationController.hasCenterSpike(profileID: rspduo, modeName: nil, isHardware: false))
    }

    func testMoveAwayOffsetStaysInsideTheCapture() async {
        XCTAssertEqual(StationController.receiverCenterOffset(sampleRate: 2e6), 50e3)
        XCTAssertEqual(StationController.receiverCenterOffset(sampleRate: 250e3), 31_250)
    }
}
#endif

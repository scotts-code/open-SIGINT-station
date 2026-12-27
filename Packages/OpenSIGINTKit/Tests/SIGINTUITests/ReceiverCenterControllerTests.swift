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
        let demod = controller.audio.demod
        let offset = StationController.receiverCenterOffset(passband: demod.mode.passband(bandwidth: demod.bandwidth),
                                                            sampleRate: try XCTUnwrap(controller.displayedSettings?.sampleRate))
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

    func testMoveAwayOffsetClearsTheFilter() async {
        // A 200 kHz WFM filter: half is 100 kHz, plus the zone and a margin.
        XCTAssertEqual(StationController.receiverCenterOffset(passband: (-100e3, 100e3), sampleRate: 2e6), 125e3)
        XCTAssertEqual(StationController.receiverCenterOffset(passband: (-150e3, 150e3), sampleRate: 2e6), 156_500)
        // Narrow filters still move at least 125 kHz.
        XCTAssertEqual(StationController.receiverCenterOffset(passband: (-6_250, 6_250), sampleRate: 2e6), 125e3)
        // Never past 40% of the rate, so the VFO stays in the clean span.
        XCTAssertEqual(StationController.receiverCenterOffset(passband: (-100e3, 100e3), sampleRate: 250e3), 100e3)
    }
}
#endif

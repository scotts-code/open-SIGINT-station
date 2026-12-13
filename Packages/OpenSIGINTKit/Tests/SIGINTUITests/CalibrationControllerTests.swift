// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(Observation)
import Foundation
import SIGINTProfiles
import SIGINTSources
@testable import SIGINTUI
import XCTest

/// The Calibration menu's controller actions, with the simulated receiver.
/// All tests are async: Linux test discovery needs a @MainActor class to be
/// all sync or all async.
@MainActor
final class CalibrationControllerTests: XCTestCase {
    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func openController() throws -> StationController {
        let controller = StationController(drivers: [SimulatedReceiverDriver()],
                                           profileDirectory: directory.appendingPathComponent("Profiles"),
                                           recordingsDirectory: directory.appendingPathComponent("Recordings"),
                                           historyRows: 64,
                                           sessionURL: directory.appendingPathComponent("session.json"))
        controller.scanReceivers()
        let device = try XCTUnwrap(controller.catalog.first?.devices.first)
        controller.open(device)
        XCTAssertNil(controller.errorMessage)
        return controller
    }

    func testChainOnTheDisplayedInput() async throws {
        let controller = try openController()
        defer { controller.close() }
        XCTAssertNil(controller.activeChain)
        let pad = controller.addComponent(from: ComponentLibrary.attenuator10dB)
        XCTAssertEqual(pad.id, "attenuator-10db")
        XCTAssertEqual(controller.addComponent(from: ComponentLibrary.attenuator10dB).id, "attenuator-10db-2")
        let chain = try XCTUnwrap(controller.newChain(name: "Home"))
        XCTAssertEqual(controller.activeChain?.id, chain.id)
        controller.append(componentID: pad.id, toChain: chain.id)
        XCTAssertEqual(controller.activeChain?.stages.count, 1)
        let path = try XCTUnwrap(controller.chainAnalysis)
        XCTAssertEqual(path.levelCorrectionDB(atHz: 10e6), 10, accuracy: 1e-9)
        XCTAssertEqual(controller.recordingContext()?.chain?.id, chain.id)
        controller.useChain(id: nil)
        XCTAssertNil(controller.activeChain)
        controller.deleteChain(id: chain.id)
        XCTAssertTrue(controller.chains.isEmpty)
    }

    func testFrequencyReferenceAndCorrection() async throws {
        let controller = try openController()
        defer { controller.close() }
        let before = try XCTUnwrap(controller.activeProfile?.referenceStandardUncertaintyPPM)
        controller.setFrequencyReference(.gpsdo(lockStatus: .locked))
        XCTAssertEqual(controller.currentFrequencyReference?.label, "GPSDO")
        let after = try XCTUnwrap(controller.activeProfile?.referenceStandardUncertaintyPPM)
        XCTAssertLessThan(after, before / 1_000)

        controller.setFrequencyReference(.rspduoInternal)
        let wwv = try XCTUnwrap(KnownReferenceSignal.standards.first { $0.name == "WWV 10 MHz" })
        controller.applyPPMCorrection(signal: wwv, measuredFrequencyHz: 10_000_002, estimatorUncertaintyHz: 0.2)
        XCTAssertEqual(controller.activeProfile?.referenceOffsetPPM ?? 0, 0.2, accuracy: 1e-9)
        controller.clearPPMCorrection()
        XCTAssertNil(controller.currentFrequencyReference?.correction)
    }

    func testLevelCalibrationMatchesTheSettings() async throws {
        let controller = try openController()
        defer { controller.close() }
        let conditions = try XCTUnwrap(controller.calibrationConditions)
        let calibration = LevelCalibration(conditions: conditions, tier: .signalGenerator,
                                           fullScaleDBm: [FrequencyPoint(frequencyHz: 10e6, value: -10)], uncertaintyDB: 0.7)
        controller.saveLevelCalibration(calibration)
        XCTAssertEqual(controller.activeLevelCalibration?.id, calibration.id)
        XCTAssertEqual(controller.antennaLevelOffset(atHz: 10e6) ?? 0, -10, accuracy: 1e-9)
        let check = try XCTUnwrap(controller.radioNoiseCheck(floorDBFSPerHz: -140, atHz: 10e6))
        XCTAssertEqual(check.measuredDBmPerHz, -150, accuracy: 1e-9)
        // A different gain is a different condition.
        controller.channelSettings[0].gain = .fixed(dB: 20)
        controller.refreshCalibration()
        XCTAssertNil(controller.activeLevelCalibration)
    }
}
#endif

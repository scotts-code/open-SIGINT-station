// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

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
        let builtIn = try XCTUnwrap(BuiltInComponentLibrary.parts.first { $0.id == "lib-times-lmr-400" })
        let copied = controller.addComponent(from: builtIn)
        XCTAssertEqual(copied.id, "times-lmr-400")
        XCTAssertEqual(copied.source, builtIn.source)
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
    func testNotchSwitchesFeedTheChainAndShading() async throws {
        let controller = try openController()
        defer { controller.close() }
        // The default input is the Hi-Z port: only its MW notch applies.
        XCTAssertEqual(controller.switchableFilters(forChannel: 0).map(\.driverOption), ["sdrplay.amNotch"])
        let hiZ = try XCTUnwrap(controller.switchableFilters(forChannel: 0).first)
        XCTAssertTrue(controller.stopbands(in: 400e3 ... 2e6).isEmpty)
        controller.setFilter(hiZ, on: true, channel: 0)
        XCTAssertTrue(controller.isFilterOn(hiZ, channel: 0))
        XCTAssertEqual(controller.channelSettings[0].driverOptions?["sdrplay.amNotch"], 1)
        XCTAssertFalse(controller.stopbands(in: 400e3 ... 2e6).isEmpty)
        XCTAssertGreaterThan(controller.chainAnalysis?.levelCorrectionDB(atHz: 1e6) ?? 0, 25)
        controller.setFilter(hiZ, on: false, channel: 0)
        XCTAssertTrue(controller.stopbands(in: 400e3 ... 2e6).isEmpty)

        // The 50-ohm port has the MW/FM and DAB notches instead.
        controller.updateSettings(forChannel: 0) { $0.inputName = "Tuner 1 50 ohm" }
        let filters = controller.switchableFilters(forChannel: 0)
        XCTAssertEqual(filters.map(\.driverOption), ["sdrplay.rfNotch", "sdrplay.dabNotch"])
        controller.setFilter(filters[0], on: true, channel: 0)
        XCTAssertFalse(controller.stopbands(in: 80e6 ... 110e6).isEmpty)
        XCTAssertTrue(controller.stopbands(in: 160e6 ... 230e6).isEmpty)
        XCTAssertTrue(controller.events.entries.contains { $0.text.contains("MW and FM broadcast notch: on") })
        XCTAssertTrue(filters[0].switchHelp.contains("FM more than 50 dB"))
        XCTAssertFalse(filters[0].switchHelp.contains("2 m"))
    }
    private func withAntenna(_ controller: StationController) throws -> AntennaProfile {
        let antenna = AntennaProfile(id: "loop", name: "Test loop", type: .loop,
                                     usableRange: FrequencyRange(lowerHz: 1e6, upperHz: 30e6))
        controller.saveAntenna(antenna)
        controller.switchAntenna(to: antenna.id)
        return try XCTUnwrap(controller.activeAntenna)
    }

    func testAntennaMatchAndFactorImport() async throws {
        let controller = try openController()
        defer { controller.close() }
        _ = try withAntenna(controller)
        let s1p = directory.appendingPathComponent("loop.s1p")
        try "# HZ S RI R 50\n5000000 0 0.5\n15000000 0 0.5\n".write(to: s1p, atomically: true, encoding: .utf8)
        controller.importAntennaMatch(from: s1p)
        XCTAssertNil(controller.errorMessage)
        XCTAssertEqual(controller.activeAntenna?.match?.points.count, 2)
        let loss = try XCTUnwrap(controller.chainAnalysis?.mismatchLossDB(atHz: 10e6))
        XCTAssertEqual(loss, -10 * log10(0.75), accuracy: 1e-9)

        let conditions = try XCTUnwrap(controller.calibrationConditions)
        controller.saveLevelCalibration(LevelCalibration(conditions: conditions, tier: .signalGenerator,
                                                         fullScaleDBm: [FrequencyPoint(frequencyHz: 10e6, value: -10)],
                                                         uncertaintyDB: 0.7))
        controller.levelPlane = .receiverInput
        let atInput = try XCTUnwrap(controller.calibratedLevelOffset(atHz: 10e6))
        controller.levelPlane = .antennaTerminals
        let atAntenna = try XCTUnwrap(controller.calibratedLevelOffset(atHz: 10e6))
        XCTAssertEqual(atAntenna - atInput, loss + (controller.chainAnalysis?.levelCorrectionDB(atHz: 10e6) ?? 0), accuracy: 1e-9)
        XCTAssertFalse(controller.levelText(dBFS: -50, atHz: 10e6).contains("dBµV/m"))

        let csv = directory.appendingPathComponent("af.csv")
        try "MHz,AF\n1,30\n30,10\n".write(to: csv, atomically: true, encoding: .utf8)
        controller.importAntennaFactor(from: csv, uncertaintyDB: 1)
        XCTAssertEqual(controller.activeAntenna?.antennaFactorSource, "af.csv")
        XCTAssertTrue(controller.levelText(dBFS: -50, atHz: 10e6).contains("dBµV/m"))
        controller.clearAntennaMatch()
        XCTAssertNil(controller.activeAntenna?.match)
        XCTAssertNil(controller.chainAnalysis?.mismatchLossDB(atHz: 10e6))
    }

    func testNetworkImportsDeembeddingAndReceiverMatch() async throws {
        let controller = try openController()
        defer { controller.close() }
        _ = try withAntenna(controller)
        // A matched cable: 0.5 dB loss, -90 degrees at 5 MHz, -270 at 15 MHz.
        let cableFile = directory.appendingPathComponent("feed.s2p")
        try """
        # MHZ S DB R 50
        5 -200 0 -0.5 -90 -0.5 -90 -200 0
        15 -200 0 -0.5 -270 -0.5 -270 -200 0
        """.write(to: cableFile, atomically: true, encoding: .utf8)
        let cable = controller.addComponent(from: ChainComponent(id: "feed", name: "Feedline", kind: .cable))
        controller.importMeasuredResponse(from: cableFile, into: cable.id)
        XCTAssertNil(controller.errorMessage)
        let chain = try XCTUnwrap(controller.newChain(name: "Loop"))
        controller.append(componentID: cable.id, toChain: chain.id)
        XCTAssertEqual(controller.deembeddableComponents.map(\.id), [cable.id])

        // Swept through the cable: Gm = Ga S21^2 for a matched line.
        let sweep = directory.appendingPathComponent("through.s1p")
        try "# MHZ S MA R 50\n5 0.4456254125 -180\n15 0.4456254125 -540\n".write(to: sweep, atomically: true, encoding: .utf8)
        controller.importAntennaMatch(from: sweep, deembedding: cable.id)
        XCTAssertNil(controller.errorMessage)
        let match = try XCTUnwrap(controller.activeAntenna?.match)
        XCTAssertEqual(match.deembeddedThrough, "Feedline")
        XCTAssertEqual(try XCTUnwrap(match.gamma(atHz: 5e6)).magnitude, 0.5, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(match.gamma(atHz: 5e6)).phaseDegrees, 0, accuracy: 1e-6)

        // The receiver's own match feeds the computed chain input match.
        let rx = directory.appendingPathComponent("rx.s1p")
        try "# MHZ S RI R 50\n5 0.2 0\n15 0.2 0\n".write(to: rx, atomically: true, encoding: .utf8)
        controller.importReceiverMatch(from: rx)
        XCTAssertNotNil(controller.activeChain?.receiverMatch)
        let path = try XCTUnwrap(controller.chainAnalysis)
        let gin = try XCTUnwrap(path.computedInputReflection(atHz: 5e6))
        XCTAssertEqual(gin.magnitude, 0.2 * pow(10, -1.0 / 20), accuracy: 1e-6)
        controller.clearReceiverMatch()
        XCTAssertNil(controller.activeChain?.receiverMatch)

        // A four-port needs its two ports.
        let splitter = directory.appendingPathComponent("split.s3p")
        try "# MHZ S MA R 50\n5 0 0 0.7 0 0.7 0\n0.7 0 0 0 0.1 0\n0.7 0 0.1 0 0 0\n".write(to: splitter, atomically: true, encoding: .utf8)
        XCTAssertEqual(controller.touchstonePortCount(of: splitter), 3)
        let part = controller.addComponent(from: ChainComponent(id: "split", name: "Splitter", kind: .splitter))
        controller.importMeasuredResponse(from: splitter, into: part.id)
        XCTAssertNotNil(controller.errorMessage)
        controller.errorMessage = nil
        controller.importMeasuredResponse(from: splitter, into: part.id, ports: (1, 3))
        XCTAssertNil(controller.errorMessage)
        let stored = try XCTUnwrap(controller.components.first { $0.id == part.id }?.measured)
        XCTAssertEqual(stored.ports, [1, 3])
        XCTAssertEqual(stored.gainDB(atHz: 5e6) ?? 0, 20 * log10(0.7), accuracy: 1e-9)
    }

    func testPassbandCorrectionNearTheBandEdge() async throws {
        let controller = try openController()
        defer { controller.close() }
        let settings = try XCTUnwrap(controller.displayedSettings)
        let conditions = try XCTUnwrap(controller.calibrationConditions)
        controller.saveLevelCalibration(LevelCalibration(conditions: conditions, tier: .signalGenerator,
                                                         fullScaleDBm: [FrequencyPoint(frequencyHz: settings.centerFrequencyHz, value: -10)],
                                                         uncertaintyDB: 0.7))
        let readings: [(offsetFraction: Double, dBFS: Double)] = [(-0.45, -36), (-0.3, -30), (-0.05, -30), (0.05, -30), (0.3, -30), (0.45, -33)]
        let response = try XCTUnwrap(PassbandResponse.from(readings: readings, receiverID: try XCTUnwrap(controller.receiver?.profile.id),
                                                           inputName: settings.inputName, sampleRate: settings.sampleRate,
                                                           bandwidthKHz: nil, unitName: "Test", measuredAtHz: nil))
        controller.receivers.updateOpen { $0.passbandResponses.keep(response) }
        controller.refreshCalibration()
        XCTAssertEqual(controller.activePassband?.id, response.id)
        let center = settings.centerFrequencyHz
        let middle = try XCTUnwrap(controller.calibratedLevelOffset(atHz: center))
        let edge = try XCTUnwrap(controller.calibratedLevelOffset(atHz: center + 0.45 * settings.sampleRate))
        XCTAssertEqual(edge - middle, 3, accuracy: 1e-9)
        controller.deletePassbandResponse(id: response.id)
        XCTAssertNil(controller.activePassband)
    }

    func testGuidedRunPromptsSkipsAndRestores() async throws {
        let controller = try openController()
        defer { controller.close() }
        let before = try XCTUnwrap(controller.displayedSettings)
        XCTAssertTrue(controller.hasLNAStates)
        controller.calibrationUnitName = "Shack RSPduo"
        controller.startGuidedLevelCalibration(GuidedLevelPlan(unitName: "Shack RSPduo", frequenciesHz: [7e6, 14e6]))
        let run = try XCTUnwrap(controller.guidedRun)
        XCTAssertTrue(run.waitingForUser)
        XCTAssertTrue(run.message.contains("Step 1 of 2"), run.message)
        XCTAssertTrue(run.message.contains("LNA states 0, 1, 2, 3, 4"), "the Hi-Z port has five: \(run.message)")
        controller.skipGuidedStep()
        XCTAssertTrue(controller.guidedRun?.message.contains("Step 2 of 2") == true)
        controller.skipGuidedStep()
        XCTAssertEqual(controller.guidedRun?.finished, true)
        XCTAssertTrue(controller.guidedRun?.message.contains("nothing was saved") == true)
        XCTAssertEqual(controller.displayedSettings, before, "settings put back")
        controller.dismissGuidedRun()
        XCTAssertNil(controller.guidedRun)

        // AGC on: refused.
        controller.channelSettings[0].gain = .agc
        controller.startGuidedLevelCalibration(GuidedLevelPlan(unitName: "x", frequenciesHz: [7e6]))
        XCTAssertNil(controller.guidedRun)
        XCTAssertNotNil(controller.errorMessage)
    }
    /// One live step against the simulated receiver's -30 dBFS carrier at
    /// 10 MHz: the app retunes, reads the tone and saves a calibration.
    func testGuidedRunMeasuresTheSimulatedCarrier() async throws {
        let controller = try openController()
        defer { controller.close() }
        let before = try XCTUnwrap(controller.displayedSettings)
        controller.startGuidedLevelCalibration(GuidedLevelPlan(unitName: "Sim", sourceDBm: -60, frequenciesHz: [10e6], lnaStates: [2]))
        controller.measureGuidedStep()
        var waited = 0
        while controller.guidedRun?.finished != true && waited < 200 {
            try await Task.sleep(nanoseconds: 50_000_000)
            waited += 1
        }
        let run = try XCTUnwrap(controller.guidedRun)
        XCTAssertTrue(run.finished, run.message)
        let reading = try XCTUnwrap(run.readings.first)
        XCTAssertEqual(reading.lnaState, 2)
        XCTAssertNil(reading.problem)
        XCTAssertEqual(reading.readingDBFS, -30, accuracy: 1)
        let saved = try XCTUnwrap(controller.levelCalibrations.first { $0.unitName == "Sim" })
        XCTAssertEqual(saved.conditions.driverOptions?["sdrplay.lnaState"], 2)
        XCTAssertEqual(saved.fullScaleDBm(atHz: 10e6) ?? 0, -30, accuracy: 1)
        XCTAssertEqual(controller.displayedSettings, before)
    }
}
#endif

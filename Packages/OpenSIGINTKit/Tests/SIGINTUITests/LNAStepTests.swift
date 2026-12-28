// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(Observation)
@testable import SIGINTUI
import SIGINTProfiles
import SIGINTSDRplay
import SIGINTSources
import XCTest

@MainActor
final class LNAStepTests: XCTestCase {
    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testTitlesSayTheDirectionInWords() async {
        XCTAssertEqual(LNAStep(state: 0, reductionDB: 0, measured: false).title, "0: full gain (0 dB)")
        XCTAssertEqual(LNAStep(state: 3, reductionDB: 18, measured: false).title, "3: ≈18 dB less gain (−18 dB)")
        XCTAssertEqual(LNAStep(state: 3, reductionDB: 17.6, measured: true).title, "3: 18 dB less gain (−17.6 dB)")
    }

    func testStepsFollowFrequencyAndStatesThatDoNotExistAreLowered() async throws {
        // The simulated receiver plays an RSPduo, so it has LNA states.
        let controller = StationController(drivers: [SimulatedReceiverDriver()],
                                           profileDirectory: directory.appendingPathComponent("Profiles"),
                                           recordingsDirectory: directory.appendingPathComponent("Recordings"),
                                           historyRows: 64,
                                           sessionURL: directory.appendingPathComponent("session.json"))
        defer { controller.close() }
        controller.scanReceivers()
        controller.open(try XCTUnwrap(controller.catalog.first?.devices.first))
        try XCTSkipUnless(controller.hasLNAStates, "the simulated receiver is not an RSPduo here")
        controller.updateSettings(forChannel: 0) { $0.inputName = "Tuner 1 50 ohm" }
        controller.tune(to: 100e6)
        XCTAssertEqual(controller.lnaSteps(forChannel: 0).count, 10)
        XCTAssertEqual(controller.lnaSteps(forChannel: 0)[3].reductionDB, 18)
        controller.updateSettings(forChannel: 0) { $0.driverOptions = [SDRplayConfiguration.Option.lnaState: 9] }
        controller.tune(to: 7e6)
        XCTAssertEqual(controller.lnaSteps(forChannel: 0).count, 7)
        XCTAssertEqual(controller.displayedSettings?.driverOptions?[SDRplayConfiguration.Option.lnaState], 6)
        // Hi-Z has five.
        controller.updateSettings(forChannel: 0) { $0.inputName = "Tuner 1 Hi-Z" }
        XCTAssertEqual(controller.lnaSteps(forChannel: 0).count, 5)
        XCTAssertEqual(controller.displayedSettings?.driverOptions?[SDRplayConfiguration.Option.lnaState], 4)
    }
}
#endif

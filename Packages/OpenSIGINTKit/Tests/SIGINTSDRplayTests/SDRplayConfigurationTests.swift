// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import CSDRplayShim
import SIGINTProfiles
@testable import SIGINTSDRplay
import SIGINTSources
import XCTest

final class SDRplayConfigurationTests: XCTestCase {
    private func single(_ input: String, rate: Double = 6e6, frequency: Double = 10e6, gain: GainSetting = .fixed(dB: 40),
                        options: [String: Double]? = nil) -> ReceiverSettings {
        ReceiverSettings(sampleRate: rate, centerFrequencyHz: frequency, inputName: input, modeName: "single tuner",
                         gain: gain, driverOptions: options)
    }

    func testSingleTunerOnTheHiZInput() throws {
        let config = try SDRplayConfiguration.make([single("Tuner 1 Hi-Z", options: [SDRplayConfiguration.Option.amNotch: 1])])
        XCTAssertEqual(config.mode, OSS_SDRPLAY_SINGLE_TUNER_1)
        XCTAssertEqual(config.sample_rate_hz, 6e6)
        XCTAssertEqual(config.bandwidth_khz, 6_000)
        XCTAssertEqual(config.block_samples, 120_000)
        XCTAssertEqual(config.tuner.0.rf_hz, 10e6)
        XCTAssertEqual(config.tuner.0.hiz_port, 1)
        XCTAssertEqual(config.tuner.0.am_notch, 1)
        XCTAssertEqual(config.tuner.0.gain_reduction_db, 40)
        XCTAssertEqual(config.tuner.0.agc_enabled, 0)
    }

    func testTuner2AndItsBiasT() throws {
        let options = [SDRplayConfiguration.Option.biasT: 1.0, SDRplayConfiguration.Option.lnaState: 3]
        let config = try SDRplayConfiguration.make([single("Tuner 2 50 ohm", frequency: 137e6, options: options)])
        XCTAssertEqual(config.mode, OSS_SDRPLAY_SINGLE_TUNER_2)
        XCTAssertEqual(config.tuner.0.bias_t, 1)
        XCTAssertEqual(config.tuner.0.lna_state, 3)
        XCTAssertEqual(config.tuner.0.hiz_port, 0)
    }

    func testBiasTIsNeverOnTuner1() throws {
        let config = try SDRplayConfiguration.make([single("Tuner 1 50 ohm", options: [SDRplayConfiguration.Option.biasT: 1])])
        XCTAssertEqual(config.tuner.0.bias_t, 0)
    }

    func testDualTuner() throws {
        let settings = [
            ReceiverSettings(sampleRate: 2e6, centerFrequencyHz: 10e6, inputName: "Tuner 1 Hi-Z", modeName: "dual tuner"),
            ReceiverSettings(sampleRate: 2e6, centerFrequencyHz: 915e6, inputName: "Tuner 2 50 ohm", modeName: "dual tuner", gain: .agc),
        ]
        let config = try SDRplayConfiguration.make(settings)
        XCTAssertEqual(config.mode, OSS_SDRPLAY_DUAL_TUNER)
        XCTAssertEqual(config.bandwidth_khz, 1_536)
        XCTAssertEqual(config.tuner.0.rf_hz, 10e6)
        XCTAssertEqual(config.tuner.1.rf_hz, 915e6)
        XCTAssertEqual(config.tuner.1.agc_enabled, 1)

        XCTAssertThrowsError(try SDRplayConfiguration.make(settings.reversed()))
    }

    func testFilterChoiceAndGainLimits() throws {
        XCTAssertEqual(SDRplayConfiguration.automaticBandwidthKHz(sampleRate: 2e6), 1_536)
        XCTAssertEqual(SDRplayConfiguration.automaticBandwidthKHz(sampleRate: 10.66e6), 8_000)
        XCTAssertEqual(SDRplayConfiguration.automaticBandwidthKHz(sampleRate: 5.5e6), 5_000)
        let override = try SDRplayConfiguration.make([single("Tuner 1 50 ohm", options: [SDRplayConfiguration.Option.bandwidthKHz: 600])])
        XCTAssertEqual(override.bandwidth_khz, 600)
        XCTAssertThrowsError(try SDRplayConfiguration.make([single("Tuner 1 50 ohm", options: [SDRplayConfiguration.Option.bandwidthKHz: 1_000])]))
        XCTAssertEqual(try SDRplayConfiguration.make([single("Tuner 1 50 ohm", gain: .fixed(dB: 5))]).tuner.0.gain_reduction_db, 20)
        XCTAssertEqual(try SDRplayConfiguration.make([single("Tuner 1 50 ohm", gain: .fixed(dB: 80))]).tuner.0.gain_reduction_db, 59)
    }

    func testModelNames() {
        XCTAssertEqual(SDRplayDriver.modelName(hardwareID: 3), "RSPduo")
        XCTAssertEqual(SDRplayDriver.modelName(hardwareID: 255), "RSP1A")
    }

    /// CI and Linux machines have no SDRplay API: the driver must say so
    /// rather than fail to build or crash.
    func testDriverReportsAMissingAPI() throws {
        let driver = SDRplayDriver()
        if SDRplayDriver.isCompiledIn, driver.unavailableReason == nil {
            throw XCTSkip("The SDRplay API is installed here.")
        }
        XCTAssertNotNil(driver.unavailableReason)
        XCTAssertThrowsError(try driver.devices())
        let catalog = ReceiverCatalog(drivers: [driver, SimulatedReceiverDriver()])
        let entries = catalog.scan()
        XCTAssertNotNil(entries[0].problem)
        XCTAssertEqual(entries[1].devices.count, 1)
    }
}

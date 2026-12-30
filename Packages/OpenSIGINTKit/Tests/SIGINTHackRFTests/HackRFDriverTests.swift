// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import CHackRFShim
import Foundation
import SIGINTCore
@testable import SIGINTHackRF
import SIGINTProfiles
import SIGINTSources
import XCTest

final class HackRFConfigurationTests: XCTestCase {
    private func settings(rate: Double = 10e6, frequency: Double = 433.92e6, gain: GainSetting = .fixed(dB: 32),
                          options: [String: Double]? = nil) -> ReceiverSettings {
        ReceiverSettings(sampleRate: rate, centerFrequencyHz: frequency, inputName: "ANTENNA", modeName: "receive",
                         gain: gain, driverOptions: options)
    }

    func testDefaultsAreSafe() throws {
        let config = try HackRFConfiguration.make([settings()])
        XCTAssertEqual(config.rf_hz, 433.92e6)
        XCTAssertEqual(config.sample_rate_hz, 10e6)
        XCTAssertEqual(config.baseband_filter_hz, 7_000_000, "widest filter at or below 75% of 10 MS/s")
        XCTAssertEqual(config.amp_enabled, 0, "the RF amp is never on unless asked")
        XCTAssertEqual(config.antenna_power, 0, "antenna power is never on unless asked")
        XCTAssertEqual(config.lna_gain_db, 16)
        XCTAssertEqual(config.vga_gain_db, 16)
        XCTAssertEqual(config.block_samples, 200_000)
    }

    func testFilterFollowsLibhackrf() {
        XCTAssertEqual(HackRFConfiguration.automaticFilterHz(sampleRate: 20e6), 15_000_000)
        XCTAssertEqual(HackRFConfiguration.automaticFilterHz(sampleRate: 8e6), 6_000_000)
        XCTAssertEqual(HackRFConfiguration.automaticFilterHz(sampleRate: 2e6), 1_750_000)
    }

    func testGainSplit() {
        XCTAssertEqual(HackRFConfiguration.split(gainDB: 0).lna, 0)
        XCTAssertEqual(HackRFConfiguration.split(gainDB: 0).vga, 0)
        let mid = HackRFConfiguration.split(gainDB: 50)
        XCTAssertEqual(mid.lna % 8, 0)
        XCTAssertEqual(mid.lna + mid.vga, 50)
        let top = HackRFConfiguration.split(gainDB: 102)
        XCTAssertEqual(top.lna, 40)
        XCTAssertEqual(top.vga, 62)
        let high = HackRFConfiguration.split(gainDB: 100)
        XCTAssertLessThanOrEqual(high.vga, 62)
        XCTAssertEqual(high.lna + high.vga, 100, accuracy: 2)
        let over = HackRFConfiguration.split(gainDB: 113)
        XCTAssertEqual(over.lna, 40)
        XCTAssertEqual(over.vga, 62)
    }

    func testOptionsOverrideAndAreChecked() throws {
        let options = [HackRFConfiguration.Option.amp: 1.0, HackRFConfiguration.Option.lnaGain: 24,
                       HackRFConfiguration.Option.vgaGain: 30, HackRFConfiguration.Option.antennaPower: 1,
                       HackRFConfiguration.Option.basebandFilterHz: 5_000_000]
        let config = try HackRFConfiguration.make([settings(options: options)])
        XCTAssertEqual(config.amp_enabled, 1)
        XCTAssertEqual(config.lna_gain_db, 24)
        XCTAssertEqual(config.vga_gain_db, 30)
        XCTAssertEqual(config.antenna_power, 1)
        XCTAssertEqual(config.baseband_filter_hz, 5_000_000)
        XCTAssertEqual(HackRFConfiguration.totalGainDB(config), 65)

        XCTAssertThrowsError(try HackRFConfiguration.make([settings(options: [HackRFConfiguration.Option.lnaGain: 20])]))
        XCTAssertThrowsError(try HackRFConfiguration.make([settings(options: [HackRFConfiguration.Option.vgaGain: 63])]))
        XCTAssertThrowsError(try HackRFConfiguration.make([settings(options: [HackRFConfiguration.Option.basebandFilterHz: 4e6])]))
        XCTAssertThrowsError(try HackRFConfiguration.make([settings(), settings()]))
    }

    func testAGCFallsBackToTheSuggestedStartingGain() throws {
        let config = try HackRFConfiguration.make([settings(gain: .agc)])
        XCTAssertEqual(config.lna_gain_db, 16)
        XCTAssertEqual(config.vga_gain_db, 16)
    }

    func testInputLimitWarning() {
        XCTAssertEqual(HackRFConfiguration.maximumInputDBm, ReceiverProfile.hackrfOne.sweepCapability?.maximumInputDBm)
        XCTAssertTrue(HackRFConfiguration.inputLimitWarning(ampEnabled: true).contains("-5 dBm"))
        XCTAssertTrue(HackRFConfiguration.inputLimitWarning(ampEnabled: false).contains("-5 dBm"))
    }

    func testConversionScalesAndCountsClipping() {
        let input: [UInt8] = [0x80, 0x7F, 0x00, 0x40, 0xC0, 0x01]
        var output = [Float](repeating: 9, count: input.count)
        let clipped = oss_hackrf_convert(input, Int32(input.count), &output)
        XCTAssertEqual(clipped, 2)
        let expected: [Float] = [-1, Float(127) / 128, 0, 0.5, -0.5, Float(1) / 128]
        XCTAssertEqual(output, expected)
    }

    func testShimHasNoTransmitPath() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        for file in ["Sources/CHackRFShim/oss_hackrf.c", "Sources/CHackRFShim/include/oss_hackrf.h",
                     "Sources/SIGINTHackRF/HackRFReceiver.swift", "Sources/SIGINTHackRF/HackRFConfiguration.swift"] {
            let text = try String(contentsOf: root.appendingPathComponent(file), encoding: .utf8)
            for forbidden in ["start_tx", "stop_tx", "txvga", "set_txvga_gain", "tx_vga", "transmit_gain", "hackrf_set_tx"] {
                XCTAssertFalse(text.contains(forbidden), "\(file) mentions \(forbidden)")
            }
        }
    }
}

final class HackRFDriverTests: XCTestCase {
    override func setUp() {
        super.setUp()
        FakeLibHackRF.install()
    }

    override func tearDown() {
        FakeLibHackRF.uninstall()
        super.tearDown()
    }

    private func settings(rate: Double = 10e6, frequency: Double = 100e6, options: [String: Double]? = nil) -> ReceiverSettings {
        ReceiverSettings(sampleRate: rate, centerFrequencyHz: frequency, inputName: "ANTENNA", modeName: "receive",
                         gain: .fixed(dB: 32), driverOptions: options)
    }

    private func openReceiver(profile: ReceiverProfile? = nil) throws -> HackRFReceiver {
        let driver = HackRFDriver()
        XCTAssertNil(driver.unavailableReason)
        let device = try XCTUnwrap(driver.devices().first)
        return try XCTUnwrap(driver.open(device, settings: [settings()], profile: profile) as? HackRFReceiver)
    }

    /// Collects blocks until `count` have arrived or a second passes.
    private func collect(_ stream: AsyncStream<IQBlock>, count: Int) async -> [IQBlock] {
        var blocks: [IQBlock] = []
        let deadline = Date().addingTimeInterval(2)
        for await block in stream {
            blocks.append(block)
            if blocks.count >= count || Date() > deadline { break }
        }
        return blocks
    }

    func testListsTheHackRFOne() throws {
        let devices = try HackRFDriver().devices()
        XCTAssertEqual(devices.count, 1)
        XCTAssertEqual(devices[0].name, "HackRF One")
        XCTAssertEqual(devices[0].profileID, ReceiverProfile.hackrfOne.id)
        XCTAssertEqual(devices[0].serialNumber, FakeLibHackRF.shared.serials[0])
        XCTAssertEqual(HackRFDriver.libraryVersion, "fake-2026.01")
    }

    func testOtherBoardsNeedAProfile() throws {
        FakeLibHackRF.shared.boardIDs = [0xCC15]
        let driver = HackRFDriver()
        let device = try XCTUnwrap(driver.devices().first)
        XCTAssertEqual(device.name, "rad1o")
        XCTAssertThrowsError(try driver.open(device, settings: [settings()], profile: nil))
    }

    func testStreamsBlocksInOrderWithTheSettings() async throws {
        let receiver = try openReceiver()
        defer { receiver.close() }
        let stream = receiver.makeBlockStream()
        defer { withExtendedLifetime(stream) {} }
        let blocks = await collect(stream, count: 4)
        XCTAssertGreaterThanOrEqual(blocks.count, 4)
        XCTAssertEqual(receiver.state, .streaming)
        var expected = 0
        for block in blocks {
            XCTAssertEqual(block.sampleRate, 10e6)
            XCTAssertEqual(block.centerFrequency, 100e6)
            XCTAssertEqual(block.startIndex, expected)
            expected += block.samples.count / 2
        }
        XCTAssertEqual(Double(blocks[0].samples[0]), 20.0 / 128, accuracy: 1e-6)
        XCTAssertEqual(Double(blocks[0].samples[1]), -20.0 / 128, accuracy: 1e-6)

        let calls = FakeLibHackRF.shared.callNames()
        let order = ["open", "rate 10000000", "filter 7000000", "freq 100000000", "amp 0", "lna 16", "vga 16", "antenna 0", "start_rx"]
        let positions = order.map { name in calls.firstIndex { $0.hasPrefix(name) } }
        XCTAssertFalse(positions.contains(nil), "\(calls)")
        XCTAssertEqual(positions.compactMap { $0 }, positions.compactMap { $0 }.sorted(), "libhackrf call order: \(calls)")
    }

    func testRetuneInPlaceAndRestartForANewRate() async throws {
        let receiver = try openReceiver()
        defer { receiver.close() }
        let stream = receiver.makeBlockStream()
        defer { withExtendedLifetime(stream) {} }
        _ = await collect(stream, count: 1)
        FakeLibHackRF.shared.clearCalls()
        try receiver.tune(to: 145e6)
        XCTAssertEqual(FakeLibHackRF.shared.callNames().first, "freq 145000000")
        XCTAssertFalse(FakeLibHackRF.shared.callNames().contains("start_rx"), "a retune does not restart")
        XCTAssertEqual(receiver.settings.centerFrequencyHz, 145e6)

        FakeLibHackRF.shared.clearCalls()
        var faster = receiver.settings
        faster.sampleRate = 20e6
        try receiver.apply([faster])
        let calls = FakeLibHackRF.shared.callNames()
        XCTAssertTrue(calls.contains("close"), "\(calls)")
        XCTAssertTrue(calls.contains("rate 20000000"), "\(calls)")
        XCTAssertTrue(calls.contains("filter 15000000"), "\(calls)")
        XCTAssertTrue(calls.contains("start_rx"), "\(calls)")
    }

    func testRejectsSettingsTheProfileRulesOut() throws {
        let receiver = try openReceiver()
        defer { receiver.close() }
        XCTAssertThrowsError(try receiver.tune(to: 6.5e9))
        var tooFast = receiver.settings
        tooFast.sampleRate = 25e6
        XCTAssertThrowsError(try receiver.apply([tooFast]))
    }

    func testClippingReportsOverload() async throws {
        FakeLibHackRF.shared.sampleValue = 127
        let receiver = try openReceiver()
        defer { receiver.close() }
        let stream = receiver.makeBlockStream()
        defer { withExtendedLifetime(stream) {} }
        _ = await collect(stream, count: 2)
        XCTAssertEqual(receiver.overloadedChannels, [0])
        FakeLibHackRF.shared.lock.withLock { FakeLibHackRF.shared.sampleValue = 10 }
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(receiver.overloadedChannels, [])
    }

    func testCLKINStatusAgainstTheProfilesReference() async throws {
        // Clock found but the profile still uses the internal crystal.
        let plain = try openReceiver()
        _ = await collect(plain.makeBlockStream(), count: 1)
        XCTAssertEqual(plain.clockInputDetected, true)
        XCTAssertNotNil(plain.referenceWarning)
        plain.close()

        // GPSDO in the profile and a clock found: no warning.
        var withGPSDO = ReceiverProfile.hackrfOne
        withGPSDO.frequencyReference = GPSDODevice.leoBodnarLBE1421.reference(frequencyHz: 10e6, lockStatus: .locked)
        let good = try openReceiver(profile: withGPSDO)
        _ = await collect(good.makeBlockStream(), count: 1)
        XCTAssertNil(good.referenceWarning)
        good.close()

        // GPSDO in the profile but no clock found.
        FakeLibHackRF.shared.lock.withLock { FakeLibHackRF.shared.clkinStatus = 0 }
        let missing = try openReceiver(profile: withGPSDO)
        _ = await collect(missing.makeBlockStream(), count: 1)
        XCTAssertEqual(missing.clockInputDetected, false)
        XCTAssertTrue(missing.referenceWarning?.contains("CLKIN") ?? false)
        missing.close()

        // Old firmware: unknown, so no warning either way.
        FakeLibHackRF.shared.lock.withLock { FakeLibHackRF.shared.clkinStatus = nil }
        let old = try openReceiver(profile: withGPSDO)
        _ = await collect(old.makeBlockStream(), count: 1)
        XCTAssertNil(old.clockInputDetected)
        XCTAssertNil(old.referenceWarning)
        old.close()
    }

    func testCloseTurnsAntennaPowerOffAndReleases() async throws {
        let driver = HackRFDriver()
        let device = try XCTUnwrap(driver.devices().first)
        let receiver = try XCTUnwrap(driver.open(device, settings: [settings(options: [HackRFConfiguration.Option.antennaPower: 1])],
                                                 profile: nil) as? HackRFReceiver)
        let stream = receiver.makeBlockStream()
        defer { withExtendedLifetime(stream) {} }
        _ = await collect(stream, count: 1)
        XCTAssertTrue(FakeLibHackRF.shared.callNames().contains("antenna 1"))
        FakeLibHackRF.shared.clearCalls()
        receiver.close()
        XCTAssertEqual(FakeLibHackRF.shared.callNames(), ["stop_rx", "antenna 0", "close"])
        XCTAssertEqual(receiver.state, .closed)
        XCTAssertThrowsError(try receiver.tune(to: 101e6))
    }

    func testStallIsReportedAsAFailure() async throws {
        let receiver = try openReceiver()
        defer { receiver.close() }
        receiver.stallTimeout = 0.1
        let stream = receiver.makeBlockStream()
        defer { withExtendedLifetime(stream) {} }
        _ = await collect(stream, count: 1)
        XCTAssertEqual(receiver.state, .streaming)
        // The fake's transfers go empty, as if the USB link died.
        FakeLibHackRF.shared.lock.withLock { FakeLibHackRF.shared.bytesPerTransfer = 0 }
        try await Task.sleep(nanoseconds: 400_000_000)
        guard case .failed(let message) = receiver.state else { return XCTFail("expected a failure, got \(receiver.state)") }
        XCTAssertTrue(message.contains("stopped sending"))
    }

    func testUnloadedLibraryIsReported() {
        FakeLibHackRF.uninstall()
        // On a machine without libhackrf the driver explains how to get it.
        if HackRFDriver().unavailableReason != nil {
            XCTAssertThrowsError(try HackRFDriver().devices())
        }
    }
}

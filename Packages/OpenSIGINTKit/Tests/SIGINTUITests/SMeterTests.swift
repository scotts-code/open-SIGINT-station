// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import SIGINTAudio
import SIGINTCore
import SIGINTProfiles
import SIGINTSources
@testable import SIGINTUI
import XCTest

/// Listen's signal meter in the app: what it shows and how the squelch
/// holds its level.
@MainActor
final class SMeterTests: XCTestCase {
    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: directory) }

    private func listen(reportsGain: Bool) async throws -> StationController {
        let controller = StationController(drivers: [GainDriver(reportsGain: reportsGain)],
                                           profileDirectory: directory.appendingPathComponent("Profiles"),
                                           recordingsDirectory: directory.appendingPathComponent("Recordings"),
                                           historyRows: 64, sessionURL: directory.appendingPathComponent("session.json"))
        controller.scanReceivers()
        controller.open(try XCTUnwrap(controller.catalog.first?.devices.first))
        controller.audio.output = .fileOnly
        controller.setAudioEnabled(true)
        try await wait { controller.sMeter.reading != nil }
        return controller
    }

    private func wait(until condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(20)
        while !condition() {
            guard Date() < deadline else { return XCTFail("timed out") }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    func testWithoutGainFiguresTheLevelsStayInDBFS() async throws {
        let controller = try await listen(reportsGain: false)
        defer { controller.close() }
        let reading = try XCTUnwrap(controller.sMeter.reading)
        XCTAssertNil(reading.basis)
        XCTAssertTrue(reading.name.hasSuffix(" dBFS"), reading.name)
        XCTAssertEqual(reading.levelText, "")
        controller.setSquelch(on: true)
        controller.setSquelch(place: 0.5)
        XCTAssertEqual(controller.audio.demod.squelchDB, -70)
        XCTAssertEqual(controller.effectiveSquelchDB, -70)
        XCTAssertEqual(controller.sMeter.squelch?.text, "opens at \u{2212}70 dBFS")
    }

    func testTypicalFiguresAndASquelchThatHoldsItsLevel() async throws {
        let controller = try await listen(reportsGain: true)
        defer { controller.close() }
        let receiver = try XCTUnwrap(controller.receiver as? GainReceiver)
        try await wait { controller.sMeter.reading?.basis == .typical }
        XCTAssertTrue(try XCTUnwrap(controller.sMeter.reading).name.hasPrefix("about S"))
        let offset = try XCTUnwrap(controller.sMeterReference()?.offset)
        controller.setSquelch(on: true)
        controller.setSquelch(place: SMeterScale.position(dBm: -85, atHz: controller.audio.demod.vfoFrequency))
        let setting = try XCTUnwrap(controller.audio.demod.squelchDB)
        XCTAssertEqual(setting, -85 - offset, accuracy: 1e-6)
        XCTAssertEqual(controller.sMeter.squelch?.text, "opens at S7, \u{2212}85 dBm")

        // 10 dB less gain: the demodulator's threshold goes down with it.
        receiver.gain = 40
        controller.refreshSMeter()
        XCTAssertEqual(controller.audio.demod.squelchDB, setting, "the setting stays")
        XCTAssertEqual(try XCTUnwrap(controller.effectiveSquelchDB), setting - 10, accuracy: 1e-6)
        XCTAssertEqual(controller.sMeter.squelch?.text, "opens at S7, \u{2212}85 dBm")
        // What is saved is the threshold at the gain it is saved with.
        XCTAssertEqual(try XCTUnwrap(controller.memoryOfNow().sound?.squelchDB), setting - 10, accuracy: 1e-6)
        controller.settleSquelch()
        XCTAssertEqual(try XCTUnwrap(controller.audio.demod.squelchDB), setting - 10, accuracy: 1e-6)
        XCTAssertEqual(controller.sMeter.squelch?.text, "opens at S7, \u{2212}85 dBm")
        controller.nudgeSquelch(dB: 1)
        XCTAssertEqual(controller.sMeter.squelch?.text, "opens at S7, \u{2212}84 dBm")
        controller.setAudioEnabled(false)
        controller.refreshSMeter()
        XCTAssertNil(controller.sMeter.reading)
    }
}

/// The simulated receiver, reporting a gain the test sets.
private struct GainDriver: ReceiverDriver {
    let name = "Simulated"
    let reportsGain: Bool
    let inner = SimulatedReceiverDriver()
    var unavailableReason: String? { nil }
    func devices() throws -> [ReceiverDeviceInfo] { try inner.devices() }
    func open(_ device: ReceiverDeviceInfo, settings: [ReceiverSettings], profile: ReceiverProfile?) throws -> any ReceiverSource {
        let receiver = try inner.open(device, settings: settings, profile: profile)
        return reportsGain ? GainReceiver(inner: receiver) : receiver
    }
}

private final class GainReceiver: ReceiverSource, SystemGainReporting, @unchecked Sendable {
    let inner: any ReceiverSource
    private let lock = NSLock()
    private var dB = 50.0
    init(inner: any ReceiverSource) { self.inner = inner }

    var gain: Double {
        get { lock.withLock { dB } }
        set { lock.withLock { dB = newValue } }
    }
    var systemGainDB: [Int: Double] { [0: gain] }

    var profile: ReceiverProfile { inner.profile }
    var info: SignalSourceInfo { inner.info }
    var state: ReceiverState { inner.state }
    var channelSettings: [ReceiverSettings] { inner.channelSettings }
    func apply(_ settings: [ReceiverSettings]) throws { try inner.apply(settings) }
    func stop() { inner.stop() }
    func close() { inner.close() }
    func makeBlockStream() -> AsyncStream<IQBlock> { inner.makeBlockStream() }
}
#endif

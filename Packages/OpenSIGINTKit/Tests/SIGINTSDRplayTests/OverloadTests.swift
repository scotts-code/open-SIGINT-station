// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import SIGINTProfiles
import SIGINTSources
@testable import SIGINTSDRplay
import XCTest

final class OverloadTests: XCTestCase {
    /// An overload in a session that is replaced never gets its "cleared"
    /// message, so a restart must not carry it over (the flag stayed on after
    /// a self-test went back to the user's tuner).
    func testARestartForgetsTheLastSessionsOverload() throws {
        let settings = ReceiverSettings(sampleRate: 2e6, centerFrequencyHz: 100e6, inputName: "Tuner 2 50 ohm",
                                        modeName: "single tuner", gain: .fixed(dB: 40))
        let device = ReceiverDeviceInfo(id: "test", driverName: "SDRplay", name: "RSPduo", profileID: ReceiverProfile.rspduo.id)
        let receiver = try SDRplayReceiver(device: device, profile: .rspduo, settings: [settings])
        receiver.sink.overload(channel: 0, detected: true)
        XCTAssertEqual(receiver.overloadedChannels, [0])
        // No receiver is attached, so the start itself fails.
        _ = receiver.makeBlockStream()
        XCTAssertEqual(receiver.overloadedChannels, [])
        receiver.close()
    }

    func testAnOverloadLastsUntilItIsCleared() {
        let sink = StreamSink()
        sink.overload(channel: 1, detected: true)
        sink.update([])
        XCTAssertEqual(sink.overloaded, [1])
        sink.overload(channel: 1, detected: false)
        XCTAssertEqual(sink.overloaded, [])
    }

    /// Receiver AGC's gain reports are kept per channel, and a new session
    /// starts without the last one's.
    func testAGCGainReportsAreKeptUntilTheNextSession() {
        let sink = StreamSink()
        sink.gainChanged(channel: 0, reductionDB: 38)
        sink.gainChanged(channel: 1, reductionDB: 25)
        sink.gainChanged(channel: 0, reductionDB: 41)
        XCTAssertEqual(sink.agcGainReduction, [0: 41, 1: 25])
        sink.systemGainChanged(channel: 1, dB: 61.25)
        XCTAssertEqual(sink.systemGain, [1: 61.25])
        sink.sessionWillStart()
        XCTAssertEqual(sink.agcGainReduction, [:])
        XCTAssertEqual(sink.systemGain, [:])
    }
}

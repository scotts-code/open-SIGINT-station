// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import SIGINTAnalysis
@testable import SIGINTUI
import XCTest

final class LineSettingsTests: XCTestCase {
    private func settings(channel: Int, center: Double, rate: Double = 2e6) -> LineSettings {
        LineSettings(bins: 8_192, window: .blackmanHarris, averaging: 0.5, sampleRate: rate, centerFrequency: center,
                     channel: channel, receiver: nil)
    }

    func testTunerSwitchSaysWhichTuner() {
        let note = settings(channel: 0, center: 7.15e6).change(to: settings(channel: 1, center: 144.204156e6))
        XCTAssertTrue(note.hasPrefix("switched to Tuner 2 at 144.204"), note)
        XCTAssertFalse(note.contains("retuned"), note)
        XCTAssertFalse(note.contains("gain or input"), note)
        let back = settings(channel: 1, center: 144.2e6).change(to: settings(channel: 0, center: 7.15e6, rate: 1e6))
        XCTAssertTrue(back.hasPrefix("switched to Tuner 1"), back)
        XCTAssertTrue(back.contains("rate"), back)
    }

    func testRetuneOnOneTuner() {
        let note = settings(channel: 0, center: 7.15e6).change(to: settings(channel: 0, center: 7.2e6))
        XCTAssertTrue(note.hasPrefix("retuned to 7.2"), note)
    }
}

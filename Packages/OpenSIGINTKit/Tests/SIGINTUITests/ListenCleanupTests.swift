// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
@testable import SIGINTUI
import XCTest

/// The noise blanker and automatic notch settings.
@MainActor
final class ListenCleanupTests: XCTestCase {
    func testSettingsSavedBeforeTheyExistedStillOpen() async throws {
        var audio = AudioSettings()
        audio.volume = 0.3
        var old = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(audio)) as? [String: Any])
        XCTAssertNil(old["notch"])
        old["blankerDB"] = nil
        let opened = try JSONDecoder().decode(AudioSettings.self, from: JSONSerialization.data(withJSONObject: old))
        XCTAssertEqual(opened, audio)
        XCTAssertNil(opened.blankerDB)
        XCTAssertFalse(opened.automaticNotch)

        audio.blankerDB = 15
        audio.automaticNotch = true
        XCTAssertEqual(try JSONDecoder().decode(AudioSettings.self, from: JSONEncoder().encode(audio)), audio)
    }

    /// The digital decoders read the signal themselves, and Listen hides both
    /// switches, so neither may act; they come back with an analog mode.
    func testBothRestInADigitalMode() async {
        var audio = AudioSettings()
        audio.blankerDB = 15
        audio.automaticNotch = true
        for mode in DigitalMode.allCases {
            audio.setMode(.digital(mode))
            XCTAssertNil(audio.blankerInUse)
            XCTAssertFalse(audio.notchInUse)
        }
        audio.setMode(.analog(.am))
        XCTAssertEqual(audio.blankerInUse, 15)
        XCTAssertTrue(audio.notchInUse)
    }

    func testResetTurnsBothOff() async {
        let station = StationController()
        station.audio.blankerDB = 15
        station.audio.automaticNotch = true
        let changed = station.changedSettings(in: .listen).map(\.summary)
        XCTAssertTrue(changed.contains("Noise blanker: 15 dB, default off"), "\(changed)")
        XCTAssertTrue(changed.contains("Automatic notch: on, default off"), "\(changed)")
        var listening = station.audio
        listening.enabled = true
        XCTAssertTrue(StationController.describe(listening).contains("noise blanker 15 dB, automatic notch"))
        station.resetToDefaults(.listen)
        XCTAssertNil(station.audio.blankerDB)
        XCTAssertFalse(station.audio.automaticNotch)
    }
}
#endif

// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import SIGINTProfiles
import XCTest

final class NotchWarningTests: XCTestCase {
    private func settings(input: String, rfNotch: Bool) -> ReceiverSettings {
        var settings = ReceiverSettings(sampleRate: 2e6, centerFrequencyHz: 103.5e6, inputName: input)
        settings.driverOptions = ["sdrplay.rfNotch": rfNotch ? 1 : 0]
        return settings
    }

    func testFMStationInsideTheSwitchedOnNotchIsCaught() throws {
        let filters = ReceiverFilter.rspduoNotches
        let hit = try XCTUnwrap(ReceiverFilter.notch(covering: 103.5e6, filters: filters,
                                                     settings: settings(input: "Tuner 1 50 ohm", rfNotch: true)))
        XCTAssertEqual(hit.filter.id, "rspduo-broadcast-notch")
        XCTAssertEqual(hit.stopband.rejectionDB, 50, "the deepest stopband covering 103.5 MHz")
    }

    func testNoWarningWhenOffOnAnotherInputOrOutsideTheNotch() {
        let filters = ReceiverFilter.rspduoNotches
        XCTAssertNil(ReceiverFilter.notch(covering: 103.5e6, filters: filters, settings: settings(input: "Tuner 1 50 ohm", rfNotch: false)))
        XCTAssertNil(ReceiverFilter.notch(covering: 103.5e6, filters: filters, settings: settings(input: "Tuner 1 Hi-Z", rfNotch: true)))
        XCTAssertNil(ReceiverFilter.notch(covering: 14.2e6, filters: filters, settings: settings(input: "Tuner 1 50 ohm", rfNotch: true)))
        // The FM notch's 3 dB skirt over 2 m is too small to warn about.
        XCTAssertNil(ReceiverFilter.notch(covering: 146e6, filters: filters, settings: settings(input: "Tuner 1 50 ohm", rfNotch: true)))
    }
}

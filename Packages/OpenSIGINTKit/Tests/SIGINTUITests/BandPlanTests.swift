// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTAudio
import SIGINTCore
import SIGINTDecode
import SIGINTIdentify
@testable import SIGINTUI
import XCTest

/// The band plan file behind the Band menu, and the usual listening mode.
final class BandPlanTests: XCTestCase {
    /// Saved sessions refer to bands by group and name, and scans by their
    /// limits, so an edit to the file must not move or rename them unnoticed.
    func testMenuBandsKeepTheirNamesAndLimits() async {
        let expected: [(String, String, Double, Double, DemodMode)] = [
            ("Broadcast", "LW", 0.148, 0.285, .am),
            ("Broadcast", "MW", 0.53, 1.71, .am),
            ("Broadcast", "FM broadcast", 88.0, 108.0, .wfm),
            ("Shortwave broadcast", "SW 120 m", 2.3, 2.5, .am),
            ("Shortwave broadcast", "SW 90 m", 3.2, 3.4, .am),
            ("Shortwave broadcast", "SW 75 m", 3.9, 4.0, .am),
            ("Shortwave broadcast", "SW 60 m", 4.75, 5.06, .am),
            ("Shortwave broadcast", "SW 49 m", 5.9, 6.2, .am),
            ("Shortwave broadcast", "SW 41 m", 7.2, 7.45, .am),
            ("Shortwave broadcast", "SW 31 m", 9.4, 9.9, .am),
            ("Shortwave broadcast", "SW 25 m", 11.6, 12.1, .am),
            ("Shortwave broadcast", "SW 22 m", 13.57, 13.87, .am),
            ("Shortwave broadcast", "SW 19 m", 15.1, 15.8, .am),
            ("Shortwave broadcast", "SW 16 m", 17.48, 17.9, .am),
            ("Shortwave broadcast", "SW 13 m", 21.45, 21.85, .am),
            ("Amateur HF", "160 m", 1.8, 2.0, .lsb),
            ("Amateur HF", "80 m", 3.5, 4.0, .lsb),
            ("Amateur HF", "60 m", 5.3305, 5.4065, .usb),
            ("Amateur HF", "40 m", 7.0, 7.3, .lsb),
            ("Amateur HF", "30 m", 10.1, 10.15, .cw),
            ("Amateur HF", "20 m", 14.0, 14.35, .usb),
            ("Amateur HF", "17 m", 18.068, 18.168, .usb),
            ("Amateur HF", "15 m", 21.0, 21.45, .usb),
            ("Amateur HF", "12 m", 24.89, 24.99, .usb),
            ("Amateur HF", "10 m", 28.0, 29.7, .usb),
            ("Amateur VHF/UHF", "6 m", 50.0, 54.0, .usb),
            ("Amateur VHF/UHF", "2 m", 144.0, 148.0, .nfm),
            ("Amateur VHF/UHF", "1.25 m", 222.0, 225.0, .nfm),
            ("Amateur VHF/UHF", "70 cm", 420.0, 450.0, .nfm),
            ("Amateur VHF/UHF", "33 cm", 902.0, 928.0, .nfm),
            ("Aviation & marine", "Airband", 118.0, 137.0, .am),
            ("Aviation & marine", "Marine VHF", 156.0, 162.025, .nfm),
            ("Aviation & marine", "NOAA weather radio", 162.4, 162.55, .nfm),
            ("Aviation & marine", "ADS-B 1090", 1089.0, 1091.0, .am),
            ("Personal radio", "CB", 26.965, 27.405, .am),
            ("Personal radio", "MURS", 151.82, 154.6, .nfm),
            ("Personal radio", "FRS/GMRS", 462.55, 467.725, .nfm),
            ("ISM & data", "Radiosondes", 400.0, 406.0, .nfm),
            ("ISM & data", "ISM 433 MHz", 433.05, 434.79, .nfm),
            ("ISM & data", "LoRa / Meshtastic (US)", 902.0, 928.0, .nfm),
        ]
        let fixed = BandPlan.presets.filter { $0.group != "Time signals" }
        XCTAssertEqual(fixed.count, expected.count)
        for (group, name, lower, upper, mode) in expected {
            let band = BandPreset(name, group: group, lowerMHz: lower, upperMHz: upper, mode: mode)
            XCTAssertTrue(fixed.contains(band), name)
        }
        let times = BandPlan.presets(in: "Time signals")
        XCTAssertEqual(times.map(\.name), ["WWV 2.5 MHz", "WWV 5 MHz", "WWV 10 MHz", "WWV 15 MHz", "WWV 20 MHz", "WWV 25 MHz"])
        for band in times { XCTAssertEqual(band.widthHz, 10_000, accuracy: 0.01, band.name) }
    }

    func testEveryModeInTheFileIsAListeningMode() async {
        let table = BandPlan.table
        var modes = table.bands.compactMap(\.mode)
        modes += table.segments.compactMap(\.mode)
        modes += table.channels.compactMap(\.mode)
        XCTAssertFalse(modes.isEmpty)
        for mode in Set(modes) { XCTAssertNotNil(DemodMode(rawValue: mode), mode) }
    }

    /// Private bands take their limits from the privacy policy by name, and
    /// every private band has a name to show.
    func testPrivateBandsMatchThePolicy() async {
        let named = Set(BandPlan.table.bands.compactMap(\.privateBand))
        XCTAssertEqual(named, Set(PrivacyPolicy.usDefault.blockedBands.map(\.name)))
    }

    func testUsualListening() async throws {
        let expected: [(Double, DemodMode, String)] = [
            (14.020, .cw, "CW"), (14.074, .usb, "FT8"), (14.0956, .usb, "WSPR"), (14.250, .usb, "SSB"), (14.286, .am, "AM calling"),
            (7.200, .lsb, "SSB"), (144.200, .usb, "SSB calling"), (144.390, .nfm, "APRS"), (146.520, .nfm, "FM simplex calling"),
            (146.940, .nfm, "FM repeater outputs"), (27.185, .am, "Highway calling, ch. 19"), (98.1, .wfm, "FM and HD Radio"),
            (9.650, .am, "Shortwave broadcast 31 m"), (10.0, .am, "WWV 10 MHz time signal"), (121.5, .am, "Aircraft emergency"),
            (125.0, .am, "AM voice"), (156.8, .nfm, "Distress and calling, ch. 16"), (162.55, .nfm, "Weather broadcast"),
        ]
        for (megahertz, mode, entry) in expected {
            let usual = try XCTUnwrap(BandPlan.usualListening(at: megahertz * 1e6), "\(megahertz)")
            XCTAssertEqual(usual.mode, mode, "\(megahertz)")
            XCTAssertEqual(usual.entry, entry, "\(megahertz)")
        }
        // The whole FT8 range fits only a filter wider than SSB's default.
        XCTAssertEqual(BandPlan.usualListening(at: 14.074e6)?.filterWidth, 3_000)
        XCTAssertNil(BandPlan.usualListening(at: 14.250e6)?.filterWidth)
    }

    func testNoUsualModeWhereThePlanCannotSay() async {
        // Private bands, TV, amateur TV, a gap between data and phone, and
        // nothing listed.
        for megahertz in [882.0, 1_950.0, 46.6, 180.0, 428.0, 14.130, 3_000.0] {
            XCTAssertNil(BandPlan.usualListening(at: megahertz * 1e6), "\(megahertz)")
        }
    }
}

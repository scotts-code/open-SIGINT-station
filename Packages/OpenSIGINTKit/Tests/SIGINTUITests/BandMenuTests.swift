// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import SIGINTProfiles
import SIGINTSources
@testable import SIGINTUI
import XCTest

/// The Band menu's data: labels with centre frequencies, service groups,
/// the Recent list and greying out bands the receiver cannot tune.
@MainActor
final class BandMenuTests: XCTestCase {
    func testLabelsShowTheCentreFrequency() async throws {
        func label(_ name: String) throws -> String {
            BandPlan.menuLabel(for: try XCTUnwrap(BandPlan.presets.first { $0.name == name }, name))
        }
        XCTAssertEqual(try label("SW 31 m"), "SW 31 m (9.65 MHz)")
        XCTAssertEqual(try label("LW"), "LW (216.5 kHz)")
        XCTAssertEqual(try label("FM broadcast"), "FM broadcast (98 MHz)")
        XCTAssertEqual(try label("20 m"), "20 m (14.175 MHz)")
        XCTAssertEqual(try label("ADS-B 1090"), "ADS-B 1090 (1090 MHz)")
        // The name already says the frequency, so it is not repeated.
        XCTAssertEqual(try label("WWV 10 MHz"), "WWV 10 MHz")
        XCTAssertEqual(try label("WWV 2.5 MHz"), "WWV 2.5 MHz")
    }

    func testEveryBandIsInAListedGroupOnce() async {
        XCTAssertEqual(Set(BandPlan.presets.map(\.group)), Set(BandPlan.groups))
        XCTAssertEqual(Set(BandPlan.presets.map(\.id)).count, BandPlan.presets.count)
        // No submenu is as long as the old flat list.
        for group in BandPlan.groups {
            XCTAssertLessThanOrEqual(BandPlan.presets(in: group).count, 12, group)
        }
    }

    func testTunableRanges() async throws {
        let hf = [FrequencyRange(lowerHz: 1.8e6, upperHz: 30e6)]
        let band = { (name: String) in try XCTUnwrap(BandPlan.presets.first { $0.name == name }) }
        XCTAssertTrue(BandPlan.isTunable(try band("40 m"), ranges: hf))
        XCTAssertFalse(BandPlan.isTunable(try band("2 m"), ranges: hf))
        XCTAssertFalse(BandPlan.isTunable(try band("LW"), ranges: hf))
        // A band that only overlaps the edge of the range still counts.
        XCTAssertTrue(BandPlan.isTunable(try band("160 m"), ranges: [FrequencyRange(lowerHz: 1.9e6, upperHz: 30e6)]))
        // With no receiver open, nothing is greyed out.
        XCTAssertTrue(BandPlan.isTunable(try band("2 m"), ranges: []))
    }

    func testRecentBandsKeepTheLastFiveAndPersist() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        func make() -> StationController {
            StationController(drivers: [SimulatedReceiverDriver()],
                              profileDirectory: directory.appendingPathComponent("Profiles"),
                              recordingsDirectory: directory.appendingPathComponent("Recordings"),
                              historyRows: 64,
                              sessionURL: directory.appendingPathComponent("session.json"))
        }
        let controller = make()
        XCTAssertTrue(controller.canTune(BandPlan.presets[0]), "No receiver open: every band is tunable")
        let picks = ["160 m", "80 m", "40 m", "20 m", "15 m", "10 m", "40 m"]
        for name in picks {
            controller.noteRecentBand(try XCTUnwrap(BandPlan.presets.first { $0.name == name }))
        }
        XCTAssertEqual(controller.recentBands.map(\.name), ["40 m", "10 m", "15 m", "20 m", "80 m"])
        controller.saveSession()

        let reopened = make()
        XCTAssertEqual(reopened.recentBands.map(\.name), ["40 m", "10 m", "15 m", "20 m", "80 m"])
    }
}
#endif

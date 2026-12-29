// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import SIGINTDisplay
import XCTest

final class RetuneAndPlacementTests: XCTestCase {
    func testRetunesCloseTogetherJoin() {
        // 30 lines a second: 1.5 s is 45 lines.
        XCTAssertTrue(RetuneRun.joins(line: 110, previousStep: 100, linesPerSecond: 30))
        XCTAssertTrue(RetuneRun.joins(line: 145, previousStep: 100, linesPerSecond: 30))
        XCTAssertFalse(RetuneRun.joins(line: 146, previousStep: 100, linesPerSecond: 30))
        XCTAssertFalse(RetuneRun.joins(line: 100, previousStep: 100, linesPerSecond: 30))
    }

    private func line(center: Double?) -> HistoryLine {
        HistoryLine(time: 0, sampleIndex: 0, samplesPerLine: 4, centerFrequency: center, sampleRate: 2e6,
                    levels: [0, 50, 100, 150], floorDB: -100, ceilingDB: -40)
    }

    func testFollowingTuningKeepsFrequencies() {
        let placed = line(center: 10e6).placed(followingTuning: true, currentCenter: 11e6)
        XCTAssertEqual(placed.span, 9e6 ... 11e6)
    }

    func testClassicKeepsScreenPlace() {
        let original = line(center: 10e6)
        let placed = original.placed(followingTuning: false, currentCenter: 11e6)
        XCTAssertEqual(placed.span, 10e6 ... 12e6)
        // The same column of levels sits under the same screen position.
        XCTAssertEqual(placed.level(at: 10.1e6), original.level(at: 9.1e6))
    }

    func testClassicLeavesUnknownCenterAlone() {
        XCTAssertNil(line(center: nil).placed(followingTuning: false, currentCenter: 11e6).centerFrequency)
        XCTAssertEqual(line(center: 10e6).placed(followingTuning: false, currentCenter: nil).centerFrequency, 10e6)
    }
}

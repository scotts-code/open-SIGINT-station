// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import SIGINTDisplay
import SIGINTSources
import SIGINTStation
import XCTest
@testable import SIGINTUI

/// The waterfall's time zoom: where lines are, and what stays put.
/// All tests are async: Linux test discovery stops on a @MainActor class
/// whose tests are all sync.
@MainActor
final class TimeZoomTests: XCTestCase {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent("time-zoom-\(UUID().uuidString)")

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: directory) }

    /// 64 rows, `lines` lines of 30 a second in the history.
    private func makeController(lines: Int) -> StationController {
        let controller = StationController(drivers: [SimulatedReceiverDriver()],
                                           profileDirectory: directory.appendingPathComponent("Profiles"),
                                           recordingsDirectory: directory.appendingPathComponent("Recordings"),
                                           historyRows: 64,
                                           sessionURL: directory.appendingPathComponent("session.json"))
        var history = DisplayHistory(capacity: 27_000)
        for number in 0 ..< lines {
            history.append(HistoryLine(time: Double(number) / 30, sampleIndex: number * 1_000, samplesPerLine: 1_000,
                                       centerFrequency: 7e6, sampleRate: 1e6, levels: [UInt8](repeating: 100, count: 16),
                                       floorDB: -110, ceilingDB: -40))
        }
        controller.displayHistory = history
        controller.viewport = FrequencyViewport(centerFrequency: 7e6, sampleRate: 1e6)
        return controller
    }

    func testMoreTimePutsMoreLinesOnScreen() async throws {
        let controller = makeController(lines: 2_000)
        XCTAssertEqual(controller.linesOnScreen, 64)
        controller.changeTimeScale(by: 3)
        XCTAssertEqual(controller.linesOnScreen, 512)
        XCTAssertTrue(controller.isFollowingLive)
        // Line 1,999 ends the row 1,992 to 1,999.
        XCTAssertEqual(controller.fraction(ofLine: 1_999), 0)
        XCTAssertEqual(controller.fraction(ofLine: 1_999 - 256), 0.5)
        XCTAssertEqual(controller.lineNumber(atFraction: 0.5), 1_999 - 256)
        XCTAssertEqual(controller.secondsOnScreen(), 512.0 / 30, accuracy: 1e-9)
        controller.changeTimeScale(by: -5)
        XCTAssertEqual(controller.linesOnScreen, 16)
        controller.setTimeScale(step: 99)
        XCTAssertGreaterThanOrEqual(controller.linesOnScreen, 27_000)
        XCTAssertFalse(controller.canShowMoreTime)
    }

    func testRowsNotFullYetNeverGiveLinesToCome() async throws {
        let controller = makeController(lines: 1_997)
        controller.changeTimeScale(by: 3)
        XCTAssertEqual(controller.lineNumber(atFraction: 0), 1_996)
        XCTAssertEqual(controller.fraction(ofLine: 1_999), 0)
        XCTAssertNotNil(controller.lineTime(atFraction: 0))
    }

    func testAScrolledViewKeepsTheLineUnderThePointer() async throws {
        let controller = makeController(lines: 5_000)
        controller.showHistory(topLine: 3_000)
        for (steps, fraction) in [(4, 0.25), (-2, 0.7), (-3, 0.5)] {
            let before = try XCTUnwrap(controller.lineNumber(atFraction: fraction))
            controller.changeTimeScale(by: steps, keeping: fraction)
            let after = try XCTUnwrap(controller.lineNumber(atFraction: fraction))
            XCTAssertLessThanOrEqual(abs(after - before), 2 * controller.timeScale.linesPerRow, "\(steps)")
        }
    }

    func testTimeLabelsStayOnTheirLines() async throws {
        let controller = makeController(lines: 20_000)
        controller.setTimeScale(step: 7)
        let ticks = controller.timeTicks(height: 700)
        XCTAssertGreaterThan(ticks.count, 2)
        for tick in ticks {
            let time = controller.time(ofLine: tick.line) ?? 0
            XCTAssertGreaterThanOrEqual(time, tick.time)
            XCTAssertLessThan(time - tick.time, 128.0 / 30, "within its row")
        }
        // The labels stay readable: at least the usual spacing apart.
        let places = ticks.compactMap { controller.fraction(ofLine: $0.line) }.map { $0 * 700 }
        for (a, b) in zip(places, places.dropFirst()) { XCTAssertGreaterThan(b - a, 55) }
    }

    func testTheReadoutGivesTheLevelTheRowShows() async throws {
        let controller = makeController(lines: 0)
        for number in 0 ..< 256 {
            let db: Float = (96 ..< 160).contains(number) ? -80 : -100
            controller.displayHistory.append(HistoryLine(time: Double(number) / 30, sampleIndex: number, samplesPerLine: 1,
                                                         centerFrequency: 7e6, sampleRate: 1e6,
                                                         levels: [UInt8](repeating: DisplayHistory.byte(level: db), count: 16),
                                                         floorDB: -110, ceilingDB: -40))
        }
        XCTAssertEqual(try XCTUnwrap(controller.shownLevel(ofLine: 3, at: 7e6)), -100, accuracy: 0.5)
        controller.timeScale = TimeScale(step: 8)
        XCTAssertEqual(try XCTUnwrap(controller.shownLevel(ofLine: 3, at: 7e6)), -80, accuracy: 0.5)
    }

    func testDurationsReadPlainly() async throws {
        XCTAssertEqual([4.27, 34.1, 68.3, 136.5, 546, 8_738].map(StationController.durationText),
                       ["4.3 s", "34 s", "68 s", "2.3 min", "9.1 min", "2.4 h"])
    }
}

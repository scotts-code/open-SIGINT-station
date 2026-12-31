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
        XCTAssertEqual([4.27, 8, 34.1, 59.6, 68.3, 120, 136.5, 546, 3_599.7, 8_738].map(StationController.durationText),
                       ["4.3 s", "8 s", "34 s", "1 min", "1 min 8 s", "2 min", "2 min 17 s", "9 min 6 s", "1 h", "2 h 26 min"])
    }

    func testStepsAreNamedByLinesPerRow() async throws {
        let controller = makeController(lines: 10)
        let seconds = [-1, 0, 2].map { StationController.durationText(controller.secondsOnScreen(step: $0)) }
        XCTAssertEqual([-1, 0, 2].map { controller.timeStepText($0) },
                       ["1 line over 2 rows (\(seconds[0]))", "1 line/row (\(seconds[1]))", "4 lines/row (\(seconds[2]))"])
        XCTAssertEqual(controller.timeStepText(), controller.timeStepText(0))
        XCTAssertEqual(StationController.rowText(TimeScale(step: 7)), "128 lines/row")
    }

    /// Check Signal compares the receiver centers two markers were placed at:
    /// a marker on the waterfall keeps that of the line drawn under it.
    func testAMarkerKeepsTheCenterOfTheLineUnderIt() async throws {
        let controller = makeController(lines: 1_500)
        // Retuned to 9 MHz for the last 500 lines.
        for number in 1_500 ..< 2_000 {
            controller.displayHistory.append(HistoryLine(time: Double(number) / 30, sampleIndex: number * 1_000, samplesPerLine: 1_000,
                                                         centerFrequency: 9e6, sampleRate: 1e6, levels: [UInt8](repeating: 100, count: 16),
                                                         floorDB: -110, ceilingDB: -40))
        }
        controller.viewport = FrequencyViewport(centerFrequency: 9e6, sampleRate: 1e6)
        func place(atLine number: Int) throws -> MeasureMarker {
            // The middle of the line, so rounding can't take its neighbor.
            let fraction = try XCTUnwrap(controller.fraction(ofLine: number)) + 0.5 / Double(controller.linesOnScreen)
            XCTAssertTrue((0 ... 1).contains(fraction), "line \(number) is on screen")
            controller.placeWaterfallMarker(frequency: 7.1e6, fraction: fraction)
            return try XCTUnwrap(controller.markers.last)
        }

        controller.changeTimeScale(by: 5)
        XCTAssertEqual(controller.linesOnScreen, 2_048)
        for (number, center) in [(1_900, 9e6), (1_501, 9e6), (1_498, 7e6), (600, 7e6)] {
            let marker = try place(atLine: number)
            let tuning = try XCTUnwrap(marker.tuning)
            XCTAssertEqual(tuning.centerHz, center, "line \(number)")
            XCTAssertEqual(tuning.sampleRateHz, 1e6)
            XCTAssertEqual(tuning.resolutionHz, 1e6 / 16)
            XCTAssertEqual(marker.time, Double(number) / 1_000)
        }

        // Held back at one line a row, all from before the retune.
        controller.changeTimeScale(by: -5)
        controller.scrollHistory(byLines: 700)
        XCTAssertFalse(controller.isFollowingLive)
        let held = try place(atLine: 1_280)
        XCTAssertEqual(held.tuning?.centerHz, 7e6)
        XCTAssertEqual(held.time, 1.28)
    }
}

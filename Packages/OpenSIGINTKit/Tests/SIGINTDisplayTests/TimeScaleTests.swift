// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import XCTest
@testable import SIGINTDisplay

final class TimeScaleTests: XCTestCase {
    func testStepsSetTheLinesOnScreen() {
        XCTAssertEqual(TimeScale().linesOnScreen(rows: 1_024), 1_024)
        XCTAssertEqual(TimeScale(step: 4).linesOnScreen(rows: 1_024), 16_384)
        XCTAssertEqual(TimeScale(step: 4).shownRows(of: 1_024), 1_024)
        XCTAssertEqual(TimeScale(step: -2).linesOnScreen(rows: 1_024), 256)
        XCTAssertEqual(TimeScale(step: -2).shownRows(of: 1_024), 256)
        XCTAssertEqual(TimeScale(step: -9).step, -TimeScale.maximumStretch)
        XCTAssertEqual(TimeScale.largestUsefulStep(lines: 500, rows: 1_024), 0)
        XCTAssertEqual(TimeScale.largestUsefulStep(lines: 27_000, rows: 1_024), 5)
    }

    func testRowsKeepTheSameLinesAsNewOnesArrive() {
        let scale = TimeScale(step: 3)
        XCTAssertEqual(scale.lines(inRow: scale.row(ofLine: 100)), 96 ... 103)
        XCTAssertEqual(scale.topLine(holding: 96), 103)
        XCTAssertEqual(scale.topLine(holding: 103), 103)
        XCTAssertEqual(scale.topLine(holding: 104), 111)
        XCTAssertEqual(scale.row(ofLine: -1), -1)
        XCTAssertEqual(scale.lines(inRow: -1), -8 ... -1)
        XCTAssertEqual(TimeScale(step: -1).topLine(holding: 7), 7)
    }

    private func line(_ number: Int, center: Double = 7e6, levels: [Float]) -> HistoryLine {
        HistoryLine(time: Double(number) / 30, sampleIndex: number * 1_000, samplesPerLine: 1_000, centerFrequency: center,
                    sampleRate: 1e6, levels: levels.map { DisplayHistory.byte(level: $0) }, floorDB: -110, ceilingDB: -40)
    }

    func testUpToASecondIsAveragedInPower() throws {
        var groups = LineGroups(linesPerSecond: 30)
        XCTAssertEqual(groups.linesPerRun, 32)
        // One line in four 20 dB up: 0.25 * 100 + 0.75 = 25.75, or 14.1 dB.
        let out = groups.combined(0 ... 3, newest: 3) { self.line($0, levels: [$0 == 1 ? -80 : -100, -90]) }
        XCTAssertEqual(out.count, 1)
        let levels = try XCTUnwrap(out.first).levels.map { DisplayHistory.level(byte: $0) }
        XCTAssertEqual(levels[0], -85.9, accuracy: 0.8)
        XCTAssertEqual(levels[1], -90, accuracy: 0.8)
        XCTAssertEqual(out[0].time, 0.1, accuracy: 1e-9, "the newest line's")
    }

    func testAShortBlockKeepsItsLevelInALongRow() throws {
        var groups = LineGroups(linesPerSecond: 30)
        // 48 lines (1.6 s) 6 dB over the noise, in a row of 256 (8.5 s).
        let out = groups.combined(0 ... 255, newest: 255) { self.line($0, levels: [(90 ..< 138).contains($0) ? -94 : -100]) }
        let level = DisplayHistory.level(byte: try XCTUnwrap(out.first).levels[0])
        XCTAssertEqual(level, -94, accuracy: 0.8, "a plain average would be about -98")
    }

    func testEachTuningGetsItsOwnLine() {
        var groups = LineGroups(linesPerSecond: 30)
        let out = groups.combined(0 ... 63, newest: 63) {
            self.line($0, center: $0 < 20 ? 7e6 : 8e6, levels: [$0 < 20 ? -80 : -90])
        }
        XCTAssertEqual(out.map(\.centerFrequency), [8e6, 7e6])
        XCTAssertEqual(out.map { DisplayHistory.level(byte: $0.levels[0]) }.map { ($0 / 10).rounded() * 10 }, [-90, -80])
    }

    func testFinishedRunsAreReadOnceAndTheNewestAgain() {
        var groups = LineGroups(linesPerSecond: 30)
        var reads = 0
        func read(_ number: Int) -> HistoryLine? {
            reads += 1
            return number <= 70 ? line(number, levels: [-100]) : nil
        }
        _ = groups.combined(0 ... 127, newest: 70, line: read)
        XCTAssertEqual(groups.heldRuns, 2)
        reads = 0
        _ = groups.combined(0 ... 127, newest: 70, line: read)
        XCTAssertEqual(reads, 32, "only the run still filling")
        groups.dropRuns(before: 40)
        XCTAssertEqual(groups.heldRuns, 1)
        XCTAssertTrue(groups.combined(1_024 ... 1_151, newest: 70, line: read).isEmpty)
    }

    func testTheFinePartIsCombinedOnlyWhenAllLinesHaveIt() {
        var groups = LineGroups(linesPerSecond: 30)
        func read(_ number: Int, all: Bool) -> HistoryLine {
            var line = line(number, levels: [-100, -100])
            if all || number > 1 {
                line.detail = HistoryDetail(span: 7e6 ... 7.1e6, levels: [100, 100], floorDB: -120, ceilingDB: -50)
            }
            return line
        }
        XCTAssertEqual(groups.combined(0 ... 3, newest: 3) { read($0, all: true) }.first?.detail?.levels, [100, 100])
        XCTAssertNil(groups.combined(0 ... 3, newest: 3) { read($0, all: false) }.first?.detail)
    }
}

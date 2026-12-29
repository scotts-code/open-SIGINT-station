// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import SIGINTDisplay
import XCTest

final class WaterfallScrollingTests: XCTestCase {
    // MARK: Slots

    func testScrollingWritesOnlyTheLinesThatComeIntoView() {
        var slots = WaterfallSlots(rows: 100)
        // Live at line 999: the first frame fills every row.
        let first = slots.work(top: 999)
        XCTAssertEqual(first.count, 100)
        XCTAssertEqual(first.first, 999)
        first.forEach { slots.markWritten($0) }
        XCTAssertTrue(slots.work(top: 999).isEmpty)
        // A new live line: one row.
        XCTAssertEqual(slots.work(top: 1_000), [1_000])
        slots.markWritten(1_000)
        // Scrolling back 5 lines: the 5 older lines, nothing else.
        XCTAssertEqual(slots.work(top: 995), [900, 899, 898, 897, 896])
        slots.work(top: 995).forEach { slots.markWritten($0) }
        // And forward again (back to live): the 5 newest.
        XCTAssertEqual(slots.work(top: 1_000), [1_000, 999, 998, 997, 996])
    }

    func testRowsHoldingOtherLinesAreNotShown() {
        var slots = WaterfallSlots(rows: 10)
        (90 ... 99).forEach { slots.markWritten($0) }
        XCTAssertEqual(slots.shown(top: 99), [Bool](repeating: true, count: 10))
        // Jump back 3 lines without writing: three rows hold the wrong lines.
        let shown = slots.shown(top: 96)
        XCTAssertEqual(shown.filter { !$0 }.count, 3)
        XCTAssertFalse(shown[slots.row(ofLine: 87)])
        XCTAssertTrue(shown[slots.row(ofLine: 96)])
    }

    func testAZoomRedrawsStaleRowsAfterMissingOnesAndWithinALimit() {
        var slots = WaterfallSlots(rows: 10)
        (90 ... 99).forEach { slots.markWritten($0) }
        slots.markAllStale()
        // Stale rows still show.
        XCTAssertEqual(slots.shown(top: 99), [Bool](repeating: true, count: 10))
        XCTAssertFalse(slots.holdsFresh(99))
        XCTAssertEqual(slots.work(top: 100, limit: 3), [100, 99, 98])
        XCTAssertEqual(slots.work(top: 99).count, 10)
        slots.invalidate()
        XCTAssertNil(slots.line(inRow: 0))
        XCTAssertEqual(slots.row(ofLine: -1), 9)
    }

    // MARK: Column map

    func testColumnMapMatchesResample() {
        let levels = (0 ..< 1_000).map { UInt8(($0 * 37) % 256) }
        let line = HistoryLine(time: 0, sampleIndex: 0, samplesPerLine: 1_000, centerFrequency: 10e6, sampleRate: 2e6,
                               levels: levels, floorDB: -120, ceilingDB: -20)
        for visible in [9e6 ... 11e6, 9.5e6 ... 10.2e6, 10.5e6 ... 12e6, 8e6 ... 9e6] {
            for columns in [64, 512, 3_000] {
                let map = ColumnMap(span: line.span, stored: levels.count, visible: visible, columns: columns)
                XCTAssertTrue(map.fits(line))
                var out: [Float] = []
                map.resample(line, into: &out)
                XCTAssertEqual(out, DisplayHistory.resample(line, visible: visible, columns: columns), "\(visible) \(columns)")
            }
        }
    }

    // MARK: Time ticks

    func testTicksSitOnTheLinesWhereTheClockPassesRoundTimes() {
        // 4 lines a second from t = 100.1, newest first.
        let lines = (0 ..< 80).reversed().map { (number: $0, time: 100.1 + Double($0) * 0.25) }
        let ticks = TimeTicks.ticks(lines: lines, interval: 5)
        XCTAssertEqual(ticks.map(\.time), [115, 110, 105])
        for tick in ticks {
            let line = lines.first { $0.number == tick.line }!
            XCTAssertGreaterThanOrEqual(line.time, tick.time)
            XCTAssertLessThan(line.time - 0.25, tick.time)
        }
        // The same lines scrolled further down the screen keep their ticks.
        let older = Array(lines.dropFirst(10))
        XCTAssertEqual(TimeTicks.ticks(lines: older, interval: 5), ticks.filter { $0.line < 70 })
    }

    func testTickIntervalKeepsLabelsApart() {
        XCTAssertEqual(TimeTicks.interval(pointsPerSecond: 15, minimumSpacing: 70), 5)
        XCTAssertEqual(TimeTicks.interval(pointsPerSecond: 0.5, minimumSpacing: 70), 300)
        XCTAssertEqual(TimeTicks.interval(pointsPerSecond: 200, minimumSpacing: 70), 1)
    }

    func testScrollAccumulatorKeepsTheRemainder() {
        var scroll = ScrollAccumulator()
        var total = 0
        for _ in 0 ..< 10 { total += scroll.add(points: 0.3, linesPerPoint: 1) }
        XCTAssertEqual(total, 3)
        XCTAssertEqual(scroll.add(points: -5, linesPerPoint: 2), -10)
    }
}

// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import SIGINTDisplay
@testable import SIGINTUI
import XCTest

final class HistoryBurstsTests: XCTestCase {
    /// Times follow the sample count, not the jittery wall clock, and a
    /// change of settings starts a new grid.
    func testGridsSplitAtChangesAndKeepTime() async throws {
        var lines: [HistoryLine] = []
        for i in 0 ..< 60 {
            let second = i >= 40
            lines.append(HistoryLine(time: 1_000 + Double(i) * 0.1 + (i % 2 == 0 ? 0 : 0.03), sampleIndex: 5_000 + i * 200_000, samplesPerLine: 4_096,
                                     centerFrequency: second ? 7.5e6 : 7.2e6, sampleRate: 2_000_000, levels: [UInt8](repeating: 100, count: 1_000),
                                     floorDB: -100, ceilingDB: 0, segment: second ? 1 : 0))
        }
        let grids = HistoryBursts.grids(lines)
        XCTAssertEqual(grids.map(\.rows), [40, 20])
        XCTAssertEqual(grids[0].columnWidth, 2_000)
        XCTAssertEqual(grids[0].firstFrequency, 7.2e6 - 1e6 + 1_000)
        XCTAssertEqual(grids[0].times[39] - grids[0].times[0], 3.9, accuracy: 1e-9)
        XCTAssertEqual(grids[1].times[0], 4.0, accuracy: 0.05)
        XCTAssertEqual(grids[0].levels[0], DisplayHistory.level(byte: 100))
        XCTAssertTrue(HistoryBursts.schedule(lines).blocks.isEmpty)
        XCTAssertTrue(HistoryBursts.grids([]).isEmpty)
    }
}

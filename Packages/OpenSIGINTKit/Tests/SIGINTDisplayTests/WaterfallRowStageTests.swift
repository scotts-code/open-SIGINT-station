// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import SIGINTDisplay
import XCTest

final class WaterfallRowStageTests: XCTestCase {
    func testARowWrittenTwiceGoesOnceWithItsNewestValues() {
        var stage = WaterfallRowStage(columns: 2)
        stage.put([1, 2], row: 7)
        stage.put([3, 4, 99], row: 3)
        stage.put([5, 6], row: 7)
        XCTAssertEqual(stage.rows, [7, 3])
        XCTAssertEqual(stage.values, [5, 6, 3, 4])
        stage.put([1], row: 4)
        XCTAssertEqual(stage.rows, [7, 3], "too short a row is refused")
        stage.removeAll()
        XCTAssertTrue(stage.isEmpty)
        stage.put([8, 9], row: 3)
        XCTAssertEqual(stage.rows, [3])
        XCTAssertEqual(stage.values, [8, 9])
    }
}

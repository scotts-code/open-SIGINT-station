// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import SIGINTDisplay
import XCTest

final class FrequencyHistoryTests: XCTestCase {
    func testBackForwardAndANewPlaceDropsWhatWasAhead() {
        var history = FrequencyHistory()
        XCTAssertFalse(history.canGoBack)
        history.record(1e6); history.record(2e6); history.record(3e6)
        XCTAssertEqual(history.back(), 2e6)
        XCTAssertEqual(history.back(), 1e6)
        XCTAssertNil(history.back())
        XCTAssertEqual(history.forward(), 2e6)
        // Arriving where Back sent you adds nothing.
        history.record(2e6)
        XCTAssertEqual(history.entries, [1e6, 2e6, 3e6])
        history.record(5e6)
        XCTAssertEqual(history.entries, [1e6, 2e6, 5e6])
        XCTAssertFalse(history.canGoForward)
    }

    func testOldestGoFirst() {
        var history = FrequencyHistory(limit: 3)
        for f in [1.0, 2, 3, 4] { history.record(f * 1e6) }
        XCTAssertEqual(history.entries, [2e6, 3e6, 4e6])
        XCTAssertEqual(history.go(to: 0), 2e6)
        XCTAssertEqual(history.current, 2e6)
    }
}

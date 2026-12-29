// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import SIGINTDisplay
import XCTest

final class HistoryBarHandleTests: XCTestCase {
    /// Track from 100 to 500 (the waterfall part of the column).
    func testShortHistoryFillsTrackOnly() {
        // History shorter than the screen: the oldest line on screen maps far below the track.
        let place = HistoryBarHandle.frame(topY: 100, bottomY: 2_400, trackTop: 100, trackBottom: 500)
        XCTAssertEqual(place.top, 100)
        XCTAssertEqual(place.height, 400)
    }

    func testNormalHandleUnchanged() {
        let place = HistoryBarHandle.frame(topY: 200, bottomY: 260, trackTop: 100, trackBottom: 500)
        XCTAssertEqual(place.top, 200)
        XCTAssertEqual(place.height, 60)
    }

    func testMinimumHeightStaysOnTrack() {
        let place = HistoryBarHandle.frame(topY: 498, bottomY: 499, trackTop: 100, trackBottom: 500)
        XCTAssertEqual(place.height, 14)
        XCTAssertEqual(place.top, 486)
    }

    func testNeverAboveTrack() {
        let place = HistoryBarHandle.frame(topY: -50, bottomY: 300, trackTop: 100, trackBottom: 500)
        XCTAssertEqual(place.top, 100)
        XCTAssertEqual(place.height, 200)
    }
}

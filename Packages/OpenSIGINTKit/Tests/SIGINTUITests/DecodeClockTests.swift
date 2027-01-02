// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTOperations
import XCTest
@testable import SIGINTUI

@MainActor
final class DecodeClockTests: XCTestCase {
    private func date(_ iso: String) throws -> Date { try XCTUnwrap(ISO8601DateFormatter().date(from: iso)) }
    private func zone(_ name: String) throws -> TimeZone { try XCTUnwrap(TimeZone(identifier: name)) }

    func testTheDateShowsOnlyWhereTheDaysDiffer() async throws {
        let clock = DecodeClock(timeZone: try zone("America/New_York"))
        let noon = try date("2026-12-31T17:49:12Z")
        XCTAssertEqual(clock.utcText(noon), "17:49:12")
        XCTAssertEqual(clock.localText(noon), "12:49:12")
        XCTAssertEqual(clock.both(noon), "17:49:12 UTC (12:49:12 local)")
        // Evening: UTC is already on the next day, here also the next year.
        let evening = try date("2027-01-01T02:49:12Z")
        XCTAssertEqual(clock.utcText(evening), "Jan 1, 02:49:12")
        XCTAssertEqual(clock.localText(evening), "Dec 31, 21:49:12")
        XCTAssertTrue(clock.full(evening).hasPrefix("Jan 1, 2027, 02:49:12 UTC\nDec 31, 2026, 21:49:12 local time ("))
        // Midnight itself, on both sides.
        XCTAssertEqual(clock.localText(try date("2026-12-31T04:59:59Z")), "Dec 30, 23:59:59")
        XCTAssertEqual(clock.localText(try date("2026-12-31T05:00:00Z")), "00:00:00")
    }

    func testEastOfUTCAndSummerTime() async throws {
        let tokyo = DecodeClock(timeZone: try zone("Asia/Tokyo"))
        let late = try date("2026-12-30T20:00:00Z")
        XCTAssertEqual(tokyo.utcText(late), "Dec 30, 20:00:00")
        XCTAssertEqual(tokyo.localText(late), "Dec 31, 05:00:00")
        // An old recording gets the offset of its own day, not today's.
        let newYork = DecodeClock(timeZone: try zone("America/New_York"))
        XCTAssertEqual(newYork.localText(try date("2026-07-01T12:00:00Z")), "08:00:00")
        XCTAssertEqual(newYork.localText(try date("2026-12-01T12:00:00Z")), "07:00:00")
    }

    func testCSVHasBothTimes() async throws {
        let controller = DecoderController(directory: nil)
        let entry = DecodeLogEntry(id: 1, time: try date("2026-12-31T02:49:12Z"), decoderID: "ft8", source: "FT8", frequencyHz: 7.074e6,
                                   snrDB: -5, text: "CQ K1ABC FN42", fields: [:])
        let lines = controller.csv([entry], timeZone: try zone("America/New_York")).split(separator: "\n")
        XCTAssertEqual(lines.first, "time_utc,time_local,decoder,source,frequency_hz,snr_db,message")
        XCTAssertEqual(lines.last, "2026-12-31T02:49:12Z,2026-12-30T21:49:12-05:00,ft8,\"FT8\",7074000.0,-5.0,\"CQ K1ABC FN42\"")
    }
}

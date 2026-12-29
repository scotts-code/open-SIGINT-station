// open-SIGINT-station: reading TLE and OMM, and keeping the station
// location private.
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import XCTest
@testable import SIGINTOrbit

final class ElementsAndLocationTests: XCTestCase {
    // Vanguard 1 in all three formats, as CelesTrak publishes them (the
    // example the python-sgp4 OMM tests use).
    static let vanguardTLE = """
    VANGUARD 1
    1 00005U 58002B   20287.20333880 -.00000016  00000-0 -22483-4 0  9998
    2 00005  34.2443 225.5254 1845686 162.2516 205.2356 10.84869164218149
    """
    static let vanguardJSON = """
    [{"OBJECT_NAME":"VANGUARD 1","OBJECT_ID":"1958-002B","EPOCH":"2020-10-13T04:52:48.472320",
      "MEAN_MOTION":10.84869164,"ECCENTRICITY":0.1845686,"INCLINATION":34.2443,"RA_OF_ASC_NODE":225.5254,
      "ARG_OF_PERICENTER":162.2516,"MEAN_ANOMALY":205.2356,"EPHEMERIS_TYPE":0,"CLASSIFICATION_TYPE":"U",
      "NORAD_CAT_ID":5,"ELEMENT_SET_NO":999,"REV_AT_EPOCH":21814,"BSTAR":-2.2483e-5,
      "MEAN_MOTION_DOT":-1.6e-7,"MEAN_MOTION_DDOT":0}]
    """
    static let vanguardCSV = """
    OBJECT_NAME,OBJECT_ID,EPOCH,MEAN_MOTION,ECCENTRICITY,INCLINATION,RA_OF_ASC_NODE,ARG_OF_PERICENTER,MEAN_ANOMALY,EPHEMERIS_TYPE,CLASSIFICATION_TYPE,NORAD_CAT_ID,ELEMENT_SET_NO,REV_AT_EPOCH,BSTAR,MEAN_MOTION_DOT,MEAN_MOTION_DDOT
    VANGUARD 1,1958-002B,2020-10-13T04:52:48.472320,10.84869164,.1845686,34.2443,225.5254,162.2516,205.2356,0,U,5,999,21814,-.22483E-4,-.16E-6,0

    """

    func testTLEJSONAndCSVGiveTheSameOrbit() throws {
        let tle = try XCTUnwrap(TLE.parseAll(Self.vanguardTLE).elements.first)
        let json = try XCTUnwrap(OMM.parseJSON(Data(Self.vanguardJSON.utf8)).first)
        let csv = try XCTUnwrap(OMM.parseCSV(Self.vanguardCSV).first)
        XCTAssertEqual(tle.name, "VANGUARD 1")
        XCTAssertEqual(json.internationalDesignator, "1958-002B")
        XCTAssertEqual(tle.internationalDesignator, "58002B")
        for e in [tle, json, csv] {
            XCTAssertEqual(e.catalogNumber, 5)
            XCTAssertEqual(e.bstar, -2.2483e-5, accuracy: 1e-12)
            XCTAssertEqual(e.eccentricity, 0.1845686, accuracy: 1e-12)
            XCTAssertEqual(e.epochJulian.seconds(since: tle.epochJulian), 0, accuracy: 1e-4)
        }
        // Same elements, same positions a day later.
        var a = try SGP4(elements: tle), b = try SGP4(elements: json), c = try SGP4(elements: csv)
        let pa = try a.propagate(minutesSinceEpoch: 1440).position
        let pb = try b.propagate(minutesSinceEpoch: 1440).position
        let pc = try c.propagate(minutesSinceEpoch: 1440).position
        XCTAssertLessThan((pa - pb).length, 1e-3)
        XCTAssertLessThan((pa - pc).length, 1e-3)
        XCTAssertEqual(try OMM.parseAny(Data(Self.vanguardCSV.utf8)).count, 1)
        XCTAssertEqual(try OMM.parseAny(Data(Self.vanguardJSON.utf8)).count, 1)
        XCTAssertEqual(try OMM.parseAny(Data(Self.vanguardTLE.utf8)).count, 1)
    }

    func testSixDigitCatalogNumbersComeThroughOMM() throws {
        let json = Self.vanguardJSON.replacingOccurrences(of: "\"NORAD_CAT_ID\":5,", with: "\"NORAD_CAT_ID\":\"70123\",")
        let e = try XCTUnwrap(OMM.parseJSON(Data(json.utf8)).first)
        XCTAssertEqual(e.catalogNumber, 70123)
        XCTAssertEqual(TLE.encodeCatalogNumber(70123), "70123")
        XCTAssertEqual(TLE.encodeCatalogNumber(100_000), "A0000")
        XCTAssertEqual(TLE.encodeCatalogNumber(339_999), "Z9999")
        XCTAssertNil(TLE.encodeCatalogNumber(340_000))
    }

    func testAlphaFiveCatalogNumbers() throws {
        XCTAssertEqual(try TLE.decodeCatalogNumber("A0000"), 100_000)
        XCTAssertEqual(try TLE.decodeCatalogNumber("E8493"), 148_493)
        XCTAssertEqual(try TLE.decodeCatalogNumber("J2931"), 182_931, "I is skipped")
        XCTAssertEqual(try TLE.decodeCatalogNumber("P0001"), 230_001, "O is skipped")
        XCTAssertEqual(try TLE.decodeCatalogNumber("Z9999"), 339_999)
        XCTAssertThrowsError(try TLE.decodeCatalogNumber("I0000"))
    }

    func testChecksumIsEnforced() throws {
        let lines = Self.vanguardTLE.split(separator: "\n").map(String.init)
        let broken = String(lines[1].dropLast()) + "0"
        XCTAssertThrowsError(try TLE.parse(line1: broken, line2: lines[2])) { error in
            XCTAssertEqual(error as? ElementsError, .checksum(line: 1))
        }
        XCTAssertNoThrow(try TLE.parse(line1: broken, line2: lines[2], verifyChecksum: false))
    }

    func testImpliedDecimals() throws {
        XCTAssertEqual(try TLE.impliedDecimal("28098-4"), 0.28098e-4, accuracy: 1e-15)
        XCTAssertEqual(try TLE.impliedDecimal("-11606-4"), -0.11606e-4, accuracy: 1e-15)
        XCTAssertEqual(try TLE.impliedDecimal(" 00000+0"), 0)
        XCTAssertEqual(try TLE.impliedDecimal("-30915-6"), -0.30915e-6, accuracy: 1e-15)
    }

    func testCSVQuotedFields() {
        let rows = OMM.csvRows("A,\"B, with comma\",\"say \"\"hi\"\"\"\n1,2,3\n")
        XCTAssertEqual(rows, [["A", "B, with comma", "say \"hi\""], ["1", "2", "3"]])
    }

    func testStationLocationIsHiddenFromLogsAndStoredPrivately() throws {
        let location = StationLocation(latitudeDegrees: 12.345, longitudeDegrees: -67.891, heightMeters: 20)
        XCTAssertEqual("\(location)", "StationLocation(hidden)")
        XCTAssertEqual(String(reflecting: location), "StationLocation(hidden)")
        XCTAssertFalse("\(location)".contains("12.3"))

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("orbit-store-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = StationLocationStore(directory: dir)
        XCTAssertNil(store.load())
        try store.save(location)
        XCTAssertEqual(store.load(), location)
        XCTAssertEqual(store.fileURL.lastPathComponent, "station-location.json")
        let attributes = try FileManager.default.attributesOfItem(atPath: store.fileURL.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        try store.delete()
        XCTAssertNil(store.load())
    }

    func testRoundingAndPrecisionGuidance() {
        let location = StationLocation(latitudeDegrees: 12.34567, longitudeDegrees: -67.89123, heightMeters: 20.4)
        let coarse = location.rounded(decimals: 2)
        XCTAssertEqual(coarse.latitudeDegrees, 12.35, accuracy: 1e-12)
        XCTAssertEqual(coarse.longitudeDegrees, -67.89, accuracy: 1e-12)
        // The assessment's planning figures: 1 km is about 27 Hz and 5 km
        // about 130 Hz at 437 MHz on an overhead ISS pass.
        XCTAssertEqual(StationLocation.dopplerErrorHz(positionErrorKm: 1, frequencyHz: 437e6), 27, accuracy: 1)
        XCTAssertEqual(StationLocation.dopplerErrorHz(positionErrorKm: 5, frequencyHz: 437e6), 133, accuracy: 3)
        XCTAssertFalse(StationLocation(latitudeDegrees: 91, longitudeDegrees: 0).isValid)
    }

    func testJulianDates() {
        // 2000-01-01 12:00 UTC is J2000, JD 2451545.0.
        let j2000 = JulianDate(year: 2000, month: 1, day: 1, hour: 12, minute: 0, second: 0)
        XCTAssertEqual(j2000.value, 2451545.0)
        XCTAssertEqual(JulianDate(j2000.date).seconds(since: j2000), 0, accuracy: 1e-6)
        // Day 1.5 of 2020 is 1 January 12:00.
        XCTAssertEqual(JulianDate(year: 2020, dayOfYear: 1.5).seconds(since: JulianDate(year: 2020, month: 1, day: 1, hour: 12, minute: 0, second: 0)), 0, accuracy: 1e-6)
        XCTAssertEqual(j2000.adding(seconds: 86400 * 1.25).value, 2451546.25, accuracy: 1e-9)
    }
}

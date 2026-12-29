// open-SIGINT-station: station geometry, passes and Doppler, checked against
// an independent implementation.
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
//
// Expected values come from Skyfield 1.x (Brandon Rhodes, MIT licence), run
// once by hand: EarthSatellite with the ISS elements below (the example set
// in Skyfield's documentation), a station at the Royal Observatory,
// Greenwich (a public landmark, not anyone's home), 46 m, find_events at 10
// degrees, altaz and frame_latlon_and_rates. Skyfield uses UT1 (UT1 - UTC
// was -0.117 s that day) and this module UTC, which accounts for the small
// tolerances.

import XCTest
@testable import SIGINTOrbit

final class GeometryAndPassTests: XCTestCase {
    static let issLine1 = "1 25544U 98067A   14020.93268519  .00009878  00000-0  18200-3 0  5082"
    static let issLine2 = "2 25544  51.6498 109.4756 0003572  55.9686 274.8005 15.49815350868473"
    static let greenwich = StationLocation(latitudeDegrees: 51.4769, longitudeDegrees: -0.0005, heightMeters: 46)

    private func iss() throws -> OrbitalElements {
        try TLE.parse(line1: Self.issLine1, line2: Self.issLine2, name: "ISS (ZARYA)")
    }

    private func utc(_ h: Int, _ m: Int, _ s: Double, day: Int = 21) -> Date {
        JulianDate(year: 2014, month: 1, day: day, hour: h, minute: m, second: s).date
    }

    func testLookAnglesMatchSkyfield() throws {
        var tracker = try SatelliteTracker(elements: iss(), station: Self.greenwich)
        // (time, azimuth, elevation, range km, range rate km/s)
        let expected: [(Date, Double, Double, Double, Double)] = [
            (utc(0, 0, 0), 201.578125, -29.268023, 7000.986784, -5.564692108),
            (utc(3, 28, 17), 160.027060, 54.433277, 508.817408, -0.060827712),
            (utc(5, 3, 0), 270.942887, 22.331544, 955.957216, -6.376917946),
            (utc(5, 5, 0), 354.148613, 84.820626, 422.824092, -0.049809923),
            (utc(5, 7, 0), 86.826894, 22.543740, 950.643543, 6.367968502),
            (utc(18, 45, 30), 80.214340, -31.017051, 7329.385219, -0.831577821),
        ]
        for (date, az, el, range, rate) in expected {
            let look = try tracker.look(at: date)
            // Near the zenith azimuth swings fast, so compare it by the
            // angle it subtends on the sky.
            let azError = abs(remainder(look.azimuthDegrees - az, 360)) * cos(el * .pi / 180)
            XCTAssertLessThan(azError, 0.01, "azimuth at \(date)")
            XCTAssertEqual(look.elevationDegrees, el, accuracy: 0.01, "elevation at \(date)")
            XCTAssertEqual(look.rangeKm, range, accuracy: 0.1, "range at \(date)")
            XCTAssertEqual(look.rangeRateKmPerSecond, rate, accuracy: 0.001, "range rate at \(date)")
        }
    }

    func testPassesMatchSkyfield() throws {
        var predictor = try PassPredictor(elements: iss(), station: Self.greenwich, minimumElevationDegrees: 10)
        let passes = predictor.passes(from: utc(0, 0, 0), to: utc(10, 0, 0))
        // (rise, culminate, set, maximum elevation) from find_events.
        let expected: [(Date, Date, Date, Double)] = [
            (utc(1, 50, 1.797), utc(1, 52, 3.583), utc(1, 54, 5.862), 15.2476),
            (utc(3, 25, 1.108), utc(3, 28, 17.644), utc(3, 31, 35.061), 54.4372),
            (utc(5, 1, 38.825), utc(5, 5, 0.509), utc(5, 8, 22.317), 84.8377),
            (utc(6, 38, 25.764), utc(6, 41, 44.834), utc(6, 45, 3.649), 61.0465),
            (utc(8, 15, 41.818), utc(8, 18, 3.070), utc(8, 20, 24.303), 17.8919),
        ]
        XCTAssertEqual(passes.count, expected.count)
        for (pass, e) in zip(passes, expected) {
            XCTAssertEqual(pass.aos.timeIntervalSince(e.0), 0, accuracy: 1, "rise")
            XCTAssertEqual(pass.tca.timeIntervalSince(e.1), 0, accuracy: 2, "culmination")
            XCTAssertEqual(pass.los.timeIntervalSince(e.2), 0, accuracy: 1, "set")
            XCTAssertEqual(pass.maxElevationDegrees, e.3, accuracy: 0.02)
            XCTAssertFalse(pass.startedBeforeWindow)
            XCTAssertEqual(pass.name, "ISS (ZARYA)")
        }
    }

    func testPassCutByTheWindowIsMarked() throws {
        var predictor = try PassPredictor(elements: iss(), station: Self.greenwich, minimumElevationDegrees: 10)
        let passes = predictor.passes(from: utc(5, 4, 0), to: utc(5, 6, 0))
        XCTAssertEqual(passes.count, 1)
        XCTAssertTrue(passes[0].startedBeforeWindow)
        XCTAssertTrue(passes[0].endsAfterWindow)
        XCTAssertEqual(passes[0].maxElevationDegrees, 84.84, accuracy: 0.05)
    }

    func testDopplerThroughTheOverheadPass() throws {
        var track = try DopplerTrack(elements: iss(), station: Self.greenwich, frequencyHz: 145.8e6)
        // Range rate -6.3769 km/s at 05:03:00: +3.101 kHz on 145.8 MHz.
        let early = try track.sample(at: utc(5, 3, 0))
        XCTAssertEqual(early.shiftHz, 145.8e6 * 6.376917946 / speedOfLightKmPerSecond, accuracy: 0.5)
        // The shift crosses zero at closest approach and changes fastest
        // there: about 64 Hz/s for a 420 km overhead pass at 145.8 MHz.
        var predictor = try PassPredictor(elements: iss(), station: Self.greenwich, minimumElevationDegrees: 10)
        let pass = try XCTUnwrap(predictor.nextPass(after: utc(4, 50, 0)))
        let table = track.table(for: pass, step: 5)
        XCTAssertGreaterThan(table.count, 60)
        XCTAssertGreaterThan(table.first!.shiftHz, 2500)
        XCTAssertLessThan(table.last!.shiftHz, -2500)
        let steepest = try XCTUnwrap(table.min { $0.rateHzPerSecond < $1.rateHzPerSecond })
        XCTAssertEqual(steepest.date.timeIntervalSince(pass.tca), 0, accuracy: 10)
        XCTAssertEqual(steepest.rateHzPerSecond, -64, accuracy: 6)
        let atTCA = try track.sample(at: pass.tca)
        XCTAssertEqual(atTCA.shiftHz, 0, accuracy: 40)
        // The shift only falls through a pass.
        for (a, b) in zip(table, table.dropFirst()) { XCTAssertGreaterThan(a.shiftHz, b.shiftHz) }
    }

    func testGeostationarySatelliteHasAlmostNoDoppler() throws {
        // EUTELSAT 1-F1 from the verification set (a 24-hour orbit).
        let elements = try TLE.parse(
            line1: "1 14128U 83058A   06176.02844893 -.00000158  00000-0  10000-3 0  9627",
            line2: "2 14128  11.4384  35.2134 0011562  26.4582 333.5652  0.98870114 46093", verifyChecksum: false)
        var tracker = try SatelliteTracker(elements: elements, station: StationLocation(latitudeDegrees: 0, longitudeDegrees: 0))
        let look = try tracker.look(at: elements.epoch.addingTimeInterval(3600))
        XCTAssertLessThan(abs(look.rangeRateKmPerSecond), 1.0, "only its small inclination and eccentricity move it")
        XCTAssertEqual(look.heightKm, 35_786, accuracy: 1200)
    }

    func testFramesRoundTripTheStationPosition() {
        let r = Self.greenwich.earthFixedPosition
        let g = Frames.geodetic(r)
        XCTAssertEqual(g.latitude, Self.greenwich.latitudeDegrees, accuracy: 1e-9)
        XCTAssertEqual(g.longitude, Self.greenwich.longitudeDegrees, accuracy: 1e-9)
        XCTAssertEqual(g.heightKm, 0.046, accuracy: 1e-6)
    }

    func testRefractionRaisesLowElevations() {
        let look = LookAngles(date: Date(), azimuthDegrees: 0, elevationDegrees: 0, rangeKm: 2000,
                              rangeRateKmPerSecond: 0, subSatelliteLatitude: 0, subSatelliteLongitude: 0, heightKm: 400)
        XCTAssertEqual(look.apparentElevationDegrees, 0.57, accuracy: 0.03)
    }
}

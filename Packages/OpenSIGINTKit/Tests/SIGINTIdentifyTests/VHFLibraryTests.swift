// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
@testable import SIGINTIdentify
@testable import SIGINTMeasure
import XCTest

/// The bundled VHF and up signatures, on hand-built reports.
final class VHFLibraryTests: XCTestCase {
    func identify(_ report: SignalReport) throws -> Identification { try Identifier.bundled().identify(report) }

    func report(_ family: SignalFamily, center: Double, centerU: Double = 100, occupied: Double, occupiedU: Double? = nil) -> SignalReport {
        let bw = BandwidthMeasurement(minus3dB: Reports.notMeasured, minus26dB: Reports.notMeasured,
                                      occupied99: Reports.hz(occupied, occupiedU ?? occupied * 0.03),
                                      centroid: Reports.hz(center, centerU), peakSNRDB: 20)
        return SignalReport(id: 1, family: family, familyReason: "test", firstSeen: 0, lastSeen: 1,
                            centerFrequency: Reports.hz(center, centerU), bandwidth: bw, power: Reports.notMeasured, snr: Reports.notMeasured)
    }

    func ids(_ i: Identification, _ verdict: SignatureMatch.Verdict) -> [String] {
        i.candidates.filter { $0.verdict == verdict }.map(\.signatureID)
    }

    func testBothFilesLoadWithUniqueSources() throws {
        let library = try SignatureLibrary.bundled()
        let known = Set(library.signatures.map(\.id))
        XCTAssertTrue(known.isSuperset(of: ["ft8", "ft4", "drm", "fm-broadcast", "adsb-mode-s", "nexrad"]))
        XCTAssertFalse(known.contains("chu"), "CHU left the air on 2026-06-22")
        XCTAssertFalse(library.summary.isEmpty)
        for s in library.signatures where s.constraint(for: .centerFrequency)?.intervals.contains(where: { $0.max > 60e6 }) == true {
            for source in s.sources { XCTAssertNotNil(source.url, "\(s.id): \(source.title) has no link") }
        }
    }

    func testCommonSignalsAreNamed() throws {
        let cases: [(SignalFamily, Double, Double, String)] = [
            (.continuous, 98.1e6, 180e3, "fm-broadcast"),
            (.burst, 124.35e6, 5.5e3, "aircraft-voice"),
            (.burst, 136.975e6, 13e3, "vdl2"),
            (.burst, 144.39e6, 11e3, "aprs"),
            (.burst, 161.975e6, 11e3, "ais"),
            (.continuous, 162.55e6, 9e3, "noaa-weather-radio"),
            (.burst, 433.92e6, 60e3, "ism-short-range"),
            (.continuous, 503e6, 5.38e6, "atsc-tv"),
            (.burst, 406.04e6, 1.4e3, "elt-406"),
            (.burst, 1620e6, 31.5e3, "iridium"),
            (.continuous, 1694.1e6, 1.2e6, "goes-hrit"),
            (.burst, 2437e6, 17e6, "wifi"),
            (.burst, 14.0815e6, 83, "ft4"),
        ]
        for (family, center, width, expected) in cases {
            let found = try identify(report(family, center: center, centerU: min(100, width / 20), occupied: width))
            XCTAssertEqual(found.status, .identified, "\(expected): \(found.label)")
            XCTAssertEqual(ids(found, .match), [expected])
        }
    }

    func testSatellitesInOneBandAreToldApartByWidth() throws {
        XCTAssertEqual(ids(try identify(report(.continuous, center: 137.9e6, occupied: 115e3)), .match), ["meteor-lrpt"])
        XCTAssertEqual(ids(try identify(report(.continuous, center: 137.5e6, occupied: 9e3)), .match), ["orbcomm"])
    }

    func testTheSameWidthElsewhereIsNotNamed() throws {
        // As wide as APRS and AIS, but on a channel neither uses.
        let found = try identify(report(.burst, center: 151.94e6, occupied: 11e3))
        XCTAssertEqual(found.status, .unidentified, found.label)
        // As wide as FM broadcast, but outside the band.
        XCTAssertEqual(try identify(report(.continuous, center: 225e6, occupied: 180e3)).status, .unidentified)
    }

    func testADigitalBroadcastIsAmbiguousWithAM() throws {
        // The carrier would separate them, and no parameter measures it.
        let found = try identify(report(.continuous, center: 9.62e6, occupied: 9.5e3))
        XCTAssertEqual(found.status, .ambiguous)
        XCTAssertEqual(Set(ids(found, .match)), ["am-broadcast", "drm"])
    }

    func testPulsesNameWeatherAndNavigationSignals() throws {
        let nexrad = try identify(Reports.pulsed(center: 2850e6, centerU: 50e3, prf: 1000, prfU: 1, pulseWidth: 1.57e-6, pulseWidthU: 0.03e-6))
        XCTAssertEqual(ids(nexrad, .match).first, "nexrad")
        XCTAssertEqual(nexrad.candidates.first?.variant, "short pulse")
        let dme = try identify(Reports.pulsed(center: 1100e6, centerU: 50e3, prf: 2700, prfU: 50, pulseWidth: 3.5e-6, pulseWidthU: 0.2e-6))
        XCTAssertEqual(ids(dme, .match), ["dme-tacan"])
        let interrogator = try identify(Reports.pulsed(center: 1030e6, centerU: 50e3, prf: 450, prfU: 5, pulseWidth: 0.8e-6, pulseWidthU: 0.05e-6))
        XCTAssertEqual(ids(interrogator, .match), ["ssr-interrogator"])
    }

    func testSignalsOfTheSameBandAreRuledOutFirst() throws {
        // Too wide for FM broadcast. Aircraft voice and others fail on
        // frequency alone, but that says less than the signal in this band.
        let found = try identify(report(.continuous, center: 98.1e6, occupied: 1e6))
        XCTAssertEqual(found.status, .unidentified)
        XCTAssertEqual(found.rejected.first?.signatureID, "fm-broadcast")
    }
}

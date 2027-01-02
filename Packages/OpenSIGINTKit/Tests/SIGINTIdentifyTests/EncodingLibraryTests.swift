// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTIdentify
import SIGINTMeasure
import XCTest

/// The list of protocols by modulation, and matching a measurement to it.
final class EncodingLibraryTests: XCTestCase {
    private func hertz(_ value: Double, _ off: Double) -> MeasuredValue { MeasuredValue(value, uncertainty: off, unit: .hertz) }

    func testEveryEntryPointsAtARealSignature() throws {
        let library = try EncodingLibrary.bundled.get(), signatures = Set(try SignatureLibrary.bundled().signatures.map(\.id))
        for member in library.members {
            if let id = member.signature { XCTAssertTrue(signatures.contains(id), "\(member.id): \(id)") }
            XCTAssertNotEqual(member.family, .unclear, member.id)
        }
        // What a broken file is refused for.
        let text = String(decoding: try JSONEncoder().encode(library), as: UTF8.self)
        XCTAssertThrowsError(try EncodingLibrary.load(from: Data(text.replacingOccurrences(of: "oss-encoding-library", with: "x").utf8)))
        var twice = library
        twice.members.append(library.members[0])
        XCTAssertThrowsError(try EncodingLibrary.load(from: JSONEncoder().encode(twice)))
    }

    func testMatchesNeedEveryMeasuredFigureToAgree() throws {
        let library = try EncodingLibrary.bundled.get()
        func names(_ m: EncodingMeasurement, _ hz: Double) -> [String] { library.matches(for: m, at: hz - m.width / 2 ... hz + m.width / 2).map(\.member.id) }
        var packet = EncodingMeasurement(family: .frequencyShift, certainty: .clear, carrierModulation: .fm, orders: [2], spacing: hertz(998, 5),
                                         symbolRate: hertz(1_200, 1), hasHDLCFraming: true, band: -6_000 ... 6_000)
        XCTAssertEqual(names(packet, 145.05e6), ["ax25-packet"])
        XCTAssertEqual(Set(names(packet, 144.39e6)), ["ax25-packet", "aprs"])
        packet.carrierModulation = nil
        XCTAssertEqual(names(packet, 145.05e6), [])

        // FT8 and JS8 measure the same: the frequency puts one first.
        let ft8 = EncodingMeasurement(family: .frequencyShift, certainty: .clear, orders: [8], spacing: hertz(6.25, 0.02), symbolRate: hertz(6.25, 0.02),
                                      band: -25 ... 25)
        XCTAssertEqual(names(ft8, 7.0755e6).first, "ft8")
        XCTAssertEqual(names(ft8, 7.0792e6).first, "js8")
        XCTAssertEqual(Set(names(ft8, 7.0755e6)), ["ft8", "js8"])

        // Sweeps of 8 kHz in 38.4 ms.
        let sweep = EncodingMeasurement(family: .chirp, certainty: .clear, slope: MeasuredValue(208_000, uncertainty: 6_000, unit: .hertzPerSecond),
                                        band: -4_000 ... 4_000)
        XCTAssertEqual(names(sweep, 7.8e6), ["rothr"])
        XCTAssertEqual(names(sweep, 150e6), [])

        // Nothing is matched to an undetermined modulation, only suggested.
        XCTAssertEqual(names(EncodingMeasurement(family: nil, certainty: .none, band: -5 ... 5), 7.0755e6), [])
        XCTAssertTrue(library.usual(at: 7.0755e6 - 25 ... 7.0755e6 + 25, width: 50).contains { $0.id == "ft8" })
    }

    func testSummariesUseStandardTerms() {
        let packet = EncodingMeasurement(family: .frequencyShift, certainty: .clear, carrierModulation: .fm, orders: [2], spacing: hertz(998, 5),
                                         symbolRate: hertz(1_200, 1))
        XCTAssertEqual(packet.summary, "2-tone FSK, 998 Hz shift, 1,200 baud, on an FM carrier")
        let voice = EncodingMeasurement(family: .frequencyShift, certainty: .clear, orders: [4], spacing: hertz(1_200, 5), symbolRate: hertz(4_800, 2))
        XCTAssertEqual(voice.summary, "4-tone FSK, 1,200 Hz apart, 4,800 baud")
        XCTAssertEqual(EncodingMeasurement(family: .phaseShift, certainty: .clear, orders: [2], symbolRate: hertz(31.25, 0.01)).summary, "2-phase PSK, 31.2 baud")
        XCTAssertEqual(EncodingMeasurement(family: nil, certainty: .none).summary, "Modulation not determined")
        XCTAssertEqual(EncodingMeasurement.number(45.454), "45.5")
        XCTAssertEqual(EncodingMeasurement.number(100), "100")
        XCTAssertEqual(EncodingMeasurement.number(6.25), "6.25")
    }
}

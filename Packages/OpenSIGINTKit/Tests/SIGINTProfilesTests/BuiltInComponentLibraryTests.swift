// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import XCTest
@testable import SIGINTProfiles

final class BuiltInComponentLibraryTests: XCTestCase {
    func testBundledLibraryLoadsAndValidates() throws {
        let library = try BuiltInComponentLibrary.bundled()
        XCTAssertEqual(library.format, BuiltInComponentLibrary.format)
        XCTAssertEqual(library.validate(), [])
        XCTAssertGreaterThanOrEqual(library.components.count, 40)
        XCTAssertEqual(BuiltInComponentLibrary.parts.count, library.components.count)
        for kind: ChainComponent.Kind in [.cable, .preamp, .filter, .splitter, .biasTee, .attenuator] {
            XCTAssertTrue(library.components.contains { $0.kind == kind }, "no built-in \(kind)")
        }
    }

    func testEveryPartCitesItsSource() throws {
        for part in try BuiltInComponentLibrary.bundled().components {
            let source = try XCTUnwrap(part.source, part.id)
            XCTAssertTrue(source.url.hasPrefix("https://"), part.id)
            if source.kind != .datasheet {
                XCTAssertFalse(source.verified, "\(part.id): only datasheet figures count as verified")
            }
        }
    }

    func testCableLossMatchesDatasheet() throws {
        // Belden 8267 (RG-213): 1.9 dB per 100 ft at 100 MHz.
        let parts = try BuiltInComponentLibrary.bundled().components
        var rg213 = try XCTUnwrap(parts.first { $0.id == "lib-belden-8267-rg213" })
        rg213.cable?.lengthMeters = 30.48 // 100 ft
        XCTAssertEqual(rg213.gainDB(atHz: 100e6), -1.9, accuracy: 0.01)
        XCTAssertEqual(rg213.tier(atHz: 100e6), .datasheet)
    }

    func testFilterAndPreampFigures() throws {
        let parts = try BuiltInComponentLibrary.bundled().components
        let fmStop = try XCTUnwrap(parts.first { $0.id == "lib-rtlsdr-blog-fm-bandstop" })
        XCTAssertTrue(fmStop.blocks(98e6))
        XCTAssertFalse(fmStop.blocks(144e6))

        let lna = try XCTUnwrap(parts.first { $0.id == "lib-minicircuits-zx60-p33uln" })
        XCTAssertEqual(lna.gainDB(atHz: 900e6), 19.0, accuracy: 0.01)
        XCTAssertEqual(lna.noiseFigureDB(atHz: 900e6), 0.38, accuracy: 0.001)

        let pad = try XCTUnwrap(parts.first { $0.id == "lib-minicircuits-vat-10" })
        XCTAssertEqual(pad.gainDB(atHz: 1e9), -10, accuracy: 1e-9)
        XCTAssertEqual(pad.noiseFigureDB(atHz: 1e9), 10, accuracy: 1e-9)
    }

    func testValidateCatchesBadEntries() {
        var library = BuiltInComponentLibrary(format: BuiltInComponentLibrary.format, version: 1, name: "t", summary: "t", components: [])
        library.components = [
            ChainComponent(id: "no-prefix", name: "Pad", kind: .attenuator, manufacturer: "Maker",
                           datasheet: DatasheetResponse(passbandGainDB: -3)),
            ChainComponent(id: "lib-amp", name: "Amp", kind: .filter, manufacturer: "Maker",
                           datasheet: DatasheetResponse(passbandGainDB: 10),
                           source: ComponentSource(kind: .datasheet, title: "Sheet", url: "http://example.com", verified: true)),
        ]
        let problems = library.validate()
        XCTAssertTrue(problems.contains { $0.contains("start with lib-") })
        XCTAssertTrue(problems.contains { $0.contains("no-prefix: no source") })
        XCTAssertTrue(problems.contains { $0.contains("not an https link") })
        XCTAssertTrue(problems.contains { $0.contains("without a revision") })
        XCTAssertTrue(problems.contains { $0.contains("passive part cannot have gain") })
    }

    func testSourceSurvivesRoundTrip() throws {
        let part = try XCTUnwrap(BuiltInComponentLibrary.parts.first)
        let data = try JSONEncoder.profiles.encode(part)
        XCTAssertEqual(try JSONDecoder.profiles.decode(ChainComponent.self, from: data), part)
    }

    func testOldComponentFilesWithoutSourceStillLoad() throws {
        let json = #"{"schemaVersion":1,"id":"pad","name":"Pad","kind":"attenuator","datasheet":{"passbandGainDB":-6,"passbands":[],"stopbands":[]}}"#
        let part = try JSONDecoder.profiles.decode(ChainComponent.self, from: Data(json.utf8))
        XCTAssertNil(part.source)
    }
}

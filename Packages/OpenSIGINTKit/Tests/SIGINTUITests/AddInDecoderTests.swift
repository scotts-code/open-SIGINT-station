// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation) && (os(macOS) || os(Linux))
@testable import SIGINTUI
import XCTest

@MainActor
final class AddInDecoderTests: XCTestCase {
    func testHDRadioSaysWhetherItsProgramIsThere() async {
        let station = StationController()
        defer { station.close() }
        let decoders = station.decoders
        decoders.hdRadio.chooseDecoder(URL(fileURLWithPath: "/nowhere/nrsc5"))
        XCTAssertEqual(decoders.status(of: .hdRadio), .init(isReady: false, text: "Needs an add-in: nrsc5 is not on this Mac"))
        // Any program will do for being found.
        decoders.hdRadio.chooseDecoder(URL(fileURLWithPath: "/bin/sh"))
        XCTAssertEqual(decoders.status(of: .hdRadio), .init(isReady: true, text: "Ready: /bin/sh"))
    }

    func testDigitalVoiceIsReadyOnlyWithAProgramConnected() async {
        let station = StationController()
        defer { station.close() }
        let decoders = station.decoders
        XCTAssertEqual(decoders.status(of: .digitalVoice).text, "Needs an add-in: DSD-neo is not connected")
        decoders.link.port = 0
        XCTAssertNil(decoders.link.setOn(true))
        defer { decoders.link.setOn(false) }
        XCTAssertEqual(decoders.status(of: .digitalVoice), .init(isReady: false, text: "Waiting for DSD-neo to connect"))
    }

    func testTheButtonsSayWhatTheyOpen() {
        XCTAssertEqual(AddInDecoder.hdRadio.buttonTitle(isReady: false), "Set Up…")
        XCTAssertEqual(AddInDecoder.digitalVoice.buttonTitle(isReady: false), "How to Connect…")
        XCTAssertEqual(AddInDecoder.hdRadio.buttonTitle(isReady: true), "Details…")
    }
}
#endif

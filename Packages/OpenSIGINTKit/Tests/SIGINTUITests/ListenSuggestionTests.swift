// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import SIGINTAudio
import SIGINTDetect
import SIGINTIdentify
@testable import SIGINTUI
import XCTest

@MainActor
final class ListenSuggestionTests: XCTestCase {
    private func estimate(_ modulation: ModulationClass) -> ModulationEstimate {
        ModulationEstimate(modulation: modulation, reason: "test")
    }

    func testKnownListeningNamesSignalTypesInTheLibrary() async throws {
        let ids = Set(try SignatureLibrary.bundled().signatures.map(\.id))
        for (id, known) in StationController.knownListening {
            XCTAssertTrue(ids.contains(id), id)
            if let width = known.bandwidth { XCTAssertTrue(known.mode.bandwidthRange.contains(width), id) }
        }
    }

    func testMeasuredModulationWins() async {
        let usual = BandPlan.UsualListening(mode: .usb, filterWidth: nil, entry: "20 m phone")
        XCTAssertEqual(StationController.suggestListening(estimate: estimate(.am), width: 8_000, at: 14.2e6, usual: usual)?.mode, .am)
        XCTAssertEqual(StationController.suggestListening(estimate: estimate(.onOff), width: 100, at: 14.2e6, usual: usual)?.mode, .cw)
    }

    func testFMIsToldApartByWidth() async {
        XCTAssertEqual(StationController.suggestListening(estimate: estimate(.fm), width: 180_000, at: 98.1e6, usual: nil)?.mode, .wfm)
        let simplex = BandPlan.UsualListening(mode: .nfm, filterWidth: 12_500, entry: "FM simplex calling")
        let narrow = StationController.suggestListening(estimate: estimate(.fm), width: 11_000, at: 146.52e6, usual: simplex)
        XCTAssertEqual(narrow?.mode, .nfm)
        XCTAssertEqual(narrow?.bandwidth, 12_500)
    }

    func testTheSidebandComesFromTheBandPlan() async {
        let lower = BandPlan.UsualListening(mode: .lsb, filterWidth: nil, entry: "40 m phone")
        XCTAssertEqual(StationController.suggestListening(estimate: estimate(.other), width: 2_700, at: 7.2e6, usual: lower)?.mode, .lsb)
        XCTAssertEqual(StationController.suggestListening(estimate: estimate(.other), width: 2_700, at: 7.2e6, usual: nil)?.mode, .usb)
    }

    func testUnmeasuredFallsBackToTheBandPlanOrNothing() async {
        let cw = BandPlan.UsualListening(mode: .cw, filterWidth: 500, entry: "20 m CW")
        let planned = StationController.suggestListening(estimate: nil, width: nil, at: 14.02e6, usual: cw)
        XCTAssertEqual(planned, ListenSuggestion(mode: .cw, bandwidth: 500, reason: "usual for 20 m CW"))
        XCTAssertNil(StationController.suggestListening(estimate: estimate(.unknown), width: nil, at: 5e9, usual: nil))
    }

    func testTheNoteSaysTheChangeWasAutomatic() async throws {
        XCTAssertEqual(StationController.automaticNote(ListenSuggestion(mode: .nfm, bandwidth: 12_500, reason: "measured as FM")),
                       "Set to NFM, 12.5 kHz automatically: measured as FM")
        XCTAssertEqual(StationController.automaticNote(ListenSuggestion(mode: .am, reason: "measured as AM")),
                       "Set to AM automatically: measured as AM")
    }
}
#endif

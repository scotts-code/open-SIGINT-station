// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import SIGINTDisplay
import XCTest

/// Mode-shaped snapping: carrier, tone, centered block, sideband voice.
final class SignalSnapTests: XCTestCase {
    /// 2000 bins of 25 Hz over 0-50 kHz, noise at -100 dB, with `blocks`
    /// (low Hz, high Hz, level) and `tones` (Hz, level) added.
    private func spectrum(blocks: [(Double, Double, Float)] = [], tones: [(Double, Float)] = []) -> [Float] {
        var bins = (0 ..< 2_000).map { i -> Float in -100 + Float((i * 7919) % 7) * 0.5 }
        for (low, high, level) in blocks {
            for i in Int(low / 25) ..< Int(high / 25) {
                // Speech is ragged: dips of up to 8 dB.
                bins[i] = max(bins[i], level - Float((i * 31) % 9))
            }
        }
        for (hz, level) in tones { bins[Int(hz / 25)] = max(bins[Int(hz / 25)], level) }
        return bins
    }

    private let span = 0.0 ... 50_000.0

    func testUSBLandsBelowTheVoice() throws {
        let bins = spectrum(blocks: [(20_300, 22_700, -60)])
        let vfo = try XCTUnwrap(SignalSnap.find(.upperSideband(carrierOffset: 300), in: bins, span: span,
                                                near: 21_500, tolerance: 2_400))
        XCTAssertEqual(vfo, 20_000, accuracy: 100, "300 Hz below the voice's low edge")
    }

    func testLSBLandsAboveTheVoice() throws {
        let bins = spectrum(blocks: [(17_300, 19_700, -60)])
        let vfo = try XCTUnwrap(SignalSnap.find(.lowerSideband(carrierOffset: 300), in: bins, span: span,
                                                near: 18_500, tolerance: 2_400))
        XCTAssertEqual(vfo, 20_000, accuracy: 100)
    }

    func testSidebandIgnoresALoneCarrier() {
        let bins = spectrum(tones: [(21_000, -50)])
        XCTAssertNil(SignalSnap.find(.upperSideband(carrierOffset: 300), in: bins, span: span,
                                     near: 21_000, tolerance: 2_400))
    }

    func testFMLandsInTheMiddle() throws {
        // An NFM signal 12.5 kHz wide, stronger on one side, with a spur
        // nearby that must not pull it.
        var bins = spectrum(blocks: [(14_000, 26_500, -70)])
        for i in Int(14_000 / 25) ..< Int(17_000 / 25) { bins[i] += 3 }
        let centre = try XCTUnwrap(SignalSnap.find(.centered(minimumWidth: 2_500), in: bins, span: span,
                                                   near: 22_000, tolerance: 12_500))
        XCTAssertEqual(centre, 20_250, accuracy: 1_000)
        XCTAssertNil(SignalSnap.find(.centered(minimumWidth: 2_500), in: spectrum(tones: [(20_000, -40)]),
                                     span: span, near: 20_000, tolerance: 12_500), "a lone tone isn't an FM signal")
    }

    func testCWTakesOnlyANarrowTone() throws {
        let tone = try XCTUnwrap(SignalSnap.find(.carrier(maximumWidth: 300), in: spectrum(tones: [(10_010, -50)]),
                                                 span: span, near: 10_200, tolerance: 500))
        XCTAssertEqual(tone, 10_010, accuracy: 25)
        let wide = spectrum(blocks: [(9_000, 11_000, -48)], tones: [(10_010, -45)])
        XCTAssertNil(SignalSnap.find(.carrier(maximumWidth: 300), in: wide, span: span, near: 10_200, tolerance: 500))
        // AM takes the carrier however wide its sidebands.
        XCTAssertEqual(try XCTUnwrap(SignalSnap.find(.carrier(maximumWidth: nil), in: wide, span: span,
                                                     near: 10_200, tolerance: 500)), 10_010, accuracy: 25)
    }

    func testNothingNearbyGivesNil() {
        let bins = spectrum(blocks: [(40_000, 42_400, -60)])
        XCTAssertNil(SignalSnap.find(.upperSideband(carrierOffset: 300), in: bins, span: span, near: 10_000, tolerance: 2_400))
        XCTAssertNil(SignalSnap.find(.centered(minimumWidth: 2_500), in: spectrum(), span: span, near: 10_000, tolerance: 12_500))
    }
}

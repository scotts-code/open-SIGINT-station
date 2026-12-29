// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

@testable import SIGINTDisplay
import XCTest

final class PeakSnapTests: XCTestCase {
    /// 1000 bins of 100 Hz from 0 to 100 kHz, noise at -100 dB.
    private func spectrum(peaks: [Int: Float]) -> [Float] {
        var bins = [Float](repeating: -100, count: 1_000)
        for (index, level) in peaks { bins[index] = level }
        return bins
    }

    func testSnapsToAPeakWithinTolerance() throws {
        let bins = spectrum(peaks: [500: -60])
        let snapped = try XCTUnwrap(PeakSnap.nearest(in: bins, span: 0 ... 100_000, near: 49_700, tolerance: 800))
        XCTAssertEqual(snapped, 50_050, accuracy: 1)
    }

    func testIgnoresPeaksOutOfReachOrTooWeak() {
        XCTAssertNil(PeakSnap.nearest(in: spectrum(peaks: [500: -60]), span: 0 ... 100_000, near: 40_000, tolerance: 800))
        XCTAssertNil(PeakSnap.nearest(in: spectrum(peaks: [500: -95]), span: 0 ... 100_000, near: 50_000, tolerance: 800))
    }

    func testRefinesBetweenBins() throws {
        // Equal neighbors on the high side pull the estimate up half a bin.
        let bins = spectrum(peaks: [500: -60, 501: -60])
        let snapped = try XCTUnwrap(PeakSnap.nearest(in: bins, span: 0 ... 100_000, near: 50_000, tolerance: 800))
        XCTAssertEqual(snapped, 50_100, accuracy: 1)
    }
}

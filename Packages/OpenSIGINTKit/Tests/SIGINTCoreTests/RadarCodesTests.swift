// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import XCTest
@testable import SIGINTCore

final class RadarCodesTests: XCTestCase {
    /// Periodic autocorrelation magnitude at every non-zero lag, relative to the peak.
    private func worstPeriodicSidelobe(_ phases: [Double]) -> Double {
        let n = phases.count
        var worst = 0.0
        for lag in 1 ..< n {
            var re = 0.0, im = 0.0
            for k in 0 ..< n {
                let d = phases[(k + lag) % n] - phases[k]
                re += cos(d)
                im += sin(d)
            }
            worst = max(worst, (re * re + im * im).squareRoot() / Double(n))
        }
        return worst
    }

    func testBarkerSidelobesAreAtMostOneChip() {
        for (length, _) in PhaseCode.barkerSequences {
            let code = PhaseCode(.barker, order: length)
            XCTAssertEqual(code.chipCount, length)
            XCTAssertLessThanOrEqual(code.peakSidelobeDB(), 20 * log10(1 / Double(length)) + 1e-9, "Barker-\(length)")
        }
        XCTAssertEqual(PhaseCode(.barker, order: 13).peakSidelobeDB(), -22.28, accuracy: 0.01)
        XCTAssertFalse(PhaseCode(.barker, order: 6).isValid)
    }

    func testFrankMatchesThePublishedTable() {
        // Frank N = 3 (Levanon and Mozeson, table 6.1): 0 0 0 / 0 120 240 / 0 240 120 degrees.
        let degrees = PhaseCode(.frank, order: 3).phases().map { ($0 * 180 / .pi).truncatingRemainder(dividingBy: 360) }
        let expected: [Double] = [0, 0, 0, 0, 120, 240, 0, 240, 480]
        for (got, want) in zip(degrees, expected) {
            XCTAssertEqual(got, want.truncatingRemainder(dividingBy: 360), accuracy: 1e-9)
        }
    }

    func testPolyphaseCodesHaveIdealPeriodicAutocorrelation() {
        // Frank, P1 and P3/P4 of even length are perfect sequences: every
        // periodic sidelobe is zero (Levanon and Mozeson, section 6.2).
        for code in [PhaseCode(.frank, order: 4), PhaseCode(.frank, order: 5), PhaseCode(.p1, order: 5), PhaseCode(.p1, order: 4),
                     PhaseCode(.p3, order: 16), PhaseCode(.p4, order: 16), PhaseCode(.p4, order: 64)] {
            XCTAssertLessThan(worstPeriodicSidelobe(code.phases()), 1e-9, code.name)
        }
    }

    func testPolyphaseAperiodicSidelobesAreLow() {
        // Peak aperiodic sidelobe of an N²-chip Frank code is about
        // 1 / (pi N) of the peak; P3/P4 of M chips about sqrt(2 / (pi² M)).
        XCTAssertLessThan(PhaseCode(.frank, order: 8).peakSidelobeDB(), -24)
        XCTAssertLessThan(PhaseCode(.p1, order: 8).peakSidelobeDB(), -24)
        XCTAssertLessThan(PhaseCode(.p2, order: 8).peakSidelobeDB(), -24)
        XCTAssertLessThan(PhaseCode(.p4, order: 64).peakSidelobeDB(), -24)
        XCTAssertFalse(PhaseCode(.p2, order: 5).isValid, "P2 needs an even N")
    }

    func testP4IsP3ShiftedByHalfTheChipRate() {
        let p3 = PhaseCode(.p3, order: 10).phases()
        let p4 = PhaseCode(.p4, order: 10).phases()
        for k in 0 ..< 10 {
            XCTAssertEqual(p4[k], p3[k] - .pi * Double(k), accuracy: 1e-12)
        }
    }

    func testWelchConstructionGivesCostasArrays() throws {
        let array = try XCTUnwrap(CostasArray.welch(prime: 11, root: 2))
        XCTAssertEqual(array.count, 10)
        XCTAssertTrue(CostasArray.isCostas(array))
        XCTAssertNil(CostasArray.welch(prime: 11, root: 3), "3 is not a primitive root of 11")
        XCTAssertTrue(CostasArray.isPermutation([0, 1, 2, 3]))
        XCTAssertFalse(CostasArray.isCostas([0, 1, 2, 3]), "a linear stepped sequence repeats its differences")
    }
}

// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTMeasure
@testable import SIGINTFrames
import XCTest

final class SymbolCursorsTests: XCTestCase {
    func testPeriodRateAndUncertainty() throws {
        // 10 cells over 2.5 ms: 250 µs, 4000 symbols/s.
        let cursors = SymbolCursors(start: 0.0105, end: 0.008, cells: 10)
        XCTAssertEqual(cursors.start, 0.008, "edges are put in order")
        XCTAssertEqual(cursors.edges.count, 11)
        XCTAssertEqual(cursors.edges[5], 0.00925, accuracy: 1e-12)

        let resolution = 1e-6
        let period = try XCTUnwrap(cursors.period(edgeResolution: resolution).value)
        XCTAssertEqual(period.value, 250e-6, accuracy: 1e-12)
        // √2 · r/√12 / N
        XCTAssertEqual(period.standardUncertainty, 2.0.squareRoot() * resolution / 12.0.squareRoot() / 10, accuracy: 1e-15)
        let rate = try XCTUnwrap(cursors.rate(edgeResolution: resolution).value)
        XCTAssertEqual(rate.value, 4_000, accuracy: 1e-6)
        XCTAssertEqual(rate.standardUncertainty, period.standardUncertainty * 4_000 * 4_000, accuracy: 1e-9)

        // More cells over the same placement error: a tighter period.
        let longer = SymbolCursors(start: 0, end: 0.025, cells: 100)
        XCTAssertLessThan(try XCTUnwrap(longer.period(edgeResolution: resolution).value).standardUncertainty,
                          period.standardUncertainty)

        XCTAssertNil(SymbolCursors(start: 1, end: 1, cells: 4).rate(edgeResolution: resolution).value)
        XCTAssertEqual(SymbolCursors(start: 0, end: 1, cells: 0).cells, 1)
    }

    func testStartingFromARateAndAgreement() throws {
        let cursors = SymbolCursors(start: 0.01, rate: 10_000, cells: 20)
        XCTAssertEqual(cursors.end, 0.012, accuracy: 1e-12)
        let auto = Parameter.measured(MeasuredValue(10_010, uncertainty: 10, unit: .hertz))
        let z = try XCTUnwrap(cursors.agreement(with: auto, edgeResolution: 1e-6))
        XCTAssertLessThan(abs(z), 2)
        XCTAssertNil(cursors.agreement(with: .notMeasured(reason: "none"), edgeResolution: 1e-6))
    }

    func testConstellationTurnsOutTheOffsetAndScales() {
        // BPSK at +500 Hz, amplitude 3, symbols alternating, one burst.
        let rate = 48_000.0
        var samples: [Float] = []
        for n in 0 ..< 4_800 {
            let symbol: Double = (n / 48) % 2 == 0 ? 1 : -1
            let angle = 2 * Double.pi * 500 * Double(n) / rate
            samples.append(Float(3 * symbol * cos(angle)))
            samples.append(Float(3 * symbol * sin(angle)))
        }
        let points = Constellation.points(samples: samples, sampleRate: rate, bursts: [Burst(start: 0, end: 4_800)],
                                          offsetHz: 500, maximumPoints: 300)
        XCTAssertLessThanOrEqual(points.count, 301)
        XCTAssertGreaterThan(points.count, 200)
        for p in points {
            XCTAssertEqual(abs(p.i), 1, accuracy: 1e-3)
            XCTAssertEqual(p.q, 0, accuracy: 1e-3)
        }
        XCTAssertTrue(Constellation.points(samples: [], sampleRate: rate, bursts: []).isEmpty)
    }
}

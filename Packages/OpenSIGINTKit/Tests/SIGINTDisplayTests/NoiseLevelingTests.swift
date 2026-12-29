// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

@testable import SIGINTDisplay
import XCTest

final class NoiseLevelingTests: XCTestCase {
    /// Noise-like values around `level(column)`.
    private func picture(lines: Int, width: Int, level: (Int) -> Float) -> [[Float]] {
        var state: UInt64 = 5
        return (0 ..< lines).map { _ in
            (0 ..< width).map { i in
                state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                return level(i) + Float(state >> 40) / Float(1 << 24) * 4 - 2
            }
        }
    }

    private func mean(_ v: [Float]) -> Float { v.reduce(0, +) / Float(v.count) }

    func testASlopeAndASteadyLineGoAndABurstStays() {
        var x = picture(lines: 80, width: 200) { -100 + Float($0) * 0.05 + ($0 == 50 ? 30 : 0) }
        for row in 30 ..< 60 { for i in 100 ..< 140 { x[row][i] += 3 } }
        let y = NoiseLeveling.leveled(x)
        XCTAssertEqual(y.count, 80)
        XCTAssertEqual(mean(y[5]), mean(y[70]), accuracy: 1)
        let columns = (0 ..< 200).map { i in mean((0 ..< 25).map { y[$0][i] }) }
        XCTAssertLessThan(columns.max()! - columns.min()!, 3, "the slope and the line are gone")
        let burst = mean((30 ..< 60).flatMap { y[$0][100 ..< 140] }), around = mean((0 ..< 25).flatMap { y[$0][100 ..< 140] })
        XCTAssertEqual(burst - around, 3, accuracy: 0.3)
        // The picture as a whole stays at the level it had.
        XCTAssertEqual(mean(y[5]), mean(x[5]), accuracy: 1)
    }

    func testCellsWithoutDataStay() {
        var x = picture(lines: 40, width: 10) { Float($0) }
        for row in 0 ..< 40 { x[row][3] = -300 }
        x[4][5] = -.infinity
        let y = NoiseLeveling.leveled(x)
        XCTAssertEqual(y[7][3], -300)
        XCTAssertEqual(y[4][5], -.infinity)
        XCTAssertTrue(y[5][5].isFinite)
    }

    func testTooLittleToLevelIsLeftAlone() {
        let few = picture(lines: 15, width: 10) { Float($0) }
        XCTAssertEqual(NoiseLeveling.leveled(few), few)
        XCTAssertEqual(NoiseLeveling.leveled([]), [])
        var uneven = picture(lines: 20, width: 10) { Float($0) }
        uneven[3].removeLast()
        XCTAssertEqual(NoiseLeveling.leveled(uneven), uneven)
    }
}

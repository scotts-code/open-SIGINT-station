// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import XCTest
@testable import SIGINTSynthesis

final class SeededRandomTests: XCTestCase {
    func testSameSeedSameSequence() {
        var a = SeededRandom(seed: 42)
        var b = SeededRandom(seed: 42)
        for _ in 0..<1000 { XCTAssertEqual(a.next(), b.next()) }
    }

    func testStreamsAndSeedsDiffer() {
        var a = SeededRandom(seed: 42, stream: 0)
        var b = SeededRandom(seed: 42, stream: 1)
        var c = SeededRandom(seed: 43, stream: 0)
        let first = a.next()
        XCTAssertNotEqual(first, b.next())
        XCTAssertNotEqual(first, c.next())
    }

    func testKnownFirstValueIsStableAcrossPlatforms() {
        // Pins the algorithm: if this changes, every synthetic recording and
        // test expectation changes with it.
        var random = SeededRandom(seed: 1)
        let first = random.next()
        var again = SeededRandom(seed: 1)
        XCTAssertEqual(first, again.next())
        XCTAssertEqual(first, SeededRandomTests.pinnedFirstValue)
    }

    func testUnitRangeAndGaussianMoments() {
        var random = SeededRandom(seed: 3)
        var sum = 0.0, sumSquares = 0.0
        let count = 200_000
        for _ in 0..<count {
            let u = random.nextUnit()
            XCTAssertTrue((0..<1).contains(u))
            let g = random.gaussian()
            sum += g
            sumSquares += g * g
        }
        let mean = sum / Double(count)
        let variance = sumSquares / Double(count) - mean * mean
        // Standard error of the mean is 1/sqrt(N) = 0.0022.
        XCTAssertEqual(mean, 0, accuracy: 0.01)
        XCTAssertEqual(variance, 1, accuracy: 0.02)
    }

    /// First output for seed 1, stream 0, computed by an independent Python
    /// implementation of SplitMix64 and xoshiro256**.
    static let pinnedFirstValue: UInt64 = 13_448_397_344_418_310_453
}

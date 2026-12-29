// open-SIGINT-station: SGP4 checked against the authors' verification set.
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
//
// SGP4-VER.TLE and tcppver.out come with the reference code of Vallado,
// Crawford, Hujsak and Kelso, "Revisiting Spacetrack Report #3" (AIAA
// 2006-6753), https://celestrak.org/publications/AIAA/2006-6753/ , run in
// improved mode with WGS-72. They cover near-Earth and deep-space orbits,
// 12-hour and 24-hour resonances, low perigees, the Lyddane choice at low
// inclination, and cases that end in errors.

import XCTest
@testable import SIGINTOrbit

final class SGP4VerificationTests: XCTestCase {
    private func resource(_ name: String) throws -> String {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Resources"))
        return try String(contentsOf: url, encoding: .utf8)
    }

    struct Case {
        var elements: OrbitalElements
        var start: Double
        var stop: Double
        var step: Double
    }

    /// The test elements, in file order, with each one's stop time.
    private func cases() throws -> [Case] {
        let lines = try resource("SGP4-VER.TLE").split(separator: "\n").map(String.init).filter { !$0.hasPrefix("#") }
        var result: [Case] = []
        var i = 0
        while i + 1 < lines.count {
            guard lines[i].hasPrefix("1 "), lines[i + 1].hasPrefix("2 ") else { i += 1; continue }
            let elements = try TLE.parse(line1: lines[i], line2: lines[i + 1], verifyChecksum: false)
            let extra = lines[i + 1].dropFirst(69).split(separator: " ").compactMap { Double($0) }
            result.append(Case(elements: elements, start: extra.count == 3 ? extra[0] : 0,
                               stop: extra.count == 3 ? extra[1] : 0, step: extra.count == 3 ? extra[2] : 1))
            i += 2
        }
        return result
    }

    /// Expected lines: catalog number, then (minutes, position, velocity).
    private func expected() throws -> [(Int, [(Double, [Double])])] {
        var blocks: [(Int, [(Double, [Double])])] = []
        for line in try resource("tcppver.out").split(separator: "\n") {
            let fields = line.split(separator: " ")
            if fields.count == 2, fields[1] == "xx", let n = Int(fields[0]) {
                blocks.append((n, []))
            } else if fields.count >= 7, !blocks.isEmpty {
                let values = fields.prefix(7).compactMap { Double($0) }
                blocks[blocks.count - 1].1.append((values[0], Array(values[1...6])))
            }
        }
        return blocks
    }

    func testEveryVerificationCaseMatchesTheReference() throws {
        let cases = try cases()
        let blocks = try expected()
        XCTAssertEqual(cases.count, blocks.count)
        XCTAssertEqual(cases.count, 33)

        var worstPosition = 0.0, worstVelocity = 0.0, checked = 0
        var errorCodes: [Int] = []
        for (c, block) in zip(cases, blocks) {
            XCTAssertEqual(c.elements.catalogNumber, block.0)
            var sgp4 = try SGP4(elements: c.elements)
            var stoppedEarly = false
            for (minutes, values) in block.1 {
                do {
                    let state = try sgp4.propagate(minutesSinceEpoch: minutes)
                    let got = [state.position.x, state.position.y, state.position.z,
                               state.velocity.x, state.velocity.y, state.velocity.z]
                    for k in 0..<3 { worstPosition = max(worstPosition, abs(got[k] - values[k])) }
                    for k in 3..<6 { worstVelocity = max(worstVelocity, abs(got[k] - values[k])) }
                    checked += 1
                } catch let error as SGP4Error {
                    // The reference prints the previous data line when the
                    // very first step fails; that is the only expected throw.
                    XCTAssertEqual(minutes, 0, "\(block.0) at \(minutes) min: \(error)")
                    errorCodes.append(error.rawValue)
                    stoppedEarly = true
                    break
                }
            }
            // The reference stops a satellite at its first error, so a block
            // that ends before its stop time must fail on the next step.
            if !stoppedEarly, let last = block.1.last?.0, last < c.stop - 1e-6,
               let step = c.nextStep(after: last) {
                do {
                    _ = try sgp4.propagate(minutesSinceEpoch: step)
                    XCTFail("\(block.0) should fail at \(step) min")
                } catch let error as SGP4Error {
                    errorCodes.append(error.rawValue)
                }
            }
        }

        // Same errors, in the same order, as the reference implementation.
        XCTAssertEqual(errorCodes, [1, 1, 6, 6, 4, 3, 6])
        XCTAssertGreaterThan(checked, 600)
        // The file prints 8 decimals for km and 9 for km/s.
        XCTAssertLessThan(worstPosition, 2e-7, "worst position difference \(worstPosition) km")
        XCTAssertLessThan(worstVelocity, 1e-9, "worst velocity difference \(worstVelocity) km/s")
    }

    func testDeepSpaceAndResonanceAreRecognized() throws {
        let cases = try cases()
        func find(_ n: Int) throws -> SGP4 { try SGP4(elements: XCTUnwrap(cases.first { $0.elements.catalogNumber == n }).elements) }
        XCTAssertFalse(try find(5).isDeepSpace, "Vanguard 1, 134-minute period")
        XCTAssertTrue(try find(8195).isDeepSpace, "Molniya, 12-hour resonance")
        XCTAssertTrue(try find(14128).isDeepSpace, "geostationary, 24-hour resonance")
    }
}

extension SGP4VerificationTests.Case {
    /// The reference's next time after `last`, given the file's step. Only
    /// used to find where a satellite fails.
    func nextStep(after last: Double) -> Double? {
        var t = start
        while t <= last + 1e-6 { t += step }
        return min(t, stop)
    }
}

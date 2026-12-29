// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

@testable import SIGINTMeasure
import XCTest

final class ScanAnalyzerTests: XCTestCase {
    let limits = MeasurementLimits(sampleRate: 2e6)
    let analyzer = ScanAnalyzer()

    /// Pulse amplitudes (dB) for a Gaussian beam passing at `hits`, with
    /// pulses only seen within `visibleDB` of the peak.
    func beamTrain(pri: Double, duration: Double, hits: [Double], width3dB: Double,
                   visibleDB: Double = 25, noiseDB: Double = 0.3, seed: UInt64 = 1) -> ([Double], [Double]) {
        var rng = SeededGenerator(seed: seed)
        var times: [Double] = [], amps: [Double] = []
        var t = 0.0
        while t < duration {
            // A Gaussian beam: -3 dB at +/- width/2, so dB = -12 (x / width)^2.
            let nearest = hits.min { abs($0 - t) < abs($1 - t) }!
            let x = (t - nearest) / width3dB
            let db = -20 - 12 * x * x
            if db >= -20 - visibleDB {
                times.append(t)
                amps.append(db + noiseDB * rng.nextGaussian())
            }
            t += pri
        }
        return (times, amps)
    }

    func testCircularScan() throws {
        let (t, a) = beamTrain(pri: 1e-3, duration: 20, hits: [1.3, 5.3, 9.3, 13.3, 17.3], width3dB: 0.05)
        let r = analyzer.analyze(times: t, amplitudesDB: a, observation: 0 ... 20, amplitudeNoiseDB: 0.3, accuracy: limits)
        XCTAssertEqual(r.type, .circular, r.explanation)
        XCTAssertEqual(r.beamHits, 5)
        let p = try XCTUnwrap(r.period.value)
        XCTAssertTrue(p.agrees(with: 4.0), "\(p)")
        XCTAssertLessThan(p.standardUncertainty, 1e-3)
        let ill = try XCTUnwrap(r.illuminationTime.value)
        XCTAssertTrue(ill.agrees(with: 0.05), "\(ill)")
    }

    func testSectorScan() throws {
        // Back and forth: hits alternate 1.0 s and 2.0 s apart.
        let hits = [0.5, 1.5, 3.5, 4.5, 6.5, 7.5, 9.5]
        let (t, a) = beamTrain(pri: 0.5e-3, duration: 10, hits: hits, width3dB: 0.03)
        let r = analyzer.analyze(times: t, amplitudesDB: a, observation: 0 ... 10, amplitudeNoiseDB: 0.3, accuracy: limits)
        XCTAssertEqual(r.type, .sector, r.explanation)
        XCTAssertTrue(try XCTUnwrap(r.period.value).agrees(with: 3.0))
    }

    func testSteady() {
        var rng = SeededGenerator(seed: 2)
        let t = stride(from: 0.0, to: 2.0, by: 1e-3).map { $0 }
        let a = t.map { _ in -30 + 0.2 * rng.nextGaussian() }
        let r = analyzer.analyze(times: t, amplitudesDB: a, observation: 0 ... 2, amplitudeNoiseDB: 0.2, accuracy: limits)
        XCTAssertEqual(r.type, .steady, r.explanation)
        XCTAssertNotNil(r.period.reason)
    }

    func testConicalScan() throws {
        var rng = SeededGenerator(seed: 3)
        let t = stride(from: 0.0, to: 2.0, by: 1e-3).map { $0 }
        // 30 Hz conical scan, 4 dB peak to peak.
        let a = t.map { -30 + 2 * sin(2 * Double.pi * 30 * $0) + 0.2 * rng.nextGaussian() }
        let r = analyzer.analyze(times: t, amplitudesDB: a, observation: 0 ... 2, amplitudeNoiseDB: 0.2, accuracy: limits)
        XCTAssertEqual(r.type, .conical, r.explanation)
        let p = try XCTUnwrap(r.period.value)
        XCTAssertEqual(p.value, 1.0 / 30, accuracy: 2e-4)
        XCTAssertEqual(try XCTUnwrap(r.modulationDepth.value).value, 4, accuracy: 1)
    }

    /// A looping recording repeats its noise exactly: periodic, but no scan.
    func testRepeatedNoiseIsNoConicalScan() {
        var g = SeededGenerator(seed: 7)
        let once = (0 ..< 2_000).map { _ in g.nextGaussian() }
        let amplitudes: [Double] = once + once + Array(once.prefix(400))
        let times = amplitudes.indices.map { Double($0) * 1e-3 }
        let s = analyzer.analyze(times: times, amplitudesDB: amplitudes, observation: 0 ... 4.4, amplitudeNoiseDB: 0.3,
                                       accuracy: limits)
        XCTAssertEqual(s.type, .unknown, s.explanation)
        XCTAssertNil(s.period.value)
    }

    func testTwoHitsIsNotEnough() {
        let (t, a) = beamTrain(pri: 1e-3, duration: 6, hits: [1.5, 5.5], width3dB: 0.05)
        let r = analyzer.analyze(times: t, amplitudesDB: a, observation: 0 ... 6, amplitudeNoiseDB: 0.3, accuracy: limits)
        XCTAssertEqual(r.period.reason, "scan period needs at least three scans, saw 2")
        XCTAssertNotNil(r.illuminationTime.value)
    }

    func testHitsCutByTheDataEdgeAreNotTimed() {
        let (t, a) = beamTrain(pri: 1e-3, duration: 12, hits: [0.0, 4.0, 8.0, 12.0], width3dB: 0.05)
        let r = analyzer.analyze(times: t, amplitudesDB: a, observation: 0 ... 12, amplitudeNoiseDB: 0.3, accuracy: limits)
        XCTAssertEqual(r.beamHits, 2)
    }
}

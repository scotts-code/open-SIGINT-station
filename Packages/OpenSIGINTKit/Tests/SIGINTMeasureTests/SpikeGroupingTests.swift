// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

@testable import SIGINTMeasure
import XCTest

/// Spikes that are not a radar: at random times, and in small bunches with
/// loosely similar spacing, as a switching power supply gives.
final class SpikeGroupingTests: XCTestCase {
    let limits = MeasurementLimits(sampleRate: 2e6, referencePPM: 0.5)

    /// `bunches` a second, at random times, of `sizes` spikes 35 to 50 us apart.
    func spikes(bunches: Double, sizes: ClosedRange<Int>, seconds: Double, seed: UInt64) -> [PulseDescriptor] {
        var random = SeededGenerator(seed: seed)
        var pulses: [PulseDescriptor] = []
        var start = 0.0
        while start < seconds {
            start -= log(Double.random(in: 1e-9 ..< 1, using: &random)) / bunches
            var t = start
            for _ in 0 ..< Int.random(in: sizes, using: &random) {
                pulses.append(pulse(at: t, using: &random))
                t += Double.random(in: 35e-6 ... 50e-6, using: &random)
            }
        }
        return pulses.sorted { $0.timeOfArrival < $1.timeOfArrival }
    }

    /// A spike shorter than two samples: its frequency says nothing.
    func pulse(at t: Double, using random: inout SeededGenerator) -> PulseDescriptor {
        PulseDescriptor(timeOfArrival: t, pulseWidth: Double.random(in: 0.6e-6 ... 0.9e-6, using: &random),
                        frequency: Double.random(in: -50e3 ... 50e3, using: &random), amplitudeDBFS: -30,
                        snrDB: Double.random(in: 13 ... 16, using: &random))
    }

    /// The groups that read as a pulse train of 20 or more pulses.
    func trains(_ pulses: [PulseDescriptor]) -> [(pulses: Int, pri: PRIAnalysis)] {
        PulseGrouper().group(pulses, accuracy: limits).filter { $0.pulses.count >= 20 }.map { group in
            (group.pulses.count, PRIAnalyzer().analyze(toas: group.pulses.map { pulses[$0].timeOfArrival }, snrDB: 14, riseTime: nil, accuracy: limits))
        }.filter { $0.pri.pattern != .irregular }
    }

    func testSpikesAreNoPulseTrain() {
        let patterns: [(bunches: Double, sizes: ClosedRange<Int>, seconds: Double)] = [
            (8000, 1 ... 1, 1), (4000, 2 ... 3, 1), (3000, 2 ... 5, 1), (1500, 3 ... 9, 1), (800, 2 ... 20, 2), (300, 2 ... 20, 1)]
        for p in patterns {
            for seed in 1 ... 3 as ClosedRange<UInt64> {
                let found = trains(spikes(bunches: p.bunches, sizes: p.sizes, seconds: p.seconds, seed: seed))
                XCTAssertTrue(found.isEmpty, "\(p), seed \(seed): \(found.map { "\($0.pulses) \($0.pri.pattern)" })")
            }
        }
    }

    /// A jittered radar seen 15 pulses at a time as its beam goes past.
    func testAScanningJitteredRadarIsStillATrain() throws {
        var random = SeededGenerator(seed: 5)
        var toas: [Double] = []
        for hit in 0 ..< 6 {
            var t = 0.1 + 0.5 * Double(hit)
            for _ in 0 ..< 15 {
                toas.append(t)
                t += 1e-3 * Double.random(in: 0.95 ... 1.05, using: &random)
            }
        }
        let pri = PRIAnalyzer().analyze(toas: toas, snrDB: 20, riseTime: nil, accuracy: limits)
        XCTAssertEqual(pri.pattern, .jitter, pri.explanation)
        XCTAssertEqual(try XCTUnwrap(pri.meanPRI.value).value, 1e-3, accuracy: 2e-5)
    }

    /// A steady radar comes out whole from among the spikes.
    func testARadarAmongSpikesIsFound() throws {
        var random = SeededGenerator(seed: 9)
        let radar = stride(from: 0.0003, to: 1, by: 0.7e-3).map { pulse(at: $0, using: &random) }
        let all = (spikes(bunches: 300, sizes: 1 ... 3, seconds: 1, seed: 4) + radar).sorted { $0.timeOfArrival < $1.timeOfArrival }
        let found = trains(all)
        XCTAssertEqual(found.count, 1, "\(found.map { "\($0.pulses) \($0.pri.pattern)" })")
        let pri = try XCTUnwrap(found.first).pri
        XCTAssertEqual(try XCTUnwrap(pri.meanPRI.value).value, 0.7e-3, accuracy: 2e-6, pri.explanation)
        XCTAssertGreaterThan(Double(try XCTUnwrap(found.first).pulses), 0.9 * Double(radar.count))
    }
}

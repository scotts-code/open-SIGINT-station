// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
@testable import SIGINTDetect
import SIGINTSynthesis
import XCTest

/// Synthetic chirps at 500 kS/s. Noise is white with a density of 1 per Hz
/// (total power = sample rate), so levels are given as C/N0 in dB-Hz.
private struct ChirpSignal {
    static let rate = 500_000.0
    static let center = 10e6

    var sweep: Double
    /// Seconds at which it passes the capture's center.
    var middle: Double
    var density: Double
    var from = -250_000.0
    var to = 250_000.0

    static func samples(seconds: Double, seed: UInt64 = 1, noise: Bool = true, _ chirps: [ChirpSignal]) -> [Float] {
        let n = Int(seconds * rate)
        var out = [Float](repeating: 0, count: 2 * n)
        if noise {
            var state = seed &* 0x9E37_79B9_7F4A_7C15
            let sigma = Float((rate / 2).squareRoot())
            out.withUnsafeMutableBufferPointer { p in
                for i in 0 ..< p.count {
                    // Sum of eight 16-bit uniforms: near enough to Gaussian, and fast.
                    var sum: Int32 = 0
                    for _ in 0 ..< 2 {
                        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                        let x = (state ^ (state >> 29)) &* 0xBF58_476D_1CE4_E5B9
                        sum &+= Int32(truncatingIfNeeded: x & 0xFFFF) &+ Int32(truncatingIfNeeded: (x >> 16) & 0xFFFF)
                        sum &+= Int32(truncatingIfNeeded: (x >> 32) & 0xFFFF) &+ Int32(truncatingIfNeeded: x >> 48)
                    }
                    p[i] = (Float(sum) - 262_140) / 53_509 * sigma
                }
            }
        }
        for c in chirps {
            let amplitude = pow(10, c.density / 20)
            let first = max(0, Int(((c.middle + c.from / c.sweep) * rate).rounded(.up)))
            let last = min(n, Int((c.middle + c.to / c.sweep) * rate))
            guard first < last else { continue }
            for i in first ..< last {
                let t = Double(i) / rate - c.middle
                let phase = Double.pi * c.sweep * t * t
                out[2 * i] += Float(amplitude * cos(phase))
                out[2 * i + 1] += Float(amplitude * sin(phase))
            }
        }
        return out
    }

    static func find(_ samples: [Float], search: Bool = false, chunk: Int = 65_536) throws -> [ChirpDetection] {
        let finder = try XCTUnwrap(ChirpFinder(sampleRate: rate, centerHz: center, settings: ChirpFinderSettings(searchOtherRates: search)))
        var found: [ChirpDetection] = []
        var at = 0
        while at < samples.count {
            let end = min(samples.count, at + 2 * chunk)
            found += finder.process(Array(samples[at ..< end]))
            at = end
        }
        return found + finder.finish()
    }
}

final class ChirpFinderTests: XCTestCase {
    func testFindsAWeakSweepAndTimesIt() throws {
        // 25 dB-Hz: 9 dB below the noise in an SSB-wide receiver.
        let samples = ChirpSignal.samples(seconds: 8, [ChirpSignal(sweep: 100_000, middle: 4.321, density: 25)])
        let found = try ChirpSignal.find(samples)
        XCTAssertEqual(found.count, 1)
        let chirp = try XCTUnwrap(found.first)
        XCTAssertEqual(chirp.rate, 100_000)
        XCTAssertTrue(chirp.listedRate)
        // Time at the center, in seconds.
        let middle = chirp.crossingSample / ChirpSignal.rate + (ChirpSignal.center - chirp.referenceHz) / chirp.rate
        XCTAssertEqual(middle, 4.321, accuracy: 0.004)
        XCTAssertEqual(chirp.zeroFrequencySample(sampleRate: ChirpSignal.rate) / ChirpSignal.rate, 4.321 - 100, accuracy: 0.004)
        XCTAssertEqual(chirp.snrDB, 25 - 10 * log10(2_500), accuracy: 2)
        XCTAssertTrue(chirp.highestIsLimit)
    }

    func testSNRHoldsOverLevelsAndRates() throws {
        for (rate, density) in [(50_000.0, 28.0), (100_000, 55), (500_008.4, 40)] {
            let found = try ChirpSignal.find(ChirpSignal.samples(seconds: 9, [ChirpSignal(sweep: rate, middle: 5, density: density)]))
            XCTAssertEqual(found.map(\.rate), [rate])
            XCTAssertEqual(found.first?.snrDB ?? -99, density - 10 * log10(2_500), accuracy: 2, "\(rate) Hz/s at \(density) dB-Hz")
        }
    }

    func testReportsWhereASweepFadesOut() throws {
        let samples = ChirpSignal.samples(seconds: 9, [ChirpSignal(sweep: 100_000, middle: 5, density: 35, from: -100_000, to: 120_000)])
        let chirp = try XCTUnwrap(ChirpSignal.find(samples).first)
        XCTAssertEqual(chirp.lowestHz, 9.9e6, accuracy: 60_000)
        XCTAssertEqual(chirp.highestHz, 10.12e6, accuracy: 60_000)
        XCTAssertFalse(chirp.lowestIsLimit)
        XCTAssertFalse(chirp.highestIsLimit)
    }

    func testSamplesEndingMidSweepAreALimitNotAFade() throws {
        let samples = ChirpSignal.samples(seconds: 5.5, [ChirpSignal(sweep: 100_000, middle: 5, density: 40)])
        let chirp = try XCTUnwrap(ChirpSignal.find(samples).first)
        XCTAssertTrue(chirp.highestIsLimit)
        XCTAssertLessThan(chirp.highestHz, 10.08e6)
    }

    func testChunkSizeDoesNotMatter() throws {
        let samples = ChirpSignal.samples(seconds: 7, [ChirpSignal(sweep: 100_000, middle: 4, density: 30)])
        let whole = try ChirpSignal.find(samples, chunk: samples.count)
        XCTAssertEqual(whole.count, 1)
        XCTAssertEqual(try ChirpSignal.find(samples, chunk: 777), whole)
        XCTAssertEqual(try ChirpSignal.find(samples, chunk: 2_048), whole)
    }

    func testSilenceAndNoiseGiveNothing() throws {
        XCTAssertEqual(try ChirpSignal.find(ChirpSignal.samples(seconds: 10, seed: 5, []), search: true), [])
        XCTAssertEqual(try ChirpSignal.find([Float](repeating: 0, count: 2_000_000), search: true), [])
    }

    func testDroppedSamplesDoNotHideASweep() throws {
        var samples = ChirpSignal.samples(seconds: 8, [ChirpSignal(sweep: 100_000, middle: 5, density: 35)])
        for i in 4_000_000 ..< 4_200_000 { samples[i] = 0 }  // 0.2 s near 9.9 MHz
        let found = try ChirpSignal.find(samples)
        XCTAssertEqual(found.count, 1)
        XCTAssertGreaterThan(found.first?.highestHz ?? 0, 10.1e6)
    }

    func testSearchMeasuresAnUnlistedRate() throws {
        let samples = ChirpSignal.samples(seconds: 10, [ChirpSignal(sweep: 80_000, middle: 5, density: 38)])
        XCTAssertEqual(try ChirpSignal.find(samples), [], "not on the list, and the search is off")
        let found = try ChirpSignal.find(samples, search: true)
        XCTAssertEqual(found.count, 1)
        let chirp = try XCTUnwrap(found.first)
        XCTAssertFalse(chirp.listedRate)
        XCTAssertEqual(chirp.rate, 80_000, accuracy: 400)
        XCTAssertEqual(chirp.snrDB, 38 - 10 * log10(2_500), accuracy: 2.5)
        let middle = chirp.crossingSample / ChirpSignal.rate + (ChirpSignal.center - chirp.referenceHz) / chirp.rate
        XCTAssertEqual(middle, 5, accuracy: 0.004)
    }

    func testSearchLeavesListedRatesToTheirOwnDetector() throws {
        let samples = ChirpSignal.samples(seconds: 9, [ChirpSignal(sweep: 100_000, middle: 5, density: 45)])
        XCTAssertEqual(try ChirpSignal.find(samples, search: true).map(\.listedRate), [true])
    }

    func testNarrowCaptureIsRefused() {
        XCTAssertNil(ChirpFinder(sampleRate: 96_000, centerHz: 7e6))
        XCTAssertNil(ChirpFinder(sampleRate: 2e6, centerHz: 7e6, usableHalfWidth: 50_000))
        XCTAssertNotNil(ChirpFinder(sampleRate: 200_000, centerHz: 7e6))
    }

    func testChirpsPresetAmongStrongSignals() throws {
        let scene = try XCTUnwrap(ScenePresets.scene(named: "chirps"))
        var stream = try SceneStream(scene: scene)
        let finder = try XCTUnwrap(ChirpFinder(sampleRate: scene.sampleRate, centerHz: scene.centerFrequencyHz))
        var found: [ChirpDetection] = []
        while let block = stream.next(maxSamples: 65_536) { found += finder.process(block) }
        found += finder.finish()
        XCTAssertEqual(found.map { ($0.rate / 1_000).rounded() }.sorted(), [50, 80, 100])
        for truth in stream.truth.emitters {
            guard let sweep = truth.sweep, let start = sweep.sweepStartTimes.first else { continue }
            let match = try XCTUnwrap(found.first { abs($0.rate / sweep.rateHzPerSecond - 1) < 0.01 }, truth.id)
            let seconds = match.crossingSample / scene.sampleRate + (sweep.startHz - match.referenceHz) / match.rate
            XCTAssertEqual(seconds, start, accuracy: match.listedRate ? 0.005 : 0.03, truth.id)
            XCTAssertEqual(match.highestHz, min(sweep.stopHz, finder.band.upperBound), accuracy: 60_000, truth.id)
            XCTAssertEqual(match.highestIsLimit, truth.id != "sounder-50", truth.id)
        }
    }
}

final class ChirpScheduleTests: XCTestCase {
    private let hour = 1_800_000_000.0

    private func sighting(minute: Double, second: Double, rate: Double = 100_000) -> ChirpSighting {
        ChirpSighting(zeroTime: hour + minute * 60 + second, rate: rate, lowestHz: 8e6, highestHz: 9e6, lowestIsLimit: true,
                      highestIsLimit: false, snrDB: 5, score: 20)
    }

    private func always(_ minutes: Double = 600) -> [ChirpListening] {
        [ChirpListening(start: hour - 600, end: hour + minutes * 60, lowHz: 8e6, highHz: 10e6)]
    }

    func testOneSounderWithMissedSweeps() throws {
        XCTAssertEqual(hour.truncatingRemainder(dividingBy: 3_600), 0)
        // Every 5 minutes at 1:17.9, one missed.
        let list = [1, 6, 16, 21, 26].map { sighting(minute: $0, second: 17.9 + ($0 == 16 ? 0.08 : 0)) }
        let sounders = ChirpSchedule.sounders(list, listening: always())
        XCTAssertEqual(sounders.count, 1)
        let one = try XCTUnwrap(sounders.first)
        XCTAssertEqual(one.repeatMinutes, 5)
        XCTAssertEqual(one.offsetSeconds, 77.9, accuracy: 0.05)
        XCTAssertEqual(one.sightings.count, 5)
        XCTAssertEqual(one.chances, 6)
        // Next pass of 8 MHz (80 s after 0 Hz) after minute 27: minute 31.
        XCTAssertEqual(try XCTUnwrap(one.next(atHz: 8e6, after: hour + 27 * 60 + 60)), hour + 31 * 60 + 17.9 + 80, accuracy: 0.1)
    }

    func testTwoSoundersOnTheSameSecondAreSeparated() {
        // 12-minute schedules at minutes 3 and 5, both on second 0.
        let list = [3, 5, 15, 17, 27, 29, 39, 41].map { sighting(minute: $0, second: 0) }
        let sounders = ChirpSchedule.sounders(list, listening: always())
        XCTAssertEqual(sounders.map(\.repeatMinutes), [12, 12])
        XCTAssertEqual(sounders.map(\.offsetSeconds).sorted(), [180, 300])
        XCTAssertEqual(sounders.map(\.chances), [4, 4])
    }

    func testSecondsAndRatesTellSoundersApart() {
        let list = [0, 15, 30].flatMap { [sighting(minute: $0, second: 10), sighting(minute: $0, second: 12), sighting(minute: $0, second: 10, rate: 50_000)] }
        let sounders = ChirpSchedule.sounders(list, listening: always())
        XCTAssertEqual(sounders.count, 3)
        XCTAssertEqual(Set(sounders.map(\.repeatMinutes)), [15])
    }

    func testTimesNotListenedToAreNotMisses() {
        // Heard at 0, 5, 10, then the finder was off until minute 300.
        let list = [0, 5, 10, 300, 305].map { sighting(minute: $0, second: 30) }
        let listening = [ChirpListening(start: hour, end: hour + 720, lowHz: 8e6, highHz: 10e6),
                         ChirpListening(start: hour + 299 * 60, end: hour + 320 * 60, lowHz: 8e6, highHz: 10e6)]
        let sounders = ChirpSchedule.sounders(list, listening: listening)
        XCTAssertEqual(sounders.map(\.repeatMinutes), [5])
        XCTAssertEqual(sounders.map(\.chances), [5])
    }

    func testSecondsAroundTheMinuteStayTogether() throws {
        let list = [sighting(minute: 4, second: 59.95), sighting(minute: 10, second: 0.05), sighting(minute: 15, second: 0)]
        let sounders = ChirpSchedule.sounders(list, listening: always())
        XCTAssertEqual(sounders.count, 1)
        XCTAssertEqual(sounders.first?.repeatMinutes, 5)
        let offset = try XCTUnwrap(sounders.first?.offsetSeconds)
        XCTAssertEqual(min(offset, 300 - offset), 0, accuracy: 0.05)
    }

    func testSingleSighting() {
        let sounders = ChirpSchedule.sounders([sighting(minute: 17, second: 3)], listening: always())
        XCTAssertEqual(sounders.count, 1)
        XCTAssertNil(sounders[0].repeatMinutes)
        XCTAssertNil(sounders[0].next(atHz: 8e6, after: hour))
        XCTAssertEqual(ChirpSchedule.sounders([], listening: []), [])
    }
}

// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
@testable import SIGINTIonosphere
import XCTest

final class TECAnalyzerTests: XCTestCase {
    private func analyze(_ satellite: SyntheticSatellite) throws -> SatelliteTEC {
        try XCTUnwrap(TECAnalyzer().analyze(SyntheticSatellite.file([satellite])).satellites.first)
    }

    /// Largest and RMS difference between the change shown and the truth,
    /// after the one offset nobody can know.
    private func errors(_ result: SatelliteTEC, _ satellite: SyntheticSatellite) -> (largest: Double, rms: Double) {
        let raw = result.points.map { $0.change - satellite.tec($0.time - SyntheticSatellite.start) }
        let mean = raw.reduce(0, +) / Double(raw.count)
        let e = raw.map { $0 - mean }
        return (e.map(abs).max() ?? 0, (e.reduce(0) { $0 + $1 * $1 } / Double(e.count)).squareRoot())
    }

    func testScaleBetweenCarriers() {
        // Published values: 0.105 m per TECU between L1 and L2.
        XCTAssertEqual(TECAnalyzer.metersPerTECU(SyntheticSatellite.gps), 0.1051, accuracy: 0.0001)
    }

    func testChangeFollowsTheTruth() throws {
        let satellite = SyntheticSatellite()
        let result = try analyze(satellite)
        XCTAssertEqual(result.breaks, 0)
        XCTAssertEqual(result.points.count, 480)
        XCTAssertEqual(result.points.map(\.change).min(), 0)
        // 2 mm on each carrier is 0.027 TECU.
        let e = errors(result, satellite)
        XCTAssertEqual(e.rms, 0.027, accuracy: 0.003)
        XCTAssertEqual(try XCTUnwrap(result.noise), 0.027, accuracy: 0.005)
    }

    func testOtherFrequenciesGiveTheSameAnswer() throws {
        var satellite = SyntheticSatellite()
        satellite.pair = FrequencyPair(firstName: "E1", secondName: "E5a", firstHz: 1_575.42e6, secondHz: 1_176.45e6)
        XCTAssertLessThan(errors(try analyze(satellite), satellite).largest, 0.12)
    }

    // MARK: Lost cycles

    /// Every kind of slip, including the two each test is blind to: the same
    /// number on both carriers, and 4 with 5, which moves TEC by only 0.25.
    func testSlipsAreFoundAndBridged() throws {
        for slip in [(1, 0), (0, 1), (1, 1), (-1, -1), (4, 5), (9, 7), (120, -45), (1_000, 1_000)] {
            var satellite = SyntheticSatellite()
            satellite.slips = [200: slip]
            let result = try analyze(satellite)
            XCTAssertEqual(result.breaks, 1, "\(slip)")
            let change = result.points.first { $0.stretch == 1 }?.time ?? 0
            XCTAssertEqual((change - SyntheticSatellite.start) / 30, 200, accuracy: 2, "\(slip)")
            // The codes join the stretches: good to a few tenths of a TECU.
            XCTAssertLessThan(errors(result, satellite).largest, 1.2, "\(slip)")
        }
    }

    func testReportedLossOfLockBreaksTheStretch() throws {
        var file = SyntheticSatellite.file([SyntheticSatellite()])
        file.tracks[0].lostLock[100] = true
        // The flagged epoch itself has no second carrier: the break still counts.
        file.tracks[0].phase2[100] = .nan
        XCTAssertEqual(try XCTUnwrap(TECAnalyzer().analyze(file).satellites.first).breaks, 1)
    }

    /// Codes with a meter of noise must not create slips.
    func testNoisyCodesMakeNoFalseSlips() throws {
        for number in 1 ... 12 {
            var satellite = SyntheticSatellite()
            satellite.number = number
            satellite.codeNoise = 1.0
            satellite.count = 720
            XCTAssertEqual(try analyze(satellite).breaks, 0, "satellite \(number)")
        }
    }

    /// Real storm structure moves TEC by tens of TECU a minute. It must come
    /// through as measured, not be cut out as lost cycles.
    func testStormIsKept() throws {
        var satellite = SyntheticSatellite()
        satellite.tec = { t in
            let base = 80 + 20 * cos(2 * .pi * t / 43_200)
            guard t > 6_000, t < 9_000 else { return base }
            return base + 25 * sin(2 * .pi * t / 400) * sin(.pi * (t - 6_000) / 3_000) + 10 * sin(2 * .pi * t / 170) * sin(.pi * (t - 6_000) / 3_000)
        }
        let result = try analyze(satellite)
        XCTAssertEqual(result.breaks, 0)
        XCTAssertLessThan(errors(result, satellite).largest, 0.15)
        XCTAssertGreaterThan(try XCTUnwrap(result.highestROTI).value, 15)
    }

    func testWithoutCodesStretchesAreJoinedEndToEnd() throws {
        var satellite = SyntheticSatellite()
        satellite.hasCodes = false
        satellite.slips = [200: (3, 0)]
        let result = try analyze(satellite)
        XCTAssertEqual(result.breaks, 1)
        XCTAssertLessThan(errors(result, satellite).largest, 0.4)
    }

    func testLongGapStartsANewPass() throws {
        var satellite = SyntheticSatellite()
        satellite.missing = Set(200 ..< 260)
        let result = try analyze(satellite)
        XCTAssertEqual(result.breaks, 0)
        XCTAssertEqual(Set(result.points.map(\.pass)), [0, 1])
        for pass in 0 ... 1 { XCTAssertEqual(result.points.filter { $0.pass == pass }.map(\.change).min(), 0) }
    }

    // MARK: ROTI

    /// A steady 1 TECU/min ramp has no scatter; a 60 s period square-ish
    /// change of known size has exactly the scatter it is given.
    func testROTIValue() throws {
        var satellite = SyntheticSatellite()
        satellite.phaseNoise = 0
        satellite.tec = { t in 30 + t / 60 }
        XCTAssertLessThan(try XCTUnwrap(try analyze(satellite).highestROTI).value, 1e-6)
        // Every other epoch 0.1 TECU higher: rates alternate between +0.2
        // and -0.2 TECU/min, so ROTI is 0.2.
        satellite.tec = { t in 30 + (Int((t / 30).rounded()) % 2 == 0 ? 0 : 0.1) }
        let result = try analyze(satellite)
        XCTAssertEqual(result.roti.count, 48)
        for point in result.roti { XCTAssertEqual(point.value, 0.2, accuracy: 0.003) }
        XCTAssertEqual(result.roti[0].time, SyntheticSatellite.start + 150)
    }

    /// One-second files are measured on the same 30 s steps, so values can
    /// be compared between files.
    func testOneSecondFileGivesTheSameROTI() throws {
        var slow = SyntheticSatellite(), fast = SyntheticSatellite()
        let tec: (Double) -> Double = { t in 30 + 0.8 * sin(2 * .pi * t / 190) }
        slow.phaseNoise = 0
        slow.count = 120
        slow.tec = tec
        fast = slow
        fast.interval = 1
        fast.count = 3_600
        let a = try analyze(slow), b = try analyze(fast)
        XCTAssertEqual(b.points.count, 120)
        XCTAssertEqual(a.roti.count, b.roti.count)
        for (x, y) in zip(a.roti, b.roti) { XCTAssertEqual(x.value, y.value, accuracy: 1e-6) }
    }

    func testNoiseFloorAndWeakSignals() throws {
        var satellite = SyntheticSatellite()
        satellite.tec = { _ in 30 }
        let result = try analyze(satellite)
        let mean = result.roti.map(\.value).reduce(0, +) / Double(result.roti.count)
        XCTAssertEqual(mean, try XCTUnwrap(result.rotiFloor), accuracy: 0.02)
        satellite.signal = { $0 < 240 ? 30 : 46 }
        let half = try analyze(satellite)
        XCTAssertEqual(half.points.count, 480, "weak signals still show their TEC")
        XCTAssertEqual(half.roti.count, 24)
        let none = try XCTUnwrap(TECAnalyzer(minimumSignal: 0).analyze(SyntheticSatellite.file([satellite])).satellites.first)
        XCTAssertEqual(none.roti.count, 48)
    }

    func testSparseFileExplainsMissingROTI() throws {
        var satellite = SyntheticSatellite()
        satellite.interval = 60
        satellite.count = 240
        let result = TECAnalyzer().analyze(SyntheticSatellite.file([satellite]))
        XCTAssertNil(result.summary)
        XCTAssertTrue(result.notes.contains { $0.contains("every 60 seconds") }, "\(result.notes)")
        XCTAssertEqual(result.satellites.first?.points.count, 240)
    }

    // MARK: Waves

    /// A 15-minute, 0.5 TECU wave on a large daily curve comes through at
    /// nearly full size; the curve itself is taken away.
    func testVariationsKeepWavesAndDropTheDailyCurve() throws {
        var satellite = SyntheticSatellite()
        let slow = satellite.tec
        XCTAssertLessThan(try analyze(satellite).points.compactMap(\.variation).map(abs).max() ?? 9, 0.25)
        satellite.tec = { t in slow(t) + 0.5 * sin(2 * .pi * t / 900) }
        let values = try analyze(satellite).points.compactMap(\.variation)
        XCTAssertEqual(values.count, 480 - 60, "15 minutes at each end can't be judged")
        XCTAssertEqual(values.max() ?? 0, 0.5, accuracy: 0.15)
    }

    // MARK: Whole files

    func testFileThroughReaderAndSummary() throws {
        var quiet = SyntheticSatellite(), stormy = SyntheticSatellite()
        stormy.number = 7
        stormy.tec = { t in 40 + (t > 7_200 && t < 7_500 ? 3 * sin(2 * .pi * t / 130) : 0) }
        quiet.number = 3
        let source = SyntheticSatellite.file([quiet, stormy])
        let file = try RINEXReader.read(Data(RINEXWriter.version3(source).utf8))
        XCTAssertEqual(file.tracks.count, 2)
        XCTAssertEqual(file.interval, 30)
        XCTAssertEqual(file.tracks[0].phase1[100], source.tracks[0].phase1[100], accuracy: 0.0006)
        let result = TECAnalyzer().analyze(file)
        let summary = try XCTUnwrap(result.summary)
        XCTAssertEqual(summary.highestSatellite.description, "G07")
        XCTAssertEqual(summary.highestTime, SyntheticSatellite.start + 7_350)
        XCTAssertLessThan(summary.median, 0.15)
        XCTAssertGreaterThan(summary.highest, 1)
        XCTAssertEqual(result.windows.count, 48)
        XCTAssertEqual(result.windows[24].satellites, 2)
        let csv = result.csv(timeSystem: file.timeSystem).split(separator: "\n")
        XCTAssertEqual(csv.count, 961)
        XCTAssertTrue(csv[1].hasPrefix("2024-05-10T00:00:00,G03,L1/L2,1,"), String(csv[1]))
    }

    /// Position fields in a header must not reach anything the module returns.
    func testStationPositionIsNotKept() throws {
        let text = RINEXWriter.version3(SyntheticSatellite.file([SyntheticSatellite()]))
        let marked = text.replacingOccurrences(of: "\n  2024     5", with: "\n" + "  1111111.1111  2222222.2222  3333333.3333".padding(toLength: 60, withPad: " ", startingAt: 0)
            + "APPROX POSITION XYZ\n" + "SECRETNAME".padding(toLength: 60, withPad: " ", startingAt: 0) + "MARKER NAME\n  2024     5")
        XCTAssertTrue(marked.contains("SECRETNAME"))
        let file = try RINEXReader.read(Data(marked.utf8))
        let all = "\(file)" + "\(TECAnalyzer().analyze(file))" + TECAnalyzer().analyze(file).csv(timeSystem: "GPS")
        XCTAssertFalse(all.contains("SECRETNAME"))
        XCTAssertFalse(all.contains("1111111.1"))
    }
}

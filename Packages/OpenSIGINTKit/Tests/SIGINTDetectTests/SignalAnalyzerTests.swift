// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

@testable import SIGINTDetect
import SIGINTMeasure
import XCTest

/// End-to-end tests: synthetic IQ with known truth through the whole
/// pipeline. Each check is "truth within 3 standard uncertainties".
final class SignalAnalyzerTests: XCTestCase {
    let fs = 1e6
    let center = 10e6
    var limits: MeasurementLimits { MeasurementLimits(sampleRate: fs, referencePPM: 0.5) }

    func analyze(_ scene: IQFixture, band: AnalysisBand = .auto) throws -> SignalAnalyzer.Output {
        try SignalAnalyzer().analyze(samples: scene.samples, sampleRate: fs, centerFrequency: center, band: band, accuracy: limits).get()
    }

    func report(_ out: SignalAnalyzer.Output, near frequency: Double, tolerance: Double = 5e3) throws -> SignalReport {
        try XCTUnwrap(out.reports.first { r in
            guard let f = r.centerFrequency.value?.value else { return false }
            return abs(f - frequency) <= tolerance
        }, "no report near \(frequency): \(out.reports.map { ($0.family, $0.centerFrequency) })")
    }

    func assertAgrees(_ p: Parameter?, _ truth: Double, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        guard let v = p?.value else { return XCTFail("\(what) not measured: \(String(describing: p))", file: file, line: line) }
        XCTAssertTrue(v.agrees(with: truth), "\(what): \(v.value) +/- \(v.standardUncertainty), truth \(truth)", file: file, line: line)
    }

    func testContinuousCarrier() throws {
        var scene = IQFixture(sampleRate: fs, duration: 0.5, noiseDBFS: -50)
        scene.addTone(frequency: 123_456.7, powerDBFS: -30)
        let out = try analyze(scene)
        XCTAssertEqual(out.reports.count, 1, "\(out.reports.map(\.family))")
        let r = try report(out, near: center + 123_456.7)
        XCTAssertEqual(r.family, .continuous, r.familyReason)
        assertAgrees(r.centerFrequency, center + 123_456.7, "frequency")
        assertAgrees(r.power, -30, "power")
        XCTAssertEqual(r.bandwidth?.minus3dB.value?.bound, .atMost)
        XCTAssertEqual(r.scan?.type, .steady, r.scan?.explanation ?? "")
        // The reference error dominates: 0.5 ppm at 10.12 MHz over sqrt(3).
        XCTAssertEqual(try XCTUnwrap(r.centerFrequency.value).standardUncertainty, 0.5e-6 * 10.123e6 / 3.0.squareRoot(), accuracy: 0.2)
    }

    func testPulsedRadarWithCircularScan() throws {
        var scene = IQFixture(sampleRate: fs, duration: 2.0, noiseDBFS: -50, seed: 4)
        let pri = 1e-3, pw = 20e-6, f = -150e3
        let scanPeriod = 0.5, beam = 0.04
        var t = 0.0005
        while t < 2.0 {
            // Gaussian beam passing at 0.2, 0.7, 1.2, 1.7 s.
            let phase = (t - 0.2).truncatingRemainder(dividingBy: scanPeriod)
            let x = (phase > scanPeriod / 2 ? phase - scanPeriod : phase) / beam
            let db = -20 - 12 * x * x
            if db > -50 { scene.addPulse(toa: t, width: pw, frequency: f, powerDBFS: db, rise: 3e-6) }
            t += pri
        }
        let out = try analyze(scene)
        let r = try report(out, near: center + f)
        XCTAssertEqual(r.family, .pulsed, r.familyReason)
        let pulses = try XCTUnwrap(r.pulses)
        XCTAssertEqual(pulses.pri.pattern, .constant, pulses.pri.explanation)
        assertAgrees(pulses.pri.meanPRI, pri, "PRI")
        assertAgrees(pulses.pulseWidth, pw, "PW")
        assertAgrees(r.centerFrequency, center + f, "frequency")
        assertAgrees(pulses.pri.dutyCycle, 100 * pw / pri, "duty cycle")
        let scan = try XCTUnwrap(r.scan)
        XCTAssertEqual(scan.type, .circular, scan.explanation)
        assertAgrees(scan.period, scanPeriod, "scan period")
        assertAgrees(scan.illuminationTime, beam, "illumination time")
    }

    func testStaggeredRadar() throws {
        var scene = IQFixture(sampleRate: fs, duration: 0.3, noiseDBFS: -50, seed: 6)
        let levels = [800e-6, 1000e-6, 1150e-6]
        var t = 0.001
        var k = 0
        while t < 0.3 {
            scene.addPulse(toa: t, width: 10e-6, frequency: 200e3, powerDBFS: -25, rise: 2e-6)
            t += levels[k % 3]
            k += 1
        }
        let out = try analyze(scene)
        let r = try report(out, near: center + 200e3)
        let pri = try XCTUnwrap(r.pulses?.pri)
        XCTAssertEqual(pri.pattern, .stagger, pri.explanation)
        XCTAssertEqual(pri.staggerLevels.count, 3)
        for (m, truth) in zip(pri.staggerLevels, levels) { XCTAssertTrue(m.agrees(with: truth), "\(m) vs \(truth)") }
        assertAgrees(pri.framePeriod, levels.reduce(0, +), "frame")
    }

    func testTwoRadarsOnOneFrequencyAreSeparatedByPRI() throws {
        var scene = IQFixture(sampleRate: fs, duration: 0.3, noiseDBFS: -50, seed: 8)
        for t in stride(from: 0.001, to: 0.3, by: 1e-3) {
            scene.addPulse(toa: t, width: 15e-6, frequency: -50e3, powerDBFS: -25, rise: 2e-6)
        }
        for t in stride(from: 0.00137, to: 0.3, by: 1.37e-3) {
            scene.addPulse(toa: t, width: 15e-6, frequency: -50e3, powerDBFS: -28, rise: 2e-6)
        }
        let out = try analyze(scene)
        let radars = out.reports.filter { $0.family == .pulsed }
        XCTAssertEqual(radars.count, 2, "\(out.reports.map { ($0.family, $0.pulses?.pri.meanPRI) })")
        let pris = radars.compactMap { $0.pulses?.pri.meanPRI.value?.value }.sorted()
        XCTAssertEqual(pris.count, 2)
        if pris.count == 2 {
            XCTAssertEqual(pris[0], 1e-3, accuracy: 1e-7)
            XCTAssertEqual(pris[1], 1.37e-3, accuracy: 1e-7)
        }
    }

    func testSawtoothSweeps() throws {
        // A chirp sounder: -300 kHz to +300 kHz at 1.5 MHz/s (0.4 s), every 0.5 s.
        var scene = IQFixture(sampleRate: fs, duration: 2.0, noiseDBFS: -50, seed: 10)
        scene.addSweeps(start: -300e3, rate: 1.5e6, sweepDuration: 0.4, period: 0.5, t0: 0.05, powerDBFS: -30)
        let out = try analyze(scene)
        let r = try XCTUnwrap(out.reports.first { $0.family == .swept }, "\(out.reports.map { ($0.family, $0.familyReason) })")
        let sweep = try XCTUnwrap(r.sweep)
        XCTAssertEqual(sweep.shape, .sawtooth)
        XCTAssertEqual(sweep.sweeps, 4)
        assertAgrees(sweep.rate, 1.5e6, "sweep rate")
        assertAgrees(sweep.repetitionInterval, 0.5, "repetition interval")
        assertAgrees(sweep.start, center - 300e3, "sweep start")
        assertAgrees(sweep.stop, center + 300e3, "sweep stop")
        XCTAssertEqual(out.reports.count, 1, "\(out.reports.map { ($0.family, $0.centerFrequency) })")
    }

    func testIrregularBurstsAreBursts() throws {
        var scene = IQFixture(sampleRate: fs, duration: 1.0, noiseDBFS: -50, seed: 12)
        var rng = FixtureRandom(seed: 99)
        var t = 0.01
        var count = 0
        while t < 0.95 {
            let length = 0.005 + 0.02 * rng.uniform()
            scene.addPulse(toa: t, width: length, frequency: 300e3, powerDBFS: -30, rise: 20e-6)
            t += length + 0.01 + 0.08 * rng.uniform()
            count += 1
        }
        let out = try analyze(scene)
        let r = try report(out, near: center + 300e3)
        XCTAssertEqual(r.family, .burst, r.familyReason)
        XCTAssertEqual(r.pulses?.pulseCount, count)
    }

    func testManualBandAndTimeWindowSelectOneSignal() throws {
        var scene = IQFixture(sampleRate: fs, duration: 0.5, noiseDBFS: -50, seed: 14)
        scene.addTone(frequency: 100e3, powerDBFS: -30)
        scene.addTone(frequency: -200e3, powerDBFS: -30)
        scene.addTone(frequency: 350e3, powerDBFS: -35, from: 0.3, to: 0.5)
        // Only the band around +100 kHz.
        let band = AnalysisBand(mode: .manual(lower: center + 50e3, upper: center + 150e3))
        let out = try analyze(scene, band: band)
        XCTAssertEqual(out.reports.count, 1, "\(out.reports.map(\.centerFrequency))")
        assertAgrees(try report(out, near: center + 100e3).centerFrequency, center + 100e3, "frequency in manual band")
        // A time window before the third tone starts.
        let windowed = try analyze(scene, band: AnalysisBand(timeWindow: 0 ... 0.25))
        XCTAssertNil(windowed.reports.first { abs(($0.centerFrequency.value?.value ?? 0) - (center + 350e3)) < 5e3 })
        XCTAssertEqual(windowed.reports.count, 2)
    }

    func testPulseWidthBelowFourSamplesGivesTheRequirementReason() throws {
        var scene = IQFixture(sampleRate: fs, duration: 0.1, noiseDBFS: -50, seed: 16)
        for t in stride(from: 0.001, to: 0.1, by: 1e-3) {
            scene.addPulse(toa: t, width: 3e-6, frequency: 0, powerDBFS: -20, rise: 1e-6)
        }
        let out = try analyze(scene)
        let r = try report(out, near: center, tolerance: 20e3)
        // Not measured, but bounded: the requirement's reason goes in the notes.
        let width = try XCTUnwrap(r.pulses?.pulseWidth.value)
        XCTAssertEqual(width.bound, .atMost)
        XCTAssertGreaterThanOrEqual(width.value, 3e-6)
        XCTAssertTrue(r.notes.contains { $0.hasPrefix("PW below 4 samples at 1 MS/s") }, "\(r.notes)")
    }

    func testReportsExportAsJSONAndPDWsAsCSV() throws {
        var scene = IQFixture(sampleRate: fs, duration: 0.1, noiseDBFS: -50)
        for t in stride(from: 0.001, to: 0.1, by: 2e-3) { scene.addPulse(toa: t, width: 50e-6, frequency: 0, powerDBFS: -25, rise: 3e-6) }
        let out = try analyze(scene)
        let json = try out.reports.jsonData()
        XCTAssertEqual(try JSONDecoder().decode([SignalReport].self, from: json), out.reports)
        XCTAssertEqual(out.pulses.csv().split(separator: "\n").count, 1 + out.pulses.count)
    }
}

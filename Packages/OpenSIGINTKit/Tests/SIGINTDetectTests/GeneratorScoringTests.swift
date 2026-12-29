// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTDetect
import SIGINTMeasure
import SIGINTProfiles
import SIGINTSynthesis
import XCTest

/// Scores the pipeline against the synthesis module's preset scenes and
/// their exact ground truth, with the ideal synthetic receiver profile.
/// Every row is "truth within 3 standard uncertainties"; the table printed
/// at the end is the accuracy report.
final class GeneratorScoringTests: XCTestCase {
    struct Row {
        var scene: String
        var emitter: String
        var parameter: String
        var truth: Double
        var measured: MeasuredValue?
        var reason: String?

        var z: Double? {
            guard let m = measured, m.standardUncertainty > 0 else { return nil }
            switch m.bound {
            case .estimate: return (m.value - truth) / m.standardUncertainty
            case .atMost: return truth <= m.value ? 0 : (truth - m.value) / m.standardUncertainty
            case .atLeast: return truth >= m.value ? 0 : (m.value - truth) / m.standardUncertainty
            }
        }

        var passed: Bool { measured?.agrees(with: truth) ?? false }
    }

    nonisolated(unsafe) static var rows: [Row] = []

    override class func tearDown() {
        print(table(rows))
        super.tearDown()
    }

    static func table(_ rows: [Row]) -> String {
        var lines = ["| Scene | Emitter | Parameter | Truth | Measured | 1-sigma | Error / sigma | Within 3 sigma |",
                     "|---|---|---|---|---|---|---|---|"]
        for r in rows {
            let m = r.measured
            let bound = m.map { $0.bound == .atMost ? "<= " : $0.bound == .atLeast ? ">= " : "" } ?? ""
            lines.append("| \(r.scene) | \(r.emitter) | \(r.parameter) | \(fmt(r.truth)) | "
                + (m.map { bound + fmt($0.value) } ?? "not measured: \(r.reason ?? "?")") + " | "
                + (m.map { fmt($0.standardUncertainty) } ?? "") + " | "
                + (r.z.map { String(format: "%.2f", $0) } ?? "") + " | " + (r.passed ? "yes" : "NO") + " |")
        }
        return lines.joined(separator: "\n")
    }

    static func fmt(_ v: Double) -> String {
        let a = abs(v)
        if a == 0 { return "0" }
        if a >= 1e5 || a < 1e-3 { return String(format: "%.6g", v) }
        return String(format: "%.6g", v)
    }

    /// The true 99% occupied bandwidth of a tone-modulated carrier. The
    /// truth's bandwidth is nominal (Carson's rule for FM holds about 98%
    /// of the power); the spectrum is a set of lines at multiples of the
    /// modulating frequency, so the 0.5% points fall on the outermost line
    /// needed: the smallest n with more than 0.5% of the power beyond the
    /// lines up to n - 1 on each side, giving 2 n fm.
    static func occupied99(_ e: EmitterTruth) -> Double {
        guard let fm = e.modulatingHz else { return e.bandwidthHz }
        var lines: [Double]  // power of line k (k >= 1) relative to the total, one side
        switch e.kind {
        case .fm:
            let beta = (e.deviationHz ?? 0) / fm
            lines = (1 ... 20).map { pow(jn(Int32($0), beta), 2) }  // Bessel: total power is 1
        case .am:
            let m = e.modulationIndex ?? 0
            lines = [m * m / 4 / (1 + m * m / 2)]
        default:
            return e.bandwidthHz
        }
        var beyond = lines.reduce(0, +)
        for (k, p) in lines.enumerated() {
            if beyond - p < 0.005 { return 2 * Double(k + 1) * fm }
            beyond -= p
        }
        return 2 * Double(lines.count) * fm
    }

    func run(_ scene: SynthScene, name: String) throws -> (SignalAnalyzer.Output, GroundTruth) {
        let rendered = try SynthRenderer.render(scene)
        let accuracy = ProfileAccuracy(receiver: .synthetic(sampleRate: scene.sampleRate),
                                       settings: ReceiverSettings(sampleRate: scene.sampleRate, centerFrequencyHz: scene.centerFrequencyHz))
        let out = try SignalAnalyzer().analyze(samples: rendered.samples, sampleRate: scene.sampleRate,
                                               centerFrequency: scene.centerFrequencyHz, accuracy: accuracy).get()
        return (out, rendered.truth)
    }

    /// The report whose center frequency is nearest the emitter's carrier,
    /// within half its bandwidth plus 5 kHz.
    func match(_ e: EmitterTruth, in reports: [SignalReport], family: SIGINTMeasure.SignalFamily? = nil) -> SignalReport? {
        reports.filter { r in
            guard let f = r.centerFrequency.value?.value else { return false }
            return abs(f - e.carrierHz) <= e.bandwidthHz / 2 + 5e3 && (family == nil || r.family == family)
        }.min { abs($0.centerFrequency.value!.value - e.carrierHz) < abs($1.centerFrequency.value!.value - e.carrierHz) }
    }

    /// Fails the test for every row of `scene` whose truth is outside 3
    /// standard uncertainties of the measurement.
    func assertWithinThreeSigma(_ scene: String, file: StaticString = #filePath, line: UInt = #line) {
        for r in Self.rows where r.scene == scene && !r.passed {
            XCTFail("\(scene) \(r.emitter) \(r.parameter): truth \(r.truth), measured \(r.measured.map { "\($0.value) +/- \($0.standardUncertainty)" } ?? r.reason ?? "nothing")",
                    file: file, line: line)
        }
    }

    func add(_ scene: String, _ e: EmitterTruth, _ parameter: String, _ truth: Double, _ p: Parameter?) {
        Self.rows.append(Row(scene: scene, emitter: e.id, parameter: parameter, truth: truth, measured: p?.value,
                             reason: p?.reason ?? (p == nil ? "no report" : nil)))
    }

    func testRadarScene() throws {
        let (out, truth) = try run(ScenePresets.radar(), name: "radar")
        for e in truth.emitters {
            let r = match(e, in: out.reports, family: .pulsed)
            XCTAssertNotNil(r, "no pulsed report for \(e.id): \(out.reports.map { ($0.family, $0.centerFrequency.value?.value ?? 0) })")
            add("radar", e, "family pulsed", 1, r.map { _ in .measured(MeasuredValue(1, uncertainty: 0.01, unit: .count)) })
            add("radar", e, "carrier (Hz)", e.carrierHz, r?.centerFrequency)
            if let pw = e.pulseWidth { add("radar", e, "PW (s)", pw, r?.pulses?.pulseWidth) }
            let pri = r?.pulses?.pri
            switch e.priPattern {
            case let .constant(p)?:
                add("radar", e, "PRI (s)", p, pri?.meanPRI)
                XCTAssertEqual(pri?.pattern, .constant, pri?.explanation ?? "")
            case let .stagger(levels)?:
                XCTAssertEqual(pri?.pattern, .stagger, pri?.explanation ?? "")
                add("radar", e, "stagger frame (s)", levels.reduce(0, +), pri?.framePeriod)
                // Levels are reported in the order seen; align by rotation.
                if let measured = pri?.staggerLevels, measured.count == levels.count {
                    func mismatch(_ shift: Int) -> Double {
                        var total = 0.0
                        for (i, l) in levels.enumerated() { total += abs(measured[(i + shift) % levels.count].value - l) }
                        return total
                    }
                    let shift = (0 ..< levels.count).min { mismatch($0) < mismatch($1) }!
                    for (i, l) in levels.enumerated() {
                        add("radar", e, "stagger level \(i + 1) (s)", l, .measured(measured[(i + shift) % levels.count]))
                    }
                }
            case let .jitter(mean, fraction)?:
                XCTAssertEqual(pri?.pattern, .jitter, pri?.explanation ?? "")
                // The truth's mean is nominal; compare with the realized intervals.
                let realized = e.pulses.compactMap(\.priBefore)
                add("radar", e, "mean PRI (s)", realized.reduce(0, +) / Double(realized.count), pri?.meanPRI)
                add("radar", e, "jitter (%)", 100 * fraction, pri?.jitterPercent)
                _ = mean
            case let .dwellSwitch(dwells)?:
                XCTAssertEqual(pri?.pattern, .dwellSwitch, pri?.explanation ?? "")
                for d in dwells {
                    let m = pri?.dwells.min { abs($0.pri.value - d.pri) < abs($1.pri.value - d.pri) }
                    add("radar", e, "dwell PRI (s)", d.pri, m.map { .measured($0.pri) })
                }
            default:
                break
            }
            if let scan = e.scan {
                XCTAssertEqual(r?.scan?.type.rawValue, scan.kind.rawValue, r?.scan?.explanation ?? "")
                add("radar", e, "scan period (s)", scan.period, r?.scan?.period)
                if let ill = scan.illuminationTime { add("radar", e, "illumination (s)", ill, r?.scan?.illuminationTime) }
            }
            if case let .linearFM(bandwidth)? = e.intrapulse, let pw = e.pulseWidth {
                add("radar", e, "intrapulse chirp (Hz/s)", bandwidth / pw, r?.pulses?.intrapulseChirpRate)
            }
        }
        assertWithinThreeSigma("radar")
    }

    func testOverTheHorizonScene() throws {
        let (out, truth) = try run(ScenePresets.overTheHorizon(), name: "oth")
        for e in truth.emitters {
            if let sweep = e.sweep {
                let r = out.reports.filter { $0.family == .swept }.min { a, b in
                    abs((a.centerFrequency.value?.value ?? 0) - e.carrierHz) < abs((b.centerFrequency.value?.value ?? 0) - e.carrierHz)
                }
                XCTAssertNotNil(r, "no swept report for \(e.id)")
                add("oth", e, "sweep rate (Hz/s)", sweep.shape == .triangle ? abs(sweep.rateHzPerSecond) : sweep.rateHzPerSecond, r?.sweep?.rate)
                add("oth", e, "sweep repetition (Hz)", sweep.repetitionHz, r?.sweep?.repetitionFrequency)
                add("oth", e, "sweep start (Hz)", min(sweep.startHz, sweep.stopHz), r?.sweep?.start)
                add("oth", e, "sweep stop (Hz)", max(sweep.startHz, sweep.stopHz), r?.sweep?.stop)
            } else {
                let r = match(e, in: out.reports)
                add("oth", e, "carrier (Hz)", e.carrierHz, r?.centerFrequency)
                add("oth", e, "occupied BW 99% (Hz)", Self.occupied99(e), r?.bandwidth?.occupied99)
            }
        }
        assertWithinThreeSigma("oth")
    }

    func testCommsScene() throws {
        let (out, truth) = try run(ScenePresets.comms(), name: "comms")
        for e in truth.emitters {
            let r = match(e, in: out.reports)
            XCTAssertNotNil(r, "no report for \(e.id)")
            add("comms", e, "carrier (Hz)", e.carrierHz, r?.centerFrequency)
            // The generator's level is the carrier's; the report measures
            // total power, which AM's sidebands raise by 1 + m^2 / 2.
            let total = e.kind == .am ? e.powerDBFS + 10 * log10(1 + pow(e.modulationIndex ?? 0, 2) / 2) : e.powerDBFS
            add("comms", e, "power (dBFS)", total, r?.power)
            if e.bandwidthHz > 0 { add("comms", e, "occupied BW 99% (Hz)", Self.occupied99(e), r?.bandwidth?.occupied99) }
        }
        assertWithinThreeSigma("comms")
    }

    func testBasicScene() throws {
        let (out, truth) = try run(ScenePresets.basic(), name: "basic")
        for e in truth.emitters {
            switch e.family {
            case .swept:
                let r = out.reports.first { $0.family == .swept }
                add("basic", e, "sweep rate (Hz/s)", e.sweep!.rateHzPerSecond, r?.sweep?.rate)
                add("basic", e, "sweep repetition (Hz)", e.sweep!.repetitionHz, r?.sweep?.repetitionFrequency)
            case .pulsed:
                let r = match(e, in: out.reports, family: .pulsed)
                add("basic", e, "carrier (Hz)", e.carrierHz, r?.centerFrequency)
                add("basic", e, "PW (s)", e.pulseWidth!, r?.pulses?.pulseWidth)
                if case let .constant(p)? = e.priPattern { add("basic", e, "PRI (s)", p, r?.pulses?.pri.meanPRI) }
            default:
                let r = match(e, in: out.reports, family: .continuous)
                add("basic", e, "carrier (Hz)", e.carrierHz, r?.centerFrequency)
                add("basic", e, "power (dBFS)", e.powerDBFS, r?.power)
            }
        }
        XCTAssertEqual(out.reports.count, truth.emitters.count, "\(out.reports.map { ($0.family, $0.centerFrequency.value?.value ?? 0) })")
        assertWithinThreeSigma("basic")
    }
}

// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import SIGINTAnalysis
import SIGINTSources

/// The self-test's checks, in the order they run.
public enum SelfTestCheck: String, CaseIterable, Codable, Sendable, Identifiable {
    case streaming, dualTuner, inputs, gain, notches, tuning, restarts, recording, frequency, display, endurance

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .streaming: return "Streaming"
        case .dualTuner: return "Both tuners"
        case .inputs: return "Antenna inputs"
        case .gain: return "Gain control"
        case .notches: return "Notch filters"
        case .tuning: return "Tuning while listening"
        case .restarts: return "Stop and start"
        case .recording: return "Recording"
        case .frequency: return "Frequency accuracy"
        case .display: return "Display"
        case .endurance: return "30-minute run"
        }
    }

    /// What the check looks at, in one line.
    public var purpose: String {
        switch self {
        case .streaming: return "Samples arrive at the right rate, and none are lost."
        case .dualTuner: return "Both tuners stream at once, each on its own frequency."
        case .inputs: return "Every antenna input opens and gives samples."
        case .gain: return "Turning the gain down makes a steady signal weaker by the same amount."
        case .notches: return "Each notch filter takes out the band it is meant for."
        case .tuning: return "The waterfall and the sound keep up while the receiver jumps between bands."
        case .restarts: return "The receiver comes back every time it is stopped and started."
        case .recording: return "A short recording reads back the same as what was received."
        case .frequency: return "A standard-frequency station appears where it should."
        case .display: return "The waterfall and zoom move by themselves, without the mouse."
        case .endurance: return "The receiver runs for 30 minutes with no lost samples."
        }
    }
}

public enum SelfTestOutcome: String, Codable, Sendable {
    case waiting, running, passed, failed
    /// The check could not say either way (no signal, not on this receiver).
    case notTested

    public var title: String {
        switch self {
        case .waiting: return "Waiting"
        case .running: return "Running"
        case .passed: return "Passed"
        case .failed: return "Failed"
        case .notTested: return "Not tested"
        }
    }
}

/// How one check went.
public struct SelfTestResult: Codable, Sendable, Equatable, Identifiable {
    public var check: SelfTestCheck
    public var outcome: SelfTestOutcome
    /// The result in one line, with what was measured.
    public var summary: String
    public var details: [String]

    public var id: String { check.rawValue }

    public init(_ check: SelfTestCheck, _ outcome: SelfTestOutcome, _ summary: String = "", details: [String] = []) {
        self.check = check
        self.outcome = outcome
        self.summary = summary
        self.details = details
    }
}

/// A number kept so the next run can be compared with this one.
public struct SelfTestMetric: Codable, Sendable, Equatable {
    public var name: String
    public var value: Double
    public var unit: String
    /// How far it may move between runs before the report says so.
    public var notable: Double

    public init(_ name: String, _ value: Double, unit: String, notable: Double) {
        self.name = name
        self.value = value
        self.unit = unit
        self.notable = notable
    }
}

/// A finished run. It names the receiver model but never a serial number, a
/// station's frequency or anything else that points to a place.
public struct SelfTestReport: Codable, Sendable, Equatable {
    public var date: Date
    public var build: String
    public var system: String
    public var receiver: String
    public var seconds: Double
    public var results: [SelfTestResult]
    public var metrics: [SelfTestMetric]
    /// Why the run ended early, if it did.
    public var stopped: String?

    public init(date: Date, build: String, system: String, receiver: String, seconds: Double, results: [SelfTestResult],
                metrics: [SelfTestMetric], stopped: String? = nil) {
        self.date = date
        self.build = build
        self.system = system
        self.receiver = receiver
        self.seconds = seconds
        self.results = results
        self.metrics = metrics
        self.stopped = stopped
    }

    public func count(_ outcome: SelfTestOutcome) -> Int {
        results.reduce(0) { $0 + ($1.outcome == outcome ? 1 : 0) }
    }

    /// "8 passed, 1 failed, 2 not tested".
    public var headline: String {
        var parts: [String] = ["\(count(.passed)) passed"]
        if count(.failed) > 0 { parts.append("\(count(.failed)) failed") }
        if count(.notTested) > 0 { parts.append("\(count(.notTested)) not tested") }
        return parts.joined(separator: ", ")
    }

    /// What moved since `earlier`, a run with the same receiver.
    public func changes(since earlier: SelfTestReport) -> [String] {
        guard earlier.receiver == receiver else { return [] }
        var notes: [String] = []
        for metric in metrics {
            guard let old = earlier.metrics.first(where: { $0.name == metric.name && $0.unit == metric.unit }) else { continue }
            let change: Double = metric.value - old.value
            guard abs(change) >= metric.notable else { continue }
            let direction = change > 0 ? "up" : "down"
            notes.append(String(format: "%@ is %@ %.1f %@ since the last run (%.1f, was %.1f).", metric.name, direction,
                                abs(change), metric.unit, metric.value, old.value))
        }
        return notes
    }

    /// The report as plain text, for pasting into a message.
    public func text(changes: [String] = []) -> String {
        let formatter = ISO8601DateFormatter()
        var lines: [String] = [
            "Self-test: \(headline)",
            "\(formatter.string(from: date)), open-SIGINT-station \(build), \(system)",
            String(format: "Receiver: %@, took %.0f s", receiver, seconds),
        ]
        if let stopped { lines.append("Stopped early: \(stopped)") }
        lines.append("")
        for result in results {
            lines.append("[\(result.outcome.title)] \(result.check.title): \(result.summary)")
            for detail in result.details { lines.append("    \(detail)") }
        }
        if !changes.isEmpty {
            lines.append("")
            lines += changes
        }
        return lines.joined(separator: "\n")
    }
}

/// How strict and how long the checks are. The defaults are for a Mac with
/// a real receiver; the package tests shorten them for busy build machines.
public struct SelfTestLimits: Sendable {
    /// Seconds of streaming measured at each sample rate.
    public var streamSeconds = 3.0
    /// Largest error of the measured sample rate, as a fraction.
    public var rateTolerance = 0.02
    /// Wait after a change before measuring, for the receiver to settle.
    public var settleSeconds = 0.25
    /// Longest wait for samples after a change or a start.
    public var startTimeout = 6.0
    /// Samples averaged for one level reading.
    public var levelSeconds = 0.2
    /// Largest error of a gain step, dB.
    public var gainToleranceDB = 3.0
    /// Share of a notch's datasheet rejection that must be seen.
    public var notchShare = 0.6
    /// Band changes and steps with Listen on.
    public var bandJumps = 16
    public var bandSteps = 8
    public var restarts = 10
    public var recordingSeconds = 2.0
    /// Seconds of a standard-frequency carrier measured.
    public var carrierSeconds = 4.0
    public var displaySeconds = 3.0
    /// Longest the main thread may be held up, seconds.
    public var longestPause = 0.25
    public var enduranceSeconds = 1_800.0

    public init() {}
}

/// Pass or fail from the numbers, apart from the receiver so tests can
/// check the rules.
enum SelfTestJudge {
    static func rate(measured: Double, wanted: Double, dropped: Int, limits: SelfTestLimits) -> (ok: Bool, text: String) {
        let error: Double = wanted > 0 ? measured / wanted - 1 : 1
        let text = String(format: "%.1f MS/s: measured %.3f MS/s, %@", wanted / 1e6, measured / 1e6,
                          dropped == 0 ? "no samples lost" : "\(dropped) samples lost")
        return (abs(error) <= limits.rateTolerance && dropped == 0, text)
    }

    struct GainStep: Equatable {
        /// Change asked for and seen, dB (negative: weaker).
        var wantedDB: Double
        var measuredDB: Double
    }

    static func gain(_ steps: [GainStep], returnErrorDB: Double, limits: SelfTestLimits) -> (outcome: SelfTestOutcome, text: String) {
        guard abs(returnErrorDB) <= limits.gainToleranceDB else {
            return (.notTested, String(format: "The signal used changed by %.1f dB during the check, so the steps say nothing. Try again.",
                                       abs(returnErrorDB)))
        }
        let list: String = steps.map { step in String(format: "%.0f dB asked, %.1f dB seen", step.wantedDB, step.measuredDB) }
            .joined(separator: "; ")
        let ok = steps.allSatisfy { abs($0.measuredDB - $0.wantedDB) <= limits.gainToleranceDB }
        return (ok && !steps.isEmpty ? .passed : .failed, list)
    }

    /// Whether a notch did its job: levels of one signal with it off, on and
    /// off again, against the noise in the same width. `sunk`: with the notch
    /// on, the signal no longer stood out of the noise.
    static func notch(offDB: Double, onDB: Double, againDB: Double, noiseDB: Double, sunk: Bool, rejectionDB: Double,
                      limits: SelfTestLimits) -> (outcome: SelfTestOutcome, text: String) {
        let snr: Double = offDB - noiseDB
        guard snr >= 20 else {
            return (.notTested, "no signal strong enough in its band")
        }
        guard abs(againDB - offDB) <= 6 else {
            return (.notTested, String(format: "the signal used changed by %.0f dB meanwhile", abs(againDB - offDB)))
        }
        let drop: Double = (offDB + againDB) / 2 - onDB
        // A signal that sinks into the noise cannot be seen to drop further.
        let wanted: Double = min(rejectionDB * limits.notchShare, snr - 6)
        let text = String(format: "took out %.0f dB of the strongest signal (datasheet: at least %.0f dB)", drop, rejectionDB)
        return (drop >= wanted || (sunk && drop >= 15) ? .passed : .failed, text)
    }

    /// `offsetHz` is where the carrier appeared relative to where it should
    /// be, `correctionPPM` the receiver's known offset.
    static func frequency(offsetHz: Double, carrierHz: Double, correctionPPM: Double, ratedPPM: Double) -> (ok: Bool, text: String) {
        let error: Double = offsetHz - correctionPPM * 1e-6 * carrierHz
        // A hertz for the ionosphere, which shifts a sky-wave carrier a little.
        let limit: Double = ratedPPM * 1e-6 * carrierHz + 1
        let ppm: Double = error / carrierHz * 1e6
        let text = String(format: "%.1f Hz off at %g MHz (%.2f ppm), limit %.1f Hz", abs(error), carrierHz / 1e6, abs(ppm), limit)
        return (abs(error) <= limit, text)
    }
}

/// Levels read from raw samples, independent of the display's settings.
struct SelfTestSpectrum: Sendable {
    static let window = SpectrumWindow.blackmanHarris

    var centerHz: Double
    var sampleRate: Double
    /// Mean power per bin, linear, lowest frequency first.
    var power: [Double]

    init?(samples: [Float], centerHz: Double, sampleRate: Double, size: Int = 4_096) {
        guard sampleRate > 0, let analyzer = SpectrumAnalyzer(size: size, window: Self.window) else { return nil }
        analyzer.accumulate(samples)
        guard let line = analyzer.takeLine() else { return nil }
        self.centerHz = centerHz
        self.sampleRate = sampleRate
        power = line.map { pow(10, Double($0) / 10) }
    }

    init?(_ slice: RollingIQBuffer.Slice, size: Int = 4_096) {
        self.init(samples: slice.samples, centerHz: slice.centerFrequency ?? 0, sampleRate: slice.sampleRate, size: size)
    }

    var binHz: Double { sampleRate / Double(power.count) }

    func frequency(ofBin bin: Int) -> Double { centerHz + Double(bin - power.count / 2) * binHz }

    /// Bins of `low ... high`, inside the clean middle of the capture.
    func bins(_ low: Double, _ high: Double, usable: Double = 0.8) -> Range<Int> {
        let half = Double(power.count) / 2
        func index(_ hertz: Double) -> Double { (hertz - centerHz) / binHz + half }
        let edge = half * (1 - usable)
        let first = Int(max(index(low), edge).rounded(.up))
        let last = Int(min(index(high), Double(power.count) - edge).rounded(.down))
        return first ..< max(last, first)
    }

    /// Half the width left out around the center, where a receiver puts a
    /// spike of its own.
    static let spikeHz = 10_000.0

    /// Power in `width` hertz around `frequency`, dBFS, without the
    /// receiver's own spike at its center.
    func levelDB(at frequency: Double, width: Double) -> Double {
        let range = bins(frequency - width / 2, frequency + width / 2, usable: 1)
        var sum: Double = power[range].reduce(0, +)
        let spike = bins(centerHz - Self.spikeHz, centerHz + Self.spikeHz, usable: 1).clamped(to: range)
        if sampleRate > 10 * Self.spikeHz { sum -= power[spike].reduce(0, +) }
        return 10 * log10(max(sum / Self.window.enbwBins(size: power.count), 1e-30))
    }

    /// The noise in `width` hertz, dBFS, from a low percentile of the clean
    /// bins so that a crowded band does not count as noise.
    func noiseDB(width: Double) -> Double {
        let half = sampleRate / 2
        let clean = power[bins(centerHz - half, centerHz + half)].sorted()
        guard !clean.isEmpty else { return -300 }
        let typical: Double = clean[clean.count / 4]
        return 10 * log10(max(typical * width / binHz / Self.window.enbwBins(size: power.count), 1e-30))
    }

    /// The strongest `width`-wide piece of `low ... high`.
    func strongest(from low: Double, to high: Double, width: Double) -> (frequency: Double, levelDB: Double)? {
        var best: (frequency: Double, levelDB: Double)?
        let range = bins(low + width / 2, high - width / 2)
        let step = max(Int(width / binHz / 2), 1)
        for bin in stride(from: range.lowerBound, to: range.upperBound, by: step) {
            let frequency = frequency(ofBin: bin)
            let level = levelDB(at: frequency, width: width)
            if level > (best?.levelDB ?? -.infinity) { best = (frequency, level) }
        }
        return best
    }
}

/// What the main waterfall has drawn, counted for the self-test.
@MainActor
final class DisplayProbe {
    private(set) var frames = 0
    private(set) var framesWithNewLine = 0
    /// Whether the waterfall is in a window that can be seen; false until
    /// there is one.
    var isOnScreen: () -> Bool = { false }

    func frame(showsNewLine: Bool) {
        frames += 1
        if showsNewLine { framesWithNewLine += 1 }
    }
}

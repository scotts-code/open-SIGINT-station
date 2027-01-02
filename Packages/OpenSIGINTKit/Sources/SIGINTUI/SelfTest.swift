// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTAnalysis
import SIGINTSources

/// The self-test's checks, in the order they run.
public enum SelfTestCheck: String, CaseIterable, Codable, Sendable, Identifiable {
    case streaming, dualTuner, inputs, gain, notches, tuning, restarts, recording, frequency, display, endurance
    // The guided steps, which need someone at the receiver.
    case listening, watching, antenna, usb, sleep

    public var id: String { rawValue }

    /// Whether it stops and asks for hands, eyes or ears.
    public var isGuided: Bool {
        switch self {
        case .listening, .watching, .antenna, .usb, .sleep: return true
        default: return false
        }
    }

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
        case .listening: return "Sound"
        case .watching: return "Waterfall by eye"
        case .antenna: return "Antenna unplugged"
        case .usb: return "USB unplugged"
        case .sleep: return "Sleep and wake"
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
        case .listening: return "You listen to a station and say how it sounds."
        case .watching: return "You watch the waterfall and say how it moves."
        case .antenna: return "You unplug the antenna and plug it back in: the signal should go and come back."
        case .usb: return "You unplug the receiver's USB cable and plug it back in: the app should notice and recover."
        case .sleep: return "You put the Mac to sleep for a minute: the receiver should come back after it wakes."
        }
    }
}

public enum SelfTestOutcome: String, Codable, Sendable {
    case waiting, running, passed, failed
    /// It works, but something is off that the user may want to put right.
    case attention
    /// The check could not say either way (no signal, not on this receiver).
    case notTested

    public var title: String {
        switch self {
        case .waiting: return "Waiting"
        case .running: return "Running"
        case .passed: return "Passed"
        case .failed: return "Failed"
        case .attention: return "Needs a look"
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
    /// Checks of the chosen kind that the user left out; nil for none.
    public var leftOut: [SelfTestCheck]?
    /// Written before a step that could take the app down with it, and
    /// replaced when the run ends. One still marked after a launch tells of
    /// an app that quit in the middle.
    public var isUnfinished: Bool?

    public init(date: Date, build: String, system: String, receiver: String, seconds: Double, results: [SelfTestResult],
                metrics: [SelfTestMetric], stopped: String? = nil,
                leftOut: [SelfTestCheck]? = nil) {
        self.date = date
        self.build = build
        self.system = system
        self.receiver = receiver
        self.seconds = seconds
        self.results = results
        self.metrics = metrics
        self.stopped = stopped
        self.leftOut = leftOut
    }

    /// "Partial run: 1 of 10 checks", or nil when none was left out.
    public var partialText: String? {
        guard let leftOut, !leftOut.isEmpty else { return nil }
        return "Partial run: \(results.count) of \(results.count + leftOut.count) checks"
    }

    public func count(_ outcome: SelfTestOutcome) -> Int {
        results.reduce(0) { $0 + ($1.outcome == outcome ? 1 : 0) }
    }

    /// "8 passed, 1 failed, 1 needs a look, 2 not tested".
    public var headline: String {
        var parts: [String] = ["\(count(.passed)) passed"]
        if count(.failed) > 0 { parts.append("\(count(.failed)) failed") }
        if count(.attention) > 0 { parts.append("\(count(.attention)) \(count(.attention) == 1 ? "needs" : "need") a look") }
        if count(.notTested) > 0 { parts.append("\(count(.notTested)) not tested") }
        return parts.joined(separator: ", ")
    }

    /// What moved since the earlier runs with the same receiver, newest
    /// first. A run can leave checks out, so each number is compared with the
    /// newest run that has it.
    public func changes(since earlier: [SelfTestReport]) -> [String] {
        let runs = earlier.filter { $0.receiver == receiver }
        var notes: [String] = []
        for metric in metrics {
            let values = runs.lazy.compactMap { run in run.metrics.first { $0.name == metric.name && $0.unit == metric.unit } }
            guard let old = values.first else { continue }
            let change: Double = metric.value - old.value
            guard abs(change) >= metric.notable else { continue }
            let direction = change > 0 ? "up" : "down"
            notes.append(String(format: "%@ is %@ %.1f %@ since it was last checked (%.1f, was %.1f).", metric.name, direction,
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
        if let partialText {
            lines.append("\(partialText). Left out: " + (leftOut ?? []).map(\.title).joined(separator: ", "))
        }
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
    /// How long samples are expected to say that the gain, a filter or the
    /// input changed. After that they are measured anyway.
    public var tagSeconds = 2.0
    /// Samples averaged for one level reading.
    public var levelSeconds = 0.2
    /// How often a measurement is tried when samples go missing in it.
    public var collectTries = 5
    /// Largest error of a gain step, dB.
    public var gainToleranceDB = 3.0
    /// Height above the noise a signal needs for the gain check, dB.
    public var gainSignalDB = 12.0
    /// The same for the notch check.
    public var notchSignalDB = 15.0
    /// Share of a notch's datasheet rejection that must be seen.
    public var notchShare = 0.6
    /// Band changes and steps with Listen on.
    public var bandJumps = 16
    public var bandSteps = 8
    /// Retunes to a frequency far off, as when one is typed in.
    public var plainRetunes = 4
    public var restarts = 10
    public var recordingSeconds = 2.0
    /// Seconds of a standard-frequency carrier measured.
    public var carrierSeconds = 4.0
    public var displaySeconds = 3.0
    /// Share of the waterfall's lines that should come one by one, and of the
    /// pictures the screen should ask for. Provisional: no run at 60 lines a
    /// second has been measured since lines are spread out.
    public var evenLines = 0.5
    /// Longest the main thread may be held up, seconds.
    public var longestPause = 0.25
    public var enduranceSeconds = 1_800.0
    /// Height above the noise a signal needs for the antenna step, dB.
    public var antennaSignalDB = 15.0
    /// How long the antenna step goes on measuring for the signal to go, or
    /// to come back, after the answer.
    public var antennaWait = 4.0
    /// Longest the app may take to say that the receiver is gone. Its
    /// watchdog waits three seconds.
    public var noticeSeconds = 6.0
    /// Longest wait for the receiver after it is plugged back in, the time
    /// to reach for the cable included, and after the Mac wakes.
    public var plugSeconds = 180.0
    public var wakeSeconds = 60.0
    /// Time between looks for a receiver that was unplugged.
    public var lookSeconds = 2.0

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

    /// Samples per second from when batches of them arrived: the slope of the
    /// line that fits the arrivals best. Batches come unevenly, so counting
    /// between two moments would be off by up to a batch.
    static func sampleRate(_ arrivals: [(seconds: Double, samples: Int)]) -> Double {
        guard arrivals.count >= 2 else { return 0 }
        let first = arrivals[0].samples
        let n = Double(arrivals.count)
        let meanTime: Double = arrivals.reduce(0.0) { $0 + $1.seconds } / n
        let meanCount: Double = arrivals.reduce(0.0) { $0 + Double($1.samples - first) } / n
        var together = 0.0
        var spread = 0.0
        for arrival in arrivals {
            let time: Double = arrival.seconds - meanTime
            together += time * (Double(arrival.samples - first) - meanCount)
            spread += time * time
        }
        return spread > 0 ? together / spread : 0
    }

    /// A level read off a spectrum, with the noise in the same width.
    struct Level {
        var levelDB: Double
        var noiseDB: Double

        var aboveNoiseDB: Double { levelDB - noiseDB }
        /// The signal's own level, with the noise's share taken out.
        var signalDB: Double {
            let power: Double = pow(10, levelDB / 10) - pow(10, noiseDB / 10)
            return 10 * log10(max(power, 1e-30))
        }
    }

    struct GainStep: Equatable {
        /// Change asked for and seen, dB (negative: weaker).
        var wantedDB: Double
        var measuredDB: Double
    }

    /// One step of the gain, or nil when the signal went too deep into the
    /// noise to tell, which a weak one does even with a sound gain control.
    static func gainStep(wantedDB: Double, from first: Level, to now: Level, limits: SelfTestLimits) -> GainStep? {
        let visible = now.noiseDB + 6
        if now.levelDB >= visible { return GainStep(wantedDB: wantedDB, measuredDB: now.signalDB - first.signalDB) }
        // It should still have been in view, so it dropped too far.
        guard first.signalDB + wantedDB - limits.gainToleranceDB > visible else { return nil }
        return GainStep(wantedDB: wantedDB, measuredDB: now.levelDB - first.signalDB)
    }

    static func gain(_ steps: [GainStep], returnErrorDB: Double, limits: SelfTestLimits) -> (outcome: SelfTestOutcome, text: String) {
        guard abs(returnErrorDB) <= limits.gainToleranceDB else {
            return (.notTested, String(format: "The signal used changed by %.1f dB during the check, so the steps say nothing. Try again.",
                                       abs(returnErrorDB)))
        }
        guard !steps.isEmpty else {
            return (.notTested, "The signal used went into the noise when the gain was turned down.")
        }
        let list: String = steps.map { step in String(format: "%.0f dB asked, %.1f dB seen", step.wantedDB, step.measuredDB) }
            .joined(separator: "; ")
        let ok = steps.allSatisfy { abs($0.measuredDB - $0.wantedDB) <= limits.gainToleranceDB }
        return (ok ? .passed : .failed, list)
    }

    /// Whether a notch did its job: levels of one signal with it off, on and
    /// off again, against the noise in the same width. `sunk`: with the notch
    /// on, the signal no longer stood out of the noise.
    static func notch(offDB: Double, onDB: Double, againDB: Double, noiseDB: Double, sunk: Bool, rejectionDB: Double,
                      limits: SelfTestLimits) -> (outcome: SelfTestOutcome, text: String) {
        let snr: Double = offDB - noiseDB
        guard snr >= limits.notchSignalDB else {
            return (.notTested, String(format: "the strongest signal in its band was %.0f dB above the noise, and %.0f is needed",
                                       max(snr, 0), limits.notchSignalDB))
        }
        // A signal that sinks into the noise cannot be seen to drop further.
        let wanted: Double = min(rejectionDB * limits.notchShare, snr - 6)
        guard abs(againDB - offDB) <= min(6, wanted / 2) else {
            return (.notTested, String(format: "the signal used changed by %.0f dB meanwhile", abs(againDB - offDB)))
        }
        let drop: Double = (offDB + againDB) / 2 - onDB
        var text = String(format: "took out %.0f dB of the strongest signal (datasheet: at least %.0f dB)", drop, rejectionDB)
        if drop < rejectionDB, sunk || snr - 6 < rejectionDB {
            text += String(format: ". The signal was only %.0f dB above the noise, so the notch may be deeper than could be seen", snr)
        }
        return (drop >= wanted || (sunk && drop >= 10) ? .passed : .failed, text)
    }

    /// One time station: where its carrier appeared.
    struct Carrier {
        var hertz: Double
        /// How far from its place it appeared; positive: too high.
        var offsetHz: Double
        /// The same with the receiver tuned elsewhere, where that was tried.
        var retunedOffsetsHz: [Double] = []
        /// Other signals close to it, seen at any of the tunings.
        var othersHz: [Double] = []

        var readings: [Double] { [offsetHz] + retunedOffsetsHz }
        /// How far the readings lie apart.
        var spreadHz: Double { (readings.max() ?? 0) - (readings.min() ?? 0) }
        /// An error of the receiver's clock is the same at every tuning. A
        /// tuner can also land a few hertz off at some center frequencies;
        /// then the readings differ.
        var movesWithTuning: Bool { spreadHz > SelfTestJudge.sameReadingHz(hertz) }
        /// The offset most tunings agree on; nil when no two do.
        var agreedOffsetHz: Double? {
            guard movesWithTuning else { return offsetHz }
            let sorted = readings.sorted()
            let pairs = zip(sorted, sorted.dropFirst()).filter { $1 - $0 <= SelfTestJudge.sameReadingHz(hertz) }
            return pairs.min { $0.1 - $0.0 < $1.1 - $1.0 }.map { ($0.0 + $0.1) / 2 }
        }
    }

    /// Readings of one station closer than this count as the same, in hertz:
    /// one for the ionosphere, and a part that grows with the frequency, as
    /// an error of the clock does (3 Hz at 15 MHz, 1.7 Hz at 5 MHz).
    static func sameReadingHz(_ hertz: Double) -> Double { 1 + 0.133e-6 * hertz }
    /// A good clock that reads further apart than this in two runs, ppm, is
    /// not what was measured. A plain crystal drifts more: a quarter of its
    /// rating counts there.
    static let clockChangePPM: Double = 0.3
    /// A tuner that lands further off than this is worth a look, in hertz.
    static let tuningErrorHz: Double = 20

    /// The frequency verdict from one station within the limit, or from up
    /// to two when the first was outside it. `correctionPPM` is the
    /// receiver's known offset, `earlierPPM` what earlier runs read, before
    /// any correction.
    static func frequency(_ carriers: [Carrier], correctionPPM: Double, ratedPPM: Double, earlierPPM: [Double] = [])
        -> (outcome: SelfTestOutcome, text: String, details: [String]) {
        guard let first = carriers.first else { return (.notTested, "No standard-frequency station was strong enough.", []) }
        let known: Double = correctionPPM * 1e-6
        func error(_ carrier: Carrier) -> Double { (carrier.agreedOffsetHz ?? carrier.offsetHz) - known * carrier.hertz }
        func ppm(_ carrier: Carrier) -> Double { error(carrier) / carrier.hertz * 1e6 }
        // A hertz for the ionosphere, which shifts a sky-wave carrier a little.
        func limit(_ carrier: Carrier) -> Double { ratedPPM * 1e-6 * carrier.hertz + 1 }
        func isWithin(_ carrier: Carrier) -> Bool { abs(error(carrier)) <= limit(carrier) }

        var details: [String] = carriers.map { carrier in
            String(format: "%g MHz reads %.1f Hz too %@ (%.2f ppm), limit %.1f Hz", carrier.hertz / 1e6, abs(error(carrier)),
                   error(carrier) < 0 ? "low" : "high", abs(ppm(carrier)), limit(carrier))
        }
        details.append(correctionPPM == 0 ? "No frequency correction is saved for this receiver."
            : String(format: "The saved correction of %.2f ppm is already taken into account.", correctionPPM))
        func list(_ offsets: [Double], _ carrier: Carrier) -> String {
            offsets.map { String(format: "%+.1f", $0 - known * carrier.hertz) }.joined(separator: ", ")
        }
        for carrier in carriers {
            if !carrier.retunedOffsetsHz.isEmpty {
                details.append(String(format: "%g MHz measured at %d tunings: off by %@ Hz.", carrier.hertz / 1e6, carrier.readings.count,
                                      list(carrier.readings, carrier)))
            }
            if !carrier.othersHz.isEmpty {
                details.append(String(format: "Another signal close to %g MHz: off by %@ Hz.", carrier.hertz / 1e6, list(carrier.othersHz, carrier)))
            }
        }
        let advice = " Don't correct the frequency from this result."
        // The strongest signal is not always the station.
        if let crowded = carriers.first(where: { !$0.othersHz.isEmpty }), !isWithin(first) || first.movesWithTuning {
            return (.attention, String(format: "Two signals are close together at %g MHz, and only one of them is the station, so the "
                + "receiver's clock could not be judged.", crowded.hertz / 1e6) + advice, details)
        }
        let reading = String(format: "Reads %.2f ppm too %@", abs(ppm(first)), ppm(first) < 0 ? "low" : "high")
        if first.movesWithTuning {
            let moved = String(format: "The reading changed by up to %.0f Hz when the receiver was tuned elsewhere", first.spreadHz)
            guard first.agreedOffsetHz != nil else {
                return (.attention, moved + ", so its clock could not be judged." + advice, details)
            }
            if isWithin(first) {
                return (first.spreadHz <= tuningErrorHz ? .passed : .attention,
                        reading + String(format: " at %g MHz, within the limit. ", first.hertz / 1e6) + moved + ".", details)
            }
        }
        if isWithin(first) {
            return (.passed, reading + String(format: " at %g MHz, within the limit.", first.hertz / 1e6), details)
        }
        guard carriers.count > 1 else {
            return (.attention, reading + String(format: ". Only the signal at %g MHz was found, and it may not be the station. "
                + "Run the test again at another time of day.", first.hertz / 1e6), details)
        }
        let second = carriers[1]
        // A hertz of path shift on each.
        let slack: Double = 0.1 + 1e6 / first.hertz + 1e6 / second.hertz
        guard abs(ppm(first) - ppm(second)) <= slack else {
            return (.attention, "The two stations found do not agree, so one of them may be another signal. Run the test again.", details)
        }
        if abs(ppm(first)) > max(3, 2 * ratedPPM) {
            return (.failed, reading + ", and a second station agrees. That is far more than the receiver's rating.", details)
        }
        let raw = (first.agreedOffsetHz ?? first.offsetHz) / first.hertz * 1e6
        if let other = earlierPPM.first(where: { abs($0 - raw) > max(clockChangePPM, ratedPPM / 4) }) {
            return (.attention, reading + String(format: ", but an earlier run read %.2f ppm too %@. A clock hardly changes that much, so "
                + "something else was measured.", abs(other - correctionPPM), other < correctionPPM ? "low" : "high") + advice, details)
        }
        // One run can't tell a clock error from a signal close to the station,
        // and a real one reads the same every time.
        return (.attention, reading + ", and a second station agrees. Don't correct the frequency from one run: "
            + "run this check again at other times, and correct it only if it always reads the same.", details)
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

    /// The middle of the power in `width` hertz around `frequency`, above the noise.
    func middle(near frequency: Double, width: Double) -> Double {
        let range = bins(frequency - width / 2, frequency + width / 2, usable: 1)
        let sorted = power.sorted()
        guard !range.isEmpty, !sorted.isEmpty else { return frequency }
        let noise: Double = 2 * sorted[sorted.count / 4]
        var sum = 0.0
        var moment = 0.0
        for bin in range {
            let weight: Double = max(power[bin] - noise, 0)
            sum += weight
            moment += weight * self.frequency(ofBin: bin)
        }
        return sum > 0 ? moment / sum : frequency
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
    /// Everything counted since launch.
    struct Counts: Equatable {
        /// Times the screen asked for a picture.
        var ticks = 0
        /// Ticks passed up because earlier pictures were not finished.
        var held = 0
        /// Ticks with nothing to draw into.
        var noPicture = 0
        var frames = 0
        var framesWithNewLine = 0
    }

    private(set) var counts = Counts()
    let times = FrameTimes()
    /// Blocks of samples from the receiver, and lines as they are shown.
    let blocks = ArrivalTimes()
    let lines = ArrivalTimes()
    var frames: Int { counts.frames }
    var framesWithNewLine: Int { counts.framesWithNewLine }
    /// Whether the waterfall is in a window that can be seen; false until
    /// there is one.
    var isOnScreen: () -> Bool = { false }

    func tick(held: Bool) {
        counts.ticks += 1
        if held { counts.held += 1 }
    }

    func noPicture() { counts.noPicture += 1 }

    /// `drawableWait`: seconds the main thread waited for a picture to draw into.
    func frame(showsNewLine: Bool, drawableWait: Double = 0) {
        counts.frames += 1
        if showsNewLine { counts.framesWithNewLine += 1 }
        times.waited(drawableWait)
    }
}

/// When things came in, to tell an even flow from one that comes in groups:
/// two waterfall lines that come together can only be drawn in one picture.
/// Thread-safe.
final class ArrivalTimes: @unchecked Sendable {
    struct Window: Equatable {
        var groups = 0
        /// Between the starts of two groups, seconds.
        var longestGap = 0.0
    }

    /// Less than this apart, seconds, counts as together: well under a
    /// block's 20 ms and one picture of the screen.
    static let together = 0.005

    private let lock = NSLock()
    private var window = Window()
    private var last: Double?
    private var groupStart: Double?

    /// `now`: seconds on any clock that only goes forward.
    func arrived(now: Double = Double(DispatchTime.now().uptimeNanoseconds) / 1e9) {
        lock.withLock {
            defer { last = now }
            if let last, now - last < Self.together { return }
            window.groups += 1
            if let groupStart { window.longestGap = max(window.longestGap, now - groupStart) }
            groupStart = now
        }
    }

    /// What came in since the last call.
    func take() -> Window {
        lock.withLock {
            defer { window = Window() }
            return window
        }
    }
}

/// How long the waterfall's pictures took. The graphics chip reports on a
/// thread of its own.
final class FrameTimes: @unchecked Sendable {
    struct Window: Equatable {
        var pictures = 0
        /// From handing a picture over until it was finished, seconds.
        var finishing = 0.0
        var longestFinish = 0.0
        /// The part of that spent drawing.
        var drawing = 0.0
        var longestWait = 0.0
    }

    private let lock = NSLock()
    private var window = Window()

    func finished(after seconds: Double, drawing: Double) {
        lock.withLock {
            window.pictures += 1
            window.finishing += seconds
            window.longestFinish = max(window.longestFinish, seconds)
            window.drawing += max(drawing, 0)
        }
    }

    func waited(_ seconds: Double) {
        lock.withLock { window.longestWait = max(window.longestWait, seconds) }
    }

    /// What came in since the last call.
    func take() -> Window {
        lock.withLock {
            defer { window = Window() }
            return window
        }
    }
}

// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore
import SIGINTMeasure

/// What kind of modulation a pulse carries (MOP, modulation on pulse).
public enum IntrapulseKind: String, Codable, Sendable, CaseIterable {
    case unmodulated = "unmodulated"
    case linearFM = "linear FM"
    case phaseCode = "phase code"
    /// Frequency hopping inside the pulse: Costas or stepped frequency.
    case frequencyHopping = "frequency hopping"
    /// Modulated, but like none of the models tested.
    case unknown = "unknown modulation"
}

/// One model a pulse was tested against, and how well it fits.
public struct IntrapulseHypothesis: Sendable, Equatable, Identifiable {
    public var name: String
    public var kind: IntrapulseKind
    public var code: PhaseCode?
    /// The code runs backwards in phase (a down-chirp version).
    public var conjugate: Bool
    /// Share of the pulse's signal energy the model explains, 0 to 1, after
    /// allowing for the noise (1 means as good as the noise allows).
    public var fit: Double

    public var id: String { name }

    public init(name: String, kind: IntrapulseKind, code: PhaseCode? = nil, conjugate: Bool = false, fit: Double) {
        self.name = name
        self.kind = kind
        self.code = code
        self.conjugate = conjugate
        self.fit = fit
    }
}

/// The verdict on one pulse, or on an emitter from its pulses.
public struct IntrapulseVerdict: Sendable, Equatable {
    public var kind: IntrapulseKind
    /// "Barker-13", "P4 64", "LFM", "Costas 10", "unmodulated".
    public var name: String
    public var code: PhaseCode?
    public var conjugate: Bool
    /// Fit of the winning model (see `IntrapulseHypothesis.fit`).
    public var fit: Double
    /// Chips (phase code) or hops (frequency hopping).
    public var chips: Int?
    /// Chip or hop length, seconds.
    public var chipWidth: Double?
    /// Linear FM slope, hertz per second.
    public var chirpRate: Double?
    /// Hop frequencies in order, hertz from the carrier.
    public var hopFrequencies: [Double]?
    /// The hop order as a permutation of 0..<n (lowest frequency 0).
    public var hopSequence: [Int]?
    /// The hop order has the Costas property.
    public var isCostas: Bool?
    /// Other models that fit almost as well.
    public var alternatives: [String]
    /// How the verdict was reached, in words.
    public var explanation: String

    public init(kind: IntrapulseKind, name: String, code: PhaseCode? = nil, conjugate: Bool = false, fit: Double,
                chips: Int? = nil, chipWidth: Double? = nil, chirpRate: Double? = nil, hopFrequencies: [Double]? = nil,
                hopSequence: [Int]? = nil, isCostas: Bool? = nil, alternatives: [String] = [], explanation: String) {
        self.kind = kind
        self.name = name
        self.code = code
        self.conjugate = conjugate
        self.fit = fit
        self.chips = chips
        self.chipWidth = chipWidth
        self.chirpRate = chirpRate
        self.hopFrequencies = hopFrequencies
        self.hopSequence = hopSequence
        self.isCostas = isCostas
        self.alternatives = alternatives
        self.explanation = explanation
    }

    /// Time-bandwidth product (pulse compression ratio) for a pulse width:
    /// chips for a phase code, |chirp| × PW² for LFM, hops² for Costas.
    public func compressionRatio(pulseWidth: Double) -> Double? {
        switch kind {
        case .phaseCode: return chips.map(Double.init)
        case .linearFM:
            guard let rate = chirpRate else { return nil }
            return abs(rate) * pulseWidth * pulseWidth
        case .frequencyHopping:
            guard let n = chips else { return nil }
            return Double(n * n)
        case .unmodulated: return 1
        case .unknown: return nil
        }
    }
}

/// What a pulse looks like inside, for plotting: time from the TOA,
/// amplitude, instantaneous frequency and phase after removing the carrier.
public struct IntrapulseTraces: Sendable, Equatable {
    /// Seconds from the TOA.
    public var time: [Double]
    /// Linear amplitude, relative to the pulse's mean.
    public var amplitude: [Double]
    /// Hertz from the pulse's carrier.
    public var frequency: [Double]
    /// Radians, -π to π, after removing the fitted carrier and constant phase.
    public var phase: [Double]
    /// The winning model's phase at the same times (phase codes), radians.
    public var modelPhase: [Double]?
    /// The winning model's frequency at the same times (LFM, hopping), hertz.
    public var modelFrequency: [Double]?

    public init(time: [Double], amplitude: [Double], frequency: [Double], phase: [Double],
                modelPhase: [Double]? = nil, modelFrequency: [Double]? = nil) {
        self.time = time
        self.amplitude = amplitude
        self.frequency = frequency
        self.phase = phase
        self.modelPhase = modelPhase
        self.modelFrequency = modelFrequency
    }
}

/// The intrapulse analysis of one pulse.
public struct PulseIntrapulse: Sendable, Equatable, Identifiable {
    /// Index of the pulse in its emitter's pulse list.
    public var pulseIndex: Int
    public var timeOfArrival: Double
    public var snrDB: Double
    public var verdict: IntrapulseVerdict
    /// Every model tested, best first (at most 12 kept).
    public var hypotheses: [IntrapulseHypothesis]
    /// Best possible fit given the pulse's signal-to-noise ratio.
    public var ceiling: Double
    public var traces: IntrapulseTraces

    public var id: Int { pulseIndex }
}

/// The intrapulse analysis of an emitter: the verdict its pulses agree on.
public struct IntrapulseReport: Sendable, Equatable {
    public var verdict: IntrapulseVerdict
    /// Pulses analyzed, strongest first.
    public var pulses: [PulseIntrapulse]
    /// How many of them gave the emitter's verdict.
    public var agreeing: Int
    public var notes: [String]

    public init(verdict: IntrapulseVerdict, pulses: [PulseIntrapulse], agreeing: Int, notes: [String]) {
        self.verdict = verdict
        self.pulses = pulses
        self.agreeing = agreeing
        self.notes = notes
    }
}

/// Classifies the modulation inside radar pulses from raw IQ: unmodulated,
/// linear FM, a phase code (Barker, Frank, P1, P2, P3, P4) or frequency
/// hopping (Costas or stepped).
///
/// Each model is a matched filter: the pulse is multiplied by the model's
/// conjugate, what remains should be a pure tone, and the share of the
/// pulse's energy in that tone is the model's fit. The fit is divided by
/// the best a noisy pulse can do (signal power over total power, from the
/// noise just before the pulse), so 1 means "as good as the noise allows".
/// Simpler models win ties. Frequency hopping is tested by splitting the
/// pulse into equal hops and fitting a tone in each; it is called only
/// when the hop frequencies sit on an even grid of distinct levels and the
/// fit beats every fixed model clearly.
///
/// Reference: N. Levanon and E. Mozeson, "Radar Signals" (Wiley, 2004);
/// P. E. Pace, "Detecting and Classifying Low Probability of Intercept
/// Radar", 2nd ed. (Artech House, 2009), chapter 1 and the classification
/// chapters, for the families a LPI receiver is expected to tell apart.
public struct IntrapulseAnalyzer: Sendable {
    /// Pulses analyzed per emitter, strongest first.
    public var maximumPulses = 12
    /// Weakest pulse worth analyzing (pulse-top SNR in the analyzed channel).
    public var minimumSNRDB = 6.0
    /// Most samples one pulse is analyzed at; longer pulses are averaged down.
    public var maximumSamples = 2_048
    /// Fewest samples a pulse must cover.
    public var minimumSamples = 8
    /// Fit a model needs to be named (below it the pulse is "unknown").
    public var acceptFit = 0.75
    /// Fits closer than this are a tie, and the simpler model wins.
    public var tieMargin = 0.015
    /// Points kept in each plot trace.
    public var tracePoints = 400

    public init() {}

    /// Analyzes an emitter's pulses.
    /// - Parameters:
    ///   - samples: interleaved IQ, the same samples the pulses were measured in.
    ///   - centerFrequency: the capture's center, when the pulse frequencies are absolute.
    public func analyze(pulses: [PulseDescriptor], samples: [Float], sampleRate: Double, centerFrequency: Double?) -> IntrapulseReport? {
        let count = samples.count / 2
        let ranked = pulses.enumerated()
            .filter { !$0.element.truncated && $0.element.snrDB >= minimumSNRDB && $0.element.pulseWidth * sampleRate >= Double(minimumSamples) }
            .filter { $0.element.timeOfArrival >= 0 && ($0.element.timeOfArrival + $0.element.pulseWidth) * sampleRate < Double(count) }
            .sorted { a, b in
                let ca = a.element.clipped == true, cb = b.element.clipped == true
                if ca != cb { return !ca }
                return a.element.snrDB > b.element.snrDB
            }
        // The very strongest of many are often two radars' pulses on top of
        // each other: leave out the strongest tenth, and odd widths.
        let width = Statistics.median(ranked.map(\.element.pulseWidth))
        let usual = ranked.dropFirst(ranked.count >= 40 ? ranked.count / 10 : 0)
            .filter { abs($0.element.pulseWidth - width) <= 0.1 * width }
        let candidates = (usual.isEmpty ? ranked : Array(usual)).prefix(maximumPulses)
        guard !candidates.isEmpty else { return nil }
        var results: [PulseIntrapulse] = []
        for (index, pulse) in candidates {
            if var result = analyze(pulse: pulse, samples: samples, sampleRate: sampleRate, centerFrequency: centerFrequency) {
                result.pulseIndex = index
                results.append(result)
            }
        }
        guard !results.isEmpty else { return nil }
        return Self.combine(results, pulseWidth: Statistics.median(candidates.map(\.element.pulseWidth)))
    }

    /// The emitter's verdict: the name most pulses gave, with the median fit.
    static func combine(_ results: [PulseIntrapulse], pulseWidth: Double) -> IntrapulseReport {
        var votes: [String: Int] = [:]
        for r in results { votes[r.verdict.name, default: 0] += 1 }
        let winner = votes.max { a, b in a.value == b.value ? a.key > b.key : a.value < b.value }?.key ?? results[0].verdict.name
        let agreeing = results.filter { $0.verdict.name == winner }
        var verdict = agreeing[0].verdict
        verdict.fit = Statistics.median(agreeing.map(\.verdict.fit))
        if verdict.chirpRate != nil, agreeing.count > 1 {
            verdict.chirpRate = Statistics.median(agreeing.compactMap(\.verdict.chirpRate))
        }
        var notes: [String] = []
        if agreeing.count < results.count {
            let others = votes.filter { $0.key != winner }.sorted { $0.value > $1.value }.map { "\($0.key) (\($0.value))" }
            notes.append("\(agreeing.count) of \(results.count) pulses read as \(winner); the rest as " + others.joined(separator: ", ") + ".")
        } else {
            notes.append("All \(results.count) pulses analyzed read as \(winner).")
        }
        if let ratio = verdict.compressionRatio(pulseWidth: pulseWidth), verdict.kind != .unmodulated {
            notes.append(String(format: "Pulse compression ratio (time-bandwidth product) about %.0f.", ratio))
        }
        if let code = verdict.code {
            notes.append(String(format: "%@ has a peak sidelobe of %.1f dB after pulse compression.", code.name, code.peakSidelobeDB()))
        }
        return IntrapulseReport(verdict: verdict, pulses: results, agreeing: agreeing.count, notes: notes)
    }

    // MARK: One pulse

    /// Analyzes one pulse. `pulseIndex` in the result is 0; the caller sets it.
    public func analyze(pulse: PulseDescriptor, samples: [Float], sampleRate: Double, centerFrequency: Double?) -> PulseIntrapulse? {
        let offset = pulse.frequency - (centerFrequency ?? 0)
        // Trim half of each edge so the envelope ramps don't count as modulation.
        let trim = min(0.5 * max(pulse.riseTime ?? 0, pulse.fallTime ?? 0), 0.1 * pulse.pulseWidth)
        guard let window = Window(samples: samples, sampleRate: sampleRate, offsetHz: offset, start: pulse.timeOfArrival,
                                  width: pulse.pulseWidth, trim: trim, maximumSamples: maximumSamples) else { return nil }
        guard window.count >= minimumSamples else { return nil }
        let noise = Window.noisePower(samples: samples, sampleRate: sampleRate, offsetHz: offset, before: pulse.timeOfArrival,
                                      width: pulse.pulseWidth, decimation: window.decimation)
        let total = window.power
        let ceiling: Double
        if let noise, total > 0 {
            ceiling = min(max((total - noise) / total, 0.05), 1)
        } else {
            let snr = pow(10, pulse.snrDB / 10)
            ceiling = snr / (1 + snr)
        }
        var models = Models(window: window, pulseWidth: pulse.pulseWidth)
        let fixed = models.fixedHypotheses(ceiling: ceiling)
        let hopping = models.hopping(ceiling: ceiling)
        let verdict = decide(fixed: fixed, hopping: hopping, models: models)
        let traces = models.traces(for: verdict, points: tracePoints)
        return PulseIntrapulse(pulseIndex: 0, timeOfArrival: pulse.timeOfArrival, snrDB: pulse.snrDB, verdict: verdict,
                               hypotheses: Array(fixed.prefix(12)), ceiling: ceiling, traces: traces)
    }

    /// Picks the verdict from the fixed models and the hopping test.
    func decide(fixed: [IntrapulseHypothesis], hopping: Models.Hopping?, models: Models) -> IntrapulseVerdict {
        guard let best = fixed.first else {
            return IntrapulseVerdict(kind: .unknown, name: "unknown modulation", fit: 0, explanation: "Nothing could be tested.")
        }
        // Among models within the tie margin of the best, the simplest wins.
        let close = fixed.filter { $0.fit >= best.fit - tieMargin }
        let chosen = close.min { Self.complexity($0) < Self.complexity($1) } ?? best
        let alternatives = close.filter { $0.name != chosen.name }.prefix(4).map(\.name)

        if let hop = hopping, hop.fit >= chosen.fit + 0.05, hop.distinctLevels {
            let explanation = String(format: "%d hops of %.2f µs on a %.0f kHz grid; the hop tones explain %.0f%% of the pulse, %.0f points more than the best fixed model (%@).",
                                     hop.frequencies.count, hop.hopWidth * 1e6, hop.step / 1e3, hop.fit * 100,
                                     (hop.fit - chosen.fit) * 100, chosen.name)
            let name: String
            if hop.isCostas { name = "Costas \(hop.frequencies.count)" } else if hop.isMonotonic { name = "stepped frequency \(hop.frequencies.count)" } else {
                name = "frequency hopping \(hop.frequencies.count)"
            }
            return IntrapulseVerdict(kind: .frequencyHopping, name: name, fit: hop.fit, chips: hop.frequencies.count, chipWidth: hop.hopWidth,
                                     hopFrequencies: hop.frequencies, hopSequence: hop.sequence, isCostas: hop.isCostas, explanation: explanation)
        }
        guard chosen.fit >= acceptFit else {
            let explanation = String(format: "No model explains more than %.0f%% of the pulse (best: %@). %@", best.fit * 100, best.name,
                                     models.unknownDescription())
            return IntrapulseVerdict(kind: .unknown, name: "unknown modulation", fit: best.fit, alternatives: Array(fixed.prefix(3).map(\.name)),
                                     explanation: explanation)
        }
        var verdict = IntrapulseVerdict(kind: chosen.kind, name: chosen.name, code: chosen.code, conjugate: chosen.conjugate, fit: chosen.fit,
                                        alternatives: alternatives, explanation: "")
        switch chosen.kind {
        case .linearFM:
            verdict.chirpRate = models.chirpRate
            verdict.explanation = String(format: "A chirp of %.3g MHz/µs (%.0f kHz across the pulse) explains %.0f%% of the pulse.",
                                         models.chirpRate / 1e12, abs(models.chirpRate) * models.pulseWidth / 1e3, chosen.fit * 100)
        case .phaseCode:
            if let code = chosen.code {
                verdict.chips = code.chipCount
                verdict.chipWidth = models.pulseWidth / Double(code.chipCount)
                verdict.explanation = String(format: "%@ chips of %.3g µs explain %.0f%% of the pulse.", code.name,
                                             models.pulseWidth / Double(code.chipCount) * 1e6, chosen.fit * 100)
                    + (chosen.conjugate ? " The code runs with its phases reversed (a down-chirp version)." : "")
            }
        default:
            verdict.explanation = String(format: "A plain carrier explains %.0f%% of the pulse.", chosen.fit * 100)
        }
        if !alternatives.isEmpty {
            verdict.explanation += " " + alternatives.joined(separator: ", ") + (alternatives.count == 1 ? " fits" : " fit")
                + " almost as well: a higher sample rate or a stronger pulse would separate them."
        }
        return verdict
    }

    /// Ordering for ties: plain, then LFM, then Barker, then polyphase.
    static func complexity(_ h: IntrapulseHypothesis) -> Int {
        switch h.kind {
        case .unmodulated: return 0
        case .linearFM: return 1
        case .phaseCode: return h.code?.family == .barker ? 2 : 3
        case .frequencyHopping, .unknown: return 4
        }
    }
}

// MARK: - Pulse window

/// One pulse mixed to 0 Hz: complex samples and their times from the TOA.
struct Window {
    var re: [Double]
    var im: [Double]
    /// Seconds from the TOA, at each sample's center.
    var tau: [Double]
    /// Sample rate after averaging down.
    var rate: Double
    var decimation: Int

    var count: Int { re.count }

    var power: Double {
        guard count > 0 else { return 0 }
        var total = 0.0
        for n in 0 ..< count { total += re[n] * re[n] + im[n] * im[n] }
        return total / Double(count)
    }

    init?(samples: [Float], sampleRate: Double, offsetHz: Double, start: Double, width: Double, trim: Double, maximumSamples: Int) {
        let total = samples.count / 2
        let first = Int(((start + trim) * sampleRate).rounded(.up))
        let last = Int(((start + width - trim) * sampleRate).rounded(.up)) - 1
        guard first >= 0, last < total, last > first else { return nil }
        let length = last - first + 1
        let d = max(1, Int((Double(length) / Double(maximumSamples)).rounded(.up)))
        let (r, i) = Self.mix(samples: samples, sampleRate: sampleRate, offsetHz: offsetHz, range: first ... last, decimation: d)
        re = r
        im = i
        rate = sampleRate / Double(d)
        decimation = d
        let half: Double = Double(d - 1) / 2
        tau = (0 ..< r.count).map { (k: Int) -> Double in
            // Center of the k-th block of d samples.
            let index: Double = Double(first + k * d) + half
            return index / sampleRate - start
        }
    }

    /// Mixes a range of samples down by `offsetHz` and averages blocks of `decimation`.
    static func mix(samples: [Float], sampleRate: Double, offsetHz: Double, range: ClosedRange<Int>, decimation: Int) -> ([Double], [Double]) {
        let blocks = range.count / decimation
        var re = [Double](repeating: 0, count: blocks)
        var im = [Double](repeating: 0, count: blocks)
        let step = offsetHz / sampleRate
        for k in 0 ..< blocks {
            var sr = 0.0, si = 0.0
            for j in 0 ..< decimation {
                let n = range.lowerBound + k * decimation + j
                var cycles = step * Double(n)
                cycles -= cycles.rounded(.down)
                let c = cos(2 * Double.pi * cycles), s = -sin(2 * Double.pi * cycles)
                let xr = Double(samples[2 * n]), xi = Double(samples[2 * n + 1])
                sr += xr * c - xi * s
                si += xr * s + xi * c
            }
            re[k] = sr / Double(decimation)
            im[k] = si / Double(decimation)
        }
        return (re, im)
    }

    /// Mean power, after the same mixing and averaging, of the samples
    /// just before the pulse (or just after it, near the start of the data).
    static func noisePower(samples: [Float], sampleRate: Double, offsetHz: Double, before toa: Double, width: Double, decimation: Int) -> Double? {
        let total = samples.count / 2
        let guardSamples = max(4, Int(0.1 * width * sampleRate))
        let length = min(max(Int(width * sampleRate), 32 * decimation), 4_096 * decimation)
        let end = Int(toa * sampleRate) - guardSamples
        var range: ClosedRange<Int>?
        if end - length >= 0 {
            range = (end - length) ... (end - 1)
        } else {
            let after = Int((toa + width) * sampleRate) + guardSamples
            if after + length < total { range = after ... (after + length - 1) }
        }
        guard let range, range.count >= decimation * 8 else { return nil }
        let (re, im) = mix(samples: samples, sampleRate: sampleRate, offsetHz: offsetHz, range: range, decimation: decimation)
        // The median power, so a neighbor's pulse in the gap doesn't count.
        var powers: [Double] = []
        for k in re.indices { powers.append(re[k] * re[k] + im[k] * im[k]) }
        // The median of an exponential (noise power) is ln 2 of its mean.
        return Statistics.median(powers) / log(2.0)
    }
}

// MARK: - Models

struct Models {
    let window: Window
    let pulseWidth: Double
    /// Linear FM slope from the frequency trace, hertz per second.
    private(set) var chirpRate = 0.0
    /// Fitted chirp offset at tau = 0, hertz.
    private(set) var chirpStart = 0.0

    init(window: Window, pulseWidth: Double) {
        self.window = window
        self.pulseWidth = pulseWidth
        let (slope, start) = Self.frequencyLine(window)
        chirpRate = slope
        chirpStart = start
    }

    /// A model's phase at each sample, radians.
    typealias Phases = [Double]

    /// Fit of a model: the share of energy in the best tone left after
    /// removing the model's phase. Returns the fit and that tone (cycles
    /// per sample) and its phase.
    func fit(_ model: Phases) -> (fit: Double, frequency: Double, phase: Double) {
        let n = window.count
        var yr = [Double](repeating: 0, count: n)
        var yi = [Double](repeating: 0, count: n)
        var energy = 0.0
        for k in 0 ..< n {
            let c = cos(model[k]), s = -sin(model[k])
            yr[k] = window.re[k] * c - window.im[k] * s
            yi[k] = window.re[k] * s + window.im[k] * c
            energy += yr[k] * yr[k] + yi[k] * yi[k]
        }
        guard energy > 0, n > 1 else { return (0, 0, 0) }
        // Kay's estimator for the tone, then a local search around it.
        var ar = 0.0, ai = 0.0
        for k in 1 ..< n {
            ar += yr[k] * yr[k - 1] + yi[k] * yi[k - 1]
            ai += yi[k] * yr[k - 1] - yr[k] * yi[k - 1]
        }
        let guess = atan2(ai, ar) / (2 * Double.pi)
        func tone(_ f: Double) -> (power: Double, phase: Double) {
            var sr = 0.0, si = 0.0
            for k in 0 ..< n {
                let a = -2 * Double.pi * f * Double(k)
                let c = cos(a), s = sin(a)
                sr += yr[k] * c - yi[k] * s
                si += yr[k] * s + yi[k] * c
            }
            return (sr * sr + si * si, atan2(si, sr))
        }
        var bestF = guess
        var best = tone(guess)
        var span = 0.5 / Double(n)
        for _ in 0 ..< 3 {
            for f in [bestF - span, bestF + span] {
                let t = tone(f)
                if t.power > best.power { best = t; bestF = f }
            }
            span /= 2
        }
        return (min(best.power / (Double(n) * energy), 1), bestF, best.phase)
    }

    /// The phase of a phase code at each sample: chip index from tau.
    func codePhases(_ code: PhaseCode, conjugate: Bool, shift: Double = 0) -> Phases {
        let phases = code.phases()
        let chip = pulseWidth / Double(phases.count)
        // A thousandth of a sample, so a sample exactly on a chip boundary
        // is not lost to rounding (the generator does the same).
        let epsilon = 1e-3 / window.rate
        let last = phases.count - 1
        return window.tau.map { (t: Double) -> Double in
            let position: Double = ((t + shift + epsilon) / chip).rounded(.down)
            let k: Int = min(max(Int(position), 0), last)
            return conjugate ? -phases[k] : phases[k]
        }
    }

    func chirpPhases(rate: Double) -> Phases {
        let middle: Double = pulseWidth / 2
        return window.tau.map { (t: Double) -> Double in
            let x: Double = t - middle
            return Double.pi * rate * x * x
        }
    }

    /// Every fixed model (plain, LFM, phase codes), fits divided by the
    /// ceiling, best first.
    mutating func fixedHypotheses(ceiling: Double) -> [IntrapulseHypothesis] {
        func norm(_ f: Double) -> Double { min(f / ceiling, 1) }
        var result: [IntrapulseHypothesis] = []
        let zero = [Double](repeating: 0, count: window.count)
        result.append(IntrapulseHypothesis(name: "unmodulated", kind: .unmodulated, fit: norm(fit(zero).fit)))

        // LFM: refine the slope from the frequency trace by a small search.
        var bestRate = chirpRate
        var bestChirp = fit(chirpPhases(rate: chirpRate)).fit
        var step = max(abs(chirpRate) * 0.1, 1 / (pulseWidth * pulseWidth))
        for _ in 0 ..< 4 {
            for r in [bestRate - step, bestRate + step] {
                let f = fit(chirpPhases(rate: r)).fit
                if f > bestChirp { bestChirp = f; bestRate = r }
            }
            step /= 2
        }
        chirpRate = bestRate
        result.append(IntrapulseHypothesis(name: "LFM", kind: .linearFM, fit: norm(bestChirp)))

        // Phase codes whose chips span at least one (averaged) sample.
        let samplesPerSecond = window.rate
        func fits(_ code: PhaseCode) -> Bool {
            code.isValid && pulseWidth / Double(code.chipCount) * samplesPerSecond >= 1
        }
        var codes: [PhaseCode] = PhaseCode.barkerSequences.keys.sorted().map { PhaseCode(.barker, order: $0) }
        for n in 2 ... 16 {
            codes.append(PhaseCode(.frank, order: n))
            codes.append(PhaseCode(.p1, order: n))
            if n % 2 == 0 { codes.append(PhaseCode(.p2, order: n)) }
        }
        // P3 and P4 lengths near the chirp's time-bandwidth product, and
        // the square lengths that Frank-derived designs use.
        var lengths = Set<Int>()
        for n in 2 ... 16 { lengths.insert(n * n) }
        let product = abs(chirpRate) * pulseWidth * pulseWidth
        if product >= 2 {
            let low = max(2, Int((product * 0.7).rounded(.down)))
            let high = Int((product * 1.4).rounded(.up))
            if low <= high { for m in low ... high { lengths.insert(m) } }
        }
        // And the chip count the phase jumps repeat at (a P3 code's steps
        // near 2π hide its chirp from the frequency trace).
        if let chips = chipCountEstimate() {
            for m in max(2, chips - 2) ... chips + 2 { lengths.insert(m) }
        }
        for m in lengths.sorted() {
            codes.append(PhaseCode(.p3, order: m))
            codes.append(PhaseCode(.p4, order: m))
        }
        var coded: [IntrapulseHypothesis] = []
        for code in codes where fits(code) {
            let forward = fit(codePhases(code, conjugate: false)).fit
            coded.append(IntrapulseHypothesis(name: code.name, kind: .phaseCode, code: code, fit: norm(forward)))
            if code.family != .barker {
                let backward = fit(codePhases(code, conjugate: true)).fit
                coded.append(IntrapulseHypothesis(name: code.name + " (reversed)", kind: .phaseCode, code: code, conjugate: true, fit: norm(backward)))
            }
        }
        // The best few again with the chips shifted half a sample either
        // way, for a TOA that is off by a fraction of a sample.
        coded.sort { $0.fit > $1.fit }
        let half = 0.5 / window.rate
        for i in 0 ..< min(6, coded.count) {
            guard let code = coded[i].code else { continue }
            for shift in [-half, half] {
                let f = norm(fit(codePhases(code, conjugate: coded[i].conjugate, shift: shift)).fit)
                if f > coded[i].fit { coded[i].fit = f }
            }
        }
        result += coded
        return result.sorted { $0.fit > $1.fit }
    }

    /// The fewest equal chips whose boundaries explain where the phase
    /// jumps: the jumps are found as peaks of the phase step from sample to
    /// sample, and a chip count fits when 90% of them fall on its grid.
    func chipCountEstimate() -> Int? {
        let n = window.count
        guard n >= 8 else { return nil }
        var steps: [Double] = []
        steps.reserveCapacity(n - 1)
        for k in 0 ..< (n - 1) {
            let cr = window.re[k + 1] * window.re[k] + window.im[k + 1] * window.im[k]
            let ci = window.im[k + 1] * window.re[k] - window.re[k + 1] * window.im[k]
            steps.append(atan2(ci, cr))
        }
        let typical = Statistics.median(steps)
        let jump: [Double] = steps.map { 1 - cos($0 - typical) }
        guard let top = jump.max(), top > 0.05 else { return nil }
        var times: [Double] = []
        for k in jump.indices where jump[k] > 0.1 * top {
            let left = k > 0 ? jump[k - 1] : 0
            let right = k + 1 < jump.count ? jump[k + 1] : 0
            // Sample k's step sits between samples k and k + 1.
            if jump[k] >= left, jump[k] > right { times.append((window.tau[k] + window.tau[k + 1]) / 2) }
        }
        guard times.count >= 3 else { return nil }
        let sample = 1 / window.rate
        let most = Int(Double(n) / 1.5)
        guard most > times.count else { return nil }
        for m in (times.count + 1) ... most {
            let chip = pulseWidth / Double(m)
            let tolerance = 0.25 * chip + 0.5 * sample
            let on = times.filter { t in abs(t - (t / chip).rounded() * chip) <= tolerance }.count
            if Double(on) >= 0.9 * Double(times.count) { return m }
        }
        return nil
    }

    // MARK: Hopping

    struct Hopping {
        var frequencies: [Double]
        var hopWidth: Double
        var fit: Double
        var step: Double
        var sequence: [Int]?
        var distinctLevels: Bool
        var isCostas: Bool
        var isMonotonic: Bool
    }

    /// Splits the pulse into 2 to 16 equal hops, fits a tone in each, and
    /// keeps the fewest hops that do (nearly) as well as any.
    func hopping(ceiling: Double) -> Hopping? {
        let n = window.count
        var trials: [(hops: Int, fit: Double, frequencies: [Double])] = []
        for hops in 2 ... 16 where n / hops >= 4 {
            var explained = 0.0, energy = 0.0
            var frequencies: [Double] = []
            for k in 0 ..< hops {
                let lo = k * n / hops, hi = (k + 1) * n / hops
                // Leave a sample out at each hop boundary.
                let range = (lo + (k > 0 ? 1 : 0)) ..< (hi - (k < hops - 1 ? 1 : 0))
                guard range.count >= 2 else { continue }
                let part = Window.sub(window, range)
                let sub = Models.fitTone(part)
                explained += sub.fit * part.energy
                energy += part.energy
                frequencies.append(sub.frequency * window.rate)
            }
            guard energy > 0 else { continue }
            trials.append((hops, min(explained / energy / ceiling, 1), frequencies))
        }
        guard let top = trials.map(\.fit).max() else { return nil }
        guard let pick = trials.first(where: { $0.fit >= top - 0.02 }) else { return nil }
        let hops = pick.frequencies.count
        let hopWidth = pulseWidth / Double(hops)
        guard let low = pick.frequencies.min(), let high = pick.frequencies.max(), hops >= 2 else { return nil }
        let step = (high - low) / Double(hops - 1)
        var levels: [Int] = []
        var onGrid = step >= 0.5 / hopWidth
        if onGrid {
            for f in pick.frequencies {
                let level = (f - low) / step
                if abs(level - level.rounded()) > 0.25 { onGrid = false }
                levels.append(Int(level.rounded()))
            }
        }
        let distinct = onGrid && CostasArray.isPermutation(levels)
        let monotonic = distinct && (levels == levels.sorted() || levels == levels.sorted(by: >))
        return Hopping(frequencies: pick.frequencies, hopWidth: hopWidth, fit: pick.fit, step: step,
                       sequence: distinct ? levels : nil, distinctLevels: distinct,
                       isCostas: distinct && !monotonic && CostasArray.isCostas(levels), isMonotonic: monotonic)
    }

    /// Fit of a plain tone to a window (no ceiling).
    static func fitTone(_ w: Window) -> (fit: Double, frequency: Double) {
        let m = Models(window: w, pulseWidth: max(w.tau.last ?? 0, 1e-12))
        let r = m.fit([Double](repeating: 0, count: w.count))
        return (r.fit, r.frequency)
    }

    // MARK: Frequency trace

    /// Instantaneous frequency (hertz) at each sample from the phase step
    /// to the next, averaged over `half` samples each way.
    static func frequencyTrace(_ w: Window, half: Int) -> [Double] {
        let n = w.count
        guard n > 1 else { return [Double](repeating: 0, count: n) }
        var cr = [Double](repeating: 0, count: n - 1)
        var ci = [Double](repeating: 0, count: n - 1)
        for k in 0 ..< (n - 1) {
            cr[k] = w.re[k + 1] * w.re[k] + w.im[k + 1] * w.im[k]
            ci[k] = w.im[k + 1] * w.re[k] - w.re[k + 1] * w.im[k]
        }
        var result = [Double](repeating: 0, count: n)
        for k in 0 ..< n {
            var sr = 0.0, si = 0.0
            let lo = max(0, k - half), hi = min(n - 2, k + half)
            if lo <= hi { for j in lo ... hi { sr += cr[j]; si += ci[j] } }
            result[k] = atan2(si, sr) / (2 * Double.pi) * w.rate
        }
        return result
    }

    /// Linear FM slope (Hz/s) and the frequency at tau = PW / 2. The
    /// slope comes from the lag product z[m + L] z*[m] with L half the
    /// pulse: for a chirp it is a tone at slope × L / rate² cycles per
    /// sample, found as the peak of its spectrum (robust at low SNR, and a
    /// P3 code's near-2π steps don't fool it as they fool the frequency
    /// trace). The center frequency is the mean of the frequency trace.
    static func frequencyLine(_ w: Window) -> (slope: Double, center: Double) {
        let n = w.count
        guard n >= 8 else { return (0, 0) }
        let lag = n / 2
        let m = n - lag
        var pr = [Double](repeating: 0, count: m)
        var pi = [Double](repeating: 0, count: m)
        for k in 0 ..< m {
            pr[k] = w.re[k + lag] * w.re[k] + w.im[k + lag] * w.im[k]
            pi[k] = w.im[k + lag] * w.re[k] - w.re[k + lag] * w.im[k]
        }
        let points = min(2 * m, 2_048)
        var bestF = 0.0, bestPower = -1.0
        for g in 0 ..< points {
            let f = -0.5 + (Double(g) + 0.5) / Double(points)
            var sr = 0.0, si = 0.0
            for k in 0 ..< m {
                let a = -2 * Double.pi * f * Double(k)
                let c = cos(a), sn = sin(a)
                sr += pr[k] * c - pi[k] * sn
                si += pr[k] * sn + pi[k] * c
            }
            let power = sr * sr + si * si
            if power > bestPower { bestPower = power; bestF = f }
        }
        let slope = bestF * w.rate * w.rate / Double(lag)
        let trace = frequencyTrace(w, half: max(1, n / 32))
        return (slope, trace.reduce(0, +) / Double(n))
    }

    // MARK: Traces and description

    /// Plot traces of the pulse under a verdict, thinned to `points`.
    func traces(for verdict: IntrapulseVerdict, points: Int) -> IntrapulseTraces {
        let n = window.count
        let frequency = Self.frequencyTrace(window, half: max(1, n / 128))
        var model: Phases = [Double](repeating: 0, count: n)
        var modelFrequency: [Double]?
        switch verdict.kind {
        case .linearFM:
            model = chirpPhases(rate: chirpRate)
        case .phaseCode:
            if let code = verdict.code { model = codePhases(code, conjugate: verdict.conjugate) }
        case .frequencyHopping:
            if let hops = verdict.hopFrequencies, !hops.isEmpty {
                let width = pulseWidth / Double(hops.count)
                let last = hops.count - 1
                modelFrequency = window.tau.map { (t: Double) -> Double in
                    let k: Int = min(max(Int(t / width), 0), last)
                    return hops[k]
                }
            }
        default:
            break
        }
        let best = fit(model)
        let carrierCycles = best.frequency
        var phase = [Double](repeating: 0, count: n)
        var amplitude = [Double](repeating: 0, count: n)
        var meanAmplitude = 0.0
        for k in 0 ..< n {
            let a = (window.re[k] * window.re[k] + window.im[k] * window.im[k]).squareRoot()
            amplitude[k] = a
            meanAmplitude += a
            // Phase after removing the fitted tone and the constant phase
            // (but not the model), so a phase code shows its chips.
            let p = atan2(window.im[k], window.re[k]) - 2 * Double.pi * carrierCycles * Double(k) - best.phase
            phase[k] = Self.wrap(p)
        }
        meanAmplitude /= Double(max(n, 1))
        if verdict.kind == .linearFM {
            let center = chirpStart
            let rate: Double = chirpRate
            let middle: Double = pulseWidth / 2
            modelFrequency = window.tau.map { (t: Double) -> Double in center + rate * (t - middle) }
        }
        let stride = max(1, n / max(points, 1))
        let picks = Array(Swift.stride(from: 0, to: n, by: stride))
        var times: [Double] = [], amplitudes: [Double] = [], frequencies: [Double] = [], phases: [Double] = []
        var modelPhases: [Double] = [], modelFrequencies: [Double] = []
        for k in picks {
            times.append(window.tau[k])
            amplitudes.append(meanAmplitude > 0 ? amplitude[k] / meanAmplitude : 0)
            frequencies.append(frequency[k])
            phases.append(phase[k])
            modelPhases.append(Self.wrap(model[k]))
            if let m = modelFrequency { modelFrequencies.append(m[k]) }
        }
        return IntrapulseTraces(time: times, amplitude: amplitudes, frequency: frequencies, phase: phases,
                                modelPhase: verdict.kind == .phaseCode ? modelPhases : nil,
                                modelFrequency: modelFrequency == nil ? nil : modelFrequencies)
    }

    /// For a pulse no model explains: is it binary-phase-like, and how
    /// often does its phase jump?
    func unknownDescription() -> String {
        let n = window.count
        let tone = fit([Double](repeating: 0, count: n))
        var jumps: [Int] = []
        var previous: Double?
        var nearZeroOrPi = 0
        for k in 0 ..< n {
            let p = Self.wrap(atan2(window.im[k], window.re[k]) - 2 * Double.pi * tone.frequency * Double(k) - tone.phase)
            if abs(p) < Double.pi / 4 || abs(p) > 3 * Double.pi / 4 { nearZeroOrPi += 1 }
            if let q = previous, abs(Self.wrap(p - q)) > Double.pi / 3 { jumps.append(k) }
            previous = p
        }
        guard jumps.count >= 2 else { return "Its phase and frequency wander without clear steps." }
        let gaps = zip(jumps.dropFirst(), jumps).map { Double($0 - $1) }.filter { $0 > 1 }
        let chip = (gaps.min() ?? 1) / window.rate
        let binary = Double(nearZeroOrPi) / Double(n) > 0.85
        return String(format: "Its phase jumps %d times, at least %.3g µs apart%@: an unlisted %@ code, or a code longer than the ones tested.",
                      jumps.count, chip * 1e6, binary ? ", between two levels" : "", binary ? "binary phase" : "polyphase")
    }

    static func wrap(_ x: Double) -> Double {
        var y = x.truncatingRemainder(dividingBy: 2 * Double.pi)
        if y > Double.pi { y -= 2 * Double.pi }
        if y < -Double.pi { y += 2 * Double.pi }
        return y
    }
}

extension Window {
    /// Signal energy (sum of power).
    var energy: Double { power * Double(count) }

    /// A part of a window, keeping its times and rate.
    static func sub(_ w: Window, _ range: Range<Int>) -> Window {
        var copy = w
        copy.re = Array(w.re[range])
        copy.im = Array(w.im[range])
        copy.tau = Array(w.tau[range])
        return copy
    }
}

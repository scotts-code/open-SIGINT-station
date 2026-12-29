// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTMeasure

/// How a burst carries its symbols.
public enum FrameModulation: String, Codable, Sendable, CaseIterable {
    /// On-off keying: the carrier is there or not.
    case ook
    /// Amplitude-shift keying: two amplitudes, neither zero.
    case ask
    /// Two-tone frequency-shift keying.
    case fsk
    /// Binary phase-shift keying.
    case psk

    public var title: String {
        switch self {
        case .ook: return "OOK"
        case .ask: return "ASK"
        case .fsk: return "2-FSK"
        case .psk: return "BPSK"
        }
    }
}

/// The numbers behind a modulation guess, so it can be checked.
public struct ModulationEvidence: Codable, Sendable, Equatable {
    public var guess: FrameModulation
    /// Standard deviation over mean of the amplitude inside the bursts.
    public var amplitudeSpread: Double
    /// Fraction of each burst where the amplitude drops below the burst
    /// threshold, back to the noise (0 for ASK and constant envelopes).
    public var offFraction: Double
    /// Separation of the two frequency clusters over their pooled spread.
    public var toneSeparation: Double
    /// Share of samples in the smaller frequency cluster.
    public var smallerToneShare: Double
    /// Strength of the squared-signal line that BPSK leaves (0 to 1).
    public var squaredLine: Double
}

/// What the slicer should do; anything nil is measured.
public struct SlicerSettings: Codable, Sendable, Equatable {
    public var bursts: BurstSettings
    /// nil: guessed per channel from the evidence.
    public var modulation: FrameModulation?
    /// Chips per second. nil: measured from the edge timing.
    public var symbolRate: Double?
    /// Swap 0 and 1 chips.
    public var invert: Bool
    /// PSK: follow the carrier with a BPSK Costas loop instead of taking out
    /// one fixed offset, so a drifting transmitter still slices cleanly.
    public var carrierLoop: Bool
    /// Read each chip at the symbol timing loop's strobes instead of cutting
    /// runs between threshold crossings by length. nil: run lengths.
    public var timingLoop: TimingDetector?

    public init(bursts: BurstSettings = .init(), modulation: FrameModulation? = nil, symbolRate: Double? = nil, invert: Bool = false,
                carrierLoop: Bool = false, timingLoop: TimingDetector? = nil) {
        self.bursts = bursts
        self.modulation = modulation
        self.symbolRate = symbolRate
        self.invert = invert
        self.carrierLoop = carrierLoop
        self.timingLoop = timingLoop
    }

    enum CodingKeys: String, CodingKey {
        case bursts, modulation, symbolRate, invert, carrierLoop, timingLoop
    }

    /// Settings saved before the loops existed read with both off.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        bursts = try c.decodeIfPresent(BurstSettings.self, forKey: .bursts) ?? .init()
        modulation = try c.decodeIfPresent(FrameModulation.self, forKey: .modulation)
        symbolRate = try c.decodeIfPresent(Double.self, forKey: .symbolRate)
        invert = try c.decodeIfPresent(Bool.self, forKey: .invert) ?? false
        carrierLoop = try c.decodeIfPresent(Bool.self, forKey: .carrierLoop) ?? false
        timingLoop = try c.decodeIfPresent(TimingDetector.self, forKey: .timingLoop)
    }
}

/// The measurements of a channel's bursts that need no content: what the
/// app may always show (externals first).
public struct ChannelMeasurement: Sendable, Equatable {
    public var search: BurstSearch
    public var evidence: ModulationEvidence?
    /// The modulation used to slice (the user's choice or the guess).
    public var modulation: FrameModulation?
    /// Measured chip rate with its standard uncertainty, from a straight
    /// line through the edge times of every burst (or the user's value,
    /// with zero uncertainty, when one is set).
    public var symbolRate: Parameter
    public var symbolRateIsUserSet: Bool
    /// The decision trace per burst (amplitude, frequency or phase) and the
    /// threshold between 0 and 1.
    public var decisionTraces: [[Float]]
    public var thresholds: [Double]
    /// FSK: the two tones, hertz from the channel center. PSK: the carrier
    /// offset that was removed, as one value.
    public var tones: [Double]
    /// Per burst, when the timing loop slices: chip centers in samples from
    /// the burst start. Timing only, no content.
    public var strobes: [[Double]] = []
    /// The timing loop's own symbol rate, beside the edge fit's.
    public var loopSymbolRate: Parameter? = nil
    /// The carrier loop's frequency, when it ran.
    public var loopCarrier: Parameter? = nil
}

/// Turns bursts into chips: guess the modulation, build a decision trace,
/// threshold it, measure the chip length from the edges, and cut each run
/// into whole chips. The approach (thresholds from two clusters, chip length
/// from run lengths) is the textbook one also used by URH; this is written
/// from first principles, with the chip rate as a measured value with an
/// uncertainty.
public enum FrameDemodulator {
    /// Measures the channel without slicing anything into chips that leave
    /// this function. Safe to show everywhere.
    public static func measure(samples: [Float], sampleRate: Double, settings: SlicerSettings) -> ChannelMeasurement {
        let traces = SignalTraces(samples: samples, sampleRate: sampleRate)
        return measure(traces: traces, samples: samples, settings: settings)
    }

    public static func measure(traces: SignalTraces, samples: [Float], settings: SlicerSettings) -> ChannelMeasurement {
        let search = BurstFinder.find(amplitude: traces.amplitude, sampleRate: traces.sampleRate, settings: settings.bursts)
        guard !search.bursts.isEmpty else {
            return ChannelMeasurement(search: search, evidence: nil, modulation: settings.modulation,
                                      symbolRate: .notMeasured(reason: "no bursts above the threshold"), symbolRateIsUserSet: false,
                                      decisionTraces: [], thresholds: [], tones: [])
        }
        let evidence = guess(traces: traces, samples: samples, bursts: search.bursts, keyed: search.keyed, threshold: search.threshold)
        let modulation = settings.modulation ?? evidence.guess
        var tones: [Double] = []
        var offset = 0.0
        var samples = samples
        var loopCarrier: Parameter? = nil
        if modulation == .psk {
            offset = carrierOffset(samples: samples, bursts: search.bursts, sampleRate: traces.sampleRate)
            tones = [offset]
            if settings.carrierLoop {
                // The loop takes the offset (and any drift) out itself; the
                // slicer then sees a carrier already at 0 Hz.
                let rate = settings.symbolRate ?? firstPassRate(traces: traces, samples: samples, bursts: search.bursts, offset: offset)
                let loop = CarrierLoop.run(samples: samples, sampleRate: traces.sampleRate, symbolRate: rate, bursts: search.bursts,
                                           settings: CarrierLoopSettings(order: .bpsk))
                if loop.carrier.value != nil {
                    samples = loop.samples
                    loopCarrier = loop.carrier
                    offset = 0
                }
            }
        }

        // First pass with light smoothing, to find the chip length.
        var decision = decisionTraces(traces: traces, samples: samples, bursts: search.bursts, modulation: modulation, offset: offset, smoothing: 3)
        var thresholds = decision.map(threshold(_:))
        var rate = chipRate(traces: decision, thresholds: thresholds, sampleRate: traces.sampleRate)
        // Second pass smoothed over about a quarter chip (frequency and phase
        // are noisy sample to sample).
        let chipSamples: Double? = settings.symbolRate.map { traces.sampleRate / $0 } ?? rate.map { traces.sampleRate / $0.value }
        if let chipSamples, modulation == .fsk || modulation == .psk {
            let width = max(1, Int((chipSamples / 4).rounded()))
            decision = decisionTraces(traces: traces, samples: samples, bursts: search.bursts, modulation: modulation, offset: offset, smoothing: width)
            thresholds = decision.map(threshold(_:))
            if settings.symbolRate == nil {
                rate = chipRate(traces: decision, thresholds: thresholds, sampleRate: traces.sampleRate)
            }
        }
        if modulation == .fsk, let chipSamples {
            tones = fskTones(traces: traces, bursts: search.bursts, decision: decision, thresholds: thresholds, chip: chipSamples)
        }

        let symbolRate: Parameter
        if let user = settings.symbolRate {
            symbolRate = .measured(MeasuredValue(user, uncertainty: 0, unit: .hertz))
        } else if let rate {
            symbolRate = .measured(rate)
        } else {
            symbolRate = .notMeasured(reason: "too few edges to time the chips")
        }
        var result = ChannelMeasurement(search: search, evidence: evidence, modulation: modulation, symbolRate: symbolRate,
                                        symbolRateIsUserSet: settings.symbolRate != nil, decisionTraces: decision,
                                        thresholds: thresholds, tones: tones)
        result.loopCarrier = loopCarrier
        if let detector = settings.timingLoop, let nominal = symbolRate.value?.value {
            // Each decision trace is timed on its own, about its threshold,
            // so the strobes are relative to the burst start.
            var strobes: [[Double]] = []
            var groups: [Burst] = []
            var joined: [Float] = []
            for trace in decision {
                groups.append(Burst(start: joined.count, end: joined.count + trace.count))
                joined += trace
            }
            let timing = SymbolSynchronizer.run(trace: joined, centers: thresholds, sampleRate: traces.sampleRate,
                                                nominalRate: nominal, bursts: groups,
                                                settings: TimingLoopSettings(detector: detector))
            for (group, burstStrobes) in zip(groups, timing.strobes) {
                strobes.append(burstStrobes.map { $0 - Double(group.start) })
            }
            result.strobes = strobes
            result.loopSymbolRate = timing.symbolRate
        }
        return result
    }

    /// A quick chip rate for the carrier loop's bandwidth, before the
    /// slicer has measured one.
    static func firstPassRate(traces: SignalTraces, samples: [Float], bursts: [Burst], offset: Double) -> Double? {
        let decision = decisionTraces(traces: traces, samples: samples, bursts: bursts, modulation: .psk, offset: offset, smoothing: 3)
        return chipRate(traces: decision, thresholds: decision.map(threshold(_:)), sampleRate: traces.sampleRate)?.value
    }

    /// Cuts each burst into chips (true = 1). Content: only `BitsDecoder`,
    /// behind the privacy gate, calls this.
    static func chips(measurement: ChannelMeasurement, invert: Bool, sampleRate: Double) -> [[Bool]]? {
        guard let rate = measurement.symbolRate.value?.value, rate > 0 else { return nil }
        let chip = sampleRate / rate
        var result: [[Bool]] = []
        if !measurement.strobes.isEmpty {
            // One chip per strobe, read off the decision trace there. Strobes
            // within a quarter chip of the burst's ends sit on its rise or
            // fall and are left out.
            for (k, (trace, center)) in zip(measurement.decisionTraces, measurement.thresholds).enumerated() {
                let strobes = k < measurement.strobes.count ? measurement.strobes[k] : []
                var chips: [Bool] = []
                for t in strobes where t >= chip / 4 && t <= Double(trace.count) - chip / 4 {
                    let i = min(max(Int(t.rounded()), 0), trace.count - 1)
                    chips.append((Double(trace[i]) >= center) != invert)
                }
                result.append(chips)
            }
            return result
        }
        for (trace, center) in zip(measurement.decisionTraces, measurement.thresholds) {
            var chips: [Bool] = []
            let pieces = absorbingGlitches(runs(trace, center: center), shorterThan: 0.4 * chip)
            for (k, run) in pieces.enumerated() {
                // The first and last runs include the burst's rise and fall,
                // so they count a chip only from three quarters of one. A low
                // edge run of an amplitude-keyed burst is mostly that ramp (the
                // burst is found where the amplitude rises out of the noise,
                // well before the decision threshold), so it needs a whole chip.
                let edge = k == 0 || k == pieces.count - 1
                let exact = Double(run.length) / chip
                let count: Int
                if edge {
                    let ramp = !run.high && (measurement.modulation == .ook || measurement.modulation == .ask)
                    count = Int((ramp ? exact - 0.1 : exact + 0.25).rounded(.down))
                } else {
                    count = max(1, Int(exact.rounded()))
                }
                guard count > 0 else { continue }
                chips += Array(repeating: run.high != invert, count: count)
            }
            result.append(chips)
        }
        return result
    }

    // MARK: Modulation

    static func guess(traces: SignalTraces, samples: [Float], bursts: [Burst], keyed: Bool, threshold: Float) -> ModulationEvidence {
        var spreads: [Double] = [], offs: [Double] = []
        var frequencies: [Float] = []
        for burst in bursts {
            let trim = burst.duration / 20
            let range = (burst.start + trim)..<(burst.end - trim)
            guard range.count >= 4 else { continue }
            let amps = SignalTraces.smooth(Array(traces.amplitude[range]), width: 3)
            let m = FloatStats.mean(amps[...])
            spreads.append(m > 0 ? FloatStats.standardDeviation(amps[...]) / m : 0)
            offs.append(Double(amps.filter { $0 < threshold }.count) / Double(amps.count))
            frequencies += SignalTraces.smooth(Array(traces.frequency[range]), width: 5)
        }
        let spread = spreads.isEmpty ? 0 : spreads.reduce(0, +) / Double(spreads.count)
        let off = offs.isEmpty ? 0 : offs.reduce(0, +) / Double(offs.count)

        let clusters = FloatStats.twoMeans(frequencies[...])
        var pooled = 0.0, n = 0
        for f in frequencies {
            let center = Double(f) < (clusters.low + clusters.high) / 2 ? clusters.low : clusters.high
            pooled += (Double(f) - center) * (Double(f) - center)
            n += 1
        }
        let pooledSD = n > 2 ? (pooled / Double(n - 2)).squareRoot() : 0
        let separation = pooledSD > 0 ? (clusters.high - clusters.low) / pooledSD : 0
        let smaller = frequencies.isEmpty ? 0 : Double(min(clusters.lowCount, clusters.highCount)) / Double(frequencies.count)
        let line = squaredLine(samples: samples, bursts: bursts, sampleRate: traces.sampleRate)

        let guess: FrameModulation
        if keyed || off > 0.1 {
            guess = .ook
        } else if spread > 0.2 {
            guess = .ask
        } else if separation > 4 && smaller > 0.15 {
            guess = .fsk
        } else if line > 0.5 {
            guess = .psk
        } else {
            guess = .fsk
        }
        return ModulationEvidence(guess: guess, amplitudeSpread: spread, offFraction: off, toneSeparation: separation,
                                  smallerToneShare: smaller, squaredLine: line)
    }

    /// |mean(x^2 / |x|^2)| after removing twice the carrier offset: near 1
    /// for BPSK (squaring removes the modulation), near 0 otherwise.
    static func squaredLine(samples: [Float], bursts: [Burst], sampleRate: Double) -> Double {
        let offset = carrierOffset(samples: samples, bursts: bursts, sampleRate: sampleRate)
        var total = 0.0, weight = 0.0
        for burst in bursts {
            var re = 0.0, im = 0.0
            for i in burst.start..<burst.end {
                let (sRe, sIm) = squared(samples, i)
                let m = (sRe * sRe + sIm * sIm).squareRoot()
                guard m > 0 else { continue }
                let angle = -2 * Double.pi * 2 * offset * Double(i) / sampleRate
                re += (sRe * cos(angle) - sIm * sin(angle)) / m
                im += (sRe * sin(angle) + sIm * cos(angle)) / m
            }
            total += (re * re + im * im).squareRoot()
            weight += Double(burst.duration)
        }
        return weight > 0 ? total / weight : 0
    }

    /// Carrier offset from the squared signal's mean phase step (half of
    /// it), hertz. Exact for BPSK; for other signals, the power-weighted
    /// mean frequency halved and doubled again.
    static func carrierOffset(samples: [Float], bursts: [Burst], sampleRate: Double) -> Double {
        var re = 0.0, im = 0.0
        for burst in bursts where burst.duration > 1 {
            for i in (burst.start + 1)..<burst.end {
                let (aRe, aIm) = squared(samples, i - 1)
                let (bRe, bIm) = squared(samples, i)
                re += bRe * aRe + bIm * aIm
                im += bIm * aRe - bRe * aIm
            }
        }
        return atan2(im, re) * sampleRate / (2 * Double.pi) / 2
    }

    static func squared(_ samples: [Float], _ i: Int) -> (Double, Double) {
        let re = Double(samples[2 * i]), im = Double(samples[2 * i + 1])
        return (re * re - im * im, 2 * re * im)
    }

    /// The two FSK tones: the median unsmoothed frequency over the middle
    /// half of every run at least one chip long, averaged per tone, so
    /// smoothing across transitions does not pull them together.
    static func fskTones(traces: SignalTraces, bursts: [Burst], decision: [[Float]], thresholds: [Double], chip: Double) -> [Double] {
        var low: [Double] = [], high: [Double] = []
        for (burst, (trace, center)) in zip(bursts, zip(decision, thresholds)) {
            var offset = 0
            for run in runs(trace, center: center) {
                defer { offset += run.length }
                guard Double(run.length) >= chip * 0.9 else { continue }
                let a = burst.start + offset + run.length / 4, b = burst.start + offset + 3 * run.length / 4
                guard b > a else { continue }
                let value = Double(FloatStats.percentile(Array(traces.frequency[a..<b]), 0.5))
                if run.high { high.append(value) } else { low.append(value) }
            }
        }
        guard !low.isEmpty, !high.isEmpty else { return [] }
        return [low.reduce(0, +) / Double(low.count), high.reduce(0, +) / Double(high.count)]
    }

    // MARK: Decision traces

    static func decisionTraces(traces: SignalTraces, samples: [Float], bursts: [Burst], modulation: FrameModulation,
                               offset: Double, smoothing: Int) -> [[Float]] {
        bursts.map { burst in
            let range = burst.start..<burst.end
            switch modulation {
            case .ook, .ask:
                return SignalTraces.smooth(Array(traces.amplitude[range]), width: smoothing)
            case .fsk:
                return SignalTraces.smooth(Array(traces.frequency[range]), width: smoothing)
            case .psk:
                return pskTrace(samples: samples, range: range, offset: offset, sampleRate: traces.sampleRate, smoothing: smoothing)
            }
        }
    }

    /// The in-phase part after removing the carrier offset and the 0/pi
    /// ambiguity (from the squared signal's phase), so the two symbols sit
    /// near +1 and -1.
    static func pskTrace(samples: [Float], range: Range<Int>, offset: Double, sampleRate: Double, smoothing: Int) -> [Float] {
        var zRe = [Double](), zIm = [Double]()
        zRe.reserveCapacity(range.count)
        zIm.reserveCapacity(range.count)
        var sRe = 0.0, sIm = 0.0
        for i in range {
            let re = Double(samples[2 * i]), im = Double(samples[2 * i + 1])
            let angle = -2 * Double.pi * offset * Double(i) / sampleRate
            let r = re * cos(angle) - im * sin(angle), q = re * sin(angle) + im * cos(angle)
            zRe.append(r)
            zIm.append(q)
            let m = r * r + q * q
            if m > 0 {
                sRe += (r * r - q * q) / m
                sIm += 2 * r * q / m
            }
        }
        let theta = atan2(sIm, sRe) / 2
        var out = [Float](repeating: 0, count: range.count)
        for k in 0..<range.count {
            out[k] = Float(zRe[k] * cos(theta) + zIm[k] * sin(theta))
        }
        // BPSK cannot tell 0 from pi by itself: by convention the burst
        // starts with a 1 (most preambles do),
        // judged on its first chip (smoothing is about a quarter chip).
        let w = max(1, smoothing)
        let lead = out[min(out.count, w)..<min(out.count, 3 * w)]
        if !lead.isEmpty, FloatStats.mean(lead) < 0 {
            for k in 0..<out.count { out[k] = -out[k] }
        }
        return SignalTraces.smooth(out, width: smoothing)
    }

    static func threshold(_ trace: [Float]) -> Double {
        let c = FloatStats.twoMeans(trace[...])
        return (c.low + c.high) / 2
    }

    // MARK: Chip timing

    struct Run: Equatable {
        var high: Bool
        var length: Int
    }

    static func runs(_ trace: [Float], center: Double) -> [Run] {
        var out: [Run] = []
        for v in trace {
            let high = Double(v) >= center
            if let last = out.last, last.high == high {
                out[out.count - 1].length += 1
            } else {
                out.append(Run(high: high, length: 1))
            }
        }
        return out
    }

    /// Folds runs shorter than `limit` samples (noise flicking across the
    /// threshold) into the run before them, or after them at the start,
    /// and joins neighbors that end up equal.
    static func absorbingGlitches(_ runs: [Run], shorterThan limit: Double) -> [Run] {
        var out: [Run] = []
        var pending = 0
        for run in runs {
            if Double(run.length) < limit {
                if out.isEmpty { pending += run.length } else { out[out.count - 1].length += run.length }
                continue
            }
            var r = run
            r.length += pending
            pending = 0
            if let last = out.last, last.high == r.high {
                out[out.count - 1].length += r.length
            } else {
                out.append(r)
            }
        }
        return out
    }

    /// Chip rate from a straight line through the edge times against the
    /// number of chips before each edge, pooled over every burst. The chip
    /// count per run comes from a first length (the median of the shortest
    /// fifth of runs), refined twice. Its standard uncertainty is the
    /// line's slope uncertainty.
    static func chipRate(traces: [[Float]], thresholds: [Double], sampleRate: Double) -> MeasuredValue? {
        let allRuns = zip(traces, thresholds).map { runs($0, center: $1) }
        let lengths = allRuns.flatMap { $0.map(\.length) }.filter { $0 >= 2 }
        guard lengths.count >= 3 else { return nil }
        let sorted = lengths.sorted()
        let shortest = Array(sorted.prefix(max(1, sorted.count / 5)))
        var chip = Double(shortest[shortest.count / 2])

        var slope = chip
        var residualSD = 0.0
        var spread = 0.0
        for _ in 0..<3 {
            // Per burst: edge positions and cumulative chip counts.
            var sumNT = 0.0, sumNN = 0.0
            var groups: [[(n: Double, t: Double)]] = []
            for runs in allRuns where runs.count >= 2 {
                var points: [(n: Double, t: Double)] = []
                var t = 0.0, n = 0.0
                for run in runs.dropLast() {
                    t += Double(run.length)
                    n += max(1, (Double(run.length) / chip).rounded())
                    points.append((n, t))
                }
                guard points.count >= 2 else { continue }
                let meanN = points.map(\.n).reduce(0, +) / Double(points.count)
                let meanT = points.map(\.t).reduce(0, +) / Double(points.count)
                for p in points {
                    sumNT += (p.n - meanN) * (p.t - meanT)
                    sumNN += (p.n - meanN) * (p.n - meanN)
                }
                groups.append(points.map { (n: $0.n - meanN, t: $0.t - meanT) })
            }
            guard sumNN > 0 else { return nil }
            slope = sumNT / sumNN
            var squares = 0.0, count = 0
            for group in groups {
                for p in group {
                    let e = p.t - slope * p.n
                    squares += e * e
                    count += 1
                }
            }
            let dof = max(1, count - groups.count - 1)
            residualSD = (squares / Double(dof)).squareRoot()
            spread = sumNN
            chip = slope
        }
        guard slope > 0 else { return nil }
        // Edges land on whole samples, so even a perfect signal has a
        // timing scatter of 1/sqrt(12) samples.
        let edgeSD = max(residualSD, 1 / 12.0.squareRoot())
        let slopeSD = edgeSD / spread.squareRoot()
        let rate = sampleRate / slope
        return MeasuredValue(rate, uncertainty: rate * slopeSD / slope, unit: .hertz)
    }
}

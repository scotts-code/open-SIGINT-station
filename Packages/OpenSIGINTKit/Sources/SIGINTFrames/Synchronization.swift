// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTMeasure

// Carrier and symbol synchronization: the textbook loops a receiver uses to
// lock onto a digital signal. A Costas loop (with a frequency-locked assist)
// follows the carrier's phase and frequency; a timing loop (Gardner or
// Mueller and Muller detector, cubic interpolator) finds the symbol centers.
// Written from M. Rice, "Digital Communications: A Discrete-Time Approach"
// (Pearson, 2009), chapters 7 and 8 and appendix C, and F. M. Gardner,
// "A BPSK/QPSK timing-error detector for sampled receivers", IEEE Trans.
// Commun. 34(5), 1986. GNU Radio's blocks were used only offline, to make
// reference results for the tests (Tools/sync_oracle.py); no code is taken
// from them.
//
// What the loops report (lock time, carrier frequency and drift, phase and
// timing jitter, symbol rate) is measurement: it says nothing about content.
// The symbol values at the strobes stay inside the bits slicer and the
// constellation plot.

/// Gains of the proportional-plus-integrator filter of a second-order loop.
public struct LoopFilterGains: Sendable, Equatable {
    public var proportional: Double
    public var integral: Double

    /// Rice, eq. C.58: with θ = BnT / (ζ + 1/(4ζ)),
    /// K1 = 4ζθ / ((1 + 2ζθ + θ²) Kp K0) and K2 = 4θ² / ((1 + 2ζθ + θ²) Kp K0).
    ///
    /// - Parameters:
    ///   - bandwidth: loop noise bandwidth times the update interval (BnT).
    ///   - damping: ζ; 1/√2 gives the usual fast, lightly overshooting loop.
    ///   - detectorGain: Kp, the error detector's slope at lock.
    ///   - ncoGain: K0, how far one unit of filter output moves the NCO.
    public init(bandwidth: Double, damping: Double = 1 / 2.0.squareRoot(), detectorGain: Double = 1, ncoGain: Double = 1) {
        let theta = bandwidth / (damping + 1 / (4 * damping))
        let d = (1 + 2 * damping * theta + theta * theta) * detectorGain * ncoGain
        proportional = 4 * damping * theta / d
        integral = 4 * theta * theta / d
    }
}

// MARK: Carrier loop

/// Which phase-shift keying the Costas loop expects: it removes the
/// modulation by raising the signal to this power.
public enum CarrierLoopOrder: Int, Codable, Sendable, CaseIterable {
    case bpsk = 2
    case qpsk = 4

    public var title: String {
        switch self {
        case .bpsk: return "BPSK Costas loop"
        case .qpsk: return "QPSK Costas loop"
        }
    }

    /// x^M of a locked constellation point: +1 for BPSK on the I axis,
    /// -1 for QPSK on the diagonals.
    var lockedPower: Double { self == .bpsk ? 1 : -1 }
    /// Kp of the hard-decision Costas detector on a unit signal.
    var detectorGain: Double { self == .bpsk ? 1 : 2.0.squareRoot() }
}

public struct CarrierLoopSettings: Codable, Sendable, Equatable {
    public var order: CarrierLoopOrder
    /// Loop noise bandwidth as a fraction of the symbol rate (BnTs). Narrow
    /// loops jitter less but take longer to lock and pull in less offset.
    public var bandwidth: Double
    public var damping: Double
    /// A first-order frequency-locked loop on the M-th power alongside the
    /// phase loop, so a burst starting off frequency still pulls in.
    public var frequencyAssist: Bool

    public init(order: CarrierLoopOrder = .bpsk, bandwidth: Double = 0.02, damping: Double = 1 / 2.0.squareRoot(),
                frequencyAssist: Bool = true) {
        self.order = order
        self.bandwidth = bandwidth
        self.damping = damping
        self.frequencyAssist = frequencyAssist
    }
}

/// The carrier loop's output over a whole channel.
public struct CarrierRecovery: Sendable, Equatable {
    public var sampleRate: Double
    public var settings: CarrierLoopSettings
    /// The channel with the loop's phase taken out, interleaved IQ.
    public var samples: [Float]
    /// Phase of the corrected signal, radians (-π to π). Locked BPSK sits
    /// at 0 and ±π; QPSK at ±π/4 and ±3π/4.
    public var phase: [Float]
    /// The loop's frequency estimate per sample, hertz from the channel
    /// center (the coarse estimate plus what the loop tracked).
    public var frequency: [Float]
    /// The coarse offset from the M-th power line that started the loop.
    public var coarseOffsetHz: Double
    /// Per burst: the sample from which the loop stays locked (nil: never).
    public var lockedFrom: [Int?]
    /// Mean loop frequency over the locked samples.
    public var carrier: Parameter
    /// Straight-line slope of the loop frequency over the locked samples.
    public var drift: Parameter
    /// RMS phase error at lock, degrees.
    public var phaseJitter: Parameter
    /// Share of burst samples that are locked.
    public var lockedFraction: Double
}

public enum CarrierLoop {
    /// Runs the loop over the channel. It updates only inside `bursts`
    /// (with no signal it would wander); between them its oscillator keeps
    /// turning at the last frequency, as a flywheel.
    ///
    /// - Parameters:
    ///   - symbolRate: sets the loop bandwidth (settings are per symbol);
    ///     nil uses 1/200 of the sample rate as the symbol rate.
    public static func run(samples: [Float], sampleRate: Double, symbolRate: Double?, bursts: [Burst],
                           settings: CarrierLoopSettings) -> CarrierRecovery {
        let n = samples.count / 2
        let m = Double(settings.order.rawValue)
        let ranges = bursts.map { max(0, $0.start) ..< min(n, $0.end) }.filter { !$0.isEmpty }
        let coarse = powerLineOffset(samples: samples, ranges: ranges.isEmpty ? [0 ..< n] : ranges,
                                     sampleRate: sampleRate, order: settings.order.rawValue)
        let symbols = symbolRate.flatMap { $0 > 0 ? $0 : nil } ?? sampleRate / 200
        let perSample = min(max(settings.bandwidth * symbols / sampleRate, 1e-6), 0.05)
        let gains = LoopFilterGains(bandwidth: perSample, damping: settings.damping, detectorGain: settings.order.detectorGain)
        let frequencyGain = settings.frequencyAssist ? perSample : 0

        var out = [Float](repeating: 0, count: 2 * n)
        var phase = [Float](repeating: 0, count: n)
        var frequency = [Float](repeating: 0, count: n)
        var lockMetric = [Float](repeating: 0, count: n)
        var inBurst = [Bool](repeating: false, count: n)
        for r in ranges { for i in r { inBurst[i] = true } }

        let omega0 = 2 * Double.pi * coarse / sampleRate
        var theta = 0.0, integrator = 0.0
        var previousRe = 0.0, previousIm = 0.0, havePrevious = false
        for i in 0 ..< n {
            let re = Double(samples[2 * i]), im = Double(samples[2 * i + 1])
            let c = cos(theta), s = sin(theta)
            let yRe = re * c + im * s, yIm = im * c - re * s
            out[2 * i] = Float(yRe)
            out[2 * i + 1] = Float(yIm)
            phase[i] = Float(atan2(yIm, yRe))
            var error = 0.0
            if inBurst[i] {
                let magnitude = (yRe * yRe + yIm * yIm).squareRoot()
                if magnitude > 0 {
                    let uRe = yRe / magnitude, uIm = yIm / magnitude
                    error = detector(uRe, uIm, order: settings.order)
                    let (pRe, pIm) = power(uRe, uIm, settings.order.rawValue)
                    lockMetric[i] = Float(pRe * settings.order.lockedPower)
                    if havePrevious, frequencyGain > 0 {
                        let step = atan2(pIm * previousRe - pRe * previousIm, pRe * previousRe + pIm * previousIm) / m
                        integrator += frequencyGain * step
                    }
                    previousRe = pRe
                    previousIm = pIm
                    havePrevious = true
                }
                integrator += gains.integral * error
            } else {
                havePrevious = false
            }
            // The oscillator's actual step, proportional path included: with
            // the integrator alone the estimate lags a drifting carrier.
            let step = omega0 + integrator + gains.proportional * error
            frequency[i] = Float(step * sampleRate / (2 * Double.pi))
            theta += step
            theta -= 2 * Double.pi * (theta / (2 * Double.pi)).rounded()
        }

        // Locked from the last time the smoothed lock metric fell below
        // 0.5, judged over about ten symbols.
        let window = max(8, Int((10 * sampleRate / symbols).rounded()))
        var lockedFrom: [Int?] = []
        var lockedSamples = 0, burstSamples = 0
        var lockedIndices: [Int] = []
        for r in ranges {
            burstSamples += r.count
            let w = min(window, max(4, r.count / 4))
            var sum = 0.0
            var lastBad: Int? = nil
            var start: Int? = nil
            for i in r {
                sum += Double(lockMetric[i])
                if i - r.lowerBound >= w { sum -= Double(lockMetric[i - w]) }
                guard i - r.lowerBound >= w - 1 else { continue }
                if sum / Double(w) < 0.5 { lastBad = i }
            }
            if let lastBad {
                start = lastBad + 1 < r.upperBound ? lastBad + 1 : nil
            } else if r.count >= w {
                start = r.lowerBound + w - 1
            }
            // A lock in the last window only is not a lock.
            if let s = start, r.upperBound - s < w { start = nil }
            lockedFrom.append(start)
            if let s = start {
                lockedSamples += r.upperBound - s
                lockedIndices += Array(s ..< r.upperBound)
            }
        }

        let summary = summarize(indices: lockedIndices, frequency: frequency, phase: phase, order: settings.order,
                                sampleRate: sampleRate, perSampleBandwidth: perSample)
        return CarrierRecovery(sampleRate: sampleRate, settings: settings, samples: out, phase: phase, frequency: frequency,
                               coarseOffsetHz: coarse, lockedFrom: lockedFrom, carrier: summary.carrier, drift: summary.drift,
                               phaseJitter: summary.jitter,
                               lockedFraction: burstSamples > 0 ? Double(lockedSamples) / Double(burstSamples) : 0)
    }

    /// Hard-decision Costas detector on a unit-magnitude sample, radians:
    /// sgn(I)·Q for BPSK, sgn(I)·Q − sgn(Q)·I for QPSK (Rice, 7.4).
    static func detector(_ i: Double, _ q: Double, order: CarrierLoopOrder) -> Double {
        switch order {
        case .bpsk: return sign(i) * q
        case .qpsk: return sign(i) * q - sign(q) * i
        }
    }

    static func sign(_ x: Double) -> Double { x >= 0 ? 1 : -1 }

    /// (re + j im)^k for small k.
    static func power(_ re: Double, _ im: Double, _ k: Int) -> (Double, Double) {
        var pRe = 1.0, pIm = 0.0
        for _ in 0 ..< k {
            (pRe, pIm) = (pRe * re - pIm * im, pRe * im + pIm * re)
        }
        return (pRe, pIm)
    }

    /// Carrier offset from the M-th power signal's mean phase step, divided
    /// by M, hertz. Unambiguous within ±fs/(2M).
    public static func powerLineOffset(samples: [Float], ranges: [Range<Int>], sampleRate: Double, order: Int) -> Double {
        var re = 0.0, im = 0.0
        for r in ranges where r.count > 1 {
            var (aRe, aIm) = power(Double(samples[2 * r.lowerBound]), Double(samples[2 * r.lowerBound + 1]), order)
            for i in (r.lowerBound + 1) ..< r.upperBound {
                let (bRe, bIm) = power(Double(samples[2 * i]), Double(samples[2 * i + 1]), order)
                re += bRe * aRe + bIm * aIm
                im += bIm * aRe - bRe * aIm
                aRe = bRe
                aIm = bIm
            }
        }
        guard re != 0 || im != 0 else { return 0 }
        return atan2(im, re) * sampleRate / (2 * Double.pi) / Double(order)
    }

    /// Carrier, drift and jitter over the locked samples. The loop's
    /// output is correlated over about 1/(2 BnT) samples, so the mean's
    /// standard uncertainty uses that many fewer independent samples; and
    /// it is never better than the phase jitter allows over the time locked
    /// (a straight-line fit of phase against time, GUM-style).
    static func summarize(indices: [Int], frequency: [Float], phase: [Float], order: CarrierLoopOrder, sampleRate: Double,
                          perSampleBandwidth: Double) -> (carrier: Parameter, drift: Parameter, jitter: Parameter) {
        guard indices.count >= 16 else {
            let reason = "the loop did not lock"
            return (.notMeasured(reason: reason), .notMeasured(reason: reason), .notMeasured(reason: reason))
        }
        let count = Double(indices.count)
        let independent = max(1, count * 2 * perSampleBandwidth)
        var mean = 0.0, meanT = 0.0
        for i in indices {
            mean += Double(frequency[i])
            meanT += Double(i)
        }
        mean /= count
        meanT /= count
        var sxx = 0.0, sxy = 0.0, squares = 0.0, phaseSquares = 0.0
        let slot = 2 * Double.pi / Double(order.rawValue)
        let lockedAngle = order == .bpsk ? 0.0 : Double.pi / 4
        for i in indices {
            let dt = Double(i) - meanT, df = Double(frequency[i]) - mean
            sxx += dt * dt
            sxy += dt * df
            squares += df * df
            // Phase error: distance to the nearest constellation angle.
            var e = Double(phase[i]) - lockedAngle
            e -= slot * (e / slot).rounded()
            phaseSquares += e * e
        }
        let sd = (squares / max(count - 1, 1)).squareRoot()
        let jitter = (phaseSquares / count).squareRoot()
        let span = Double((indices.max() ?? 0) - (indices.min() ?? 0)) / sampleRate
        let fromPhase = span > 0 ? jitter * (12 / independent).squareRoot() / (2 * Double.pi * span) : 0
        let carrierU = max(sd / independent.squareRoot(), fromPhase)
        let carrier = Parameter.measured(MeasuredValue(mean, uncertainty: carrierU, unit: .hertz))

        let drift: Parameter
        if sxx > 0, span > 0 {
            let slope = sxy / sxx * sampleRate
            var residual = 0.0
            for i in indices {
                let e = Double(frequency[i]) - mean - sxy / sxx * (Double(i) - meanT)
                residual += e * e
            }
            let rsd = (residual / max(count - 2, 1)).squareRoot()
            let slopeU = rsd / sxx.squareRoot() * sampleRate * (count / independent).squareRoot()
            drift = .measured(MeasuredValue(slope, uncertainty: max(slopeU, carrierU / span), unit: .hertzPerSecond))
        } else {
            drift = .notMeasured(reason: "locked for too short a time")
        }
        // The jitter of N noisy samples is known to about 1/√(2N).
        let jitterDegrees = jitter * 180 / Double.pi
        let phaseJitter = Parameter.measured(MeasuredValue(jitterDegrees, uncertainty: jitterDegrees / (2 * independent).squareRoot(),
                                                           unit: .degrees))
        return (carrier, drift, phaseJitter)
    }
}

// MARK: Symbol timing loop

/// The timing error detector of the symbol timing loop.
public enum TimingDetector: String, Codable, Sendable, CaseIterable {
    /// Gardner: two samples per symbol (strobe and midpoint), works before
    /// the carrier is locked.
    case gardner
    /// Mueller and Muller: one sample per symbol and decisions, so it wants
    /// the carrier locked first.
    case muellerMuller

    public var title: String {
        switch self {
        case .gardner: return "Gardner"
        case .muellerMuller: return "Mueller and Muller"
        }
    }
}

public struct TimingLoopSettings: Codable, Sendable, Equatable {
    public var detector: TimingDetector
    /// Loop noise bandwidth times the symbol period (BnTs).
    public var bandwidth: Double
    public var damping: Double
    /// Average over one symbol before timing: the matched filter for the
    /// rectangular chips the bits workspace sees.
    public var matchedFilter: Bool

    public init(detector: TimingDetector = .gardner, bandwidth: Double = 0.01, damping: Double = 1, matchedFilter: Bool = true) {
        self.detector = detector
        self.bandwidth = bandwidth
        self.damping = damping
        self.matchedFilter = matchedFilter
    }
}

/// The timing loop's output.
public struct SymbolTiming: Sendable, Equatable {
    public var settings: TimingLoopSettings
    /// Per burst: the symbol centers, in samples from the start of the
    /// channel (fractional).
    public var strobes: [[Double]]
    /// Per burst: the matched-filter output at each strobe, scaled to unit
    /// RMS. Content: only the slicer and the constellation read it.
    public var values: [[ConstellationPoint]]
    /// Per burst: the detector's timing error at each strobe, in symbols.
    public var timingError: [[Float]]
    /// From a straight line through the strobe times after pull-in.
    public var symbolRate: Parameter
    /// RMS timing error after pull-in, percent of a symbol.
    public var timingJitter: Parameter

    public var strobeCount: Int { strobes.reduce(0) { $0 + $1.count } }
}

public enum SymbolSynchronizer {
    /// Times complex symbols (PSK, or any IQ channel).
    public static func run(samples: [Float], sampleRate: Double, nominalRate: Double, bursts: [Burst],
                           settings: TimingLoopSettings) -> SymbolTiming {
        let n = samples.count / 2
        var re = [Double](repeating: 0, count: n), im = [Double](repeating: 0, count: n)
        for i in 0 ..< n {
            re[i] = Double(samples[2 * i])
            im[i] = Double(samples[2 * i + 1])
        }
        let ranges = bursts.map { max(0, $0.start) ..< min(n, $0.end) }
        return run(re: re, im: im, centers: Array(repeating: 0, count: ranges.count), sampleRate: sampleRate,
                   nominalRate: nominalRate, ranges: ranges, settings: settings)
    }

    /// Times a real decision trace (amplitude or frequency), each burst
    /// taken about its own threshold.
    public static func run(trace: [Float], centers: [Double], sampleRate: Double, nominalRate: Double, bursts: [Burst],
                           settings: TimingLoopSettings) -> SymbolTiming {
        let re = trace.map(Double.init)
        let ranges = bursts.map { max(0, $0.start) ..< min(trace.count, $0.end) }
        return run(re: re, im: nil, centers: centers, sampleRate: sampleRate, nominalRate: nominalRate, ranges: ranges,
                   settings: settings)
    }

    /// Runs the loop twice: the first pass's fitted rate starts the second,
    /// so the loop's integrator has little left to settle and does not
    /// bend the strobe line it is measured from.
    static func run(re: [Double], im: [Double]?, centers: [Double], sampleRate: Double, nominalRate: Double,
                    ranges: [Range<Int>], settings: TimingLoopSettings) -> SymbolTiming {
        let first = pass(re: re, im: im, centers: centers, sampleRate: sampleRate, nominalRate: nominalRate,
                         ranges: ranges, settings: settings)
        guard let refined = first.symbolRate.value?.value, abs(refined / nominalRate - 1) < 0.05 else { return first }
        return pass(re: re, im: im, centers: centers, sampleRate: sampleRate, nominalRate: refined, ranges: ranges,
                    settings: settings)
    }

    static func pass(re: [Double], im: [Double]?, centers: [Double], sampleRate: Double, nominalRate: Double,
                     ranges: [Range<Int>], settings: TimingLoopSettings) -> SymbolTiming {
        var strobes: [[Double]] = [], values: [[ConstellationPoint]] = [], errors: [[Float]] = []
        guard nominalRate > 0, sampleRate / nominalRate >= 2 else {
            let reason = "needs at least two samples per symbol"
            return SymbolTiming(settings: settings, strobes: ranges.map { _ in [] }, values: ranges.map { _ in [] },
                                timingError: ranges.map { _ in [] }, symbolRate: .notMeasured(reason: reason),
                                timingJitter: .notMeasured(reason: reason))
        }
        let nominal = sampleRate / nominalRate
        let gains = LoopFilterGains(bandwidth: settings.bandwidth, damping: settings.damping)
        // The integrator settles over a few 1/BnTs symbols; the rate is fitted
        // only after that, or over the second half of a shorter burst.
        let pullIn = max(8, Int((2 / max(settings.bandwidth, 1e-4)).rounded()))
        var fitGroups: [[(k: Double, t: Double)]] = []
        var jitterSquares = 0.0, jitterCount = 0
        for (b, r) in ranges.enumerated() {
            let burst = timeBurst(re: re, im: im, center: b < centers.count ? centers[b] : 0, range: r, nominal: nominal,
                                  gains: gains, settings: settings)
            strobes.append(burst.strobes)
            values.append(burst.values)
            errors.append(burst.errors)
            let skip = min(pullIn, burst.strobes.count / 2)
            if burst.strobes.count - skip >= 4 {
                fitGroups.append((skip ..< burst.strobes.count).map { (k: Double($0), t: burst.strobes[$0]) })
                for e in burst.errors[skip...] {
                    jitterSquares += Double(e * e)
                    jitterCount += 1
                }
            }
        }

        let symbolRate = fitRate(groups: fitGroups, sampleRate: sampleRate, bandwidth: settings.bandwidth)
        let jitter: Parameter
        if jitterCount >= 4 {
            let rms = 100 * (jitterSquares / Double(jitterCount)).squareRoot()
            let independent = max(1, Double(jitterCount) * 2 * settings.bandwidth)
            jitter = .measured(MeasuredValue(rms, uncertainty: rms / (2 * independent).squareRoot(), unit: .percent))
        } else {
            jitter = .notMeasured(reason: "too few symbols after the loop pulled in")
        }
        return SymbolTiming(settings: settings, strobes: strobes, values: values, timingError: errors,
                            symbolRate: symbolRate, timingJitter: jitter)
    }

    struct BurstResult {
        var strobes: [Double] = []
        var values: [ConstellationPoint] = []
        var errors: [Float] = []
    }

    static func timeBurst(re: [Double], im: [Double]?, center: Double, range: Range<Int>, nominal: Double,
                          gains: LoopFilterGains, settings: TimingLoopSettings) -> BurstResult {
        let count = range.count
        guard Double(count) >= 3 * nominal else { return BurstResult() }
        // Matched filter: a moving average over one symbol (causal, so its
        // output lags by (L - 1)/2 samples; the strobes are moved back).
        let length = settings.matchedFilter ? max(1, Int(nominal.rounded())) : 1
        let delay = Double(length - 1) / 2
        var x = [Double](repeating: 0, count: count), y = [Double](repeating: 0, count: count)
        var sumRe = 0.0, sumIm = 0.0
        for k in 0 ..< count {
            sumRe += re[range.lowerBound + k] - center
            sumIm += im?[range.lowerBound + k] ?? 0
            if k >= length {
                sumRe -= re[range.lowerBound + k - length] - center
                sumIm -= im?[range.lowerBound + k - length] ?? 0
            }
            let used = Double(min(k + 1, length))
            x[k] = sumRe / used
            y[k] = sumIm / used
        }
        // Unit RMS over the part the filter has filled.
        var power = 0.0
        for k in (length - 1) ..< count { power += x[k] * x[k] + y[k] * y[k] }
        let rms = (power / Double(max(count - length + 1, 1))).squareRoot()
        guard rms > 0 else { return BurstResult() }
        for k in 0 ..< count {
            x[k] /= rms
            y[k] /= rms
        }

        // Start from a feedforward estimate (Oerder and Meyr, IEEE Trans.
        // Commun. 36(5), 1988): the symbol-rate line in |x|² has its peak
        // phase at the symbol centers.
        var lineRe = 0.0, lineIm = 0.0
        let omega = 2 * Double.pi / nominal
        for k in (length - 1) ..< count {
            let e = x[k] * x[k] + y[k] * y[k]
            lineRe += e * cos(omega * Double(k))
            lineIm -= e * sin(omega * Double(k))
        }
        var t = -atan2(lineIm, lineRe) / omega
        t -= nominal * (t / nominal).rounded(.down)
        // The first chip's center is half a chip into the burst; the filter's
        // partly filled start is still usable that far in.
        let first = delay + nominal / 4 + 1
        while t < first { t += nominal }

        var result = BurstResult()
        var integrator = 0.0
        var previous = interpolate(x, y, at: t)
        var previousDecision = decision(previous, complex: im != nil)
        result.strobes.append(Double(range.lowerBound) + t - delay)
        result.values.append(ConstellationPoint(i: Float(previous.0), q: Float(previous.1)))
        result.errors.append(0)
        var period = nominal
        t += period
        while t + 2 < Double(count) {
            let current = interpolate(x, y, at: t)
            let currentDecision = decision(current, complex: im != nil)
            let error: Double
            switch settings.detector {
            case .gardner:
                let middle = interpolate(x, y, at: t - period / 2)
                let e = (previous.0 - current.0) * middle.0 + (previous.1 - current.1) * middle.1
                error = -e * nominal / 2
            case .muellerMuller:
                let e = previousDecision.0 * current.0 + previousDecision.1 * current.1
                    - (currentDecision.0 * previous.0 + currentDecision.1 * previous.1)
                error = -e * nominal
            }
            let clamped = min(max(error, -nominal / 2), nominal / 2)
            integrator += gains.integral * clamped
            result.strobes.append(Double(range.lowerBound) + t - delay)
            result.values.append(ConstellationPoint(i: Float(current.0), q: Float(current.1)))
            result.errors.append(Float(clamped / nominal))
            previous = current
            previousDecision = currentDecision
            period = min(max(nominal - (gains.proportional * clamped + integrator), 0.5 * nominal), 1.5 * nominal)
            t += period
        }
        return result
    }

    /// Nearest constellation point: signs of I and Q for complex symbols
    /// (scaled so a QPSK point has unit magnitude), sign of I for real.
    static func decision(_ v: (Double, Double), complex: Bool) -> (Double, Double) {
        if !complex { return (v.0 >= 0 ? 1 : -1, 0) }
        // BPSK puts almost nothing on Q; a hard decision there would add
        // noise, so Q counts only when it carries real energy.
        let qShare = v.1 * v.1 / max(v.0 * v.0 + v.1 * v.1, 1e-12)
        if qShare < 0.1 { return (v.0 >= 0 ? 1 : -1, 0) }
        let s = 1 / 2.0.squareRoot()
        return (v.0 >= 0 ? s : -s, v.1 >= 0 ? s : -s)
    }

    /// Cubic Lagrange interpolation (a Farrow structure in hardware) at a
    /// fractional sample position.
    static func interpolate(_ x: [Double], _ y: [Double], at t: Double) -> (Double, Double) {
        let i = Int(t.rounded(.down))
        let mu = t - Double(i)
        let cm1 = -mu * (mu - 1) * (mu - 2) / 6
        let c0 = (mu + 1) * (mu - 1) * (mu - 2) / 2
        let c1 = -(mu + 1) * mu * (mu - 2) / 2
        let c2 = (mu + 1) * mu * (mu - 1) / 6
        let last = x.count - 1
        func at(_ k: Int) -> Int { min(max(k, 0), last) }
        let a = at(i - 1), b = at(i), c = at(i + 1), d = at(i + 2)
        return (cm1 * x[a] + c0 * x[b] + c1 * x[c] + c2 * x[d],
                cm1 * y[a] + c0 * y[b] + c1 * y[c] + c2 * y[d])
    }

    /// Symbol rate from a straight line through strobe time against symbol
    /// number, each burst with its own intercept. The loop smooths the
    /// strobes over about 1/(2 BnTs) symbols, so the line's standard error
    /// is widened by the square root of that.
    static func fitRate(groups: [[(k: Double, t: Double)]], sampleRate: Double, bandwidth: Double) -> Parameter {
        var sxx = 0.0, sxy = 0.0
        var centered: [[(k: Double, t: Double)]] = []
        var count = 0
        for g in groups {
            let mk = g.map(\.k).reduce(0, +) / Double(g.count)
            let mt = g.map(\.t).reduce(0, +) / Double(g.count)
            let c = g.map { (k: $0.k - mk, t: $0.t - mt) }
            for p in c {
                sxx += p.k * p.k
                sxy += p.k * p.t
            }
            centered.append(c)
            count += g.count
        }
        guard sxx > 0 else { return .notMeasured(reason: "too few symbols after the loop pulled in") }
        let period = sxy / sxx
        guard period > 0 else { return .notMeasured(reason: "the timing loop did not settle") }
        var squares = 0.0
        for c in centered { for p in c { squares += (p.t - period * p.k) * (p.t - period * p.k) } }
        let dof = max(1, count - groups.count - 1)
        // Strobes are interpolated, so even a perfect loop places them only
        // to about a hundredth of a sample.
        let residual = max((squares / Double(dof)).squareRoot(), 0.01)
        let correlation = max(1, 1 / (2 * max(bandwidth, 1e-4)))
        var periodU = residual / sxx.squareRoot() * correlation.squareRoot()
        // A loop still settling bends the line: the two halves' periods
        // then differ, and half that difference is added as a further
        // standard uncertainty (zero for a settled loop, beyond its noise).
        if let halves = halfPeriods(groups) {
            periodU = quadratureSum(periodU, abs(halves.0 - halves.1) / 2)
        }
        let rate = sampleRate / period
        return .measured(MeasuredValue(rate, uncertainty: rate * periodU / period, unit: .hertz))
    }

    /// Slopes of the first and second halves of every group, pooled.
    static func halfPeriods(_ groups: [[(k: Double, t: Double)]]) -> (Double, Double)? {
        func slope(_ parts: [ArraySlice<(k: Double, t: Double)>]) -> Double? {
            var sxx = 0.0, sxy = 0.0
            for g in parts where g.count >= 3 {
                let mk = g.map(\.k).reduce(0, +) / Double(g.count)
                let mt = g.map(\.t).reduce(0, +) / Double(g.count)
                for p in g {
                    sxx += (p.k - mk) * (p.k - mk)
                    sxy += (p.k - mk) * (p.t - mt)
                }
            }
            return sxx > 0 ? sxy / sxx : nil
        }
        let first = groups.map { $0[0 ..< $0.count / 2] }
        let second = groups.map { $0[($0.count / 2)...] }
        guard let a = slope(first), let b = slope(second) else { return nil }
        return (a, b)
    }
}

extension Constellation {
    /// Symbol values at the timing strobes, scaled to unit RMS and thinned
    /// evenly, for a constellation of symbol instants only.
    public static func points(strobeValues: [[ConstellationPoint]], maximumPoints: Int = 2_000) -> [ConstellationPoint] {
        let all = strobeValues.flatMap { $0 }
        guard !all.isEmpty, maximumPoints > 0 else { return [] }
        let step = max(all.count / maximumPoints, 1)
        var out: [ConstellationPoint] = []
        var power = 0.0
        var k = 0
        while k < all.count {
            out.append(all[k])
            power += Double(all[k].i * all[k].i + all[k].q * all[k].q)
            k += step
        }
        let rms = (power / Double(out.count)).squareRoot()
        guard rms > 0 else { return out }
        let scale = Float(1 / rms)
        return out.map { ConstellationPoint(i: $0.i * scale, q: $0.q * scale) }
    }
}

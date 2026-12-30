// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import CDSPCore
import Foundation
import SIGINTMeasure

/// The modulation class of one carrier, measured from first principles: the
/// envelope, the instantaneous frequency and the spectral lines of the signal
/// raised to small powers. This is a measurement, not an identification: it
/// says what the waveform does, not what system sent it.
public enum ModulationClass: String, CaseIterable, Sendable, Codable {
    /// An unmodulated carrier.
    case carrier
    /// A carrier switched on and off: Morse, OOK.
    case onOff
    /// Amplitude modulation with a carrier.
    case am
    /// Analog frequency modulation (a continuous spread of frequencies).
    case fm
    /// Frequency-shift keying (a few discrete frequencies).
    case fsk
    /// Phase-shift keying (spectral lines appear when raised to a power).
    case psk
    /// Varying amplitude without a carrier line: SSB voice, OFDM, noise-like.
    case other
    /// Too weak or too short to say.
    case unknown

    public var name: String {
        switch self {
        case .carrier: return "Carrier"
        case .onOff: return "On-off keyed"
        case .am: return "AM"
        case .fm: return "FM"
        case .fsk: return "FSK"
        case .psk: return "PSK"
        case .other: return "Other"
        case .unknown: return "Unknown"
        }
    }
}

/// What the classifier measured, so its decision can be shown.
public struct ModulationEstimate: Sendable, Codable, Equatable {
    public var modulation: ModulationClass
    /// PSK order from the power that gives a line (2 BPSK, 4 QPSK, 8 8PSK);
    /// FSK tone count; 0 otherwise.
    public var order: Int
    /// Offset of the carrier from the input's 0 Hz.
    public var offset: MeasuredValue?
    /// Symbol (keying) rate, when a clear line shows it.
    public var symbolRate: MeasuredValue?
    /// FSK shift between the outermost tones.
    public var shift: MeasuredValue?
    /// Fraction of the time the signal is on, 0 to 1.
    public var onFraction: Double
    /// Envelope spread while on (standard deviation over mean).
    public var envelopeSpread: Double
    /// Share of the power in the strongest spectral line, 0 to 1.
    public var carrierShare: Double
    /// Why it chose this class, in a sentence.
    public var reason: String

    public init(modulation: ModulationClass, order: Int = 0, offset: MeasuredValue? = nil, symbolRate: MeasuredValue? = nil,
                shift: MeasuredValue? = nil, onFraction: Double = 0, envelopeSpread: Double = 0, carrierShare: Double = 0,
                reason: String) {
        self.modulation = modulation
        self.order = order
        self.offset = offset
        self.symbolRate = symbolRate
        self.shift = shift
        self.onFraction = onFraction
        self.envelopeSpread = envelopeSpread
        self.carrierShare = carrierShare
        self.reason = reason
    }
}

public struct ModulationClassifier: Sendable {
    /// Envelope spread below this (with noise allowed for) counts as constant.
    public var constantEnvelopeSpread = 0.25
    /// A spectral line must hold this share of the power (within +/-2 bins).
    public var lineShare = 0.25
    /// Least samples to classify.
    public var minimumSamples = 512

    public init() {}

    /// Classifies a narrowband signal already shifted near 0 Hz (for
    /// example a `Channel`). `snrDB`, when known, sets how much envelope
    /// spread noise alone explains.
    public func classify(samples: [Float], sampleRate: Double, snrDB: Double? = nil) -> ModulationEstimate {
        let n = samples.count / 2
        guard n >= minimumSamples, sampleRate > 0 else {
            return ModulationEstimate(modulation: .unknown, reason: "Too few samples to classify.")
        }
        var magnitude = [Float](repeating: 0, count: n)
        for i in 0 ..< n {
            let re = samples[2 * i], im = samples[2 * i + 1]
            magnitude[i] = (re * re + im * im).squareRoot()
        }
        let sorted = magnitude.sorted()
        let high = Double(sorted[Int(Double(n - 1) * 0.95)])
        guard high > 0 else { return ModulationEstimate(modulation: .unknown, reason: "No signal.") }
        // On/off: the share of samples well above the off level.
        let onThreshold = Float(0.5 * high)
        let offThreshold = Float(0.2 * high)
        var on = 0, off = 0
        for m in magnitude {
            if m >= onThreshold { on += 1 } else if m < offThreshold { off += 1 }
        }
        let onFraction = Double(on) / Double(n)
        let offFraction = Double(off) / Double(n)
        // Envelope spread over the samples that are not off.
        var sum = 0.0, sumSquares = 0.0, active = 0
        for m in magnitude where m >= offThreshold {
            sum += Double(m)
            sumSquares += Double(m) * Double(m)
            active += 1
        }
        let mean = active > 0 ? sum / Double(active) : 0
        let spread = active > 1 && mean > 0 ? max(sumSquares / Double(active) - mean * mean, 0).squareRoot() / mean : 0
        // Noise alone spreads a constant envelope by about 1 / sqrt(2 SNR)
        // (capped: past that the signal is too weak to call constant).
        let noiseSpread = min(snrDB.map { 1 / (2 * pow(10, $0 / 10)).squareRoot() } ?? 0.05, 0.15)
        let constantLimit = constantEnvelopeSpread + noiseSpread

        // Unit-magnitude signal for the phase features.
        var unit = [Float](repeating: 0, count: 2 * n)
        for i in 0 ..< n where magnitude[i] > offThreshold {
            unit[2 * i] = samples[2 * i] / magnitude[i]
            unit[2 * i + 1] = samples[2 * i + 1] / magnitude[i]
        }
        let line1 = Self.strongestLine(Self.power(unit, n: n, order: 1), sampleRate: sampleRate)
        let directLine = Self.strongestLine(Self.power(samples, n: n, order: 1), sampleRate: sampleRate)
        let keyed = offFraction > 0.1 && onFraction > 0.1 && offFraction + onFraction > 0.8

        func offsetValue(_ line: Line, divisor: Double = 1) -> MeasuredValue {
            MeasuredValue(line.frequency / divisor, uncertainty: line.binWidth / (2 * divisor * max(line.share * 10, 1).squareRoot()),
                          unit: .hertz)
        }

        if keyed {
            let rate = Self.symbolRate(of: magnitude.map { $0 >= onThreshold ? Float(1) : 0 }, sampleRate: sampleRate)
            if line1.share >= lineShare {
                return ModulationEstimate(modulation: .onOff, offset: offsetValue(line1), symbolRate: rate, onFraction: onFraction,
                                          envelopeSpread: spread, carrierShare: line1.share,
                                          reason: String(format: "Switches on and off (on %.0f%% of the time) on a single frequency.",
                                                         onFraction * 100))
            }
            // Bursts of something else: classify the on parts below.
        }

        // A steady line in the signal itself: a carrier, or AM around it.
        if directLine.share >= 0.6 && spread < constantLimit {
            return ModulationEstimate(modulation: .carrier, offset: offsetValue(directLine), onFraction: onFraction,
                                      envelopeSpread: spread, carrierShare: directLine.share,
                                      reason: String(format: "%.0f%% of the power is in one line and the envelope is steady.",
                                                     directLine.share * 100))
        }
        if directLine.share >= lineShare && spread >= constantLimit {
            return ModulationEstimate(modulation: .am, offset: offsetValue(directLine), onFraction: onFraction, envelopeSpread: spread,
                                      carrierShare: directLine.share,
                                      reason: String(format: "A carrier line holds %.0f%% of the power and the envelope varies (spread %.2f).",
                                                     directLine.share * 100, spread))
        }

        // Phase-shift keying: a line appears in the signal squared (BPSK),
        // to the fourth (QPSK) or eighth (8PSK) power, but not before.
        if line1.share < lineShare {
            for order in [2, 4, 8] {
                let line = Self.strongestLine(Self.power(unit, n: n, order: order), sampleRate: sampleRate)
                if line.share >= lineShare {
                    let transitions = Self.transitionSignal(unit, n: n)
                    let rate = Self.symbolRate(of: transitions, sampleRate: sampleRate)
                    return ModulationEstimate(modulation: .psk, order: order, offset: offsetValue(line, divisor: Double(order)),
                                              symbolRate: rate, onFraction: onFraction, envelopeSpread: spread,
                                              carrierShare: line1.share,
                                              reason: String(format: "No line in the signal, but %.0f%% of the power is in one line after raising it to the power %d.",
                                                             line.share * 100, order))
                }
            }
        }

        // Frequency modulation: look at the instantaneous frequency.
        var frequency: [Double] = []
        frequency.reserveCapacity(n)
        for i in 1 ..< n where magnitude[i] >= onThreshold && magnitude[i - 1] >= onThreshold {
            let re = Double(unit[2 * i] * unit[2 * i - 2] + unit[2 * i + 1] * unit[2 * i - 1])
            let im = Double(unit[2 * i + 1] * unit[2 * i - 2] - unit[2 * i] * unit[2 * i - 1])
            frequency.append(atan2(im, re) * sampleRate / (2 * .pi))
        }
        if spread < constantLimit, frequency.count >= minimumSamples / 2 {
            let smoothed = Self.movingAverage(frequency, width: 8)
            if let tones = Self.tones(smoothed, sampleRate: sampleRate), tones.count >= 2 {
                let lowest = tones.first ?? 0, highest = tones.last ?? 0
                let fskRate = Self.symbolRate(of: Self.toneIndex(smoothed, tones: tones), sampleRate: sampleRate)
                let resolution = sampleRate / 200
                return ModulationEstimate(modulation: .fsk, order: tones.count,
                                          offset: MeasuredValue((lowest + highest) / 2, uncertainty: resolution / 2, unit: .hertz),
                                          symbolRate: fskRate,
                                          shift: MeasuredValue(highest - lowest, uncertainty: resolution, unit: .hertz),
                                          onFraction: onFraction, envelopeSpread: spread, carrierShare: line1.share,
                                          reason: "Steady envelope; the frequency sits on \(tones.count) discrete tones.")
            }
            let meanFrequency = frequency.reduce(0, +) / Double(frequency.count)
            let deviation = (frequency.map { ($0 - meanFrequency) * ($0 - meanFrequency) }.reduce(0, +)
                / Double(frequency.count)).squareRoot()
            return ModulationEstimate(modulation: .fm,
                                      offset: MeasuredValue(meanFrequency, uncertainty: deviation / Double(frequency.count).squareRoot(),
                                                            unit: .hertz),
                                      onFraction: onFraction, envelopeSpread: spread, carrierShare: line1.share,
                                      reason: String(format: "Steady envelope with a continuous spread of frequency (rms %.0f Hz) and no lines.",
                                                     deviation))
        }
        return ModulationEstimate(modulation: .other, onFraction: onFraction, envelopeSpread: spread, carrierShare: directLine.share,
                                  reason: String(format: "The envelope varies (spread %.2f) with no carrier line: SSB, OFDM or noise-like.",
                                                 spread))
    }

    // MARK: Spectral lines

    struct Line {
        var frequency: Double
        var share: Double
        var binWidth: Double
    }

    /// The signal (interleaved IQ) raised to a power, as interleaved IQ.
    static func power(_ x: [Float], n: Int, order: Int) -> [Float] {
        guard order > 1 else { return x }
        var out = [Float](repeating: 0, count: 2 * n)
        for i in 0 ..< n {
            var re: Float = 1, im: Float = 0
            let a = x[2 * i], b = x[2 * i + 1]
            for _ in 0 ..< order {
                let r = re * a - im * b
                im = re * b + im * a
                re = r
            }
            out[2 * i] = re
            out[2 * i + 1] = im
        }
        return out
    }

    /// The strongest line in a complex signal's spectrum and its share of
    /// the total power (within +/-2 bins).
    static func strongestLine(_ x: [Float], sampleRate: Double) -> Line {
        let n = x.count / 2
        var size = 256
        while size * 2 <= n && size < 1 << 16 { size *= 2 }
        guard n >= 64, let fft = dsp_fft_create(Int32(size)) else { return Line(frequency: 0, share: 0, binWidth: sampleRate) }
        defer { dsp_fft_destroy(fft) }
        var window = [Float](repeating: 0, count: size)
        dsp_window_fill(DSP_WINDOW_HANN, Int32(size), &window)
        var power = [Double](repeating: 0, count: size)
        var buffer = [Float](repeating: 0, count: 2 * size)
        var start = 0
        repeat {
            for i in 0 ..< size {
                let j = start + i
                let w = j < n ? window[i] : 0
                buffer[2 * i] = j < n ? x[2 * j] * w : 0
                buffer[2 * i + 1] = j < n ? x[2 * j + 1] * w : 0
            }
            buffer.withUnsafeMutableBufferPointer { b in dsp_fft_forward(fft, b.baseAddress, b.baseAddress) }
            for k in 0 ..< size {
                let re = Double(buffer[2 * k]), im = Double(buffer[2 * k + 1])
                power[k] += re * re + im * im
            }
            start += size / 2
        } while start + size <= n
        let total = power.reduce(0, +)
        guard total > 0, let peak = power.indices.max(by: { power[$0] < power[$1] }) else {
            return Line(frequency: 0, share: 0, binWidth: sampleRate / Double(size))
        }
        var near = 0.0
        for d in -2 ... 2 { near += power[(peak + d + size) % size] }
        // Parabolic interpolation on the log power.
        let l = log(max(power[(peak - 1 + size) % size], 1e-30)), c = log(max(power[peak], 1e-30))
        let r = log(max(power[(peak + 1) % size], 1e-30))
        let denominator = l - 2 * c + r
        let delta = denominator != 0 ? max(min(0.5 * (l - r) / denominator, 0.5), -0.5) : 0
        let signedBin = Double(peak >= size / 2 ? peak - size : peak) + delta
        let binWidth = sampleRate / Double(size)
        return Line(frequency: signedBin * binWidth, share: near / total, binWidth: binWidth)
    }

    // MARK: Symbol rate

    /// Energy at each sample in the change of phase: peaks at symbol transitions.
    static func transitionSignal(_ unit: [Float], n: Int) -> [Float] {
        var out = [Float](repeating: 0, count: n)
        for i in 1 ..< n {
            let dr = unit[2 * i] - unit[2 * i - 2], di = unit[2 * i + 1] - unit[2 * i - 1]
            out[i] = dr * dr + di * di
        }
        return out
    }

    /// The rate of the strongest line in the spectrum of a real signal of
    /// transitions (keying edges, phase changes, tone changes), if clear.
    static func symbolRate(of signal: [Float], sampleRate: Double) -> MeasuredValue? {
        let n = signal.count
        guard n >= 256 else { return nil }
        let mean = signal.reduce(0, +) / Float(n)
        // Edges carry the rate: use the change of the signal.
        var edges = [Float](repeating: 0, count: 2 * n)
        for i in 1 ..< n { edges[2 * i] = abs(signal[i] - signal[i - 1]) }
        if mean == 0 { return nil }
        var size = 256
        while size * 2 <= n && size < 1 << 17 { size *= 2 }
        guard let fft = dsp_fft_create(Int32(size)) else { return nil }
        defer { dsp_fft_destroy(fft) }
        var power = [Double](repeating: 0, count: size / 2)
        var buffer = [Float](repeating: 0, count: 2 * size)
        var window = [Float](repeating: 0, count: size)
        dsp_window_fill(DSP_WINDOW_HANN, Int32(size), &window)
        var start = 0
        repeat {
            var m: Float = 0
            for i in 0 ..< size where start + i < n { m += edges[2 * (start + i)] }
            m /= Float(size)
            for i in 0 ..< size {
                let j = start + i
                buffer[2 * i] = j < n ? (edges[2 * j] - m) * window[i] : 0
                buffer[2 * i + 1] = 0
            }
            buffer.withUnsafeMutableBufferPointer { b in dsp_fft_forward(fft, b.baseAddress, b.baseAddress) }
            for k in 0 ..< size / 2 {
                let re = Double(buffer[2 * k]), im = Double(buffer[2 * k + 1])
                power[k] += re * re + im * im
            }
            start += size / 2
        } while start + size <= n
        let binWidth = sampleRate / Double(size)
        // Rates from 4 bins up to sampleRate / 2.5.
        let first = 4, last = min(size / 2 - 2, Int(sampleRate / 2.5 / binWidth))
        guard last > first + 4 else { return nil }
        var best = first
        for k in first ... last where power[k] > power[best] { best = k }
        let floor = Array(power[first ... last]).sorted()[(last - first) / 2]
        guard floor > 0, power[best] / floor >= 20 else { return nil }
        // Sharp edges put lines at every multiple of the rate, and any of
        // them can be the strongest: take the lowest clear one.
        var chosen = best
        for k in first ... best where power[k] >= max(0.3 * power[best], 20 * floor)
            && power[k] >= power[k - 1] && power[k] >= power[k + 1] {
            chosen = k
            break
        }
        let l = log(max(power[chosen - 1], 1e-30)), c = log(power[chosen]), r = log(max(power[chosen + 1], 1e-30))
        let denominator = l - 2 * c + r
        let delta = denominator != 0 ? max(min(0.5 * (l - r) / denominator, 0.5), -0.5) : 0
        let ratio = power[chosen] / floor
        return MeasuredValue((Double(chosen) + delta) * binWidth, uncertainty: binWidth / (2 * ratio.squareRoot()) + binWidth * 0.05,
                             unit: .hertz)
    }

    // MARK: FSK tones

    static func movingAverage(_ x: [Double], width: Int) -> [Double] {
        guard x.count > width else { return x }
        var out = [Double](repeating: 0, count: x.count - width + 1)
        var sum = x[0 ..< width].reduce(0, +)
        out[0] = sum / Double(width)
        for i in width ..< x.count {
            sum += x[i] - x[i - width]
            out[i - width + 1] = sum / Double(width)
        }
        return out
    }

    /// Discrete tones in an instantaneous-frequency series: histogram peaks
    /// that hold most of the samples, or nil for a continuous spread.
    static func tones(_ frequency: [Double], sampleRate: Double) -> [Double]? {
        guard frequency.count >= 100 else { return nil }
        let ordered = frequency.sorted()
        let low = ordered[ordered.count / 200], high = ordered[ordered.count - 1 - ordered.count / 200]
        guard high > low else { return nil }
        let bins = 100
        let width = (high - low) / Double(bins)
        var histogram = [Int](repeating: 0, count: bins)
        for f in frequency where f >= low && f <= high { histogram[min(Int((f - low) / width), bins - 1)] += 1 }
        // Smooth over 3 bins.
        var smooth = [Double](repeating: 0, count: bins)
        for i in 0 ..< bins {
            var s = 0
            for d in -2 ... 2 where (0 ..< bins).contains(i + d) { s += histogram[i + d] }
            smooth[i] = Double(s)
        }
        let peakHeight = smooth.max() ?? 0
        guard peakHeight > 0 else { return nil }
        var peaks: [Int] = []
        for i in 0 ..< bins where smooth[i] >= 0.2 * peakHeight {
            let left = i > 0 ? smooth[i - 1] : -1, right = i < bins - 1 ? smooth[i + 1] : -1
            guard smooth[i] >= left && smooth[i] > right else { continue }
            // Separate peaks need a valley below half the smaller between them.
            if let previous = peaks.last {
                let valley = smooth[previous ... i].min() ?? 0
                if valley > 0.5 * min(smooth[previous], smooth[i]) {
                    if smooth[i] > smooth[previous] { peaks[peaks.count - 1] = i }
                    continue
                }
            }
            peaks.append(i)
        }
        guard peaks.count >= 2, peaks.count <= 8 else { return nil }
        // Most samples must sit near a tone (within a quarter of the spacing).
        var spacing = bins
        for (a, b) in zip(peaks, peaks.dropFirst()) { spacing = min(spacing, b - a) }
        let reach = max(spacing / 4, 1)
        let near = peaks.reduce(0) { total, p in
            total + (max(p - reach, 0) ... min(p + reach, bins - 1)).reduce(0) { $0 + histogram[$1] }
        }
        guard Double(near) >= 0.7 * Double(frequency.count) else { return nil }
        return peaks.map { low + (Double($0) + 0.5) * width }
    }

    /// The index of the nearest tone at each sample, as a real signal.
    static func toneIndex(_ frequency: [Double], tones: [Double]) -> [Float] {
        frequency.map { f in
            var best = 0
            for (i, tone) in tones.enumerated() where abs(f - tone) < abs(f - tones[best]) { best = i }
            return Float(best)
        }
    }
}

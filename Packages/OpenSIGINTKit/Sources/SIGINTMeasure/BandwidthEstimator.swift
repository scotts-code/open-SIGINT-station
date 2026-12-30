// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// An averaged power spectrum of one emission, with its noise floor.
public struct PowerSpectrum: Sendable, Equatable {
    /// Linear power per bin (1.0 = full-scale tone).
    public var power: [Double]
    /// Linear noise power per bin, same length as `power`.
    public var noise: [Double]
    /// Frequency of bin 0, hertz, and the spacing between bins.
    public var firstFrequency: Double
    public var binWidth: Double
    /// Equivalent noise bandwidth of one bin, hertz: the resolution
    /// bandwidth (RBW). For a Hann window, 1.5 bin widths.
    public var resolutionBandwidth: Double
    /// Number of spectra averaged into `power`; sets how well the noise
    /// floor can be subtracted.
    public var averages: Int

    public init(power: [Double], noise: [Double], firstFrequency: Double, binWidth: Double,
                resolutionBandwidth: Double, averages: Int) {
        precondition(power.count == noise.count)
        self.power = power
        self.noise = noise
        self.firstFrequency = firstFrequency
        self.binWidth = binWidth
        self.resolutionBandwidth = resolutionBandwidth
        self.averages = averages
    }

    public func frequency(ofBin index: Double) -> Double { firstFrequency + index * binWidth }
}

/// The bandwidth measurements of one emission.
public struct BandwidthMeasurement: Sendable, Codable, Equatable {
    /// Between the outermost points 3 dB below the peak (ITU-R SM.443's
    /// x-dB bandwidth with x = 3).
    public var minus3dB: Parameter
    /// The same at 26 dB, used for many emission designators.
    public var minus26dB: Parameter
    /// Occupied bandwidth: 0.5% of the power lies below its lower limit and
    /// 0.5% above its upper one (ITU-R SM.328, beta = 1%).
    public var occupied99: Parameter
    /// Power-weighted center of the occupied band, hertz.
    public var centroid: Parameter
    /// Peak signal-to-noise per bin, dB (signal power after removing the
    /// noise floor, over the noise floor).
    public var peakSNRDB: Double
}

/// Measures bandwidth from an averaged power spectrum.
///
/// The noise floor is subtracted bin by bin before any measurement. The
/// noise-induced uncertainty is found by repeating the measurement with the
/// noise floor moved up and down by its own standard error (1/sqrt(M) for
/// M averages) and taking half the change: a sensitivity evaluation in the
/// spirit of GUM 5.1.3. It is added in quadrature to the resolution term
/// from the accuracy model.
///
/// The -3 dB width of a signal many bins wide is read from a smoothed
/// spectrum. In fine bins, noise and the signal's own data make some bins
/// stand far above their neighbors, and half of the highest one is then
/// passed close beside it: a burst 2.5 kHz wide read 0.4 kHz.
public struct BandwidthEstimator: Sendable {
    /// Half-width, in bins, over which the analysis window spreads a single
    /// spectral line enough to move a 0.5% power point: about 1.5 bins for
    /// a Hann window (its main lobe is 2 bins either side).
    public var occupiedKernelBins = 1.5
    /// Peak SNR per bin that the 99% width needs, dB.
    public var occupiedMinimumSNRDB = 10.0

    /// Resolution for the -3 dB width, as a part of the 99% width: 3%, the
    /// coarse end of the 1 to 3% usual for bandwidth measurements, and up to
    /// 10% when a weak signal or a short one needs it.
    public var smoothing = 0.03 ... 0.1
    /// Random error of the smoothed spectrum at its peak to aim for.
    public var smoothedError = 0.05

    public init() {}

    public func measure(_ spectrum: PowerSpectrum, accuracy: some AccuracyModeling) -> BandwidthMeasurement {
        let central = measureOnce(spectrum, noiseScale: 1)
        let se = 1 / Double(max(spectrum.averages, 1)).squareRoot()
        let up = measureOnce(spectrum, noiseScale: 1 + se)
        let down = measureOnce(spectrum, noiseScale: max(0, 1 - se))
        let rbw = spectrum.resolutionBandwidth

        func parameter(_ pick: (Raw) -> Double?, name: String, minimumSNR: Double, kernelBins: Double = 0) -> Parameter {
            guard central.peakSNRDB >= minimumSNR else {
                return .notMeasured(reason: String(format: "%@ needs a spectrum peak %.0f dB over the noise, averaged over time; this one is at %.1f dB", name, minimumSNR, central.peakSNRDB))
            }
            guard let value = pick(central) else { return .notMeasured(reason: "\(name): no signal above the noise floor") }
            let spread = 0.5 * abs((pick(up) ?? value) - (pick(down) ?? value))
            // For a power-fraction width, each edge can sit anywhere in the
            // window's own spread of a spectral line (`kernelBins` either
            // side): a uniform spread of that half-width per edge.
            let kernel = kernelBins * spectrum.binWidth / 3.0.squareRoot() * 2.0.squareRoot()
            let resolution = quadratureSum(accuracy.bandwidth(value, resolutionHz: rbw).standard ?? rbw, kernel)
            // A width under two RBWs is the window's own shape, not the
            // signal's: report it as an upper bound (A-06).
            if value < 2 * rbw {
                return .measured(MeasuredValue(max(value, rbw), uncertainty: quadratureSum(resolution, spread), unit: .hertz, bound: .atMost))
            }
            return .measured(MeasuredValue(value, uncertainty: quadratureSum(resolution, spread), unit: .hertz))
        }

        var result = BandwidthMeasurement(
            minus3dB: parameter({ $0.minus3 }, name: "-3 dB bandwidth", minimumSNR: 6),
            minus26dB: parameter({ $0.minus26 }, name: "-26 dB bandwidth", minimumSNR: 29),
            occupied99: parameter({ $0.occupied }, name: "99% occupied bandwidth", minimumSNR: occupiedMinimumSNRDB, kernelBins: occupiedKernelBins),
            centroid: .notMeasured(reason: "no signal above the noise floor"),
            peakSNRDB: central.peakSNRDB
        )
        if result.minus3dB.value != nil, let wide = smoothedMinus3(spectrum, occupied: central.occupied) {
            let resolution = quadratureSum(accuracy.bandwidth(wide.width, resolutionHz: rbw).standard ?? rbw, wide.resolution / 12.0.squareRoot())
            result.minus3dB = .measured(MeasuredValue(wide.width, uncertainty: quadratureSum(resolution, wide.spread), unit: .hertz))
        }
        if let c = central.centroid {
            let spread = 0.5 * abs((up.centroid ?? c) - (down.centroid ?? c))
            result.centroid = .measured(MeasuredValue(c, uncertainty: quadratureSum(spectrum.binWidth / 12.0.squareRoot(), spread,
                                                                                     accuracy.referenceUncertainty(atHz: c)), unit: .hertz))
        }
        return result
    }

    /// The -3 dB width of the smoothed spectrum, hertz, with its random error
    /// and the smoothing used. Nil when the bins are to be used as they are:
    /// for a signal only a few bins wide, and where a single line, such as
    /// an AM station's carrier, holds a quarter of the power or more. A line
    /// with under a tenth of it, such as the plain carrier some transmitters
    /// send for a moment before their data, is left out.
    func smoothedMinus3(_ s: PowerSpectrum, occupied: Double?) -> (width: Double, spread: Double, resolution: Double)? {
        guard let occupied, s.averages > 0 else { return nil }
        let bins = occupied / s.binWidth, averages = Double(s.averages)
        var signal = zip(s.power, s.noise).map { $0 - $1 }

        // Noise alone lifts the highest of n bins by about this factor.
        let n = log(Double(max(signal.count, 2)))
        let byNoise = 1 + (2 * n / averages).squareRoot() + n / averages
        if let top = signal.indices.max(by: { signal[$0] < signal[$1] }) {
            let total = signal.reduce(0, +)
            let line = max(0, top - 2) ... min(signal.count - 1, top + 2)
            let beside = Array(signal[max(0, top - 12) ..< line.lowerBound]) + Array(signal[(line.upperBound + 1) ..< max(line.upperBound + 1, min(signal.count, top + 13))])
            let level = max(0, beside.isEmpty ? 0 : Statistics.mean(beside))
            let excess: Double = line.reduce(0.0) { $0 + signal[$1] - level }
            let share = excess / max(total, 1e-300)
            if share >= 0.25 { return nil }
            let scatter: Double = 1.1 * byNoise * (level + s.noise[top])
            if share < 0.1, signal[top] + s.noise[top] > scatter {
                for i in line { signal[i] = level }
            }
        }

        /// Mean over `w` bins around each bin, fewer at the ends.
        func smooth(_ x: [Double], _ w: Int) -> [Double] {
            var sums = [0.0]
            sums.reserveCapacity(x.count + 1)
            for v in x { sums.append(sums[sums.count - 1] + v) }
            return x.indices.map { i in
                let a = max(0, i - w / 2), b = min(x.count, i + w / 2 + 1)
                return (sums[b] - sums[a]) / Double(b - a)
            }
        }
        func odd(_ x: Double) -> Int { 2 * Int(x / 2) + 1 }

        var w = odd(bins * smoothing.lowerBound)
        let widest = odd(bins * smoothing.upperBound)
        guard widest >= 5 else { return nil }
        w = max(w, 5)
        var y = smooth(signal, w)
        var peak = 0, error = 0.0
        while true {
            guard let top = y.indices.max(by: { y[$0] < y[$1] }), y[top] > 0 else { return nil }
            peak = top
            error = (1 + s.noise[peak] / y[peak]) / (averages * Double(w)).squareRoot()
            guard error > smoothedError, w < widest else { break }
            w = min(widest, max(w + 2, odd(Double(w) * (error / smoothedError) * (error / smoothedError)) + 2))
            y = smooth(signal, w)
        }

        func width(of y: [Double], at level: Double) -> Double {
            let lo = y.firstIndex { $0 >= level } ?? peak, hi = y.lastIndex { $0 >= level } ?? peak
            let left = lo > 0 ? Double(lo) - (y[lo] - level) / max(y[lo] - y[lo - 1], 1e-300) : Double(lo) - 0.5
            let right = hi < y.count - 1 ? Double(hi) + (y[hi] - level) / max(y[hi] - y[hi + 1], 1e-300) : Double(hi) + 0.5
            return (right - left) * s.binWidth
        }
        // Noise moves the peak, and with it the level, and the spectrum
        // where it crosses that level: there twice as much in proportion.
        let half = y[peak] / 2
        let atEdge = (1 + 2 * s.noise[peak] / y[peak]) / (averages * Double(w)).squareRoot()
        let shift = min(0.9, quadratureSum(error, atEdge))
        // The larger of the two: the edges may be steep on one side of it.
        let value = width(of: y, at: half)
        let byChance = max(abs(width(of: y, at: half * (1 - shift)) - value), abs(width(of: y, at: half * (1 + shift)) - value))
        // Another choice of smoothing would have given another width.
        let smoother = smooth(signal, widest)
        let bySmoothing = abs(width(of: smoother, at: (smoother.max() ?? 0) / 2) - value)
        let spread = quadratureSum(byChance, bySmoothing)
        return (value, spread, Double(w) * s.binWidth)
    }

    struct Raw {
        var minus3: Double?
        var minus26: Double?
        var occupied: Double?
        var centroid: Double?
        var peakSNRDB: Double
    }

    func measureOnce(_ s: PowerSpectrum, noiseScale: Double) -> Raw {
        let signal = zip(s.power, s.noise).map { max($0 - noiseScale * $1, 0) }
        guard let peakIndex = signal.indices.max(by: { signal[$0] < signal[$1] }), signal[peakIndex] > 0 else {
            return Raw(peakSNRDB: -.infinity)
        }
        let peak = signal[peakIndex]
        let peakSNR = 10 * log10(peak / max(noiseScale * s.noise[peakIndex], 1e-300))

        func xdB(_ db: Double) -> Double? {
            let level = peak * pow(10, -db / 10)
            guard let lo = signal.indices.first(where: { signal[$0] >= level }),
                  let hi = signal.indices.last(where: { signal[$0] >= level }) else { return nil }
            // Interpolate each edge with its outer neighbor.
            let left = lo > 0 ? Double(lo) - (signal[lo] - level) / max(signal[lo] - signal[lo - 1], 1e-300) : Double(lo) - 0.5
            let right = hi < signal.count - 1 ? Double(hi) + (signal[hi] - level) / max(signal[hi] - signal[hi + 1], 1e-300) : Double(hi) + 0.5
            return (right - left) * s.binWidth
        }

        // Cumulative power with bins as rectangles of width 1.
        let total = signal.reduce(0, +)
        func fractionPoint(_ f: Double) -> Double {
            let target = f * total
            var acc = 0.0
            for (i, p) in signal.enumerated() {
                if acc + p >= target, p > 0 { return Double(i) - 0.5 + (target - acc) / p }
                acc += p
            }
            return Double(signal.count) - 0.5
        }
        let occupied = (fractionPoint(0.995) - fractionPoint(0.005)) * s.binWidth
        let centroidBin = zip(signal.indices, signal).reduce(0.0) { $0 + Double($1.0) * $1.1 } / total
        return Raw(minus3: xdB(3), minus26: xdB(26), occupied: occupied,
                   centroid: s.frequency(ofBin: centroidBin), peakSNRDB: peakSNR)
    }
}

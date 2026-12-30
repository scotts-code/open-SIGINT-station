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
public struct BandwidthEstimator: Sendable {
    /// Half-width, in bins, over which the analysis window spreads a single
    /// spectral line enough to move a 0.5% power point: about 1.5 bins for
    /// a Hann window (its main lobe is 2 bins either side).
    public var occupiedKernelBins = 1.5
    /// Peak SNR per bin that the 99% width needs, dB.
    public var occupiedMinimumSNRDB = 10.0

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
        if let c = central.centroid {
            let spread = 0.5 * abs((up.centroid ?? c) - (down.centroid ?? c))
            result.centroid = .measured(MeasuredValue(c, uncertainty: quadratureSum(spectrum.binWidth / 12.0.squareRoot(), spread,
                                                                                     accuracy.referenceUncertainty(atHz: c)), unit: .hertz))
        }
        return result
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

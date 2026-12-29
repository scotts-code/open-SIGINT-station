// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// Amplitude statistics of a stretch of IQ: is the background Gaussian
/// (thermal or many small sources) or impulsive (switching supplies,
/// ignition, lightning)?
///
/// - APD / CCDF: share of the time the instantaneous power exceeds a level,
///   in dB relative to the mean power. Gaussian noise follows the Rayleigh
///   line exp(-10^(x/10)); impulsive noise has a long tail above it
///   (ITU-R SM.1753, ITU-R P.372).
/// - Kurtosis of I and Q: 3 for Gaussian noise, more for impulsive.
/// - Vd: 20 log10(rms amplitude / mean amplitude); 1.05 dB for Gaussian noise.
public struct AmplitudeStatistics: Sendable, Equatable {
    /// Levels, dB relative to the mean power, lowest first.
    public var levelsDB: [Double]
    /// Measured share of samples whose power exceeds each level, 0...1.
    public var exceedance: [Double]
    /// Mean power, dB (of the samples' full scale).
    public var meanPowerDB: Double
    /// Peak power over mean power, dB.
    public var peakToAverageDB: Double
    /// Power exceeded 0.01 % of the time, dB over the mean (nil with under 10,000 samples).
    public var level0_01PercentDB: Double?
    /// Kurtosis of I and of Q (3 for Gaussian noise).
    public var kurtosisI: Double
    public var kurtosisQ: Double
    /// Voltage deviation Vd, dB (1.05 for Gaussian noise).
    public var vdDB: Double
    public var sampleCount: Int

    /// Vd of Gaussian noise: 20 log10(2 / sqrt(pi)).
    public static let gaussianVdDB = 20 * log10(2 / Double.pi.squareRoot())

    /// Share of the time Gaussian noise exceeds `levelDB` above its mean power.
    public static func rayleighExceedance(_ levelDB: Double) -> Double { exp(-pow(10, levelDB / 10)) }

    /// Mean of the two kurtoses.
    public var kurtosis: Double { (kurtosisI + kurtosisQ) / 2 }

    /// How the statistics read.
    public enum Verdict: String, Sendable {
        case gaussian, impulsive, notGaussian
        public var name: String {
            switch self {
            case .gaussian: return "Gaussian (thermal-like)"
            case .impulsive: return "Impulsive"
            case .notGaussian: return "Not Gaussian (signal or interference present)"
            }
        }
    }

    /// Impulsive when the kurtosis or Vd is clearly above Gaussian, Gaussian
    /// when both are within sampling scatter, otherwise not Gaussian (a
    /// steady carrier lowers the kurtosis and Vd below Gaussian).
    public var verdict: Verdict {
        let tolerance = max(0.15, 6 * (24 / Double(max(sampleCount, 1))).squareRoot())
        if kurtosis > 3 + tolerance || vdDB > Self.gaussianVdDB + 0.5 { return .impulsive }
        if abs(kurtosis - 3) <= tolerance && abs(vdDB - Self.gaussianVdDB) <= 0.25 { return .gaussian }
        return .notGaussian
    }

    /// - Parameters:
    ///   - samples: interleaved I/Q.
    ///   - levels: levels to report, dB relative to the mean power.
    public init?(samples: [Float], levels: StrideThrough<Double> = stride(from: -30, through: 20, by: 1)) {
        let n = samples.count / 2
        guard n >= 16 else { return nil }
        var power = [Double](repeating: 0, count: n)
        var sumI = 0.0, sumQ = 0.0
        for k in 0 ..< n {
            sumI += Double(samples[2 * k])
            sumQ += Double(samples[2 * k + 1])
        }
        let meanI = sumI / Double(n), meanQ = sumQ / Double(n)
        var m2I = 0.0, m4I = 0.0, m2Q = 0.0, m4Q = 0.0, sumP = 0.0, sumA = 0.0, peak = 0.0
        for k in 0 ..< n {
            let i = Double(samples[2 * k]) - meanI, q = Double(samples[2 * k + 1]) - meanQ
            let i2 = i * i, q2 = q * q
            m2I += i2; m4I += i2 * i2
            m2Q += q2; m4Q += q2 * q2
            let p = i2 + q2
            power[k] = p
            sumP += p
            sumA += p.squareRoot()
            peak = max(peak, p)
        }
        let meanP = sumP / Double(n)
        guard meanP > 0 else { return nil }
        m2I /= Double(n); m4I /= Double(n); m2Q /= Double(n); m4Q /= Double(n)
        kurtosisI = m2I > 0 ? m4I / (m2I * m2I) : 0
        kurtosisQ = m2Q > 0 ? m4Q / (m2Q * m2Q) : 0
        vdDB = 20 * log10(meanP.squareRoot() / max(sumA / Double(n), 1e-30))
        meanPowerDB = 10 * log10(meanP)
        peakToAverageDB = 10 * log10(peak / meanP)
        sampleCount = n

        power.sort()
        func exceeding(_ threshold: Double) -> Double {
            // First index whose power is above the threshold.
            var low = 0, high = n
            while low < high {
                let mid = (low + high) / 2
                if power[mid] > threshold { high = mid } else { low = mid + 1 }
            }
            return Double(n - low) / Double(n)
        }
        levelsDB = Array(levels)
        exceedance = levelsDB.map { exceeding(meanP * pow(10, $0 / 10)) }
        level0_01PercentDB = n >= 10_000 ? 10 * log10(power[n - 1 - n / 10_000] / meanP) : nil
    }
}

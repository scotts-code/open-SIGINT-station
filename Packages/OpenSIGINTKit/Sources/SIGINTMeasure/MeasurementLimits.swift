// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// A minimal, self-contained accuracy model built from a few receiver
/// numbers. Used by tests and as the fallback when no receiver profile is
/// known (R-04: a conservative default).
public struct MeasurementLimits: AccuracyModeling, Equatable {
    public var sampleRate: Double
    /// Reference oscillator accuracy as a +/- bound, parts per million.
    public var referencePPM: Double
    /// Effective number of bits, if known; limits amplitude dynamic range.
    public var effectiveBits: Double?
    /// Known spur frequencies (absolute hertz) and the tolerance around them.
    public var spurs: [Double]
    public var spurToleranceHz: Double

    public init(sampleRate: Double, referencePPM: Double = 1, effectiveBits: Double? = nil,
                spurs: [Double] = [], spurToleranceHz: Double = 100) {
        self.sampleRate = sampleRate
        self.referencePPM = referencePPM
        self.effectiveBits = effectiveBits
        self.spurs = spurs
        self.spurToleranceHz = spurToleranceHz
    }

    public func withSampleRate(_ sampleRate: Double) -> MeasurementLimits {
        var copy = self
        copy.sampleRate = sampleRate
        return copy
    }

    private var samplePeriod: Double { 1 / sampleRate }
    private static func linear(_ db: Double) -> Double { pow(10, db / 10) }

    /// A +/- a bound with no better knowledge is a rectangular distribution,
    /// standard uncertainty a / sqrt(3) (GUM 4.3.7).
    public func referenceUncertainty(atHz frequency: Double) -> Double {
        referencePPM * 1e-6 * abs(frequency) / 3.0.squareRoot()
    }

    /// The sample clock usually comes from the same reference.
    public var relativeClockUncertainty: Double { referencePPM * 1e-6 / 3.0.squareRoot() }

    /// Cramer-Rao bound for a complex tone in complex white noise (Rife and
    /// Boorstyn, IEEE Trans. IT-20(5), 1974):
    /// var(f) = 6 fs^2 / ((2 pi)^2 SNR N (N^2 - 1)), with SNR the per-sample
    /// power ratio. Combined with the reference error.
    public func frequency(atHz frequency: Double, snrDB: Double, samples: Int) -> Assessment {
        guard samples >= 2 else { return .notMeasurable(reason: "fewer than 2 samples") }
        let n = Double(samples)
        let snr = Self.linear(snrDB)
        let crlb = sampleRate / (2 * Double.pi) * (6 / (snr * n * (n * n - 1))).squareRoot()
        return .measurable(standard: quadratureSum(crlb, referenceUncertainty(atHz: frequency)),
                           resolution: sampleRate / n)
    }

    /// Leading-edge timing. Noise of power N0 moves the 50% crossing by
    /// sigma_a / slope, with sigma_a = sqrt(N0 / 2) (the noise component along
    /// the signal) and slope = 0.8 A / t_r for a 10-90% rise time t_r. So
    /// sigma_t = t_r / (0.8 sqrt(2 SNR)) (compare Skolnik, "Introduction to
    /// Radar Systems", 3rd ed., 6.4). An edge spanning two or more samples
    /// is located by interpolation; a faster one only to within a sample,
    /// so a quantization term up to T / sqrt(12) is added in quadrature,
    /// fading out linearly as the edge grows from one to two samples.
    /// An unknown rise time counts as a one-sample edge.
    public func timeOfArrival(snrDB: Double, riseTime: Double?) -> Assessment {
        guard snrDB >= 6 else {
            return .notMeasurable(reason: String(format: "SNR %.1f dB is below the 6 dB needed for edge timing", snrDB))
        }
        let rise = max(riseTime ?? samplePeriod, samplePeriod)
        let noise = rise / (0.8 * (2 * Self.linear(snrDB)).squareRoot())
        let edgeSamples = rise * sampleRate
        let quantization = samplePeriod / 12.0.squareRoot() * min(1, max(0, 2 - edgeSamples))
        return .measurable(standard: quadratureSum(noise, quantization), resolution: samplePeriod)
    }

    /// Two independent edges, plus the clock error scaled by the width.
    public func pulseWidth(_ width: Double, snrDB: Double, riseTime: Double?) -> Assessment {
        let samples = width * sampleRate
        guard samples >= 4 else {
            return .notMeasurable(reason: String(format: "PW below 4 samples at %@", Self.rate(sampleRate)))
        }
        switch timeOfArrival(snrDB: snrDB, riseTime: riseTime) {
        case let .notMeasurable(reason): return .notMeasurable(reason: reason)
        case let .measurable(edge, resolution):
            return .measurable(standard: quadratureSum(2.0.squareRoot() * edge, width * relativeClockUncertainty),
                               resolution: resolution)
        }
    }

    /// Rise time needs the 10% point 3 dB above the noise rms (23 dB SNR,
    /// the same test the pulse extractor applies) and an edge spanning at
    /// least two samples.
    public func riseTime(_ time: Double, snrDB: Double) -> Assessment {
        guard snrDB >= 23 else {
            return .notMeasurable(reason: String(format: "rise time needs 23 dB SNR, have %.1f dB", snrDB))
        }
        guard time * sampleRate >= 2 else {
            return .notMeasurable(reason: String(format: "edge faster than 2 samples at %@", Self.rate(sampleRate)))
        }
        // Each of the 10% and 90% crossings is uncertain by about T / sqrt(12)
        // (interpolation on a sampled edge), so the difference by T / sqrt(6).
        // Treat it as rough: the doc's accuracy table says so too.
        return .measurable(standard: samplePeriod / 6.0.squareRoot(), resolution: samplePeriod)
    }

    /// Each band edge is located to within a resolution bin.
    public func bandwidth(_ bandwidth: Double, resolutionHz: Double) -> Assessment {
        guard resolutionHz > 0 else { return .notMeasurable(reason: "no resolution bandwidth") }
        return .measurable(standard: resolutionHz / 6.0.squareRoot(), resolution: resolutionHz)
    }

    /// Relative power from N samples at the given SNR: the estimate's
    /// relative variance is (2 / SNR + 1 / SNR^2) / N.
    public func amplitude(snrDB: Double, samples: Int) -> Assessment {
        guard samples >= 1 else { return .notMeasurable(reason: "no samples") }
        let snr = Self.linear(snrDB)
        let relative = ((2 / snr + 1 / (snr * snr)) / Double(samples)).squareRoot()
        return .measurable(standard: 10 * log10(1 + relative), resolution: 0.01)
    }

    public func scanPeriod(_ period: Double, scans: Int) -> Assessment {
        guard scans >= 3 else {
            return .notMeasurable(reason: "scan period needs at least three scans, saw \(scans)")
        }
        return .measurable(standard: period * relativeClockUncertainty, resolution: samplePeriod)
    }

    public func isPossibleSpur(atHz frequency: Double) -> Bool {
        spurs.contains { abs($0 - frequency) <= spurToleranceHz }
    }

    static func rate(_ rate: Double) -> String {
        rate >= 1e6 ? String(format: "%g MS/s", rate / 1e6) : String(format: "%g kS/s", rate / 1e3)
    }
}

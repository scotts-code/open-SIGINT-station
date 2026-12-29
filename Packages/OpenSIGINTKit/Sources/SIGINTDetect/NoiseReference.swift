// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTMeasure

/// The noise level around a band, measured before the band was cut out.
///
/// A cut-out is sampled faster than it is wide, so most of its spectrum is
/// the filter's stopband, 100 dB or more below the receiver's noise. A noise
/// floor estimated from the cut-out alone lands there, and everything in the
/// band then looks like a very strong signal.
public struct NoiseReference: Sendable, Equatable {
    /// Noise power density, full-scale power per hertz.
    public var density: Double
    /// Standard uncertainty of the density, dB.
    public var uncertaintyDB: Double

    /// Smallest uncertainty claimed for a noise floor, dB.
    static let minimumUncertaintyDB = 0.3
    /// Fewest bins looked at on each side of the band.
    static let minimumSideBins = 16
    /// Fewest bins inside the band for it to set the level by itself.
    static let minimumBandBins = 8
    /// Frames averaged at most: a long capture is sampled evenly.
    static let maximumFrames = 400

    public init(density: Double, uncertaintyDB: Double) {
        self.density = density
        self.uncertaintyDB = uncertaintyDB
    }

    /// Measures the noise around `band` (hertz from the 0 Hz of `samples`).
    ///
    /// Each bin's level is its median over time, so pulses and passing sweeps
    /// don't count. The noise is the lowest of three lower quartiles over
    /// bins: the band with twice its width on each side; the whole capture plus
    /// 6 dB, for a band inside a wider signal; and the band itself, for a
    /// quiet band between strong neighbors.
    ///
    /// With `surroundings` false only the band itself is used, for samples
    /// that hold nothing real outside it. `recorded` is the part of a wider
    /// spectrum that holds something real, when that isn't all of it: a
    /// region played back has only the filter's stopband beside it. Returns nil when there are too few
    /// samples for a spectrum.
    public init?(samples: [Float], sampleRate: Double, band: ClosedRange<Double>, surroundings: Bool = true,
                 recorded: ClosedRange<Double>? = nil) {
        let count = samples.count / 2
        guard sampleRate > 0 else { return nil }
        var n = SignalAnalyzer.autoFFTSize(sampleRate: sampleRate)
        while n > 64, count < 8 * n { n /= 2 }
        let hop = max(n / 2, (count - n) / Self.maximumFrames)
        guard let s = Spectrogram(samples: samples, sampleRate: sampleRate, fftSize: n, hop: hop) else { return nil }
        var column = [Double](repeating: 0, count: s.frames)
        let levels = (0 ..< n).map { k -> Double in
            for f in 0 ..< s.frames { column[f] = Double(s[f, k]) }
            // The median of an exponential variable is ln 2 times its mean.
            return Statistics.median(column) / log(2)
        }
        func bin(_ hertz: Double) -> Int { min(max(Int((hertz / s.binWidth).rounded()) + n / 2, 0), n - 1) }
        let real = recorded.map { bin($0.lowerBound) ... bin($0.upperBound) } ?? 0 ... (n - 1)
        // The receiver's own filter rolls off at both ends of the capture:
        // no noise to be had there.
        let quarter = Self.quantile(levels[real].sorted(), 0.25)
        let first = real.first { levels[$0] >= 0.25 * quarter } ?? real.lowerBound
        let last = real.last { levels[$0] >= 0.25 * quarter } ?? real.upperBound
        let low = min(max(bin(band.lowerBound), real.lowerBound), real.upperBound)
        let high = min(max(bin(band.upperBound), low), real.upperBound)
        let inside = levels[low ... high].sorted()
        var pool = inside
        if surroundings {
            let side = max(2 * (high - low + 1), Self.minimumSideBins)
            pool = levels[max(min(first, low), low - side) ... min(max(last, high), high + side)].sorted()
        }
        var level = Self.quantile(pool, 0.25)
        if surroundings {
            level = min(level, 4 * quarter)
            if inside.count >= Self.minimumBandBins { level = min(level, Self.quantile(inside, 0.25)) }
        }
        guard level > 0 else { return nil }
        let spread = 10 * log10(Self.quantile(pool, 0.25) / max(Self.quantile(pool, 0.1), 1e-30))
        density = s.noiseDensity(fromBinPower: level)
        uncertaintyDB = max(spread, Self.minimumUncertaintyDB)
    }

    private static func quantile(_ sorted: [Double], _ q: Double) -> Double {
        guard !sorted.isEmpty else { return 0 }
        return sorted[Int((q * Double(sorted.count - 1)).rounded())]
    }
}

// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// FT8 transmit waveform as complex baseband: Gaussian-smoothed 8-FSK
/// (GFSK, BT = 2), 6.25 Hz tone spacing, 0.16 s symbols, with a short
/// raised-cosine ramp at each end. Used to make test signals and for the
/// synthetic generator; open-SIGINT-station never transmits.
public enum FT8Modulator {
    static let bt = 2.0

    /// The frequency pulse: response of the Gaussian filter to one
    /// symbol-long rectangle, with t in symbols centered on the symbol.
    static func pulse(_ t: Double) -> Double {
        let c = Double.pi * (2 / log(2.0)).squareRoot()  // about 5.336
        return 0.5 * (erf(c * bt * (t + 0.5)) - erf(c * bt * (t - 0.5)))
    }

    /// Interleaved complex samples of one transmission whose lowest tone is
    /// at `baseHz` from 0 Hz, starting `startTime` seconds into a buffer
    /// of `duration` seconds.
    public static func waveform(tones: [Int], baseHz: Double, sampleRate: Double, amplitude: Double = 1,
                                startTime: Double = 0, duration: Double? = nil, phase: Double = 0) -> [Float] {
        let symbol = FT8Codec.symbolPeriod
        let length = duration ?? (Double(tones.count) * symbol + startTime)
        let n = Int((length * sampleRate).rounded())
        var out = [Float](repeating: 0, count: 2 * n)
        let first = Int((startTime * sampleRate).rounded())
        let count = Int((Double(tones.count) * symbol * sampleRate).rounded())
        var theta = phase
        let ramp = Int(sampleRate * symbol / 8)
        // Extended tone list: the first and last tones repeated so the
        // smoothing has neighbors at the ends.
        let extended = [tones.first ?? 0] + tones + [tones.last ?? 0]
        for k in 0 ..< count where first + k < n && first + k >= 0 {
            let t = Double(k) / sampleRate / symbol  // in symbols
            let i = Int(t)
            var dev = 0.0
            for j in max(0, i - 1) ... min(tones.count + 1, i + 3) {
                // extended[j] is centered on symbol j - 1.
                dev += Double(extended[j]) * pulse(t - Double(j - 1) - 0.5)
            }
            let f = baseHz + dev * FT8Codec.toneSpacing
            theta += 2 * Double.pi * f / sampleRate
            var a = amplitude
            if k < ramp { a *= 0.5 * (1 - cos(Double.pi * Double(k) / Double(ramp))) }
            if count - 1 - k < ramp { a *= 0.5 * (1 - cos(Double.pi * Double(count - 1 - k) / Double(ramp))) }
            out[2 * (first + k)] = Float(a * cos(theta))
            out[2 * (first + k) + 1] = Float(a * sin(theta))
        }
        return out
    }
}

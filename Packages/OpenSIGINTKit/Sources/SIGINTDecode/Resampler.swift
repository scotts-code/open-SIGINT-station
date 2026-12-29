// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// Complex baseband helpers for decoders: shift a band to 0 Hz and bring
/// it to a lower sample rate.
enum Resampler {
    /// Shifts interleaved IQ down by `shiftHz` and resamples it to
    /// `outputRate`, keeping roughly +/- 0.4 x `outputRate` around 0 Hz.
    /// Large ratios first decimate by an integer factor with a
    /// windowed-sinc lowpass, then a windowed-sinc interpolator reaches the
    /// exact output rate.
    static func baseband(_ iq: [Float], sampleRate: Double, shiftHz: Double, outputRate: Double) -> [Float] {
        let n = iq.count / 2
        var re = [Double](repeating: 0, count: n)
        var im = [Double](repeating: 0, count: n)
        let w = -2 * Double.pi * shiftHz / sampleRate
        for k in 0 ..< n {
            let c = cos(w * Double(k)), s = sin(w * Double(k))
            let x = Double(iq[2 * k]), y = Double(iq[2 * k + 1])
            re[k] = x * c - y * s
            im[k] = x * s + y * c
        }
        var rate = sampleRate
        let ratio = sampleRate / outputRate
        if ratio > 8 {
            let d = Int(ratio / 4)
            (re, im) = decimate(re, im, factor: d)
            rate /= Double(d)
        }
        return interpolate(re, im, inputRate: rate, outputRate: outputRate)
    }

    static func kernel(_ x: Double, cutoff: Double, halfWidth: Double) -> Double {
        // Blackman-windowed sinc; cutoff as a fraction of the input rate.
        guard abs(x) < halfWidth else { return 0 }
        let s = x == 0 ? 2 * cutoff : sin(2 * Double.pi * cutoff * x) / (Double.pi * x)
        let u = (x + halfWidth) / (2 * halfWidth)
        let window = 0.42 - 0.5 * cos(2 * Double.pi * u) + 0.08 * cos(4 * Double.pi * u)
        return s * window
    }

    static func decimate(_ re: [Double], _ im: [Double], factor d: Int) -> ([Double], [Double]) {
        let half = 4 * d
        let cutoff = 0.5 / Double(d) * 0.8
        var taps = [Double](repeating: 0, count: 2 * half + 1)
        for i in 0 ..< taps.count { taps[i] = kernel(Double(i - half), cutoff: cutoff, halfWidth: Double(half + 1)) }
        let count = re.count / d
        var oRe = [Double](repeating: 0, count: count)
        var oIm = [Double](repeating: 0, count: count)
        for k in 0 ..< count {
            let center = k * d
            var a = 0.0, b = 0.0
            let lo = max(0, center - half), hi = min(re.count - 1, center + half)
            if lo <= hi {
                for j in lo ... hi {
                    let t = taps[j - center + half]
                    a += t * re[j]
                    b += t * im[j]
                }
            }
            oRe[k] = a
            oIm[k] = b
        }
        return (oRe, oIm)
    }

    static func interpolate(_ re: [Double], _ im: [Double], inputRate: Double, outputRate: Double) -> [Float] {
        let step = inputRate / outputRate
        let count = Int(Double(re.count) / step)
        // Low-pass at 0.45 of the lower of the two rates.
        let cutoff = 0.45 * min(1, outputRate / inputRate)
        let halfWidth = 8 * max(1, step)
        var out = [Float](repeating: 0, count: 2 * count)
        // The kernel from a table, in steps of 1/512 sample with straight
        // lines between (within 1e-5 of the kernel itself).
        let fine = 512.0
        let table = (0 ... Int(halfWidth * fine) + 2).map { kernel(Double($0) / fine, cutoff: cutoff, halfWidth: halfWidth) }
        for k in 0 ..< count {
            let t = Double(k) * step
            let lo = max(0, Int((t - halfWidth).rounded(.up))), hi = min(re.count - 1, Int((t + halfWidth).rounded(.down)))
            var a = 0.0, b = 0.0
            if lo <= hi {
                for j in lo ... hi {
                    let x = abs(Double(j) - t) * fine
                    let i = Int(x)
                    let h = table[i] + (x - Double(i)) * (table[i + 1] - table[i])
                    a += h * re[j]
                    b += h * im[j]
                }
            }
            out[2 * k] = Float(a)
            out[2 * k + 1] = Float(b)
        }
        return out
    }
}

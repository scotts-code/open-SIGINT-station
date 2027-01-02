// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore

/// A sync pattern found in a frequency-modulated signal at
/// `DStarDecoder.rate`, which D-STAR, P25 and System Fusion share (4800
/// symbols a second, ten samples each).
struct FMSync {
    /// Sample of the middle of the pattern's first bit.
    var sample: Int
    /// Normalized correlation, 0 to 1.
    var quality: Double
    /// Carrier offset and frequency shift of a 1 bit, hertz (negative
    /// when the spectrum is inverted).
    var offsetHz: Double
    var deviationHz: Double

    static let samplesPerSymbol = DStarDecoder.samplesPerBit

    static func match(_ pattern: [UInt8], in x: [Float], at start: Int) -> FMSync? {
        let n = pattern.count
        guard start >= 0, start + (n - 1) * samplesPerSymbol < x.count else { return nil }
        var sum = 0.0, squares = 0.0, ones = 0.0, sumOnes = 0.0
        for i in 0 ..< n {
            let v = Double(x[start + i * samplesPerSymbol])
            sum += v
            squares += v * v
            if pattern[i] == 1 {
                ones += 1
                sumOnes += v
            }
        }
        let count = Double(n), zeros = count - ones
        let variance = squares - sum * sum / count
        guard variance > 0 else { return nil }
        let high = sumOnes / ones, low = (sum - sumOnes) / zeros
        let explained = (high - low) * (high - low) * ones * zeros / count
        return FMSync(sample: start, quality: (explained / variance).squareRoot(), offsetHz: (high + low) / 2, deviationHz: (high - low) / 2)
    }

    /// Shifts by `-shiftHz`, low-pass filters, and takes the phase steps as
    /// hertz.
    static func frequency(_ iq: [Float], shiftHz: Double, cutoffHz: Double) -> [Float] {
        let n = iq.count / 2
        guard n > 1 else { return [] }
        let rate = DStarDecoder.rate
        let half = 24
        let taps: [Float] = (-half ... half).map { i in Float(Resampler.kernel(Double(i), cutoff: cutoffHz / rate, halfWidth: Double(half + 1))) }
        var re = [Float](repeating: 0, count: n + 2 * half), im = re
        let w = -2 * Double.pi * shiftHz / rate
        for k in 0 ..< n {
            let c = Float(cos(w * Double(k))), s = Float(sin(w * Double(k)))
            re[k + half] = iq[2 * k] * c - iq[2 * k + 1] * s
            im[k + half] = iq[2 * k] * s + iq[2 * k + 1] * c
        }
        var steps = [Float](repeating: 0, count: n)
        let hertz = Float(rate / (2 * Double.pi))
        var pr: Float = 0, pi: Float = 0
        for k in 0 ..< n {
            var a: Float = 0, b: Float = 0
            for j in 0 ... 2 * half {
                a += taps[j] * re[k + j]
                b += taps[j] * im[k + j]
            }
            if k > 0 { steps[k] = atan2(b * pr - a * pi, a * pr + b * pi) * hertz }
            (pr, pi) = (a, b)
        }
        return steps
    }
}

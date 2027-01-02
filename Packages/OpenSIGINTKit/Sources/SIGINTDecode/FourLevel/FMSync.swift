// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import CDSPCore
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

    private init(_ m: dsp_fm_match) {
        sample = Int(m.sample)
        quality = m.quality
        offsetHz = (m.high + m.low) / 2
        deviationHz = (m.high - m.low) / 2
    }

    /// How well a pattern (1 for the higher frequency) fits at `start`.
    static func match(_ pattern: [UInt8], in x: [Float], at start: Int) -> FMSync? {
        var found = dsp_fm_match()
        guard dsp_fm_match_at(x, Int32(x.count), pattern, Int32(pattern.count), Int32(samplesPerSymbol), Int32(start), &found) != 0 else { return nil }
        return FMSync(found)
    }

    /// Every place the pattern (or its inverse) fits, best of each cluster.
    static func find(_ pattern: [UInt8], in x: [Float], threshold: Double, deviation: ClosedRange<Double>) -> [FMSync] {
        func search(_ out: inout [dsp_fm_match]) -> Int {
            Int(dsp_fm_find(x, Int32(x.count), pattern, Int32(pattern.count), Int32(samplesPerSymbol), threshold,
                            2 * deviation.lowerBound, 2 * deviation.upperBound, &out, Int32(out.count)))
        }
        var out = [dsp_fm_match](repeating: dsp_fm_match(), count: 256)
        let count = search(&out)
        if count > out.count {
            out = [dsp_fm_match](repeating: dsp_fm_match(), count: count)
            _ = search(&out)
        }
        return out.prefix(count).map { FMSync($0) }
    }

    /// Shifts by `-shiftHz`, low-pass filters, and takes the phase steps as
    /// hertz.
    static func frequency(_ iq: [Float], shiftHz: Double, cutoffHz: Double) -> [Float] {
        let n = iq.count / 2
        guard n > 1 else { return [] }
        let rate = DStarDecoder.rate
        let half = 24
        let taps: [Float] = (-half ... half).map { i in Float(Resampler.kernel(Double(i), cutoff: cutoffHz / rate, halfWidth: Double(half + 1))) }
        var steps = [Float](repeating: 0, count: n)
        dsp_fm_frequency(iq, Int32(n), 2 * Double.pi * shiftHz / rate, taps, Int32(half), Float(rate / (2 * Double.pi)), &steps)
        return steps
    }
}

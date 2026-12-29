// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// Amplitude, instantaneous frequency and phase of a channel, sample by
/// sample: the raw views every frame measurement is made from, and what the
/// Bits window plots under the spectrogram (the inspectrum idea of derived
/// plots, written here from first principles).
///
/// The channel is complex baseband with the signal near 0 Hz, as the
/// inspector's region extraction produces.
public struct SignalTraces: Sendable, Equatable {
    public var sampleRate: Double
    /// |x[n]|, full scale = 1.
    public var amplitude: [Float]
    /// Instantaneous frequency in hertz, from the phase step between
    /// x[n - 1] and x[n] (sample 0 repeats sample 1).
    public var frequency: [Float]
    /// Phase of x[n] in radians (-pi to pi), after removing `offsetHz`.
    public var phase: [Float]
    /// The frequency offset removed from `phase`, hertz.
    public var offsetHz: Double

    public var count: Int { amplitude.count }

    /// - Parameters:
    ///   - samples: interleaved IQ.
    ///   - removingOffsetHz: a carrier offset to take out of the phase, so
    ///     a PSK signal shows its phase steps instead of a steady rotation.
    public init(samples: [Float], sampleRate: Double, removingOffsetHz: Double = 0) {
        let n = samples.count / 2
        self.sampleRate = sampleRate
        offsetHz = removingOffsetHz
        var amplitude = [Float](repeating: 0, count: n)
        var frequency = [Float](repeating: 0, count: n)
        var phase = [Float](repeating: 0, count: n)
        let scale = sampleRate / (2 * Double.pi)
        let step = -2 * Double.pi * removingOffsetHz / sampleRate
        var previousRe = 0.0, previousIm = 0.0
        for i in 0..<n {
            let re = Double(samples[2 * i]), im = Double(samples[2 * i + 1])
            amplitude[i] = Float((re * re + im * im).squareRoot())
            if i > 0 {
                let dRe = re * previousRe + im * previousIm
                let dIm = im * previousRe - re * previousIm
                frequency[i] = Float(atan2(dIm, dRe) * scale)
            }
            var angle = atan2(im, re) + step * Double(i)
            angle -= 2 * Double.pi * (angle / (2 * Double.pi)).rounded()
            phase[i] = Float(angle)
            previousRe = re
            previousIm = im
        }
        if n > 1 { frequency[0] = frequency[1] }
        self.amplitude = amplitude
        self.frequency = frequency
        self.phase = phase
    }

    /// Centered moving average over `width` samples (1 returns the input).
    public static func smooth(_ values: [Float], width: Int) -> [Float] {
        guard width > 1, values.count > 1 else { return values }
        let half = width / 2
        var prefix = [Double](repeating: 0, count: values.count + 1)
        for i in 0..<values.count { prefix[i + 1] = prefix[i] + Double(values[i]) }
        var out = [Float](repeating: 0, count: values.count)
        for i in 0..<values.count {
            let lo = max(0, i - half), hi = min(values.count, i - half + width)
            out[i] = Float((prefix[hi] - prefix[lo]) / Double(hi - lo))
        }
        return out
    }

    /// Minimum and maximum of each of `points` equal slices, for drawing a
    /// long trace as a band without losing short spikes.
    public static func envelope(_ values: [Float], range: Range<Int>? = nil, points: Int) -> (minimum: [Float], maximum: [Float]) {
        let span = range ?? 0..<values.count
        guard points > 0, !span.isEmpty else { return ([], []) }
        let count = min(points, span.count)
        var lows = [Float](repeating: 0, count: count), highs = [Float](repeating: 0, count: count)
        for p in 0..<count {
            let a = span.lowerBound + p * span.count / count
            let b = max(a + 1, span.lowerBound + (p + 1) * span.count / count)
            var lo = Float.greatestFiniteMagnitude, hi = -Float.greatestFiniteMagnitude
            for i in a..<b {
                lo = min(lo, values[i])
                hi = max(hi, values[i])
            }
            lows[p] = lo
            highs[p] = hi
        }
        return (lows, highs)
    }
}

/// A long trace reduced once to a fixed number of min/max columns, so a
/// plot can redraw (on resize or a cursor drag) from a few thousand values
/// instead of every sample.
public struct TraceOverview: Sendable, Equatable {
    public var minimum: [Float]
    public var maximum: [Float]
    /// Samples in the trace it was made from.
    public var sampleCount: Int

    public static let columns = 4_096

    public init(_ values: [Float], columns: Int = TraceOverview.columns) {
        let band = SignalTraces.envelope(values, points: columns)
        minimum = band.minimum
        maximum = band.maximum
        sampleCount = values.count
    }

    /// Phase reduced for drawing: each column holds the circular mean of
    /// its samples' phase, weighted by amplitude (minimum and maximum both),
    /// or NaN where the phase turns so much within the column that no mean
    /// means anything (resultant under `coherence`). A plain min/max band
    /// of wrapped phase fills the whole plot as soon as a column holds more
    /// than a few samples, which showed as a solid block.
    public init(phase: [Float], amplitude: [Float], columns: Int = TraceOverview.columns, coherence: Double = 0.3) {
        let mean = Self.phaseColumns(phase: phase, amplitude: amplitude, range: 0..<min(phase.count, amplitude.count),
                                     points: columns, coherence: coherence)
        minimum = mean
        maximum = mean
        sampleCount = phase.count
    }

    /// Circular mean phase of each of `points` equal slices of `range`
    /// (NaN where incoherent), radians.
    public static func phaseColumns(phase: [Float], amplitude: [Float], range: Range<Int>, points: Int,
                                    coherence: Double = 0.3) -> [Float] {
        let span = range.clamped(to: 0..<min(phase.count, amplitude.count))
        guard points > 0, !span.isEmpty else { return [] }
        let count = min(points, span.count)
        var out = [Float](repeating: .nan, count: count)
        for p in 0..<count {
            let a = span.lowerBound + p * span.count / count
            let b = max(a + 1, span.lowerBound + (p + 1) * span.count / count)
            var re = 0.0, im = 0.0, weight = 0.0
            for i in a..<b {
                let w = Double(amplitude[i])
                re += w * cos(Double(phase[i]))
                im += w * sin(Double(phase[i]))
                weight += w
            }
            guard weight > 0 else { continue }
            if (re * re + im * im).squareRoot() / weight >= coherence { out[p] = Float(atan2(im, re)) }
        }
        return out
    }

    /// The same band at `points` columns (never more than it holds).
    public func reduced(to points: Int) -> (minimum: [Float], maximum: [Float]) {
        let count = min(minimum.count, maximum.count)
        guard points > 0, count > 0 else { return ([], []) }
        guard points < count else { return (minimum, maximum) }
        var lows = [Float](repeating: 0, count: points), highs = [Float](repeating: 0, count: points)
        for p in 0..<points {
            let a = p * count / points
            let b = max(a + 1, (p + 1) * count / points)
            var lo = Float.greatestFiniteMagnitude, hi = -Float.greatestFiniteMagnitude
            for i in a..<b where minimum[i].isFinite && maximum[i].isFinite {
                lo = min(lo, minimum[i])
                hi = max(hi, maximum[i])
            }
            // A column with nothing finite stays NaN (left blank).
            lows[p] = lo <= hi ? lo : .nan
            highs[p] = lo <= hi ? hi : .nan
        }
        return (lows, highs)
    }
}

/// Small statistics helpers on Float arrays.
enum FloatStats {
    static func percentile(_ values: [Float], _ fraction: Double) -> Float {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let index = min(sorted.count - 1, max(0, Int((fraction * Double(sorted.count - 1)).rounded())))
        return sorted[index]
    }

    static func percentile(_ values: [Int], _ fraction: Double) -> Int {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        return sorted[min(sorted.count - 1, max(0, Int((fraction * Double(sorted.count - 1)).rounded())))]
    }

    static func mean(_ values: ArraySlice<Float>) -> Double {
        guard !values.isEmpty else { return 0 }
        var total = 0.0
        for v in values { total += Double(v) }
        return total / Double(values.count)
    }

    static func standardDeviation(_ values: ArraySlice<Float>) -> Double {
        guard values.count > 1 else { return 0 }
        let m = mean(values)
        var total = 0.0
        for v in values { total += (Double(v) - m) * (Double(v) - m) }
        return (total / Double(values.count - 1)).squareRoot()
    }

    /// Two-means clustering on one dimension: the two centers, low first,
    /// and how many values fall nearer each.
    static func twoMeans(_ values: ArraySlice<Float>) -> (low: Double, high: Double, lowCount: Int, highCount: Int) {
        guard !values.isEmpty else { return (0, 0, 0, 0) }
        let array = Array(values)
        var low = Double(percentile(array, 0.1)), high = Double(percentile(array, 0.9))
        var lowCount = 0, highCount = 0
        for _ in 0..<20 {
            let middle = (low + high) / 2
            var sumLow = 0.0, sumHigh = 0.0
            lowCount = 0
            highCount = 0
            for v in array {
                if Double(v) < middle { sumLow += Double(v); lowCount += 1 } else { sumHigh += Double(v); highCount += 1 }
            }
            let newLow = lowCount > 0 ? sumLow / Double(lowCount) : low
            let newHigh = highCount > 0 ? sumHigh / Double(highCount) : high
            if newLow == low && newHigh == high { break }
            low = newLow
            high = newHigh
        }
        return (low, high, lowCount, highCount)
    }
}

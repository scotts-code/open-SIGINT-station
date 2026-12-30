// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// Peak search on a spectrum, the way a spectrum analyzer's Peak Search,
/// Next Peak Left and Next Peak Right keys work: a peak is a local maximum
/// that stands `thresholdDB` above the noise (the spectrum's median) and
/// rises at least `excursionDB` above the dip that separates it from any
/// stronger neighbor, so the ripples on top of one wide signal count as one
/// peak.
///
/// `spectrum` covers `span`, lowest frequency first, in equal bins.
public enum SpectrumPeaks {
    public enum Direction: Sendable { case left, right }

    /// Peaks within `range` (the whole span if nil), lowest frequency first,
    /// each refined between bins with a parabola.
    public static func peaks(in spectrum: [Float], span: ClosedRange<Double>, within range: ClosedRange<Double>? = nil,
                             thresholdDB: Float = 10, excursionDB: Float = 6) -> [Double] {
        peakBins(in: spectrum, span: span, within: range, thresholdDB: thresholdDB, excursionDB: excursionDB)
            .map { refined(spectrum, bin: $0, span: span) }
    }

    /// The strongest peak within `range`.
    public static func highest(in spectrum: [Float], span: ClosedRange<Double>, within range: ClosedRange<Double>? = nil,
                               thresholdDB: Float = 10, excursionDB: Float = 6) -> Double? {
        let bins = peakBins(in: spectrum, span: span, within: range, thresholdDB: thresholdDB, excursionDB: excursionDB)
        guard let best = bins.max(by: { spectrum[$0] < spectrum[$1] }) else { return nil }
        return refined(spectrum, bin: best, span: span)
    }

    /// The nearest peak to the left or right of `frequency` (more than half
    /// a bin away), within `range`.
    public static func next(in spectrum: [Float], span: ClosedRange<Double>, from frequency: Double, direction: Direction,
                            within range: ClosedRange<Double>? = nil, thresholdDB: Float = 10, excursionDB: Float = 6) -> Double? {
        let found = peaks(in: spectrum, span: span, within: range, thresholdDB: thresholdDB, excursionDB: excursionDB)
        let binWidth = (span.upperBound - span.lowerBound) / Double(max(spectrum.count, 1))
        switch direction {
        case .left: return found.last { $0 < frequency - binWidth / 2 }
        case .right: return found.first { $0 > frequency + binWidth / 2 }
        }
    }

    // MARK: Internals

    static func peakBins(in spectrum: [Float], span: ClosedRange<Double>, within range: ClosedRange<Double>?,
                         thresholdDB: Float, excursionDB: Float) -> [Int] {
        let count = spectrum.count
        let width = span.upperBound - span.lowerBound
        guard count >= 3, width > 0 else { return [] }
        let binWidth = width / Double(count)
        let limits = range ?? span
        let low = max(Int(((limits.lowerBound - span.lowerBound) / binWidth).rounded(.down)), 0)
        let high = min(Int(((limits.upperBound - span.lowerBound) / binWidth).rounded(.down)), count - 1)
        guard low <= high, let noise = noiseFloor(spectrum) else { return [] }
        let floor = noise + thresholdDB

        // Local maxima over the threshold (a flat top counts once, at its
        // first bin).
        var candidates: [Int] = []
        for i in low ... high {
            let level = spectrum[i]
            guard level.isFinite, level >= floor else { continue }
            let left = i > 0 ? spectrum[i - 1] : -.infinity
            let right = i < count - 1 ? spectrum[i + 1] : -.infinity
            if level > left && level >= right { candidates.append(i) }
        }
        // Merge neighbors not separated by a dip of `excursionDB` below the
        // weaker one: keep the stronger.
        var merged = true
        while merged && candidates.count > 1 {
            merged = false
            var kept: [Int] = [candidates[0]]
            for next in candidates.dropFirst() {
                let previous = kept[kept.count - 1]
                var dip = spectrum[previous]
                for j in previous ... next where spectrum[j] < dip { dip = spectrum[j] }
                let weaker = min(spectrum[previous], spectrum[next])
                if weaker - dip < excursionDB {
                    if spectrum[next] > spectrum[previous] { kept[kept.count - 1] = next }
                    merged = true
                } else {
                    kept.append(next)
                }
            }
            candidates = kept
        }
        return candidates
    }

    /// The median level: the noise floor when signals cover less than half
    /// the span.
    static func noiseFloor(_ spectrum: [Float]) -> Float? {
        let finite = spectrum.filter(\.isFinite).sorted()
        return finite.isEmpty ? nil : finite[finite.count / 2]
    }

    /// The noise floor for reading levels at a marker, also when one wide
    /// signal (a cellular carrier) covers most of the span and the median is
    /// the signal's own level. The span's middle three quarters, clear of
    /// the receiver filter's slopes, is averaged in short stretches; when the
    /// second quietest is `gapDB` or more under the median, it is the noise.
    /// Not for finding peaks: with a notch or sloping noise it would call the
    /// louder noise a signal.
    public static func quietFloor(_ spectrum: [Float], gapDB: Float = 6) -> Float? {
        guard let median = noiseFloor(spectrum) else { return nil }
        let length = spectrum.count / 128
        // Shorter ones ripple too much to tell quiet from chance.
        guard length >= 8 else { return median }
        var stretches: [Float] = []
        for block in 16 ..< 112 {
            var sum: Float = 0
            for i in block * length ..< (block + 1) * length where spectrum[i].isFinite { sum += Foundation.pow(10, spectrum[i] / 10) }
            if sum > 0 { stretches.append(10 * Foundation.log10(sum / Float(length))) }
        }
        guard stretches.count > 2 else { return median }
        let quiet = stretches.sorted()[1]
        return median - quiet >= gapDB ? quiet : median
    }

    static func refined(_ spectrum: [Float], bin best: Int, span: ClosedRange<Double>) -> Double {
        let count = spectrum.count
        let binWidth = (span.upperBound - span.lowerBound) / Double(count)
        var offset = 0.0
        if best > 0, best < count - 1 {
            let a = Double(spectrum[best - 1]), b = Double(spectrum[best]), c = Double(spectrum[best + 1])
            let denominator = a - 2 * b + c
            if denominator < 0 { offset = min(max(0.5 * (a - c) / denominator, -0.5), 0.5) }
        }
        return span.lowerBound + (Double(best) + 0.5 + offset) * binWidth
    }
}

/// The levels of one signal, or of a band, read off a spectrum.
///
/// The spectrum is in dBFS per bin with coherent-gain scaling (a full-scale
/// tone on a bin centre reads 0 dBFS), so a tone's energy spreads over the
/// window's main lobe and the bins add up to its power times the window's
/// equivalent noise bandwidth in bins: band power = sum of bins / ENBW.
public struct SpectrumLevels: Equatable, Sendable {
    /// Where the strongest bin is, refined between bins, in Hz.
    public var peakHz: Double
    /// The strongest bin, in dBFS.
    public var peakDB: Double
    /// The mean bin level (averaged in power), in dBFS per bin: the height
    /// of the trace across the band.
    public var averageDB: Double
    /// Total power in the band (channel power), noise included, in dBFS.
    public var bandPowerDB: Double
    /// The band the levels were taken over, in Hz.
    public var lowerHz: Double
    public var upperHz: Double
    /// The spectrum's noise floor (its median), in dBFS per bin.
    public var noiseDB: Double

    public var widthHz: Double { upperHz - lowerHz }

    /// Levels over a band, e.g. between two markers. `noise` is the
    /// spectrum's median unless given.
    public static func band(_ range: ClosedRange<Double>, in spectrum: [Float], span: ClosedRange<Double>,
                            enbwBins: Double, noise given: Float? = nil) -> SpectrumLevels? {
        let count = spectrum.count
        let width = span.upperBound - span.lowerBound
        guard count >= 3, width > 0, enbwBins > 0, let noise = given ?? SpectrumPeaks.noiseFloor(spectrum) else { return nil }
        let binWidth = width / Double(count)
        let a = max(Int(((range.lowerBound - span.lowerBound) / binWidth).rounded(.down)), 0)
        let b = min(Int(((range.upperBound - span.lowerBound) / binWidth).rounded(.down)), count - 1)
        guard a <= b else { return nil }
        return levels(spectrum, from: a, to: b, span: span, enbwBins: enbwBins, noise: noise)
    }

    /// Levels of the signal at `frequency`: its strongest bin within
    /// `tolerance` Hz, and the bins either side of it while they stay
    /// `edgeDB` over the noise floor (the signal's occupied band, as the
    /// spectrum shows it). Nil when nothing there stands `edgeDB` over the
    /// noise: the spectrum's median, or `noise` when given.
    public static func signal(near frequency: Double, tolerance: Double, in spectrum: [Float], span: ClosedRange<Double>,
                              enbwBins: Double, edgeDB: Float = 6, noise given: Float? = nil) -> SpectrumLevels? {
        let count = spectrum.count
        let width = span.upperBound - span.lowerBound
        guard count >= 3, width > 0, enbwBins > 0, let noise = given ?? SpectrumPeaks.noiseFloor(spectrum) else { return nil }
        let binWidth = width / Double(count)
        func bin(_ f: Double) -> Int { Int(((f - span.lowerBound) / binWidth).rounded(.down)) }
        let low = max(bin(frequency - max(tolerance, 0)), 0)
        let high = min(bin(frequency + max(tolerance, 0)), count - 1)
        guard low <= high else { return nil }
        var peak = low
        for i in low ... high where spectrum[i] > spectrum[peak] { peak = i }
        let edge = noise + edgeDB
        guard spectrum[peak].isFinite, spectrum[peak] >= edge else { return nil }
        var a = peak, b = peak
        while a > 0, spectrum[a - 1] >= edge { a -= 1 }
        while b < count - 1, spectrum[b + 1] >= edge { b += 1 }
        return levels(spectrum, from: a, to: b, span: span, enbwBins: enbwBins, noise: noise)
    }

    private static func levels(_ spectrum: [Float], from a: Int, to b: Int, span: ClosedRange<Double>,
                               enbwBins: Double, noise: Float) -> SpectrumLevels? {
        let binWidth = (span.upperBound - span.lowerBound) / Double(spectrum.count)
        var sum = 0.0
        var peak = a
        for i in a ... b where spectrum[i].isFinite {
            sum += Foundation.pow(10, Double(spectrum[i]) / 10)
            if spectrum[i] > spectrum[peak] || !spectrum[peak].isFinite { peak = i }
        }
        guard sum > 0 else { return nil }
        let bins = Double(b - a + 1)
        return SpectrumLevels(peakHz: SpectrumPeaks.refined(spectrum, bin: peak, span: span),
                              peakDB: Double(spectrum[peak]),
                              averageDB: 10 * Foundation.log10(sum / bins),
                              bandPowerDB: 10 * Foundation.log10(sum / enbwBins),
                              lowerHz: span.lowerBound + Double(a) * binWidth,
                              upperHz: span.lowerBound + Double(b + 1) * binWidth,
                              noiseDB: Double(noise))
    }
}

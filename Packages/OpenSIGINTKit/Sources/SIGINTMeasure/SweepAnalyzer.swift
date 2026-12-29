// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// One point of a time-frequency ridge: the strongest frequency at a time.
public struct RidgePoint: Sendable, Equatable {
    public var time: Double
    public var frequency: Double
    /// Linear power above the noise, used as a fit weight.
    public var weight: Double

    public init(time: Double, frequency: Double, weight: Double) {
        self.time = time
        self.frequency = frequency
        self.weight = weight
    }
}

public enum SweepShape: String, Sendable, Codable, Equatable {
    /// Every sweep in the same direction (up or down) then a fly-back.
    case sawtooth
    /// Alternating up and down sweeps.
    case triangle
    /// A single sweep seen.
    case single
}

/// Measurements of a swept (linear FM) emitter, such as an FMCW or chirp
/// sounder, an over-the-horizon radar or an ionosonde.
public struct SweepAnalysis: Sendable, Codable, Equatable {
    public var shape: SweepShape
    /// Sweep rate, Hz/s (negative for a down-sweep). For a triangle, the
    /// magnitude.
    public var rate: Parameter
    /// Lowest and highest frequency seen in a sweep, and their difference.
    /// atLeast / atMost bounds when a sweep runs past the analysis band.
    public var start: Parameter
    public var stop: Parameter
    public var span: Parameter
    /// Time from one sweep's start to the next, seconds, and its inverse.
    public var repetitionInterval: Parameter
    public var repetitionFrequency: Parameter
    public var sweeps: Int
    public var explanation: String
}

/// Measures sweeps from time-frequency ridges, one ridge per sweep.
///
/// Each sweep's rate is a weighted least-squares line through its ridge.
/// Sweeps are timed by the moment each one crosses a common reference
/// frequency (the middle of the overlapping range), which does not depend on
/// where the band edges cut them; the repetition interval is the slope of a
/// line through those times against sweep number.
public struct SweepAnalyzer: Sendable {
    /// Ridges with fewer points than this are ignored.
    public var minimumPoints = 4
    /// A step between neighboring ridge points larger than this many
    /// frequency bins starts a new piece (a fly-back, or another signal).
    public var jumpBins = 4.0
    /// Points dropped from each end of a sweep before fitting its rate:
    /// a detection frame that straddles the start or end of a sweep holds
    /// only part of it, so its peak is pulled towards the middle.
    public var trimPoints = 2

    public init() {}

    /// `band` is the analyzed frequency range; `observation` the analyzed
    /// time. A sweep that reaches either edge is cut, so its extent is a bound.
    public func analyze(ridges: [[RidgePoint]], band: ClosedRange<Double>, observation: ClosedRange<Double>,
                        frequencyResolution: Double, timeResolution: Double,
                        accuracy: some AccuracyModeling) -> SweepAnalysis {
        let jump = jumpBins * frequencyResolution
        let pieces = ridges.flatMap { Self.segments(of: $0, jump: jump, minimumPoints: minimumPoints) }
        let joined = Self.joinCollinear(pieces, frequencyResolution: frequencyResolution, timeResolution: timeResolution)
        let fits = joined.filter { $0.count >= minimumPoints }.compactMap { ridge -> (fit: LineFit, ridge: [RidgePoint])? in
            guard let fit = Self.robustFit(ridge, trim: trimPoints) else { return nil }
            return fit.slope == 0 ? nil : (fit, ridge)
        }.sorted { $0.ridge[0].time < $1.ridge[0].time }
        var result = SweepAnalysis(shape: .single, rate: .notMeasured(reason: "no sweep with enough points"),
                                   start: .notMeasured(reason: "no sweep"), stop: .notMeasured(reason: "no sweep"),
                                   span: .notMeasured(reason: "no sweep"),
                                   repetitionInterval: .notMeasured(reason: "needs at least two sweeps"),
                                   repetitionFrequency: .notMeasured(reason: "needs at least two sweeps"),
                                   sweeps: fits.count, explanation: "")
        guard !fits.isEmpty else {
            result.explanation = "No ridge long enough to fit a sweep."
            return result
        }
        let up = fits.filter { $0.fit.slope > 0 }.count
        let signs = fits.map { $0.fit.slope > 0 }
        let alternating = fits.count >= 2 && zip(signs.dropFirst(), signs).allSatisfy { $0 != $1 }
        result.shape = fits.count == 1 ? .single : (alternating ? .triangle : .sawtooth)

        // Rate: inverse-variance mean of the per-sweep slopes (magnitudes for
        // a triangle), plus the clock and reference terms: a rate is a
        // frequency per time, so both scale it.
        let slopes = fits.map { result.shape == .triangle ? abs($0.fit.slope) : $0.fit.slope }
        let ses = fits.map { max($0.fit.slopeStandardError, 1e-12) }
        let w = ses.map { 1 / ($0 * $0) }
        let rate = zip(slopes, w).reduce(0) { $0 + $1.0 * $1.1 } / w.reduce(0, +)
        let statistical = (1 / w.reduce(0, +)).squareRoot()
        let scatter = slopes.count > 2 ? PRIAnalyzer.standardDeviation(slopes) / Double(slopes.count).squareRoot() : 0
        let relative = 2.0.squareRoot() * accuracy.relativeClockUncertainty
        result.rate = .measured(MeasuredValue(rate, uncertainty: quadratureSum(max(statistical, scatter), abs(rate) * relative), unit: .hertzPerSecond))

        // Extent: lowest and highest fitted frequency over all sweeps.
        let edgeTolerance = 2 * frequencyResolution
        var lows: [Double] = [], highs: [Double] = []
        for (fit, ridge) in fits {
            let f0 = fit.intercept + fit.slope * ridge.first!.time
            let f1 = fit.intercept + fit.slope * ridge.last!.time
            lows.append(min(f0, f1))
            highs.append(max(f0, f1))
        }
        let low = lows.reduce(0, +) / Double(lows.count)
        let high = highs.reduce(0, +) / Double(highs.count)
        let lowCut = low - band.lowerBound <= edgeTolerance
        let highCut = band.upperBound - high <= edgeTolerance
        let fu = quadratureSum(frequencyResolution / 12.0.squareRoot(), abs(rate) * timeResolution / 12.0.squareRoot())
        result.start = .measured(MeasuredValue(low, uncertainty: quadratureSum(fu, accuracy.referenceUncertainty(atHz: low)), unit: .hertz, bound: lowCut ? .atMost : .estimate))
        result.stop = .measured(MeasuredValue(high, uncertainty: quadratureSum(fu, accuracy.referenceUncertainty(atHz: high)), unit: .hertz, bound: highCut ? .atLeast : .estimate))
        result.span = .measured(MeasuredValue(high - low, uncertainty: 2.0.squareRoot() * fu, unit: .hertz, bound: lowCut || highCut ? .atLeast : .estimate))

        // Repetition: crossing times of a reference frequency, same direction only.
        let direction = up >= fits.count - up
        let sameWay = fits.filter { ($0.fit.slope > 0) == direction }
        let reference = 0.5 * (lows.max()! + highs.min()!)
        let crossings = sameWay.map { ($0.fit.intercept, $0.fit.slope) }.map { (reference - $0.0) / $0.1 }.sorted()
        if crossings.count >= 2 {
            let gaps = zip(crossings.dropFirst(), crossings).map { $0 - $1 }
            let base = gaps.min()!
            // Number the sweeps, allowing for missed ones.
            var index = [0.0]
            for g in gaps { index.append(index.last! + max(1, (g / base).rounded())) }
            let fit = LineFit(x: index, y: crossings)
            let crossingU = timeResolution / 12.0.squareRoot() + frequencyResolution / abs(rate) / 12.0.squareRoot()
            let theory = crossingU * (12 / (Double(index.count) * (Double(index.count * index.count) - 1))).squareRoot()
            let u = quadratureSum(max(theory, fit.slopeStandardError), fit.slope * accuracy.relativeClockUncertainty)
            result.repetitionInterval = .measured(MeasuredValue(fit.slope, uncertainty: u, unit: .seconds))
            result.repetitionFrequency = .measured(MeasuredValue(1 / fit.slope, uncertainty: u / (fit.slope * fit.slope), unit: .hertz))
        }
        result.explanation = String(format: "%d %@ sweep%@ at %.4g kHz/s over %.4g kHz.", fits.count, result.shape.rawValue,
                                    fits.count == 1 ? "" : "s", rate / 1e3, (high - low) / 1e3)
        return result
    }

    // MARK: Ridge pieces

    /// Splits a ridge into straight pieces: at a jump in frequency larger
    /// than `jump` (or larger than four times the typical step, for a fast
    /// sweep), at a gap in time of more than three typical steps, and where
    /// the direction of travel reverses (the turning point of a triangle).
    /// Direction is the sign of the median step over five points, and a
    /// run of fewer than three points in one direction is not a turn.
    public static func segments(of ridge: [RidgePoint], jump: Double, minimumPoints: Int) -> [[RidgePoint]] {
        guard ridge.count >= 3 else { return ridge.isEmpty ? [] : [ridge] }
        let steps = zip(ridge.dropFirst(), ridge).map { $0.frequency - $1.frequency }
        let dts = zip(ridge.dropFirst(), ridge).map { $0.time - $1.time }
        let typicalDT = Statistics.median(dts)
        let typicalStep = Statistics.median(steps.map(abs))
        let jumpLimit = max(jump, 4 * typicalStep)
        // Break first at jumps and gaps.
        var pieces: [[RidgePoint]] = [[ridge[0]]]
        for i in 0 ..< steps.count {
            if abs(steps[i]) > jumpLimit || dts[i] > 3 * typicalDT {
                pieces.append([])
            }
            pieces[pieces.count - 1].append(ridge[i + 1])
        }
        // Then at turning points.
        var out: [[RidgePoint]] = []
        for piece in pieces {
            guard piece.count >= 2 * minimumPoints else {
                out.append(piece)
                continue
            }
            let d = zip(piece.dropFirst(), piece).map { $0.frequency - $1.frequency }
            var sign = [Int](repeating: 0, count: d.count)
            for i in d.indices {
                let window = Array(d[max(0, i - 2) ... min(d.count - 1, i + 2)])
                let m = Statistics.median(window)
                sign[i] = m > 0 ? 1 : (m < 0 ? -1 : 0)
            }
            // Runs of one direction; short runs and zeros join the run before.
            var runs: [(sign: Int, start: Int, end: Int)] = []
            for i in sign.indices {
                if let last = runs.last, sign[i] == last.sign || sign[i] == 0 {
                    runs[runs.count - 1].end = i
                } else {
                    runs.append((sign[i], i, i))
                }
            }
            var merged: [(sign: Int, start: Int, end: Int)] = []
            for r in runs {
                if let last = merged.last, r.end - r.start + 1 < 3 || last.sign == r.sign {
                    merged[merged.count - 1].end = r.end
                } else if merged.isEmpty || r.end - r.start + 1 >= 3 {
                    merged.append(r)
                }
            }
            // Step i joins points i and i + 1; the turning point belongs to both legs.
            for r in merged { out.append(Array(piece[r.start ... (r.end + 1)])) }
        }
        return out.filter { !$0.isEmpty }
    }

    /// Joins pieces of one sweep that something cut apart (a carrier it
    /// crossed, a fade): the later piece must start within a short gap of
    /// the earlier one's end, run the same way at a rate within 20%, and lie
    /// on the earlier piece's line to within three bins.
    public static func joinCollinear(_ pieces: [[RidgePoint]], frequencyResolution: Double,
                                     timeResolution: Double) -> [[RidgePoint]] {
        let sorted = pieces.filter { $0.count >= 2 }.sorted { $0[0].time < $1[0].time }
        var chains: [[RidgePoint]] = []
        var fits: [LineFit] = []
        for piece in sorted {
            let fit = LineFit(x: piece.map(\.time), y: piece.map(\.frequency))
            var joined = false
            for c in chains.indices {
                let last = chains[c].last!, first = piece[0]
                let gap = first.time - last.time
                let chainSpan = last.time - chains[c][0].time
                guard gap > 0, gap <= max(8 * timeResolution, 0.25 * chainSpan) else { continue }
                let rate = fits[c].slope
                guard rate != 0, (rate > 0) == (fit.slope > 0), abs(fit.slope - rate) <= 0.2 * abs(rate) || piece.count < 4 else { continue }
                let predicted = fits[c].intercept + rate * first.time
                guard abs(predicted - first.frequency) <= 3 * frequencyResolution + abs(rate) * timeResolution else { continue }
                chains[c] += piece
                fits[c] = LineFit(x: chains[c].map(\.time), y: chains[c].map(\.frequency))
                joined = true
                break
            }
            if !joined {
                chains.append(piece)
                fits.append(fit)
            }
        }
        return chains
    }

    /// Weighted line fit with the end points trimmed and outliers (beyond
    /// four robust standard deviations of the residuals, from the median
    /// absolute deviation) rejected, refitting up to three times.
    public static func robustFit(_ ridge: [RidgePoint], trim: Int) -> LineFit? {
        var points = ridge
        if points.count >= 2 * trim + 6 { points = Array(points[trim ..< (points.count - trim)]) }
        guard points.count >= 3 else { return nil }
        var fit = LineFit(x: points.map(\.time), y: points.map(\.frequency), weights: points.map(\.weight))
        for _ in 0 ..< 3 {
            let residuals = points.map { $0.frequency - (fit.intercept + fit.slope * $0.time) }
            let mad = 1.4826 * Statistics.median(residuals.map(abs))
            guard mad > 0 else { break }
            let kept = zip(points, residuals).filter { abs($0.1) <= 4 * mad }.map(\.0)
            if kept.count == points.count || kept.count < 3 { break }
            points = kept
            fit = LineFit(x: points.map(\.time), y: points.map(\.frequency), weights: points.map(\.weight))
        }
        return fit
    }
}

// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// The shape of a pulse train's repetition interval over time.
public enum PRIPattern: String, Sendable, Codable, Equatable {
    /// One PRI, within the timing noise.
    case constant
    /// Random variation about a mean; reported as a jitter fraction.
    case jitter
    /// A short repeating sequence of PRIs, changing every pulse (stagger
    /// "levels" or "positions", repeating every frame).
    case stagger
    /// Several PRIs, each held for a group of pulses (dwell-and-switch).
    case dwellSwitch
    /// A PRI that changes steadily from pulse to pulse.
    case sliding
    /// Too irregular to be a radar pulse train: bursts or several emitters
    /// that were not separated.
    case irregular
}

/// One dwell of a dwell-and-switch pulse train.
public struct PRIDwell: Sendable, Codable, Equatable {
    public var pri: MeasuredValue
    /// Pulses in the dwell (intervals + 1).
    public var pulses: Int
    /// TOA of the dwell's first pulse, seconds.
    public var start: Double
}

/// The result of PRI analysis of one emitter's pulses.
public struct PRIAnalysis: Sendable, Codable, Equatable {
    public var pattern: PRIPattern
    public var pulseCount: Int
    /// Intervals longer than about twice their neighbors but at most
    /// `PRIAnalyzer.silenceLimit` PRIs, counted as missed pulses
    /// (round(interval / local PRI) - 1 each).
    public var missedPulses: Int
    /// Longer gaps: times the emitter was not seen, such as between the
    /// main-beam hits of a scanning radar.
    public var silences: Int
    /// Pulses set aside as off the PRI grid (constant PRI only).
    public var outliers: Int
    /// Mean PRI over the train (for stagger, the frame period divided by the
    /// number of positions).
    public var meanPRI: Parameter
    public var meanPRF: Parameter
    /// Jitter as a percentage of the mean PRI: sqrt(3) times the relative
    /// standard deviation, which is the +/- half-range for uniform jitter.
    public var jitterPercent: Parameter
    /// Stagger positions in the order seen, one frame.
    public var staggerLevels: [MeasuredValue]
    public var framePeriod: Parameter
    public var dwells: [PRIDwell]
    /// Change of PRI per pulse for a sliding PRI, seconds per pulse.
    public var slideRate: Parameter
    /// Duty cycle: mean pulse width over mean PRI (filled in by the caller,
    /// which knows the pulse widths).
    public var dutyCycle: Parameter
    /// A plain-language account of how the pattern was decided.
    public var explanation: String
}

/// Classifies and measures the PRI of a single emitter's pulse train.
///
/// The pulses should already be sorted into emitters (see `PulseGrouper`);
/// interleaved trains look `irregular` here.
///
/// Method, in order (each step only runs if the earlier ones fail):
/// 1. Intervals much longer than their neighbors are gaps (missed pulses)
///    and are left out of the pattern search.
/// 2. Constant: a weighted line through the TOAs, numbered on the PRI grid,
///    leaves at most 5% of pulses beyond 5 sigma and the rest scattered like
///    timing noise.
/// 3. Dwell-and-switch: the sequence splits into blocks of at least
///    `minimumDwell` near-equal intervals with different PRIs.
/// 4. Stagger: the smallest period k with interval[i] = interval[i + k]
///    for at least 90% of pairs, over at least two frames.
/// 5. Dwell-and-switch again, for a train with many pulses missing: most
///    intervals are one to four times one of a few PRIs, and neighbors
///    keep the same one.
/// 6. Constant again, if three in four intervals agree within their timing
///    noise (the rest belong to pulses that landed on another radar's).
/// 7. Sliding: a straight-line trend in the intervals.
/// 8. Otherwise jitter, or irregular if the jitter exceeds `irregularLimit`
///    or the pulses only come in short runs (`minimumJitterRun`).
/// The tolerance is 4 standard deviations of an interval's timing noise
/// plus `relativeFloor` of the median interval.
public struct PRIAnalyzer: Sendable {
    public var gapFactor: Double = 1.8
    public var minimumDwell: Int = 4
    public var maximumStaggerPositions: Int = 16
    public var irregularLimit: Double = 0.3
    public var relativeFloor: Double = 0.002
    /// Gaps longer than this many PRIs are silences, not missed pulses.
    public var silenceLimit: Int = 10

    /// Fewest pulses in a row, typically, for a jittered PRI. A few spikes in
    /// a row at loosely similar spacing (a switching power supply, or chance
    /// in dense noise) repeated at random times add up to any number of
    /// pulses, but a jittered radar keeps going for as long as it is heard.
    public var minimumJitterRun: Int = 12

    public init() {}

    /// Analyzes TOAs with one timing model for every pulse. `snrDB` and
    /// `riseTime` describe the pulses (medians).
    public func analyze(toas: [Double], snrDB: Double, riseTime: Double?,
                        accuracy: some AccuracyModeling) -> PRIAnalysis {
        analyze(toas: toas, toaUncertainties: nil, snrDB: snrDB, riseTime: riseTime, accuracy: accuracy)
    }

    /// Analyzes TOAs with a standard uncertainty for each pulse (for example
    /// from its own SNR, which varies through a scanning beam). Each
    /// interval's tolerance then follows its own two pulses, and the PRI fit
    /// weights each pulse by 1 / sigma^2. `snrDB` and `riseTime` are used
    /// when `toaUncertainties` is nil.
    public func analyze(toas unsortedTOAs: [Double], toaUncertainties: [Double]?, snrDB: Double, riseTime: Double?,
                        accuracy: some AccuracyModeling) -> PRIAnalysis {
        let order = unsortedTOAs.indices.sorted { unsortedTOAs[$0] < unsortedTOAs[$1] }
        let toas = order.map { unsortedTOAs[$0] }
        var result = PRIAnalysis(pattern: .irregular, pulseCount: toas.count, missedPulses: 0, silences: 0, outliers: 0,
                                 meanPRI: .notMeasured(reason: ""), meanPRF: .notMeasured(reason: ""),
                                 jitterPercent: .notMeasured(reason: "not a jittered train"), staggerLevels: [],
                                 framePeriod: .notMeasured(reason: "not a staggered train"), dwells: [],
                                 slideRate: .notMeasured(reason: "not a sliding PRI"),
                                 dutyCycle: .notMeasured(reason: "no pulse widths"), explanation: "")
        guard toas.count >= 3 else {
            let reason = "PRI analysis needs at least 3 pulses, have \(toas.count)"
            result.meanPRI = .notMeasured(reason: reason)
            result.meanPRF = .notMeasured(reason: reason)
            result.explanation = reason
            return result
        }
        let sigmas: [Double]
        if let given = toaUncertainties, given.count == toas.count {
            sigmas = order.map { given[$0] }
        } else {
            switch accuracy.timeOfArrival(snrDB: snrDB, riseTime: riseTime) {
            case let .measurable(standard, _): sigmas = [Double](repeating: standard, count: toas.count)
            case let .notMeasurable(reason):
                result.meanPRI = .notMeasured(reason: reason)
                result.meanPRF = .notMeasured(reason: reason)
                result.explanation = reason
                return result
            }
        }
        let edge = Self.median(sigmas)
        let sigmaInterval = 2.0.squareRoot() * edge
        let intervals = zip(toas.dropFirst(), toas).map { $0 - $1 }
        let median = Self.median(intervals)
        let tolerance = 4 * sigmaInterval + relativeFloor * median

        // 1. Gaps: longer than gapFactor times the median of up to six
        //    neighboring intervals (so a slower dwell is not a gap).
        var isGap = [Bool](repeating: false, count: intervals.count)
        var missed = 0, silences = 0
        for i in intervals.indices {
            let lo = max(0, i - 3), hi = min(intervals.count - 1, i + 3)
            let neighbors = (lo ... hi).filter { $0 != i }.map { intervals[$0] }
            guard !neighbors.isEmpty else { continue }
            let local = Self.median(neighbors)
            if intervals[i] > gapFactor * local {
                isGap[i] = true
                let skipped = max(0, Int((intervals[i] / local).rounded()) - 1)
                if skipped > silenceLimit { silences += 1 } else { missed += skipped }
            }
        }
        result.missedPulses = missed
        result.silences = silences
        // Runs of consecutive non-gap intervals.
        var runs: [[Double]] = [[]]
        for i in intervals.indices {
            if isGap[i] {
                if !runs[runs.count - 1].isEmpty { runs.append([]) }
            } else {
                runs[runs.count - 1].append(intervals[i])
            }
        }
        runs.removeAll { $0.isEmpty }
        var valid = runs.flatMap { $0 }
        guard valid.count >= 2 else {
            result.meanPRI = .notMeasured(reason: "too many missed pulses to find a PRI")
            result.meanPRF = result.meanPRI
            result.explanation = "Only \(valid.count) usable intervals after removing gaps."
            return result
        }
        let validMedian = Self.median(valid)
        let clock = accuracy.relativeClockUncertainty

        // 2. Constant, allowing a few outliers: weak pulses split by noise,
        // whose leading edge is not the true one.
        if let constant = constantFit(toas: toas, sigmas: sigmas, intervals: intervals, isGap: isGap,
                                      validMedian: validMedian) {
            let u = quadratureSum(max(constant.theory, constant.fit.slopeStandardError), clock * constant.fit.slope)
            setPRI(&result, constant.fit.slope, u)
            result.pattern = .constant
            result.outliers = constant.outliers
            result.explanation = String(format: "%d pulses on a %.6g us grid within 5 sigma of their timing noise%@: constant PRI.",
                                        toas.count - constant.outliers, constant.fit.slope * 1e6,
                                        constant.outliers > 0 ? String(format: " (%d outliers set aside)", constant.outliers) : "")
            return result
        }

        // 3. Dwell-and-switch.
        if let dwells = dwellBlocks(intervals: intervals, isGap: isGap, toas: toas, tolerance: tolerance,
                                    edge: edge, clock: clock) {
            result.pattern = .dwellSwitch
            result.dwells = dwells
            let total = dwells.reduce(0.0) { $0 + $1.pri.value * Double($1.pulses - 1) }
            let count = dwells.reduce(0) { $0 + $1.pulses - 1 }
            let mean = total / Double(count)
            setPRI(&result, mean, quadratureSum(Self.standardDeviation(valid) / Double(valid.count).squareRoot(), clock * mean))
            let distinct = Self.distinctLevels(dwells.map(\.pri.value), tolerance: tolerance)
            result.explanation = "\(dwells.count) dwells of at least \(minimumDwell) pulses on \(distinct.count) PRIs: dwell-and-switch."
            return result
        }

        // 4. Stagger, from the longest run.
        let longest = runs.max { $0.count < $1.count }!
        if let k = staggerPeriod(runs: runs, tolerance: tolerance), longest.count >= 2 * k {
            var levels: [MeasuredValue] = []
            for p in 0 ..< k {
                // An extra or missed pulse inside the run shifts the positions
                // after it, so keep only the values near the position's
                // median (4 robust standard deviations, at least 4 timing
                // tolerances) before averaging.
                let all = stride(from: p, to: longest.count, by: k).map { longest[$0] }
                let med = Self.median(all)
                let spread = max(1.4826 * Self.median(all.map { abs($0 - med) }), tolerance)
                let near = all.filter { abs($0 - med) <= 4 * spread }
                let values = near.isEmpty ? all : near
                let mean = values.reduce(0, +) / Double(values.count)
                let empirical = values.count > 1 ? Self.standardDeviation(values) / Double(values.count).squareRoot() : 0
                let theory = sigmaInterval / Double(values.count).squareRoot()
                levels.append(MeasuredValue(mean, uncertainty: quadratureSum(max(theory, empirical), clock * mean), unit: .seconds))
            }
            let frame = levels.reduce(0) { $0 + $1.value }
            let frameU = quadratureSum(levels.map(\.standardUncertainty))
            result.pattern = .stagger
            result.staggerLevels = levels
            result.framePeriod = .measured(MeasuredValue(frame, uncertainty: frameU, unit: .seconds))
            setPRI(&result, frame / Double(k), frameU / Double(k))
            let distinct = Self.distinctLevels(levels.map(\.value), tolerance: tolerance)
            result.explanation = "Intervals repeat every \(k) pulses with \(distinct.count) distinct values: \(k)-position stagger."
            return result
        }

        // 5. Dwell-and-switch with many pulses missing or broken.
        if let levels = switchedLevels(intervals: intervals, tolerance: tolerance) {
            result.pattern = .dwellSwitch
            result.dwells = levels.dwells.map { d in
                PRIDwell(pri: MeasuredValue(d.pri, uncertainty: quadratureSum(sigmaInterval / Double(d.pulses).squareRoot(), clock * d.pri), unit: .seconds),
                         pulses: d.pulses, start: toas[d.first])
            }
            result.missedPulses = levels.missed
            setPRI(&result, levels.mean, quadratureSum(sigmaInterval / Double(levels.count).squareRoot(), clock * levels.mean))
            result.explanation = "\(levels.dwells.count) dwells on \(levels.distinct) PRIs, with \(levels.missed) pulses missing: dwell-and-switch."
            return result
        }

        // 6. Constant with more odd pulses than the grid fit allows.
        if let core = steadyCore(valid, sigmaInterval: sigmaInterval, tolerance: tolerance) {
            result.pattern = .constant
            result.outliers = valid.count - core.count
            let pri = core.reduce(0, +) / Double(core.count)
            setPRI(&result, pri, quadratureSum(sigmaInterval / Double(core.count).squareRoot(), clock * pri))
            result.explanation = String(format: "%d of %d intervals agree on %.6g us within their timing noise: constant PRI.",
                                        core.count, valid.count, pri * 1e6)
            return result
        }

        // Intervals outside Tukey's fences (1.5 interquartile ranges beyond
        // the quartiles) are outliers: an extra pulse from another emitter
        // splits one interval into two short ones. Uniform jitter of +/-j
        // has an interquartile range of j times the mean, so its own
        // intervals are never beyond the fences. Used only if it keeps 90%.
        let sortedValid = valid.sorted()
        let q1 = sortedValid[sortedValid.count / 4], q3 = sortedValid[(3 * sortedValid.count) / 4]
        let fence = 1.5 * max(q3 - q1, tolerance)
        let inside = valid.filter { $0 >= q1 - fence && $0 <= q3 + fence }
        if inside.count < valid.count, 10 * inside.count >= 9 * valid.count, inside.count >= 3 {
            result.outliers += valid.count - inside.count
            valid = inside
        }
        let mean = valid.reduce(0, +) / Double(valid.count)
        let sd = Self.standardDeviation(valid)
        let meanU = quadratureSum(max(sd / Double(valid.count).squareRoot(), sigmaInterval / Double(valid.count).squareRoot()), clock * mean)

        // 7. Sliding: a clear linear trend with small residuals.
        if longest.count >= 6 {
            let fit = LineFit(x: longest.indices.map(Double.init), y: longest)
            let change = abs(fit.slope) * Double(longest.count - 1)
            if change > 4 * tolerance, fit.residualStandardDeviation <= tolerance {
                result.pattern = .sliding
                result.slideRate = .measured(MeasuredValue(fit.slope, uncertainty: fit.slopeStandardError, unit: .seconds))
                setPRI(&result, mean, meanU)
                result.explanation = String(format: "Intervals change steadily by %.3g us per pulse: sliding PRI.", fit.slope * 1e6)
                return result
            }
        }

        // 8. Jitter or irregular.
        let jitter = 3.0.squareRoot() * sd / mean
        setPRI(&result, mean, meanU)
        let jitterU = jitter / (2 * Double(valid.count - 1)).squareRoot()
        result.jitterPercent = .measured(MeasuredValue(100 * jitter, uncertainty: 100 * jitterU, unit: .percent))
        let run = Self.typicalRun(intervals: intervals, usual: validMedian)
        if jitter <= irregularLimit, toas.count >= 20, run < minimumJitterRun {
            result.pattern = .irregular
            result.explanation = String(format: "Intervals spread +/-%.1f%% about the mean, but only about %d pulses come in a row: "
                + "irregular (spikes or bursts, not a pulse train).", 100 * jitter, run)
        } else if jitter <= irregularLimit {
            result.pattern = .jitter
            result.explanation = String(format: "No repeating structure; intervals spread +/-%.1f%% about the mean: jittered PRI.", 100 * jitter)
        } else {
            result.pattern = .irregular
            result.explanation = String(format: "Intervals spread +/-%.0f%%, more than a radar PRI jitter: irregular (bursts, or emitters not separated).", 100 * jitter)
        }
        return result
    }

    /// Largest share of pulses that may sit off a constant-PRI grid.
    public var maximumOutlierFraction: Double { 0.05 }

    /// Fits TOA = t0 + PRI k with each pulse numbered on the grid (missed
    /// pulses and silences skipped), weighted by 1 / sigma^2, rejecting pulses
    /// more than 5 sigma off the line and refitting (at most three times).
    /// Returns nil unless the survivors include 95% of pulses and scatter
    /// like timing noise (rms of residual / sigma at most 2).
    private func constantFit(toas: [Double], sigmas: [Double], intervals: [Double], isGap: [Bool],
                             validMedian: Double) -> (fit: LineFit, theory: Double, outliers: Int)? {
        // A precise PRI from the longest run of consecutive intervals, so
        // that pulses after long silences are numbered correctly.
        var bestStart = 0, bestLength = 0, start = 0
        for i in 0 ... intervals.count {
            if i == intervals.count || isGap[i] {
                if i - start > bestLength { (bestStart, bestLength) = (start, i - start) }
                start = i + 1
            }
        }
        var pri = validMedian
        if bestLength >= 2 {
            let run = Array(toas[bestStart ... bestStart + bestLength])
            pri = LineFit(x: run.indices.map(Double.init), y: run).slope
        }
        guard pri > 0 else { return nil }
        let index = toas.map { (($0 - toas[0]) / pri).rounded() }
        let floor = relativeFloor * pri
        var keep = [Bool](repeating: true, count: toas.count)
        var fit = LineFit(x: index, y: toas)
        for _ in 0 ..< 3 {
            let w = toas.indices.map { keep[$0] ? 1 / max(sigmas[$0] * sigmas[$0], 1e-30) : 0 }
            fit = LineFit(x: index, y: toas, weights: w)
            var changed = false
            for i in toas.indices {
                let off = abs(toas[i] - (fit.intercept + fit.slope * index[i])) > 5 * sigmas[i] + floor
                if off == keep[i] {
                    keep[i] = !off
                    changed = true
                }
            }
            if !changed { break }
        }
        let kept = toas.indices.filter { keep[$0] }
        let outliers = toas.count - kept.count
        guard kept.count >= 3, Double(outliers) <= maximumOutlierFraction * Double(toas.count) else { return nil }
        let normalized = kept.map { (toas[$0] - (fit.intercept + fit.slope * index[$0])) / max(sigmas[$0], 1e-30) }
        let rms = (normalized.reduce(0) { $0 + $1 * $1 } / Double(kept.count)).squareRoot()
        guard rms <= 2 || normalized.allSatisfy({ abs($0) * sigmas[0] <= floor }) else { return nil }
        // Theory: the weighted slope's standard error, 1 / sqrt(sum w (k - kbar)^2).
        let w = kept.map { 1 / max(sigmas[$0] * sigmas[$0], 1e-30) }
        let k = kept.map { index[$0] }
        let sw = w.reduce(0, +)
        let kbar = zip(w, k).reduce(0) { $0 + $1.0 * $1.1 } / sw
        let theory = 1 / zip(w, k).reduce(0) { $0 + $1.0 * ($1.1 - kbar) * ($1.1 - kbar) }.squareRoot()
        return (fit, theory, outliers)
    }

    private func setPRI(_ result: inout PRIAnalysis, _ pri: Double, _ u: Double) {
        result.meanPRI = .measured(MeasuredValue(pri, uncertainty: u, unit: .seconds))
        result.meanPRF = .measured(MeasuredValue(1 / pri, uncertainty: u / (pri * pri), unit: .hertz))
    }

    /// Splits the interval sequence into blocks of near-equal intervals.
    /// Returns the dwells if blocks of at least `minimumDwell` intervals
    /// cover 85% of the usable intervals and use at least two PRIs.
    private func dwellBlocks(intervals: [Double], isGap: [Bool], toas: [Double], tolerance: Double,
                             edge: Double, clock: Double) -> [PRIDwell]? {
        struct Block { var values: [Double]; var firstPulse: Int }
        var blocks: [Block] = []
        for i in intervals.indices where !isGap[i] {
            let d = intervals[i]
            if var last = blocks.last {
                let mean = last.values.reduce(0, +) / Double(last.values.count)
                if abs(d - mean) <= tolerance {
                    last.values.append(d)
                    blocks[blocks.count - 1] = last
                    continue
                }
            }
            blocks.append(Block(values: [d], firstPulse: i))
        }
        let long = blocks.filter { $0.values.count >= minimumDwell }
        let usable = intervals.indices.filter { !isGap[$0] }.count
        let covered = long.reduce(0) { $0 + $1.values.count }
        guard long.count >= 2, Double(covered) >= 0.85 * Double(usable) else { return nil }
        let means = long.map { $0.values.reduce(0, +) / Double($0.values.count) }
        guard Self.distinctLevels(means, tolerance: tolerance).count >= 2 else { return nil }
        return zip(long, means).map { block, mean in
            let n = Double(block.values.count)
            let empirical = n > 1 ? Self.standardDeviation(block.values) / n.squareRoot() : 0
            let theory = 2.0.squareRoot() * edge / n.squareRoot()
            let u = quadratureSum(max(empirical, theory), clock * mean)
            return PRIDwell(pri: MeasuredValue(mean, uncertainty: u, unit: .seconds),
                            pulses: block.values.count + 1, start: toas[block.firstPulse])
        }
    }

    /// The intervals that agree on one PRI, if they are three quarters of
    /// at least 12 and scatter no more than timing noise does (so that a
    /// small deliberate jitter still reads as jitter).
    private func steadyCore(_ intervals: [Double], sigmaInterval: Double, tolerance: Double) -> [Double]? {
        guard intervals.count >= 12 else { return nil }
        let middle = Self.median(intervals)
        let core = intervals.filter { abs($0 - middle) <= tolerance }
        guard 4 * core.count >= 3 * intervals.count else { return nil }
        let spread = 1.4826 * Self.median(core.map { abs($0 - middle) })
        return spread <= 2 * sigmaInterval ? core : nil
    }

    /// The PRIs a dwell-and-switch train with gaps uses. Levels are the
    /// intervals that repeat most (at least a tenth of all, and
    /// `minimumDwell` each); a multiple of a shorter level is missed pulses,
    /// not a level. Nil unless two to eight levels, or one to four times
    /// one, explain 85% of the intervals, and nine in ten neighbors share
    /// their level (which interleaved or staggered trains do not).
    private func switchedLevels(intervals: [Double], tolerance: Double)
        -> (dwells: [(pri: Double, pulses: Int, first: Int)], distinct: Int, missed: Int, mean: Double, count: Int)? {
        guard intervals.count >= 4 * minimumDwell else { return nil }
        var clusters: [[Double]] = []
        for d in intervals.sorted() {
            if let first = clusters.last?.first, d - first <= 2 * tolerance { clusters[clusters.count - 1].append(d) } else { clusters.append([d]) }
        }
        let needed = max(minimumDwell, intervals.count / 10)
        var levels: [Double] = []
        for cluster in clusters where cluster.count >= needed {
            let level = Self.median(cluster)
            let multiple = levels.contains { base in
                let k = (level / base).rounded()
                return k >= 2 && abs(level - k * base) <= 2 * tolerance
            }
            if !multiple { levels.append(level) }
        }
        guard (2 ... 8).contains(levels.count) else { return nil }
        var dwells: [(pri: Double, pulses: Int, first: Int)] = []
        var explained = 0, missed = 0, steps = 0, same = 0, previous: Int?
        var total = 0.0, count = 0
        for (i, d) in intervals.enumerated() {
            var best: (level: Int, times: Int)?
            for (n, level) in levels.enumerated() {
                let k = Int((d / level).rounded())
                guard (1 ... 4).contains(k), abs(d - Double(k) * level) <= 2 * tolerance else { continue }
                if best == nil || k < best!.times { best = (n, k) }
            }
            guard let best else { continue }
            explained += 1
            missed += best.times - 1
            total += d
            count += best.times
            if let previous {
                steps += 1
                if previous == best.level { same += 1 }
            }
            if previous == best.level, !dwells.isEmpty {
                dwells[dwells.count - 1].pulses += 1
            } else {
                dwells.append((levels[best.level], 2, i))
            }
            previous = best.level
        }
        guard 100 * explained >= 85 * intervals.count, 10 * same >= 9 * steps, dwells.count >= 2 else { return nil }
        return (dwells, levels.count, missed, total / Double(count), count)
    }

    /// The smallest k for which interval[i] matches interval[i + k] within a
    /// run for at least 90% of pairs (and at least 2k pairs), with the k
    /// positions not all equal.
    private func staggerPeriod(runs: [[Double]], tolerance: Double) -> Int? {
        let longest = runs.map(\.count).max() ?? 0
        guard longest >= 4 else { return nil }
        for k in 2 ... max(2, min(maximumStaggerPositions, longest / 2)) {
            var pairs = 0, matches = 0
            for run in runs where run.count > k {
                for i in 0 ..< (run.count - k) {
                    pairs += 1
                    if abs(run[i] - run[i + k]) <= tolerance * 2.0.squareRoot() { matches += 1 }
                }
            }
            guard pairs >= 2 * k, Double(matches) >= 0.9 * Double(pairs) else { continue }
            guard let run = runs.max(by: { $0.count < $1.count }), run.count >= k else { continue }
            let positions = (0 ..< k).map { p in
                Self.median(stride(from: p, to: run.count, by: k).map { run[$0] })
            }
            // (Positions closer than half a percent are one PRI with a few
            // odd pulses in it: no radar staggers by so little.)
            let apart = max(tolerance, 0.005 * Self.median(positions))
            if Self.distinctLevels(positions, tolerance: apart).count >= 2 { return k }
        }
        return nil
    }

    /// The length of the run (pulses in a row, up to two missing in between)
    /// that the middle pulse belongs to, when the runs are put in order of
    /// length: half the pulses are in runs at least this long.
    static func typicalRun(intervals: [Double], usual: Double) -> Int {
        var runs: [Int] = [1]
        for d in intervals {
            if d <= 3.5 * usual { runs[runs.count - 1] += 1 } else { runs.append(1) }
        }
        var left = (intervals.count + 1) / 2
        for run in runs.sorted(by: >) {
            left -= run
            if left <= 0 { return run }
        }
        return runs.max() ?? 0
    }

    static func distinctLevels(_ values: [Double], tolerance: Double) -> [Double] {
        var levels: [Double] = []
        for v in values.sorted() where !levels.contains(where: { abs($0 - v) <= tolerance }) {
            levels.append(v)
        }
        return levels
    }

    static func median(_ values: [Double]) -> Double { Statistics.median(values) }

    static func standardDeviation(_ values: [Double]) -> Double { Statistics.standardDeviation(values) }
}

/// Least-squares straight line y = a + b x, optionally weighted, with the
/// slope's standard error estimated from the residuals.
public struct LineFit: Sendable, Equatable {
    public var slope = 0.0
    public var intercept = 0.0
    public var residualStandardDeviation = 0.0
    public var slopeStandardError = 0.0
    public var rSquared = 0.0

    public init(x: [Double], y: [Double], weights: [Double]? = nil) {
        let n = x.count
        guard n >= 2, y.count == n else { return }
        let w = weights ?? [Double](repeating: 1, count: n)
        let sw = w.reduce(0, +)
        guard sw > 0 else { return }
        let mx = zip(w, x).reduce(0) { $0 + $1.0 * $1.1 } / sw
        let my = zip(w, y).reduce(0) { $0 + $1.0 * $1.1 } / sw
        var sxx = 0.0, sxy = 0.0, syy = 0.0
        for i in 0 ..< n {
            sxx += w[i] * (x[i] - mx) * (x[i] - mx)
            sxy += w[i] * (x[i] - mx) * (y[i] - my)
            syy += w[i] * (y[i] - my) * (y[i] - my)
        }
        guard sxx > 0 else { return }
        slope = sxy / sxx
        intercept = my - slope * mx
        var ss = 0.0
        for i in 0 ..< n {
            let e = y[i] - (intercept + slope * x[i])
            ss += w[i] * e * e
        }
        // Effective number of points for weighted fits (Kish).
        let neff = sw * sw / w.reduce(0) { $0 + $1 * $1 }
        if neff > 2 {
            let variance = ss / sw * neff / (neff - 2)
            residualStandardDeviation = variance.squareRoot()
            slopeStandardError = (variance / (sxx / sw * neff)).squareRoot()
        }
        rSquared = syy > 0 ? 1 - ss / syy : 1
    }
}

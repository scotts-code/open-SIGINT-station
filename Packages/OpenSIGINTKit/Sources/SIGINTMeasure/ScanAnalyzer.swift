// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// How a radar's beam moves past the receiver, inferred from received
/// amplitude over time (Wiley, "ELINT", ch. 9).
public enum ScanType: String, Sendable, Codable, Equatable {
    /// Constant amplitude: a tracking (steady) beam, or a non-scanning emitter.
    case steady
    /// Main-beam hits at equal intervals: circular (rotating) scan.
    case circular
    /// Main-beam hits at alternating intervals: a sector scan sweeping back
    /// and forth (bidirectional).
    case sector
    /// Always visible with a small, periodic, sinusoidal amplitude change:
    /// conical scan.
    case conical
    /// Main-beam hits whose intervals change and whose PRF or peak level
    /// changes from hit to hit: a volume scan, rotating at one elevation
    /// after another (weather radars), often with a different PRF and
    /// rotation rate per elevation.
    case volume
    /// Amplitude changes that fit none of the above with the data available.
    case unknown
}

public struct ScanAnalysis: Sendable, Codable, Equatable {
    public var type: ScanType
    /// Time between main-beam hits (circular), a full back-and-forth cycle
    /// (sector), or one modulation cycle (conical), seconds.
    public var period: Parameter
    /// Main-beam duration between the -3 dB points, seconds.
    public var illuminationTime: Parameter
    /// Peak-to-peak amplitude modulation for conical scan, dB.
    public var modulationDepth: Parameter
    /// Main-beam hits seen (whole ones; hits cut by the start or end of the
    /// data are not counted).
    public var beamHits: Int
    public var explanation: String
}

/// Finds the scan type, scan period and illumination time from the
/// amplitudes of an emitter's pulses (or of a continuous signal sampled
/// over time).
///
/// Method:
/// 1. Steady if the 5th-95th percentile amplitude range is within
///    `steadyRangeDB` (or four times the amplitude noise) and the emitter is
///    seen all the time.
/// 2. Otherwise find main-beam hits: samples within `beamWindowDB` of the
///    strongest, split wherever the gap exceeds `hitGapFactor` times the
///    median sample spacing.
/// 3. Each hit's peak time and -3 dB width come from a parabola fitted to
///    amplitude in dB over its top 6 dB: a Gaussian beam is exactly a
///    parabola in dB, and a sinc^2 main lobe nearly so.
/// 4. Three or more whole hits: equal intervals mean circular scan. If
///    the intervals differ and so do the hits' PRFs (by `volumePRIChange`)
///    or their peak levels fall step by step (by `volumeLevelDropDB`
///    overall), it is a volume scan; the period is then the mean interval
///    between hits, with their spread as its uncertainty. Otherwise two
///    alternating intervals mean sector scan.
/// 5. Visible all the time but modulated: an autocorrelation peak gives the
///    period of a conical scan. The change has to be as smooth as a beam
///    circling the target makes it: a looping recording repeats its noise
///    exactly, which is periodic too.
public struct ScanAnalyzer: Sendable {
    public var steadyRangeDB: Double = 1.5
    public var beamWindowDB: Double = 10
    public var hitGapFactor: Double = 5
    /// Largest relative spread of hit intervals still called equal.
    public var periodTolerance: Double = 0.05
    /// Relative change in a hit's mean pulse spacing from one hit to the
    /// next that counts as a PRF change, for volume scans.
    public var volumePRIChange: Double = 0.1
    /// Fall in main-beam peak level, first hit to last, that counts as the
    /// beam climbing through elevations.
    public var volumeLevelDropDB: Double = 3

    public init() {}

    /// `observation` is the span of time analyzed, seconds;
    /// `amplitudeNoiseDB` the standard uncertainty of one amplitude.
    public func analyze(times: [Double], amplitudesDB: [Double], observation: ClosedRange<Double>,
                        amplitudeNoiseDB: Double, accuracy: some AccuracyModeling) -> ScanAnalysis {
        var result = ScanAnalysis(type: .unknown, period: .notMeasured(reason: ""),
                                  illuminationTime: .notMeasured(reason: ""),
                                  modulationDepth: .notMeasured(reason: "not a conical scan"), beamHits: 0,
                                  explanation: "")
        guard times.count >= 3, times.count == amplitudesDB.count else {
            let reason = "scan analysis needs at least 3 amplitude samples"
            result.period = .notMeasured(reason: reason)
            result.illuminationTime = .notMeasured(reason: reason)
            result.explanation = reason
            return result
        }
        let order = times.indices.sorted { times[$0] < times[$1] }
        let t = order.map { times[$0] }
        let a = order.map { amplitudesDB[$0] }
        let spacing = PRIAnalyzer.median(zip(t.dropFirst(), t).map { $0 - $1 })
        let gapLimit = hitGapFactor * spacing
        let sortedA = a.sorted()
        let p5 = sortedA[Int(0.05 * Double(a.count - 1))]
        let p95 = sortedA[Int(0.95 * Double(a.count - 1))]
        let peak = sortedA.last!
        let seenThroughout = (t.first! - observation.lowerBound) <= gapLimit
            && (observation.upperBound - t.last!) <= gapLimit
            && zip(t.dropFirst(), t).allSatisfy { $0 - $1 <= gapLimit }

        // 1. Steady.
        if seenThroughout, p95 - p5 <= max(steadyRangeDB, 4 * amplitudeNoiseDB) {
            result.type = .steady
            let reason = "steady beam: no scan to time"
            result.period = .notMeasured(reason: reason)
            result.illuminationTime = .notMeasured(reason: reason)
            result.explanation = String(format: "Amplitude steady within %.1f dB over %.3g s: steady or tracking beam.",
                                        p95 - p5, observation.upperBound - observation.lowerBound)
            return result
        }

        // 2. Main-beam hits.
        var hits: [[Int]] = []
        for i in t.indices where a[i] >= peak - beamWindowDB {
            if let last = hits.last?.last, t[i] - t[last] <= gapLimit {
                hits[hits.count - 1].append(i)
            } else {
                hits.append([i])
            }
        }
        let beamCoverage = hits.reduce(0.0) { $0 + (t[$1.last!] - t[$1.first!]) } / (observation.upperBound - observation.lowerBound)

        if hits.count >= 2, beamCoverage < 0.7 {
            // 3. Peak time and -3 dB width of each whole hit.
            var peaks: [Double] = []
            var widths: [Double] = []
            var levels: [Double] = []
            var hitPRIs: [Double] = []
            for hit in hits {
                // A hit touching the start or end of the data is cut off.
                let cutStart = t[hit.first!] - observation.lowerBound <= gapLimit && hit.first! == 0
                let cutEnd = observation.upperBound - t[hit.last!] <= gapLimit && hit.last! == t.count - 1
                if cutStart || cutEnd { continue }
                guard let lobe = fitLobe(times: hit.map { t[$0] }, amplitudes: hit.map { a[$0] }) else { continue }
                peaks.append(lobe.peak)
                widths.append(lobe.width3dB)
                levels.append(lobe.level)
                hitPRIs.append((t[hit.last!] - t[hit.first!]) / Double(max(hit.count - 1, 1)))
            }
            result.beamHits = peaks.count
            if !widths.isEmpty {
                let mean = widths.reduce(0, +) / Double(widths.count)
                let u = widths.count > 1 ? PRIAnalyzer.standardDeviation(widths) / Double(widths.count).squareRoot() : 0.2 * mean
                result.illuminationTime = .measured(MeasuredValue(mean, uncertainty: max(u, spacing / 12.0.squareRoot()), unit: .seconds))
            } else {
                result.illuminationTime = .notMeasured(reason: "no whole main-beam hit to measure")
            }
            switch accuracy.scanPeriod(0, scans: peaks.count) {
            case let .notMeasurable(reason):
                result.period = .notMeasured(reason: reason)
                result.explanation = "Main-beam hits seen, but too few whole ones to time the scan."
                return result
            case .measurable:
                break
            }
            let intervals = zip(peaks.dropFirst(), peaks).map { $0 - $1 }
            let meanInterval = intervals.reduce(0, +) / Double(intervals.count)
            // 4a. Circular: equal intervals.
            if intervals.allSatisfy({ abs($0 - meanInterval) <= periodTolerance * meanInterval }) {
                let fit = LineFit(x: peaks.indices.map(Double.init), y: peaks)
                let clock = accuracy.scanPeriod(fit.slope, scans: peaks.count).standard ?? 0
                let empirical = peaks.count > 2 ? fit.slopeStandardError : 0
                result.type = .circular
                result.period = .measured(MeasuredValue(fit.slope, uncertainty: quadratureSum(empirical, clock, spacing / 12.0.squareRoot() / Double(peaks.count - 1)), unit: .seconds))
                result.explanation = String(format: "%d main-beam hits %.4g s apart: circular scan.", peaks.count, fit.slope)
                return result
            }
            // 4b. Volume: the intervals differ, and the PRF or the peak level
            // changes from hit to hit.
            if peaks.count >= 3 {
                let priChanges = zip(hitPRIs.dropFirst(), hitPRIs).contains { abs($0 - $1) > volumePRIChange * min($0, $1) }
                let falling = zip(levels.dropFirst(), levels).allSatisfy { $0 <= $1 + 1 } && levels.first! - levels.last! >= volumeLevelDropDB
                if priChanges || falling {
                    let spread = PRIAnalyzer.standardDeviation(intervals)
                    let clock = accuracy.scanPeriod(meanInterval, scans: peaks.count).standard ?? 0
                    result.type = .volume
                    result.period = .measured(MeasuredValue(meanInterval, uncertainty: quadratureSum(spread, clock), unit: .seconds))
                    let why = [priChanges ? "the PRF changes between hits" : nil,
                               falling ? String(format: "the peak level falls %.1f dB", levels.first! - levels.last!) : nil]
                        .compactMap { $0 }.joined(separator: " and ")
                    result.explanation = String(format: "%d main-beam hits %.4g to %.4g s apart, and %@: volume scan (rotations at a series of elevations), about %.4g s per rotation.",
                                                peaks.count, intervals.min()!, intervals.max()!, why, meanInterval)
                    return result
                }
            }
            // 4c. Sector: intervals alternate between two values.
            if intervals.count >= 2 {
                let even = stride(from: 0, to: intervals.count, by: 2).map { intervals[$0] }
                let odd = stride(from: 1, to: intervals.count, by: 2).map { intervals[$0] }
                let me = even.reduce(0, +) / Double(even.count), mo = odd.reduce(0, +) / Double(odd.count)
                let consistent = even.allSatisfy { abs($0 - me) <= periodTolerance * me }
                    && odd.allSatisfy { abs($0 - mo) <= periodTolerance * mo }
                if consistent {
                    let period = me + mo
                    let spread = quadratureSum(
                        even.count > 1 ? PRIAnalyzer.standardDeviation(even) / Double(even.count).squareRoot() : spacing,
                        odd.count > 1 ? PRIAnalyzer.standardDeviation(odd) / Double(odd.count).squareRoot() : spacing
                    )
                    let clock = accuracy.scanPeriod(period, scans: peaks.count).standard ?? 0
                    result.type = .sector
                    result.period = .measured(MeasuredValue(period, uncertainty: quadratureSum(spread, clock), unit: .seconds))
                    result.explanation = String(format: "Main-beam hits alternate %.4g s and %.4g s apart: sector scan, %.4g s per back-and-forth cycle.", me, mo, period)
                    return result
                }
            }
            result.period = .notMeasured(reason: "main-beam hit intervals are neither equal nor alternating")
            result.explanation = "Main-beam hits at irregular intervals: raster, helical or electronic scan, or several emitters."
            return result
        }

        // 5. Visible all the time but modulated: look for a periodic change.
        if seenThroughout, let (period, depth, smooth) = periodicModulation(times: t, amplitudes: a, spacing: spacing) {
            let cycles = Int((observation.upperBound - observation.lowerBound) / period)
            switch accuracy.scanPeriod(period, scans: cycles) {
            case let .notMeasurable(reason):
                result.period = .notMeasured(reason: reason)
            case let .measurable(clock, _):
                // The autocorrelation peak is located to about one sample.
                let u = quadratureSum(clock, spacing / 12.0.squareRoot() / Double(max(cycles, 1)))
                result.period = .measured(MeasuredValue(period, uncertainty: u, unit: .seconds))
            }
            result.type = depth <= beamWindowDB && smooth ? .conical : .unknown
            result.modulationDepth = .measured(MeasuredValue(depth, uncertainty: 2 * amplitudeNoiseDB, unit: .decibels))
            result.illuminationTime = .notMeasured(reason: "the beam never leaves the receiver")
            result.explanation = String(format: "Always visible, amplitude varies %.1f dB with a %.4g s period: %@.", depth, period,
                                        result.type == .conical ? "conical scan" : "periodic, not a conical scan")
            return result
        }
        result.period = .notMeasured(reason: hits.count < 2 ? "fewer than two main-beam hits in the data" : "no periodic structure")
        result.illuminationTime = .notMeasured(reason: result.period.reason ?? "")
        result.explanation = "Amplitude changes without a recognizable scan pattern."
        return result
    }

    /// Fits dB = c0 + c1 x + c2 x^2 to the top 6 dB of a lobe. Returns the
    /// vertex time and the width where the parabola is 3 dB down.
    func fitLobe(times: [Double], amplitudes: [Double]) -> (peak: Double, width3dB: Double, level: Double)? {
        guard let top = amplitudes.max() else { return nil }
        let keep = amplitudes.indices.filter { amplitudes[$0] >= top - 6 }
        guard keep.count >= 3 else { return nil }
        let t0 = keep.map { times[$0] }.reduce(0, +) / Double(keep.count)
        let x = keep.map { times[$0] - t0 }
        let y = keep.map { amplitudes[$0] }
        guard let c = Self.quadraticFit(x: x, y: y), c.2 < 0 else { return nil }
        let vertex = -c.1 / (2 * c.2)
        guard vertex >= x.min()! - 1e-12, vertex <= x.max()! + 1e-12 else { return nil }
        return (t0 + vertex, 2 * (3 / -c.2).squareRoot(), c.0 + c.1 * vertex + c.2 * vertex * vertex)
    }

    /// Least squares y = c0 + c1 x + c2 x^2 via the normal equations.
    static func quadraticFit(x: [Double], y: [Double]) -> (Double, Double, Double)? {
        var s = [Double](repeating: 0, count: 5)
        var r = [Double](repeating: 0, count: 3)
        for (xi, yi) in zip(x, y) {
            var p = 1.0
            for k in 0 ..< 5 {
                s[k] += p
                if k < 3 { r[k] += p * yi }
                p *= xi
            }
        }
        // Solve the 3x3 system by Cramer's rule.
        let m = [[s[0], s[1], s[2]], [s[1], s[2], s[3]], [s[2], s[3], s[4]]]
        func det(_ a: [[Double]]) -> Double {
            a[0][0] * (a[1][1] * a[2][2] - a[1][2] * a[2][1])
                - a[0][1] * (a[1][0] * a[2][2] - a[1][2] * a[2][0])
                + a[0][2] * (a[1][0] * a[2][1] - a[1][1] * a[2][0])
        }
        let d = det(m)
        guard abs(d) > 1e-300 else { return nil }
        func replaced(_ col: Int) -> [[Double]] {
            var a = m
            for row in 0 ..< 3 { a[row][col] = r[row] }
            return a
        }
        return (det(replaced(0)) / d, det(replaced(1)) / d, det(replaced(2)) / d)
    }

    /// Period and peak-to-peak depth of a periodic amplitude change, from the
    /// first autocorrelation peak above 0.5 after the first zero crossing.
    /// `smooth` when it changes slowly over the period: a sine's
    /// autocorrelation first crosses zero a quarter of the way. Nil for
    /// noise that repeats, whose samples have nothing to do with their
    /// neighbors.
    func periodicModulation(times: [Double], amplitudes: [Double], spacing: Double) -> (period: Double, depth: Double, smooth: Bool)? {
        guard spacing > 0, times.count >= 16 else { return nil }
        // Resample to a uniform grid by linear interpolation.
        let n = Int(((times.last! - times.first!) / spacing).rounded()) + 1
        var grid = [Double](repeating: 0, count: n)
        var j = 0
        for i in 0 ..< n {
            let ti = times.first! + Double(i) * spacing
            while j < times.count - 2, times[j + 1] < ti { j += 1 }
            let f = (ti - times[j]) / max(times[j + 1] - times[j], 1e-300)
            grid[i] = amplitudes[j] + min(max(f, 0), 1) * (amplitudes[j + 1] - amplitudes[j])
        }
        let mean = grid.reduce(0, +) / Double(n)
        let centered = grid.map { $0 - mean }
        let energy = centered.reduce(0) { $0 + $1 * $1 }
        guard energy > 0 else { return nil }
        var crossed: Int?
        var best: (lag: Int, value: Double)?
        for lag in 1 ..< n / 2 {
            var acc = 0.0
            for i in 0 ..< (n - lag) { acc += centered[i] * centered[i + lag] }
            let r = acc / energy * Double(n) / Double(n - lag)
            if crossed == nil {
                if r < 0 { crossed = lag }
                continue
            }
            if r > 0.5, r > (best?.value ?? -1) {
                best = (lag, r)
            } else if let b = best, r < b.value {
                break
            }
        }
        guard let b = best, let crossed, crossed > 2 || b.lag < 16 else { return nil }
        // Refine the lag with a parabola through the peak and its neighbors.
        func r(_ lag: Int) -> Double {
            var acc = 0.0
            for i in 0 ..< (n - lag) { acc += centered[i] * centered[i + lag] }
            return acc / Double(n - lag)
        }
        let y0 = r(b.lag - 1), y1 = r(b.lag), y2 = r(b.lag + 1)
        let denom = y0 - 2 * y1 + y2
        let delta = denom != 0 ? 0.5 * (y0 - y2) / denom : 0
        let sorted = amplitudes.sorted()
        let depth = sorted[Int(0.98 * Double(sorted.count - 1))] - sorted[Int(0.02 * Double(sorted.count - 1))]
        return ((Double(b.lag) + max(-0.5, min(0.5, delta))) * spacing, depth, 8 * crossed >= b.lag)
    }
}

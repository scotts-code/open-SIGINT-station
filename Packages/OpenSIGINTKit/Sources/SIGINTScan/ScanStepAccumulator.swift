// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// Running mean and variance (Welford).
public struct RunningStatistics: Sendable, Equatable, Codable {
    public private(set) var count = 0
    public private(set) var mean = 0.0
    private var m2 = 0.0

    public init() {}

    public mutating func add(_ x: Double) {
        count += 1
        let delta = x - mean
        mean += delta / Double(count)
        m2 += delta * (x - mean)
    }

    /// Sample standard deviation (0 under two values).
    public var standardDeviation: Double { count > 1 ? (m2 / Double(count - 1)).squareRoot() : 0 }

    /// Standard uncertainty of the mean from `effective` independent values.
    public func standardError(effective: Double) -> Double {
        guard count > 1 else { return .infinity }
        return standardDeviation / max(effective, 1).squareRoot()
    }
}

/// A possible carrier found while dwelling on one step, with running
/// statistics of what the spectrum lines say about it. These are spectral
/// externals only (level, center, width); no identification.
public struct ScanCandidate: Sendable, Equatable, Identifiable, Codable {
    public var id: Int
    public var lowHz: Double
    public var highHz: Double
    public var firstSeen: Double
    public var lastSeen: Double
    /// Lines it was up in.
    public var observations: Int
    /// Peak level per line, dB.
    public var level: RunningStatistics
    /// Power-weighted center per line, hertz.
    public var frequency: RunningStatistics
    /// Width above the detection threshold per line, hertz.
    public var bandwidth: RunningStatistics
    /// Largest height above the local floor, dB.
    public var snrDB: Double
    /// The inventory has measured its modulation.
    public var characterized: Bool
    /// Seen, then gone for longer than the gap allowance while dwelling.
    public var intermittent: Bool
    /// Precision targets met when the dwell ended.
    public var converged: Bool

    public var centerHz: Double { frequency.count > 0 ? frequency.mean : (lowHz + highHz) / 2 }
    public var bandwidthHz: Double { bandwidth.count > 0 ? bandwidth.mean : highHz - lowHz }
}

/// Why a dwell ended.
public enum DwellEnd: String, Sendable, Codable, Equatable {
    /// Survey dwell done and nothing to stay for.
    case survey
    /// Every candidate reached its precision targets.
    case converged
    /// The longest dwell ran out first.
    case maximum
    /// Paused, stopped or retuned before the dwell finished.
    case interrupted
}

/// What one visit to a step found.
public struct ScanStepResult: Sendable, Equatable, Codable {
    public var step: ScanStep
    public var pass: Int
    public var revisit: Bool
    /// When the dwell started and ended (after settling), seconds since the reference date.
    public var start: Double
    public var end: Double
    public var lines: Int
    public var endReason: DwellEnd
    /// Column centers across the step's usable range, hertz.
    public var frequencies: [Double]
    /// Median, maximum and noise floor of each column over the dwell, dB.
    public var median: [Float]
    public var maximum: [Float]
    public var floor: [Float]
    /// Share of lines each column stood `occupancyThresholdDB` above its floor.
    public var occupancy: [Float]
    /// Lines above the occupancy threshold per column (with `lines`, for pooling).
    public var aboveCounts: [Int]
    /// Noise bandwidth of one spectrum bin, hertz (for densities).
    public var noiseBandwidthHz: Double
    public var candidates: [ScanCandidate]

    public var dwellSeconds: Double { end - start }
    /// Median noise floor over the step, dB.
    public var floorDB: Float {
        let f = floor.filter(\.isFinite).sorted()
        return f.isEmpty ? .nan : f[f.count / 2]
    }
}

/// What the receiver's measurement limits are for a dwell.
public struct ScanMeasurementContext: Sendable, Equatable {
    /// Share of spectrum lines that are statistically independent: the
    /// waterfall's exponential average with factor a leaves about a / (2 - a).
    public var independence: Double
    /// Standard uncertainty of the receiver's frequency reference, ppm.
    public var referencePPM: Double
    /// Equivalent noise bandwidth of the FFT window, in bins.
    public var windowENBWBins: Double

    public init(independence: Double = 1, referencePPM: Double = 0, windowENBWBins: Double = 1) {
        self.independence = independence
        self.referencePPM = referencePPM
        self.windowENBWBins = windowENBWBins
    }

    /// Independence of lines made with an exponential average of factor `a` (1 = none).
    public static func independence(averaging a: Double) -> Double {
        let a = min(max(a, 0.01), 1)
        return a / (2 - a)
    }
}

/// Collects the spectrum lines of one dwell, finds candidate carriers and
/// decides when the dwell can end.
public struct ScanStepAccumulator: Sendable {
    /// Lines a candidate must be up in before its statistics count.
    public static let minimumObservations = 5
    /// Columns across the usable range (fewer if the FFT has fewer bins there).
    public static let maximumColumns = 1_024
    /// Lines kept for the medians (a long dwell keeps every n-th).
    static let lineLimit = 400

    public let step: ScanStep
    public let plan: ScanPlan
    public let context: ScanMeasurementContext
    public let pass: Int
    public let revisit: Bool
    public let start: Double
    public private(set) var lastTime: Double
    public private(set) var candidates: [ScanCandidate] = []
    public private(set) var lineCount = 0
    /// Require each present candidate to be characterized by the inventory.
    public var requireCharacterization = false

    private var columnFrequencies: [Double] = []
    private var columnWidth: Double = 0
    private var noiseBandwidth: Double = 0
    private var lines: [[Float]] = []
    private var sum: [Double] = []
    private var maximum: [Float] = []
    private var nextID = 1
    private var keepEvery = 1

    public init(step: ScanStep, plan: ScanPlan, context: ScanMeasurementContext = ScanMeasurementContext(), pass: Int = 1,
                revisit: Bool = false, start: Double) {
        self.step = step
        self.plan = plan
        self.context = context
        self.pass = pass
        self.revisit = revisit
        self.start = start
        lastTime = start
    }

    public var elapsed: Double { lastTime - start }
    /// Seconds a candidate may vanish and still count as present.
    public var gapSeconds: Double { max(0.3, plan.surveyDwellSeconds / 2) }

    /// The receiver's reference limits frequency precision to this, hertz.
    public var frequencyFloorHz: Double { context.referencePPM * 1e-6 * abs(step.centerHz) }

    /// Takes one spectrum line (dB, lowest frequency first, spanning
    /// `centerHz` plus or minus `sampleRate` / 2).
    public mutating func add(powerDB: [Float], centerHz: Double, sampleRate: Double, time: Double) {
        guard !powerDB.isEmpty, sampleRate > 0 else { return }
        lastTime = max(lastTime, time)
        let bins = powerDB.count
        let binWidth = sampleRate / Double(bins)
        let low = centerHz - sampleRate / 2
        let firstBin = max(Int(((step.usableLowHz - low) / binWidth).rounded(.down)), 0)
        let lastBin = min(Int(((step.usableHighHz - low) / binWidth).rounded(.up)), bins) - 1
        guard lastBin >= firstBin else { return }
        let span = lastBin - firstBin + 1
        let width = min(span, Self.maximumColumns)
        if columnFrequencies.count != width {
            columnWidth = Double(span) * binWidth / Double(width)
            let start = low + Double(firstBin) * binWidth
            columnFrequencies = (0 ..< width).map { start + (Double($0) + 0.5) * columnWidth }
            noiseBandwidth = binWidth * max(context.windowENBWBins, 1)
            lines = []
            sum = [Double](repeating: 0, count: width)
            maximum = [Float](repeating: -.infinity, count: width)
        }
        // Mean power of the bins in each column (in dB of the mean, so a
        // column of noise reads the noise level, not its peaks).
        var row = [Float](repeating: 0, count: width)
        let per = Double(span) / Double(width)
        for c in 0 ..< width {
            let a = firstBin + Int(Double(c) * per), b = max(firstBin + Int(Double(c + 1) * per), a + 1)
            var s: Float = 0
            for i in a ..< min(b, bins) { s += powf(10, powerDB[i] / 10) }
            row[c] = 10 * log10f(max(s / Float(min(b, bins) - a), 1e-30))
        }
        lineCount += 1
        for c in 0 ..< width {
            sum[c] += Double(row[c])
            maximum[c] = max(maximum[c], row[c])
        }
        if lineCount % keepEvery == 0 { lines.append(row) }
        if lines.count >= Self.lineLimit {
            lines = stride(from: 0, to: lines.count, by: 2).map { lines[$0] }
            keepEvery *= 2
        }
        let mean = sum.map { Float($0 / Double(lineCount)) }
        track(row: row, floor: Self.localFloor(mean), time: time)
    }

    private mutating func track(row: [Float], floor: [Float], time: Double) {
        let threshold = Float(plan.detectionThresholdDB)
        let width = row.count
        var runs: [ClosedRange<Int>] = []
        var c = 0
        while c < width {
            guard row[c] - floor[c] >= threshold else { c += 1; continue }
            var end = c
            while end + 1 < width {
                let next = end + 1
                let up = row[next] - floor[next] >= threshold
                let bridged = next + 1 < width && row[next + 1] - floor[next + 1] >= threshold
                guard up || bridged else { break }
                end = next
            }
            runs.append(c ... end)
            c = end + 1
        }
        var used = Set<Int>()
        for run in runs {
            let lowHz = columnFrequencies[run.lowerBound] - columnWidth / 2
            let highHz = columnFrequencies[run.upperBound] + columnWidth / 2
            var weight = 0.0, weighted = 0.0
            var peak: Float = -.infinity, excess: Float = -.infinity
            for i in run {
                let p = Double(powf(10, (row[i] - floor[i]) / 10))
                weight += p
                weighted += p * columnFrequencies[i]
                peak = max(peak, row[i])
                excess = max(excess, row[i] - floor[i])
            }
            let centroid = weight > 0 ? weighted / weight : (lowHz + highHz) / 2
            let match = candidates.indices.first { !used.contains($0) && candidates[$0].lowHz <= highHz && candidates[$0].highHz >= lowHz }
            if let m = match {
                used.insert(m)
                candidates[m].lowHz = min(candidates[m].lowHz, lowHz)
                candidates[m].highHz = max(candidates[m].highHz, highHz)
                candidates[m].lastSeen = time
                candidates[m].observations += 1
                candidates[m].level.add(Double(peak))
                candidates[m].frequency.add(centroid)
                candidates[m].bandwidth.add(highHz - lowHz)
                candidates[m].snrDB = max(candidates[m].snrDB, Double(excess))
            } else {
                var level = RunningStatistics(), frequency = RunningStatistics(), bandwidth = RunningStatistics()
                level.add(Double(peak))
                frequency.add(centroid)
                bandwidth.add(highHz - lowHz)
                candidates.append(ScanCandidate(id: nextID, lowHz: lowHz, highHz: highHz, firstSeen: time, lastSeen: time,
                                                observations: 1, level: level, frequency: frequency, bandwidth: bandwidth,
                                                snrDB: Double(excess), characterized: false, intermittent: false, converged: false))
                used.insert(candidates.count - 1)
                nextID += 1
            }
        }
        for i in candidates.indices where !used.contains(i) && time - candidates[i].lastSeen > gapSeconds {
            candidates[i].intermittent = true
        }
    }

    /// Marks candidates that overlap a characterized carrier.
    public mutating func markCharacterized(_ ranges: [ClosedRange<Double>]) {
        for i in candidates.indices where !candidates[i].characterized {
            if ranges.contains(where: { $0.lowerBound <= candidates[i].highHz && $0.upperBound >= candidates[i].lowHz }) {
                candidates[i].characterized = true
            }
        }
    }

    /// Up within the gap allowance at `time`.
    public func isPresent(_ candidate: ScanCandidate, at time: Double) -> Bool {
        time - candidate.lastSeen <= gapSeconds
    }

    /// Whether a candidate's measurements meet the precision targets.
    public func meetsTargets(_ candidate: ScanCandidate) -> Bool {
        guard candidate.observations >= Self.minimumObservations else { return false }
        let effective = Double(candidate.observations) * min(max(context.independence, 0.01), 1)
        let levelOK = candidate.level.standardError(effective: effective) <= max(plan.levelPrecisionDB, 0.01)
        let frequencyTarget = max(plan.frequencyPrecisionHz, frequencyFloorHz, 0.01)
        let frequencyOK = candidate.frequency.standardError(effective: effective) <= frequencyTarget
        let bandwidthTarget = max(plan.bandwidthPrecisionFraction * candidate.bandwidthHz, columnWidth / 2)
        let bandwidthOK = candidate.bandwidth.standardError(effective: effective) <= bandwidthTarget
        return levelOK && frequencyOK && bandwidthOK
    }

    func isSettled(_ candidate: ScanCandidate) -> Bool {
        meetsTargets(candidate) && (!requireCharacterization || candidate.characterized)
    }

    /// Whether the dwell should end now, and why.
    public func decision(at time: Double) -> DwellEnd? {
        let elapsed = time - start
        if elapsed < plan.surveyDwellSeconds { return nil }
        guard plan.adaptiveDwell else { return .survey }
        if elapsed >= max(plan.maximumDwellSeconds, plan.surveyDwellSeconds) { return .maximum }
        let holding = candidates.filter { isPresent($0, at: time) && !isSettled($0) }
        if holding.isEmpty { return candidates.isEmpty ? .survey : .converged }
        return nil
    }

    /// The visit's result.
    public func result(end reason: DwellEnd) -> ScanStepResult {
        let width = columnFrequencies.count
        var median = [Float](repeating: .nan, count: width)
        var occupancy = [Float](repeating: 0, count: width)
        var above = [Int](repeating: 0, count: width)
        var column = [Float](repeating: 0, count: lines.count)
        for c in 0 ..< width {
            for (i, line) in lines.enumerated() { column[i] = line[c] }
            column.sort()
            if !column.isEmpty { median[c] = column[column.count / 2] }
        }
        let floor = width > 0 ? Self.localFloor(median) : []
        let threshold = Float(plan.occupancyThresholdDB)
        for c in 0 ..< width {
            var n = 0
            for line in lines where line[c] - floor[c] >= threshold { n += 1 }
            occupancy[c] = lines.isEmpty ? 0 : Float(n) / Float(lines.count)
            above[c] = Int((Double(occupancy[c]) * Double(lineCount)).rounded())
        }
        var found = candidates
        for i in found.indices {
            found[i].converged = meetsTargets(found[i])
        }
        return ScanStepResult(step: step, pass: pass, revisit: revisit, start: start, end: lastTime, lines: lineCount, endReason: reason,
                              frequencies: columnFrequencies, median: median, maximum: maximum.map { $0.isFinite ? $0 : .nan },
                              floor: floor, occupancy: occupancy, aboveCounts: above, noiseBandwidthHz: noiseBandwidth,
                              candidates: found)
    }

    /// The local noise floor: the 25th percentile of blocks of 32 columns,
    /// limited to 6 dB above the lower neighbor (so a block filled by a wide
    /// carrier does not read high), interpolated between block centers.
    public static func localFloor(_ values: [Float]) -> [Float] {
        let n = values.count
        guard n > 0 else { return [] }
        let block = 32
        let blocks = max((n + block - 1) / block, 1)
        var levels = [Float](repeating: 0, count: blocks)
        var centers = [Double](repeating: 0, count: blocks)
        for b in 0 ..< blocks {
            let a = b * block, e = min(a + block, n)
            let part = values[a ..< e].filter(\.isFinite).sorted()
            levels[b] = part.isEmpty ? -200 : part[part.count / 4]
            centers[b] = Double(a + e - 1) / 2
        }
        if blocks > 2 {
            var clipped = levels
            for b in 0 ..< blocks {
                let left = b > 0 ? levels[b - 1] : levels[b + 1]
                let right = b < blocks - 1 ? levels[b + 1] : levels[b - 1]
                clipped[b] = min(levels[b], min(left, right) + 6)
            }
            levels = clipped
        }
        var out = [Float](repeating: levels[0], count: n)
        guard blocks > 1 else { return out }
        var b = 0
        for i in 0 ..< n {
            let x = Double(i)
            while b < blocks - 2 && x > centers[b + 1] { b += 1 }
            let t = Float(min(max((x - centers[b]) / max(centers[b + 1] - centers[b], 1), 0), 1))
            out[i] = levels[b] + t * (levels[b + 1] - levels[b])
        }
        return out
    }
}

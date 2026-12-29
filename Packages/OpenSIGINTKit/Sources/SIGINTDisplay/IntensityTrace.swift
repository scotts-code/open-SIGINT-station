// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// What the intensity trace beside the waterfall shows, one value per line.
public enum IntensityMetric: String, CaseIterable, Identifiable, Sendable, Codable {
    /// Median level across the band, dB. A broadband burst lifts every bin
    /// and so the median, while strong narrow carriers fill too few bins to
    /// move it: no threshold is needed.
    case median
    /// Share of the band's columns more than `occupancyThresholdDB` above
    /// their own baseline (their median over the lines on screen). Picks up
    /// small wideband rises and ignores steady carriers.
    case occupancy
    /// Total power in the band, dB: the plain integral. Strong carriers
    /// dominate it.
    case totalPower

    public var id: String { rawValue }

    public var name: String {
        switch self {
        case .median: return "Median level"
        case .occupancy: return "Broadband occupancy"
        case .totalPower: return "Total power"
        }
    }

    public var unit: String { self == .occupancy ? "%" : "dB" }
}

/// Which side of the waterfall the trace is drawn on.
public enum TraceSide: String, CaseIterable, Identifiable, Sendable, Codable {
    case off, left, right
    public var id: String { rawValue }
    public var name: String {
        switch self {
        case .off: return "Off"
        case .left: return "Left"
        case .right: return "Right"
        }
    }
}

/// The intensity trace for a run of history lines.
public struct IntensityTrace: Sendable, Equatable {
    /// One value per line, in the order given (NaN where a line does not
    /// cover the band).
    public var values: [Float]
    /// The values' median, so the trace can be drawn as the rise above it.
    public var baseline: Float
    /// Range of `values - baseline` for scaling the drawing.
    public var lowest: Float
    public var highest: Float
    public var metric: IntensityMetric
    /// Indices into `values` where a new settings segment starts (an FFT,
    /// window, rate, tuning or gain change). Each segment is measured
    /// against its own baseline, so `values` are rises above it and
    /// `baseline` is 0 when there is more than one.
    public var breaks: [Int] = []
    /// Values of the segment of the first line only (the newest, as drawn),
    /// for periodicity: a repetition must not be found across a break.
    public var firstSegment: ArraySlice<Float> { values[..<(breaks.first ?? values.count)] }

    /// Columns the computation looks at, at most; wider bands are sampled.
    public static let maximumColumns = 512

    /// - Parameters:
    ///   - lines: the lines, in any order (usually newest first, as drawn).
    ///   - band: frequencies to summarise, hertz.
    public init(lines: [HistoryLine], band: ClosedRange<Double>, metric: IntensityMetric, occupancyThresholdDB: Float = 3) {
        self.init(lines: lines, bands: [band], metric: metric, occupancyThresholdDB: occupancyThresholdDB)
    }

    /// The trace over several bands at once (background zones): their
    /// columns are pooled.
    public init(lines: [HistoryLine], bands: [ClosedRange<Double>], metric: IntensityMetric, occupancyThresholdDB: Float = 3) {
        var starts: [Int] = []
        for i in lines.indices.dropFirst() where lines[i].segment != lines[i - 1].segment { starts.append(i) }
        if starts.isEmpty {
            self = IntensityTrace(single: lines, bands: bands, metric: metric, occupancyThresholdDB: occupancyThresholdDB)
        } else {
            self = IntensityTrace(segmentsOf: lines, starts: starts, bands: bands, metric: metric,
                                  occupancyThresholdDB: occupancyThresholdDB)
        }
    }

    /// Lines of one settings segment.
    private init(single lines: [HistoryLine], bands: [ClosedRange<Double>], metric: IntensityMetric, occupancyThresholdDB: Float) {
        self.metric = metric
        var columns = [[Float]](repeating: [], count: lines.count)
        for band in bands {
            let part = Self.columnLevels(lines: lines, band: band)
            for i in part.indices { columns[i] += part[i] }
        }
        var out = [Float](repeating: .nan, count: lines.count)
        switch metric {
        case .median:
            for (i, row) in columns.enumerated() where !row.isEmpty {
                var sorted = row
                sorted.sort()
                out[i] = sorted[sorted.count / 2]
            }
        case .totalPower:
            for (i, row) in columns.enumerated() where !row.isEmpty {
                var sum = 0.0
                for db in row { sum += pow(10, Double(db) / 10) }
                out[i] = Float(10 * log10(max(sum / Double(row.count), 1e-30)))
            }
        case .occupancy:
            let width = columns.map(\.count).max() ?? 0
            var baselines = [Float](repeating: 0, count: width)
            for c in 0 ..< width {
                var history: [Float] = []
                history.reserveCapacity(columns.count)
                for row in columns where row.count == width { history.append(row[c]) }
                history.sort()
                baselines[c] = history.isEmpty ? 0 : history[history.count / 2]
            }
            for (i, row) in columns.enumerated() where row.count == width && width > 0 {
                var above = 0
                for c in 0 ..< width where row[c] - baselines[c] > occupancyThresholdDB { above += 1 }
                out[i] = 100 * Float(above) / Float(width)
            }
        }
        values = out
        let finite = out.filter(\.isFinite).sorted()
        baseline = metric == .occupancy ? 0 : (finite.isEmpty ? 0 : finite[finite.count / 2])
        lowest = (finite.first ?? 0) - baseline
        highest = (finite.last ?? 0) - baseline
    }

    /// Each segment on its own baseline, stitched together.
    private init(segmentsOf lines: [HistoryLine], starts: [Int], bands: [ClosedRange<Double>], metric: IntensityMetric,
                 occupancyThresholdDB: Float) {
        var values: [Float] = []
        values.reserveCapacity(lines.count)
        let bounds = [0] + starts + [lines.count]
        for k in 0 ..< bounds.count - 1 {
            let part = IntensityTrace(single: Array(lines[bounds[k] ..< bounds[k + 1]]), bands: bands, metric: metric,
                                      occupancyThresholdDB: occupancyThresholdDB)
            for v in part.values { values.append(v.isFinite ? v - part.baseline : v) }
        }
        self.metric = metric
        self.values = values
        breaks = starts
        baseline = 0
        let finite = values.filter(\.isFinite)
        lowest = finite.min() ?? 0
        highest = finite.max() ?? 0
    }

    /// Each line's levels inside `band`, sampled to at most `maximumColumns`.
    static func columnLevels(lines: [HistoryLine], band: ClosedRange<Double>) -> [[Float]] {
        lines.map { line in
            let span = line.span
            let low = max(band.lowerBound, span.lowerBound)
            let high = min(band.upperBound, span.upperBound)
            guard high > low, !line.levels.isEmpty else { return [] }
            let perColumn = (span.upperBound - span.lowerBound) / Double(line.levels.count)
            let first = max(Int(((low - span.lowerBound) / perColumn).rounded(.down)), 0)
            let last = min(Int(((high - span.lowerBound) / perColumn).rounded(.up)), line.levels.count) - 1
            guard last >= first else { return [] }
            let count = last - first + 1
            let step = max(1, count / maximumColumns)
            var row: [Float] = []
            row.reserveCapacity(count / step + 1)
            var i = first
            while i <= last {
                row.append(DisplayHistory.level(byte: line.levels[i]))
                i += step
            }
            return row
        }
    }
}

/// Frequency segments free of signals, for watching the noise floor alone.
public enum BackgroundZones {
    /// Picks up to `count` quiet segments across `span` from the lines given:
    /// columns whose 90th-percentile level stays within `spreadDB` of their
    /// median (nothing comes and goes there) and whose median is near the
    /// lowest (no steady carrier), leaving out `edgeFraction` at each end
    /// where the anti-alias filter rolls off. Each segment is at least
    /// `minimumWidth` hertz.
    public static func quiet(lines: [HistoryLine], span: ClosedRange<Double>, count: Int = 4, columns: Int = 256,
                             spreadDB: Float = 4, edgeFraction: Double = 0.08, minimumWidth: Double = 0) -> [ClosedRange<Double>] {
        guard lines.count >= 8, columns > 4 else { return [] }
        let width = span.upperBound - span.lowerBound
        var medians = [Float](repeating: 0, count: columns)
        var spreads = [Float](repeating: 0, count: columns)
        for c in 0 ..< columns {
            let f0 = span.lowerBound + width * Double(c) / Double(columns)
            let f1 = span.lowerBound + width * Double(c + 1) / Double(columns)
            var values: [Float] = []
            values.reserveCapacity(lines.count)
            for line in lines {
                let levels = DisplayHistory.resample(line, visible: f0 ... f1, columns: 1)
                if let v = levels.first, v > -299 { values.append(v) }
            }
            guard values.count >= 8 else { medians[c] = .infinity; spreads[c] = .infinity; continue }
            values.sort()
            medians[c] = values[values.count / 2]
            spreads[c] = values[(values.count * 9) / 10] - medians[c]
        }
        let edge = Int(Double(columns) * edgeFraction)
        let usable = Array(edge ..< (columns - edge))
        let finite = usable.map { medians[$0] }.filter(\.isFinite).sorted()
        guard !finite.isEmpty else { return [] }
        let floor = finite[finite.count / 4]
        var quiet = [Bool](repeating: false, count: columns)
        for c in usable where spreads[c] <= spreadDB && medians[c] <= floor + 3 { quiet[c] = true }
        // Contiguous runs, widest first.
        var runs: [ClosedRange<Int>] = []
        var c = 0
        while c < columns {
            guard quiet[c] else { c += 1; continue }
            var end = c
            while end + 1 < columns && quiet[end + 1] { end += 1 }
            // One column of guard each side, so a zone never touches a signal.
            if end - c >= 3 { runs.append((c + 1) ... (end - 1)) }
            c = end + 1
        }
        let perColumn = width / Double(columns)
        let zones = runs.sorted { $0.count > $1.count }
            .map { (span.lowerBound + Double($0.lowerBound) * perColumn) ... (span.lowerBound + Double($0.upperBound + 1) * perColumn) }
            .filter { $0.upperBound - $0.lowerBound >= max(minimumWidth, 2 * perColumn) }
        return Array(zones.prefix(count)).sorted { $0.lowerBound < $1.lowerBound }
    }
}

/// The strongest repetition in an evenly sampled series, by autocorrelation.
public struct PeriodicityEstimate: Sendable, Equatable {
    /// Seconds between repeats.
    public var period: Double
    /// Normalized autocorrelation at that lag, 0 to 1: above about 0.3 is a
    /// clear repetition, below 0.15 is likely noise.
    public var strength: Double
    /// Repeats seen in the series.
    public var cycles: Double

    /// - Parameters:
    ///   - values: oldest first, evenly spaced; NaNs are treated as the mean.
    ///   - interval: seconds between values.
    ///   - shortest: shortest period looked for, seconds.
    /// Needs at least three repeats inside the series.
    public init?(values: [Float], interval: Double, shortest: Double = 0.2) {
        let finite = values.filter(\.isFinite)
        guard finite.count >= 16, interval > 0 else { return nil }
        let mean = finite.reduce(0, +) / Float(finite.count)
        let x = values.map { $0.isFinite ? Double($0 - mean) : 0 }
        let n = x.count
        var zero = 0.0
        for v in x { zero += v * v }
        guard zero > 0 else { return nil }
        let minLag = max(2, Int((shortest / interval).rounded(.up)))
        let maxLag = n / 3
        guard maxLag > minLag else { return nil }
        var r = [Double](repeating: 0, count: maxLag + 1)
        for lag in minLag ... maxLag {
            var sum = 0.0
            for i in 0 ..< (n - lag) { sum += x[i] * x[i + lag] }
            // Unbiased: scale for the shorter overlap.
            r[lag] = sum / zero * Double(n) / Double(n - lag)
        }
        // The first local maximum that is close to the highest one, so a
        // multiple of the true period is not picked.
        var best = minLag
        for lag in minLag ... maxLag where r[lag] > r[best] { best = lag }
        guard r[best] > 0 else { return nil }
        // A real repeat dips between peaks: demand the peak stand 0.1 above
        // the lowest point before it. A step or slow drift (high at every
        // lag) then gives nothing instead of a ripple's lag.
        var chosen = -1
        var trough = r[minLag]
        for lag in (minLag + 1) ..< maxLag {
            trough = min(trough, r[lag])
            if r[lag] >= r[lag - 1] && r[lag] >= r[lag + 1] && r[lag] >= 0.8 * r[best] && r[lag] - trough >= 0.1 {
                chosen = lag
                break
            }
        }
        if chosen < 0 {
            guard r[best] - trough >= 0.1, best > minLag else { return nil }
            chosen = best
        }
        // Refine between lags with a parabola through the peak.
        var lag = Double(chosen)
        if chosen > minLag && chosen < maxLag {
            let a = r[chosen - 1], b = r[chosen], c = r[chosen + 1]
            let denominator = a - 2 * b + c
            if denominator < 0 { lag += 0.5 * (a - c) / denominator }
        }
        period = lag * interval
        strength = min(max(r[chosen], 0), 1)
        cycles = Double(n) * interval / period
    }
}

/// The intensity trace kept line by line as lines arrive, so it can be
/// drawn in step with the waterfall, one value per line.
///
/// Values are raw (dB, or % for occupancy); the drawing measures each
/// settings segment against its own baseline. Occupancy compares each
/// column with a slow running baseline of that column (about 10 s).
public struct TraceRing: Sendable {
    /// What the values were computed for; a change means a rebuild.
    public struct Key: Equatable, Sendable {
        public var bands: [ClosedRange<Double>]
        public var metric: IntensityMetric
        public var occupancyThresholdDB: Float
        public init(bands: [ClosedRange<Double>], metric: IntensityMetric, occupancyThresholdDB: Float) {
            self.bands = bands
            self.metric = metric
            self.occupancyThresholdDB = occupancyThresholdDB
        }
    }

    public private(set) var key: Key?
    private var values: [Float] = []
    private var numbers: [Int] = []
    private var segments: [Int] = []
    private var columnBaselines: [Float] = []
    private var baselineSegment = Int.min
    /// Running-baseline weight per line for occupancy.
    public var baselineWeight: Float = 1.0 / 300

    public init() {}

    /// Value of line `number`, if held for the current key.
    public func value(line number: Int) -> (value: Float, segment: Int)? {
        guard !values.isEmpty, number >= 0 else { return nil }
        let i = number % values.count
        guard numbers[i] == number, values[i].isFinite else { return nil }
        return (values[i], segments[i])
    }

    /// Recomputes `lines` (oldest first, with their line numbers) for `key`.
    public mutating func rebuild(key: Key, lines: [(number: Int, line: HistoryLine)], capacity: Int) {
        self.key = key
        let size = max(capacity, 1)
        values = [Float](repeating: .nan, count: size)
        numbers = [Int](repeating: -1, count: size)
        segments = [Int](repeating: 0, count: size)
        columnBaselines = []
        baselineSegment = Int.min
        if key.metric == .occupancy, let newestSegment = lines.last?.line.segment {
            // Start the running baselines at the median of the segment's lines.
            let same = lines.filter { $0.line.segment == newestSegment }.map(\.line)
            let rows = Self.pooled(lines: same, bands: key.bands)
            if let width = rows.last?.count, width > 0 {
                var baselines = [Float](repeating: 0, count: width)
                for c in 0 ..< width {
                    var column: [Float] = []
                    for row in rows where row.count == width { column.append(row[c]) }
                    column.sort()
                    baselines[c] = column.isEmpty ? 0 : column[column.count / 2]
                }
                columnBaselines = baselines
                baselineSegment = newestSegment
            }
        }
        for (number, line) in lines { append(line, number: number) }
    }

    /// Adds one line (call with the current key; does nothing without one).
    public mutating func append(_ line: HistoryLine, number: Int) {
        guard let key, !values.isEmpty, number >= 0 else { return }
        let row = Self.pooled(lines: [line], bands: key.bands).first ?? []
        var value = Float.nan
        if !row.isEmpty {
            switch key.metric {
            case .median:
                value = Self.centralMean(row)
            case .totalPower:
                var sum = 0.0
                for db in row { sum += pow(10, Double(db) / 10) }
                value = Float(10 * log10(max(sum / Double(row.count), 1e-30)))
            case .occupancy:
                if baselineSegment != line.segment || columnBaselines.count != row.count {
                    columnBaselines = row
                    baselineSegment = line.segment
                }
                var above = 0
                for c in row.indices {
                    if row[c] - columnBaselines[c] > key.occupancyThresholdDB { above += 1 }
                    // Only quiet columns pull the baseline, so a burst does not raise it.
                    let step = row[c] - columnBaselines[c]
                    columnBaselines[c] += baselineWeight * min(step, key.occupancyThresholdDB)
                }
                value = 100 * Float(above) / Float(row.count)
            }
        }
        let i = number % values.count
        values[i] = value
        numbers[i] = number
        segments[i] = line.segment
    }

    /// Mean of the middle fifth (40-60 %) of the values: as robust as the
    /// median, but finer than the history's 2/3 dB steps, so the trace does
    /// not jump between two levels.
    static func centralMean(_ row: [Float]) -> Float {
        var sorted = row
        sorted.sort()
        let low = Int(Double(sorted.count) * 0.4), high = max(Int(Double(sorted.count) * 0.6), low + 1)
        var sum: Float = 0
        for i in low ..< min(high, sorted.count) { sum += sorted[i] }
        return sum / Float(min(high, sorted.count) - low)
    }

    static func pooled(lines: [HistoryLine], bands: [ClosedRange<Double>]) -> [[Float]] {
        var rows = [[Float]](repeating: [], count: lines.count)
        for band in bands {
            let part = IntensityTrace.columnLevels(lines: lines, band: band)
            for i in part.indices { rows[i] += part[i] }
        }
        return rows
    }
}

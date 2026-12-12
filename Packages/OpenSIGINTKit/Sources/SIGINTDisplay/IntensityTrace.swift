// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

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
        var chosen = best
        for lag in (minLag + 1) ..< maxLag where r[lag] >= r[lag - 1] && r[lag] >= r[lag + 1] && r[lag] >= 0.8 * r[best] {
            chosen = lag
            break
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

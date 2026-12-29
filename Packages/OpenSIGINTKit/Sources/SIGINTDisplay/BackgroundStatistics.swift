// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// Level statistics of the background, computed from the display history.
///
/// Every line holds 4,096 peak-decimated columns quantised to 2/3 dB
/// (`DisplayHistory`), so these describe the waterfall as recorded, not the
/// raw FFT bins: levels read slightly high where many FFT bins share a
/// column. Only lines with the same frequency span as the newest one are
/// used, so a retune starts a new survey.
public struct BackgroundStatistics: Sendable, Equatable {
    /// Percentiles reported by default: 5, 10, 50, 90 and 95 %.
    public static let defaultPercentiles: [Double] = [0.05, 0.10, 0.50, 0.90, 0.95]

    /// Center frequency of each output column, hertz.
    public var frequencies: [Double]
    /// The percentiles, as fractions (0.5 is the median).
    public var percentiles: [Double]
    /// `curves[p][c]`: level at percentile `percentiles[p]` in column `c`, dB.
    public var curves: [[Float]]
    /// Share of the time each column is above `noiseFloorDB + occupancyThresholdDB`, 0...1.
    public var occupancy: [Float]
    /// For each line used (oldest first): its time and noise floor, dB (the
    /// low percentile of the columns inside the zones, or the whole span).
    public var floorTimes: [Double]
    public var floorDB: [Float]
    /// For each line used: share of columns above the occupancy threshold, 0...1.
    public var lineOccupancy: [Float]
    /// Overall noise floor: the median over columns of their 10th percentile, dB.
    public var noiseFloorDB: Float
    public var occupancyThresholdDB: Float
    /// The frequency span the lines cover, hertz.
    public var span: ClosedRange<Double>
    public var lineCount: Int
    /// Time from the first to the last line used, seconds.
    public var duration: Double
    /// Least-squares slope of the floor against time, dB per hour (nil under a minute).
    public var floorDriftDBPerHour: Float?
    /// Spread of the floor over time: 90th minus 10th percentile, dB.
    public var floorSpreadDB: Float

    /// The curve for a percentile, if it was computed.
    public func curve(_ percentile: Double) -> [Float]? {
        percentiles.firstIndex(where: { abs($0 - percentile) < 1e-9 }).map { curves[$0] }
    }

    /// - Parameters:
    ///   - lines: history lines in any order.
    ///   - columns: output columns across the span (at most the stored 4,096).
    ///   - zones: background zones; the floor uses only their columns (all
    ///     columns but the outer 5 % when empty).
    ///   - floorPercentile: the low percentile across columns that makes a line's floor.
    public init?(lines: [HistoryLine], columns: Int = 1_024, percentiles: [Double] = defaultPercentiles,
                 zones: [ClosedRange<Double>] = [], occupancyThresholdDB: Float = 6, floorPercentile: Double = 0.1) {
        guard let newest = lines.max(by: { $0.time < $1.time }), !newest.levels.isEmpty else { return nil }
        let span = newest.span
        let stored = newest.levels.count
        let used = lines
            .filter { $0.span == span && $0.levels.count == stored && $0.channel == newest.channel }
            .sorted { $0.time < $1.time }
        guard !used.isEmpty else { return nil }
        let width = max(1, min(columns, stored))
        let perOutput = Double(stored) / Double(width)

        // One 256-bin histogram of stored levels per output column.
        var histogram = [UInt32](repeating: 0, count: width * 256)
        for line in used {
            line.levels.withUnsafeBufferPointer { levels in
                for s in 0 ..< stored {
                    let c = min(Int(Double(s) / perOutput), width - 1)
                    histogram[c * 256 + Int(levels[s])] += 1
                }
            }
        }
        func percentile(_ c: Int, _ p: Double) -> Float {
            var total: UInt32 = 0
            for b in 0 ..< 256 { total += histogram[c * 256 + b] }
            guard total > 0 else { return .nan }
            let target = UInt32((p * Double(total)).rounded(.down))
            var cumulative: UInt32 = 0
            for b in 0 ..< 256 {
                cumulative += histogram[c * 256 + b]
                if cumulative > target { return DisplayHistory.level(byte: UInt8(b)) }
            }
            return DisplayHistory.level(byte: 255)
        }
        var curves: [[Float]] = []
        for p in percentiles {
            var curve = [Float](repeating: .nan, count: width)
            for c in 0 ..< width { curve[c] = percentile(c, p) }
            curves.append(curve)
        }
        var tenth = [Float](repeating: 0, count: width)
        for c in 0 ..< width { tenth[c] = percentile(c, 0.1) }
        let noiseFloor = Self.median(tenth.filter(\.isFinite)) ?? DisplayHistory.floorDB
        let thresholdByte = DisplayHistory.byte(level: noiseFloor + occupancyThresholdDB)

        var occupancy = [Float](repeating: 0, count: width)
        for c in 0 ..< width {
            var total: UInt32 = 0, above: UInt32 = 0
            for b in 0 ..< 256 {
                let n = histogram[c * 256 + b]
                total += n
                if b > Int(thresholdByte) { above += n }
            }
            occupancy[c] = total > 0 ? Float(above) / Float(total) : 0
        }

        // Stored columns that make the floor.
        let spanWidth = span.upperBound - span.lowerBound
        var floorColumns: [Int] = []
        if zones.isEmpty {
            floorColumns = Array((stored / 20) ..< (stored - stored / 20))
        } else {
            for s in 0 ..< stored {
                let f = span.lowerBound + spanWidth * (Double(s) + 0.5) / Double(stored)
                if zones.contains(where: { $0.contains(f) }) { floorColumns.append(s) }
            }
            if floorColumns.isEmpty { floorColumns = Array((stored / 20) ..< (stored - stored / 20)) }
        }
        var floorTimes: [Double] = []
        var floorValues: [Float] = []
        var lineOccupancy: [Float] = []
        floorTimes.reserveCapacity(used.count)
        var picked = [UInt8](repeating: 0, count: floorColumns.count)
        for line in used {
            for (i, s) in floorColumns.enumerated() { picked[i] = line.levels[s] }
            picked.sort()
            let index = min(Int(floorPercentile * Double(picked.count)), picked.count - 1)
            floorTimes.append(line.time)
            floorValues.append(DisplayHistory.level(byte: picked[index]))
            var above = 0
            for b in line.levels where b > thresholdByte { above += 1 }
            lineOccupancy.append(Float(above) / Float(stored))
        }

        self.frequencies = (0 ..< width).map { span.lowerBound + spanWidth * (Double($0) + 0.5) / Double(width) }
        self.percentiles = percentiles
        self.curves = curves
        self.occupancy = occupancy
        self.floorTimes = floorTimes
        self.floorDB = floorValues
        self.lineOccupancy = lineOccupancy
        self.noiseFloorDB = noiseFloor
        self.occupancyThresholdDB = occupancyThresholdDB
        self.span = span
        self.lineCount = used.count
        self.duration = (floorTimes.last ?? 0) - (floorTimes.first ?? 0)
        self.floorDriftDBPerHour = Self.slope(times: floorTimes, values: floorValues).map { Float($0 * 3_600) }
        let sortedFloor = floorValues.sorted()
        self.floorSpreadDB = sortedFloor.isEmpty ? 0
            : sortedFloor[min(Int(0.9 * Double(sortedFloor.count)), sortedFloor.count - 1)]
            - sortedFloor[Int(0.1 * Double(sortedFloor.count))]
    }

    static func median(_ values: [Float]) -> Float? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        return sorted[sorted.count / 2]
    }

    /// Least-squares slope (units per second), nil with under a minute of data.
    static func slope(times: [Double], values: [Float]) -> Double? {
        guard times.count >= 3, let first = times.first, let last = times.last, last - first >= 60 else { return nil }
        let n = Double(times.count)
        let meanT = times.reduce(0, +) / n
        var meanV = 0.0
        for v in values { meanV += Double(v) }
        meanV /= n
        var sxy = 0.0, sxx = 0.0
        for i in times.indices {
            let dt = times[i] - meanT
            sxy += dt * (Double(values[i]) - meanV)
            sxx += dt * dt
        }
        return sxx > 0 ? sxy / sxx : nil
    }
}

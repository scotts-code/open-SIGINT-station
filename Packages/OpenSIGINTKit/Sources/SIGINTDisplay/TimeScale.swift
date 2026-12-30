// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// How much time each row of the waterfall stands for: one line, several
/// lines squeezed into a row, or a line stretched over several rows.
///
/// Rows of squeezed lines start at multiples of `linesPerRow` in absolute
/// line numbers. A line therefore always shares its row with the same
/// neighbors, and the picture does not shimmer as lines arrive or scroll.
public struct TimeScale: Equatable, Hashable, Sendable {
    /// Doublings: 0 is one line per row, 1 two lines per row, 2 four;
    /// -1 is two rows per line, and so on.
    public var step: Int

    public init(step: Int = 0) { self.step = min(max(step, -Self.maximumStretch), Self.maximumSqueeze) }

    /// Most a line can be stretched: 8 rows.
    public static let maximumStretch = 3
    /// Most lines a row can hold: 4,096.
    public static let maximumSqueeze = 12

    public var linesPerRow: Int { step > 0 ? 1 << step : 1 }
    private var rowsPerLine: Int { step < 0 ? 1 << -step : 1 }

    /// Different rows a view with `rows` rows at step 0 shows.
    public func shownRows(of rows: Int) -> Int { max(rows / rowsPerLine, 1) }

    /// Lines from the top of such a view to its bottom.
    public func linesOnScreen(rows: Int) -> Int { shownRows(of: rows) * linesPerRow }

    /// The row a line belongs to, counted like line numbers: higher is newer.
    public func row(ofLine number: Int) -> Int { Self.floorDivide(number, linesPerRow) }

    public func lines(inRow row: Int) -> ClosedRange<Int> { row * linesPerRow ... row * linesPerRow + linesPerRow - 1 }

    /// The line at the very top of a view whose top row holds `number`: the
    /// newest its row has room for, which may not have arrived yet.
    public func topLine(holding number: Int) -> Int { lines(inRow: row(ofLine: number)).upperBound }

    /// The most squeezed step that is still of use: the first at which
    /// `lines` lines all fit in `rows` rows.
    public static func largestUsefulStep(lines: Int, rows: Int) -> Int {
        var step = 0
        while step < maximumSqueeze && TimeScale(step: step).linesOnScreen(rows: rows) < lines { step += 1 }
        return step
    }

    static func floorDivide(_ a: Int, _ b: Int) -> Int { a >= 0 ? a / b : -((-a + b - 1) / b) }
}

/// Combines the lines of a squeezed row for drawing.
///
/// Power is averaged over runs of about a second, and the row keeps the
/// strongest of its runs in each column. A plain average over the whole row
/// would wash out a block of a second or two once a row holds many seconds;
/// keeping the strongest single line would raise the noise until faint
/// blocks drown in it.
///
/// Finished runs are kept, so scrolling and new lines only cost what is new.
public struct LineGroups: Sendable {
    /// Lines averaged together, a power of two, so runs fit whole into rows.
    public private(set) var linesPerRun: Int
    private var runs: [Int: [HistoryLine]] = [:]

    public init(linesPerSecond: Double) { linesPerRun = Self.runLength(linesPerSecond: linesPerSecond) }

    /// The power of two nearest one second of lines.
    public static func runLength(linesPerSecond: Double) -> Int {
        guard linesPerSecond.isFinite, linesPerSecond > 1 else { return 1 }
        return 1 << Int(log2(min(linesPerSecond, 4_096)).rounded())
    }

    /// Forgets the runs if the line rate calls for another length.
    public mutating func update(linesPerSecond: Double) {
        let wanted = Self.runLength(linesPerSecond: linesPerSecond)
        guard wanted != linesPerRun else { return }
        linesPerRun = wanted
        runs = [:]
    }

    /// Forgets runs that end before line `number`.
    public mutating func dropRuns(before number: Int) {
        runs = runs.filter { ($0.key + 1) * linesPerRun > number }
    }

    public var heldRuns: Int { runs.count }

    /// What to draw for the lines `numbers` (a row of a `TimeScale`): one
    /// combined line for each part of the spectrum they were tuned to,
    /// newest first. Empty when none of them is held.
    public mutating func combined(_ numbers: ClosedRange<Int>, newest: Int, line: (Int) -> HistoryLine?) -> [HistoryLine] {
        if numbers.count <= linesPerRun {
            return Self.average(numbers.reversed().compactMap(line))
        }
        var parts: [HistoryLine] = []
        let first = TimeScale.floorDivide(numbers.lowerBound, linesPerRun)
        let last = TimeScale.floorDivide(min(numbers.upperBound, newest), linesPerRun)
        guard first <= last else { return [] }
        for run in (first ... last).reversed() {
            if let known = runs[run] {
                parts += known
                continue
            }
            let range = run * linesPerRun ... run * linesPerRun + linesPerRun - 1
            let made = Self.average(range.reversed().compactMap(line))
            // The newest run is still filling up.
            if range.upperBound <= newest { runs[run] = made }
            parts += made
        }
        return Self.strongest(parts)
    }

    /// The level a row of the lines `numbers` shows at one place, from each
    /// line's own there (nil where it has none).
    public static func level(_ numbers: ClosedRange<Int>, linesPerSecond: Double, of level: (Int) -> Float?) -> Float? {
        let length = min(runLength(linesPerSecond: linesPerSecond), numbers.count)
        if length == 1, numbers.count == 1 { return level(numbers.lowerBound) }
        var strongest: Float?
        for start in stride(from: numbers.lowerBound, through: numbers.upperBound, by: length) {
            var sum: Float = 0, count: Float = 0
            for number in start ..< start + length {
                if let db = level(number) {
                    sum += pow(10, db / 10)
                    count += 1
                }
            }
            if count > 0 { strongest = max(strongest ?? -.infinity, 10 * log10(sum / count)) }
        }
        return strongest
    }

    // MARK: Combining

    /// Lines alike enough to combine column by column.
    private struct Placement: Hashable {
        var center: Double?
        var rate: Double
        var columns: Int

        init(_ line: HistoryLine) {
            center = line.centerFrequency
            rate = line.sampleRate
            columns = line.levels.count
        }
    }

    /// `lines` (newest first) sorted by where they were tuned, newest first.
    private static func byPlacement(_ lines: [HistoryLine]) -> [[HistoryLine]] {
        var groups: [[HistoryLine]] = []
        var index: [Placement: Int] = [:]
        for line in lines {
            let placement = Placement(line)
            if let known = index[placement] {
                groups[known].append(line)
            } else {
                index[placement] = groups.count
                groups.append([line])
            }
        }
        return groups
    }

    /// The average power of `lines`, one line per tuning. Everything but
    /// the levels is the newest line's.
    static func average(_ lines: [HistoryLine]) -> [HistoryLine] {
        byPlacement(lines).map { combine($0, by: averageLevels) }
    }

    /// The strongest level of `lines` in each column, one line per tuning.
    static func strongest(_ lines: [HistoryLine]) -> [HistoryLine] {
        byPlacement(lines).map { combine($0, by: strongestLevels) }
    }

    private static func combine(_ lines: [HistoryLine], by combineLevels: ([[UInt8]]) -> [UInt8]) -> HistoryLine {
        guard lines.count > 1 else { return lines[0] }
        var out = lines[0]
        out.levels = combineLevels(lines.map(\.levels))
        // The fine part only where every line has the same one: half a
        // row's lines would understate a block.
        if let detail = out.detail {
            let details = lines.compactMap(\.detail).filter { $0.span == detail.span && $0.levels.count == detail.levels.count }
            if details.count == lines.count {
                out.detail?.levels = combineLevels(details.map(\.levels))
            } else {
                out.detail = nil
            }
        }
        return out
    }

    /// Relative power of each level byte.
    private static let power: [Float] = (0 ... 255).map { pow(10, DisplayHistory.level(byte: UInt8($0)) / 10) }

    private static func averageLevels(_ rows: [[UInt8]]) -> [UInt8] {
        var sums = [Float](repeating: 0, count: rows[0].count)
        power.withUnsafeBufferPointer { power in
            sums.withUnsafeMutableBufferPointer { sums in
                for row in rows {
                    row.withUnsafeBufferPointer { row in
                        for i in 0 ..< sums.count { sums[i] += power[Int(row[i])] }
                    }
                }
            }
        }
        let share = 1 / Float(rows.count)
        return sums.map { DisplayHistory.byte(level: 10 * log10($0 * share)) }
    }

    private static func strongestLevels(_ rows: [[UInt8]]) -> [UInt8] {
        var out = rows[0]
        out.withUnsafeMutableBufferPointer { out in
            for row in rows.dropFirst() {
                row.withUnsafeBufferPointer { row in
                    for i in 0 ..< out.count { out[i] = max(out[i], row[i]) }
                }
            }
        }
        return out
    }
}

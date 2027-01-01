// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// Which history line each row of the waterfall texture holds.
///
/// The texture is a ring indexed by line number: line `n` always lives in
/// row `n mod rows`. Showing a window of lines whose top is line `top`
/// means making sure rows hold `top`, `top - 1`, … `top - rows + 1`. Lines
/// already in place stay, so scrolling by a few lines (or a new live line)
/// writes only those few rows, never the whole texture. That keeps
/// scrolling through the history cheap, and live and scrolled-back views
/// share one texture.
///
/// A zoom, pan or retune leaves every row holding the right line drawn for
/// the old view: such rows are stale. They are still shown (slightly off
/// for a frame or two) until rewritten, which is better than a blank. A
/// row holding another line is never shown: it draws as background until
/// its line is written.
public struct WaterfallSlots: Sendable, Equatable {
    public let rows: Int
    /// Line held in each row; `Int.min` for none.
    private var held: [Int]
    private var stale: [Bool]

    public init(rows: Int) {
        self.rows = max(rows, 1)
        held = [Int](repeating: .min, count: self.rows)
        stale = [Bool](repeating: false, count: self.rows)
    }

    /// The texture row a line belongs in.
    public func row(ofLine number: Int) -> Int {
        let r = number % rows
        return r < 0 ? r + rows : r
    }

    /// Line held in a row, nil if none.
    public func line(inRow row: Int) -> Int? {
        held.indices.contains(row) && held[row] != .min ? held[row] : nil
    }

    /// Whether a line is in its row (stale or not).
    public func holds(_ number: Int) -> Bool { held[row(ofLine: number)] == number }

    /// Whether a line is in its row and drawn for the current view.
    public func holdsFresh(_ number: Int) -> Bool {
        let r = row(ofLine: number)
        return held[r] == number && !stale[r]
    }

    /// Forgets every row (a new texture).
    public mutating func invalidate() {
        for i in held.indices {
            held[i] = .min
            stale[i] = false
        }
    }

    /// Keeps the lines but marks them all for redrawing (zoom, pan, retune).
    public mutating func markAllStale() {
        for i in stale.indices where held[i] != .min { stale[i] = true }
    }

    /// Marks one line for redrawing (a row of several lines got another).
    public mutating func markStale(_ number: Int) {
        let r = row(ofLine: number)
        if held[r] == number { stale[r] = true }
    }

    /// Lines of the window with `top` at its top (and `count` lines, all
    /// rows if not given) that need writing, at most `limit`: first the missing ones, then the stale ones, newest first
    /// in each group.
    public func work(top: Int, count: Int? = nil, limit: Int = .max) -> [Int] {
        var missing: [Int] = []
        var redraw: [Int] = []
        var number = top
        while number > top - min(count ?? rows, rows) && missing.count < limit {
            let r = row(ofLine: number)
            if held[r] != number {
                missing.append(number)
            } else if stale[r] && redraw.count < limit {
                redraw.append(number)
            }
            number -= 1
        }
        return Array((missing + redraw).prefix(limit))
    }

    public mutating func markWritten(_ number: Int) {
        let r = row(ofLine: number)
        held[r] = number
        stale[r] = false
    }

    /// For each row, whether it holds the line the window with `top` at its
    /// top wants there (so the shader may show it).
    public func shown(top: Int) -> [Bool] {
        var out = [Bool](repeating: false, count: rows)
        var number = top
        while number > top - rows {
            let r = row(ofLine: number)
            out[r] = held[r] == number
            number -= 1
        }
        return out
    }
}

/// Precomputed column edges for resampling stored lines onto the screen.
///
/// `DisplayHistory.resample` works out each column's first and last stored
/// column with floating-point math for every line. Lines with the same
/// span and stored width (all lines between retunes) share those edges, so
/// they are computed once here and reused, and the per-line work is a
/// plain byte scan.
public struct ColumnMap: Sendable, Equatable {
    public let span: ClosedRange<Double>
    public let stored: Int
    public let visible: ClosedRange<Double>
    public let columns: Int
    /// First and last stored column of each screen column; first > last
    /// for a column outside the span.
    private var first: [Int32]
    private var last: [Int32]

    public init(span: ClosedRange<Double>, stored: Int, visible: ClosedRange<Double>, columns: Int) {
        self.span = span
        self.stored = stored
        self.visible = visible
        self.columns = max(columns, 0)
        first = [Int32](repeating: 1, count: self.columns)
        last = [Int32](repeating: 0, count: self.columns)
        let spanWidth = span.upperBound - span.lowerBound
        let visibleWidth = visible.upperBound - visible.lowerBound
        guard self.columns > 0, stored > 0, spanWidth > 0, visibleWidth > 0 else { return }
        let perStored = spanWidth / Double(stored)
        for column in 0 ..< self.columns {
            let f0 = visible.lowerBound + visibleWidth * Double(column) / Double(self.columns)
            let f1 = visible.lowerBound + visibleWidth * Double(column + 1) / Double(self.columns)
            if f1 <= span.lowerBound || f0 >= span.upperBound { continue }
            let a = max(Int(((f0 - span.lowerBound) / perStored).rounded(.down)), 0)
            let b = min(max(Int(((f1 - span.lowerBound) / perStored).rounded(.up)) - 1, a), stored - 1)
            guard a <= b else { continue }
            first[column] = Int32(a)
            last[column] = Int32(b)
        }
    }

    /// Whether this map fits a line (same span and stored width).
    public func fits(_ line: HistoryLine) -> Bool {
        line.span == span && line.levels.count == stored
    }

    /// The same result as `DisplayHistory.resample(line, visible:columns:)`.
    public func resample(_ line: HistoryLine, into out: inout [Float]) {
        if out.count != columns { out = [Float](repeating: -300, count: columns) }
        guard line.levels.count == stored else {
            out = DisplayHistory.resample(line, visible: visible, columns: columns)
            return
        }
        line.levels.withUnsafeBufferPointer { levels in
            first.withUnsafeBufferPointer { first in
                last.withUnsafeBufferPointer { last in
                    out.withUnsafeMutableBufferPointer { out in
                        for column in 0 ..< out.count {
                            let a = Int(first[column]), b = Int(last[column])
                            guard a <= b else { out[column] = -300; continue }
                            var peak: UInt8 = 0
                            var i = a
                            while i <= b {
                                if levels[i] > peak { peak = levels[i] }
                                i += 1
                            }
                            out[column] = DisplayHistory.level(byte: peak)
                        }
                    }
                }
            }
        }
    }
}

/// Time labels fixed to waterfall lines: a label sits on the line where the
/// clock passes a round time (every 10 s, every minute…), so it scrolls
/// with the line instead of staying put and changing its text.
public enum TimeTicks {
    /// Intervals offered, seconds.
    public static let intervals: [Double] = [1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 900, 1_800, 3_600, 7_200, 14_400]

    /// The smallest interval that keeps labels at least `minimumSpacing`
    /// points apart, given how many points a second of lines takes.
    public static func interval(pointsPerSecond: Double, minimumSpacing: Double = 70) -> Double {
        guard pointsPerSecond > 0, pointsPerSecond.isFinite else { return intervals.last ?? 3_600 }
        for interval in intervals where interval * pointsPerSecond >= minimumSpacing { return interval }
        return intervals.last ?? 3_600
    }

    public struct Tick: Sendable, Equatable {
        /// The line the label sits on: the first line at or after `time`.
        public var line: Int
        /// The round time, seconds since 2001-01-01.
        public var time: Double
    }

    /// Ticks among lines given newest first as (number, time). A tick goes
    /// on the oldest line at or after each multiple of `interval`, which
    /// the line just older than it falls short of.
    public static func ticks(lines: [(number: Int, time: Double)], interval: Double) -> [Tick] {
        guard interval > 0, lines.count > 1 else { return [] }
        var out: [Tick] = []
        for i in 0 ..< lines.count - 1 {
            let newer = lines[i], older = lines[i + 1]
            let boundary = (newer.time / interval).rounded(.down) * interval
            // The newer line is at or past the boundary and the older one before it.
            if older.time < boundary && newer.time >= boundary {
                out.append(Tick(line: newer.number, time: boundary))
            }
        }
        return out
    }
}

/// Turns scroll distances into whole lines, keeping the remainder, so slow
/// trackpad scrolls move the waterfall instead of rounding to nothing.
public struct ScrollAccumulator: Sendable {
    private var remainder: Double = 0

    public init() {}

    /// Adds `points` of scrolling at `linesPerPoint`; returns whole lines to move.
    public mutating func add(points: Double, linesPerPoint: Double) -> Int {
        remainder += points * linesPerPoint
        // A hair of slack so sums like 10 × 0.3 count as 3, not 2.999….
        let lines = (remainder + (remainder < 0 ? -1e-9 : 1e-9)).rounded(.towardZero)
        remainder -= lines
        return Int(lines)
    }

    public mutating func reset() { remainder = 0 }
}

/// Where the history bar's handle (its scroller thumb) goes on the track.
///
/// The handle stands for the lines on screen, mapped onto the track that
/// spans the whole history. Early on the history is shorter than the
/// screen, so the screen's oldest line lies past the bottom of the track:
/// the handle is clipped to the track (it then fills it) instead of
/// growing past it and spilling up beside the spectrum.
public enum HistoryBarHandle {
    /// Top and height of the handle, given the track's top and bottom and
    /// where the screen's newest and oldest lines map to (either may lie
    /// off the track).
    public static func frame(topY: Double, bottomY: Double, trackTop: Double, trackBottom: Double,
                             minimumHeight: Double = 14) -> (top: Double, height: Double) {
        let trackHeight = max(trackBottom - trackTop, 0)
        let upper = min(max(topY, trackTop), trackBottom)
        let lower = min(max(bottomY, trackTop), trackBottom)
        let height = min(max(lower - upper, minimumHeight), trackHeight)
        let top = min(max(upper, trackTop), trackBottom - height)
        return (top, height)
    }
}

/// Retunes in quick succession (each step of a tuning drag, scroll or
/// held arrow key) make one settings-change mark on the waterfall, not one
/// per step.
public enum RetuneRun {
    /// A retune within this long of the run's latest step joins the run,
    /// however long the run has lasted.
    public static let joinSeconds = 1.5

    /// Whether a retune at `line` joins the run whose latest step was at
    /// `previousStep`.
    public static func joins(line: Int, previousStep: Int, linesPerSecond: Double) -> Bool {
        let window = max(Int((joinSeconds * max(linesPerSecond, 1)).rounded()), 1)
        return line > previousStep && line - previousStep <= window
    }
}

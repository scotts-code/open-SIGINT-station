// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// A cut through an inspector's waterfall, to profile the levels along it.
///
/// One tool: drag a line at any angle (it can follow a sweep or chirp);
/// hold Shift to snap it flat (the spectrum at one moment) or upright
/// (power over time at one frequency). A width turns the line into a
/// rotated box whose cells across are averaged. A click without a drag
/// gives both straight cuts through that point at once.
///
/// Positions are fractions of the picture: x from 0 (lowest frequency) to
/// 1, y from 0 (top, the newest line) to 1 (bottom, the oldest).
public struct WaterfallSlice: Sendable, Equatable {
    public var x0: Double
    public var y0: Double
    public var x1: Double
    public var y1: Double
    /// Cells averaged across the line (1: just the line).
    public var width: Int = 1

    public init(x0: Double, y0: Double, x1: Double, y1: Double) {
        self.x0 = Self.clamp(x0)
        self.y0 = Self.clamp(y0)
        self.x1 = Self.clamp(x1)
        self.y1 = Self.clamp(y1)
    }

    /// A point slice.
    public init(x: Double, y: Double) {
        self.init(x0: x, y0: y, x1: x, y1: y)
    }

    /// The line snapped flat or upright, whichever it is closer to (Shift).
    public func snapped(columns: Int, rows: Int) -> WaterfallSlice {
        var copy = self
        let dx = abs(x1 - x0) * Double(max(columns, 1)), dy = abs(y1 - y0) * Double(max(rows, 1))
        if dx >= dy { copy.y1 = y0 } else { copy.x1 = x0 }
        return copy
    }

    public var isPoint: Bool { abs(x1 - x0) < 1e-6 && abs(y1 - y0) < 1e-6 }

    static func clamp(_ v: Double) -> Double { min(max(v.isFinite ? v : 0, 0), 1) }
}

public extension InspectorMath {
    /// Row of `lines` (newest first) at picture fraction `y`.
    static func row(atFraction y: Double, rows: Int) -> Int {
        guard rows > 0 else { return 0 }
        return min(max(Int(y * Double(rows)), 0), rows - 1)
    }

    /// The line at picture fraction `y`: the spectrum at that moment,
    /// lowest frequency first.
    static func across(_ lines: [[Float]], y: Double) -> [Float] {
        guard !lines.isEmpty else { return [] }
        return lines[row(atFraction: y, rows: lines.count)]
    }

    /// Levels at picture fraction `x` in every line, oldest first: power
    /// over time at that frequency.
    static func down(_ lines: [[Float]], x: Double) -> [Float] {
        guard let width = lines.first?.count, width > 0 else { return [] }
        let column = min(max(Int(x * Double(width)), 0), width - 1)
        return lines.reversed().map { column < $0.count ? $0[column] : -300 }
    }

    /// Levels along a line slice, from its start to its end. With `width`
    /// above 1 the slice is a rotated box: each point averages (in power)
    /// `width` cells across the line, for a steadier profile of a noisy or
    /// swept signal. Shift-snapped slices are just lines with x or y fixed.
    static func along(_ lines: [[Float]], slice: WaterfallSlice, width: Int = 1) -> [Float] {
        guard let columns = lines.first?.count, columns > 0 else { return [] }
        let rows = lines.count
        // Work in cell units so "across" means the same on both axes.
        let dx = (slice.x1 - slice.x0) * Double(columns), dy = (slice.y1 - slice.y0) * Double(rows)
        let length = (dx * dx + dy * dy).squareRoot()
        let steps = min(2_000, max(2, Int(length.rounded(.up)) + 1))
        // Unit vector across the line, in cells (any direction for a point).
        let nx = length > 0 ? -dy / length : 1, ny = length > 0 ? dx / length : 0
        let across = max(width, 1)
        var values = [Float](repeating: -300, count: steps)
        for i in 0 ..< steps {
            let t = Double(i) / Double(steps - 1)
            let cx = slice.x0 * Double(columns) + dx * t
            let cy = slice.y0 * Double(rows) + dy * t
            var sum = 0.0
            var used = 0
            for k in 0 ..< across {
                let offset = Double(k) - Double(across - 1) / 2
                let r = min(max(Int(cy + ny * offset), 0), rows - 1)
                let line = lines[r]
                guard !line.isEmpty else { continue }
                let c = min(max(Int(cx + nx * offset), 0), line.count - 1)
                sum += pow(10, Double(line[c]) / 10)
                used += 1
            }
            if used > 0, sum > 0 { values[i] = Float(10 * log10(sum / Double(used))) }
        }
        return values
    }
}

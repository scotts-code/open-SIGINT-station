// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// Waterfall lines as numbers: levels in dB, one row per line, lowest
/// frequency first.
public struct WaterfallGrid: Sendable {
    /// Row by row, `columns` values each.
    public var levels: [Float]
    public var columns: Int
    /// End of each line, s, increasing. Lines may be missing.
    public var times: [Double]
    /// Frequency of the first column's center and the column spacing, Hz.
    public var firstFrequency: Double
    public var columnWidth: Double

    public var rows: Int { times.count }

    public init(levels: [Float], columns: Int, times: [Double], firstFrequency: Double, columnWidth: Double) {
        precondition(levels.count == columns * times.count)
        self.levels = levels
        self.columns = columns
        self.times = times
        self.firstFrequency = firstFrequency
        self.columnWidth = columnWidth
    }
}

/// Finds faint blocks of signal, a few kHz wide and a few seconds long, on
/// a waterfall.
///
/// Each column's usual level is taken away first, so steady carriers
/// vanish, then each line's. The energy is averaged over boxes of several
/// sizes, and a box counts when its average stands far above what boxes of
/// that size do elsewhere. Its edges are then moved to where the average
/// stands out most. A signal that is on for more than half the time looks
/// like a steady level and is missed.
public struct BurstFinder: Sendable {
    /// Box widths tried, Hz, and lengths, s.
    public var widths: [Double] = [4_000, 8_000, 16_000, 32_000]
    public var lengths: [Double] = [0.8, 1.6, 3.2]
    /// How far a box must stand above others of its size, in standard
    /// deviations.
    public var threshold = 8.0
    /// Levels further than this from a column's usual level count as this
    /// far, dB, so one keyed carrier cannot make a block.
    public var clip: Float = 8
    public var maximumBlocks = 200

    public init() {}

    public func blocks(in grid: WaterfallGrid) -> [BurstBlock] {
        let rows = grid.rows, columns = grid.columns
        guard rows >= 20, columns >= 8, let first = grid.times.first, let last = grid.times.last, last > first else { return [] }
        // The usual step between lines; gaps only make blocks look shorter
        // in lines, and times are read from the lines themselves.
        var steps: [Double] = []
        for i in 1 ..< rows { steps.append(grid.times[i] - grid.times[i - 1]) }
        steps.sort()
        let lineTime = steps[steps.count / 2]
        guard lineTime > 0 else { return [] }

        let flat = leveled(grid)
        // sums[r][c]: total of flat over rows below r and columns below c.
        let stride = columns + 1
        var sums = [Double](repeating: 0, count: (rows + 1) * stride)
        for r in 0 ..< rows {
            var line = 0.0
            for c in 0 ..< columns {
                line += Double(flat[r * columns + c])
                sums[(r + 1) * stride + c + 1] = sums[r * stride + c + 1] + line
            }
        }
        func mean(_ b: Box) -> Double {
            let total = sums[b.r1 * stride + b.c1] - sums[b.r0 * stride + b.c1] - sums[b.r1 * stride + b.c0] + sums[b.r0 * stride + b.c0]
            return total / Double(b.area)
        }

        var found: [(box: Box, score: Double)] = []
        for width in widths {
            let w = Int((width / grid.columnWidth).rounded())
            guard w >= 3, w <= columns / 2 else { continue }
            for length in lengths {
                let h = Int((length / lineTime).rounded())
                guard h >= 5, h <= rows / 2 else { continue }
                var boxes: [Box] = [], means: [Double] = []
                for r in Swift.stride(from: 0, through: rows - h, by: max(1, h / 4)) {
                    for c in Swift.stride(from: 0, through: columns - w, by: max(1, w / 4)) {
                        let b = Box(r0: r, r1: r + h, c0: c, c1: c + w)
                        boxes.append(b)
                        means.append(mean(b))
                    }
                }
                let sorted = means.sorted()
                let middle = sorted[sorted.count / 2]
                var away: [Double] = []
                for m in means { away.append(abs(m - middle)) }
                away.sort()
                let sigma = max(1.4826 * away[away.count / 2], 1e-6)
                for (b, m) in zip(boxes, means) where (m - middle) / sigma > threshold { found.append((b, (m - middle) / sigma)) }
            }
        }
        found.sort { $0.score > $1.score }

        var kept: [Box] = []
        for candidate in found {
            if kept.count == maximumBlocks { break }
            if kept.contains(where: { $0.overlaps(candidate.box) }) { continue }
            let box = refined(candidate.box, rows: rows, columns: columns, mean: mean)
            if kept.contains(where: { $0.overlaps(box) }) { continue }
            guard fills(box, flat: flat, columns: columns, mean: mean(box)) else { continue }
            kept.append(box)
        }
        return kept.map { describe($0, grid: grid, lineTime: lineTime, level: mean($0)) }.sorted { $0.start < $1.start }
    }

    struct Box {
        var r0: Int, r1: Int, c0: Int, c1: Int
        var area: Int { (r1 - r0) * (c1 - c0) }
        func overlaps(_ o: Box) -> Bool { r0 < o.r1 && o.r0 < r1 && c0 < o.c1 && o.c0 < c1 }
    }

    private func leveled(_ grid: WaterfallGrid) -> [Float] {
        let rows = grid.rows, columns = grid.columns
        var flat = grid.levels
        var values = [Float](repeating: 0, count: rows)
        for c in 0 ..< columns {
            for r in 0 ..< rows { values[r] = flat[r * columns + c] }
            values.sort()
            let usual = values[rows / 2]
            for r in 0 ..< rows { flat[r * columns + c] = min(clip, max(-clip, flat[r * columns + c] - usual)) }
        }
        for r in 0 ..< rows {
            let line = flat[r * columns ..< (r + 1) * columns].sorted()
            let usual = line[columns / 2]
            for c in 0 ..< columns { flat[r * columns + c] -= usual }
        }
        return flat
    }

    /// Moves each edge, one at a time, to where the box stands out most:
    /// average times the square root of its area.
    private func refined(_ start: Box, rows: Int, columns: Int, mean: (Box) -> Double) -> Box {
        func score(_ b: Box) -> Double { b.r1 - b.r0 < 3 || b.c1 - b.c0 < 3 ? -.infinity : mean(b) * Double(b.area).squareRoot() }
        var box = start
        var best = score(box)
        for _ in 0 ..< 12 {
            let before = best
            let h = box.r1 - box.r0, w = box.c1 - box.c0
            let edges: [(WritableKeyPath<Box, Int>, Int, Int)] = [(\.r0, h, rows), (\.r1, h, rows), (\.c0, w, columns), (\.c1, w, columns)]
            for (edge, reach, limit) in edges {
                let from = box[keyPath: edge]
                for v in max(0, from - reach) ... min(limit, from + reach) {
                    var b = box
                    b[keyPath: edge] = v
                    let s = score(b)
                    if s > best { (best, box) = (s, b) }
                }
            }
            if best <= before { break }
        }
        return box
    }

    /// The energy is spread over the box's width, not one or two lines.
    private func fills(_ b: Box, flat: [Float], columns: Int, mean: Double) -> Bool {
        var raised = 0
        for c in b.c0 ..< b.c1 {
            var total = 0.0
            for r in b.r0 ..< b.r1 { total += Double(flat[r * columns + c]) }
            if total / Double(b.r1 - b.r0) > 0.4 * mean { raised += 1 }
        }
        return Double(raised) >= 0.7 * Double(b.c1 - b.c0)
    }

    private func describe(_ b: Box, grid: WaterfallGrid, lineTime: Double, level: Double) -> BurstBlock {
        let start = grid.times[b.r0] - lineTime, end = grid.times[b.r1 - 1]
        // Each edge is good to about a line or a column; averaging on the
        // display smears time edges by one or two more.
        let edgeTime = 1.5 * lineTime, edgeFrequency = grid.columnWidth
        let cut = b.r0 == 0 || b.r1 == grid.rows
        let low = grid.firstFrequency + (Double(b.c0) - 0.5) * grid.columnWidth
        let high = grid.firstFrequency + (Double(b.c1) - 0.5) * grid.columnWidth
        let root2 = 2.0.squareRoot()
        return BurstBlock(
            start: start,
            duration: .measured(MeasuredValue(end - start, uncertainty: root2 * edgeTime, unit: .seconds, bound: cut ? .atLeast : .estimate)),
            centerFrequency: .measured(MeasuredValue((low + high) / 2, uncertainty: edgeFrequency / root2, unit: .hertz)),
            width: .measured(MeasuredValue(high - low, uncertainty: root2 * edgeFrequency, unit: .hertz)),
            level: .measured(MeasuredValue(level, uncertainty: 0.5, unit: .decibels)))
    }
}

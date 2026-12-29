// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTMeasure

/// Symbol cursors: a span split into N equal cells, laid over the traces by
/// hand to read a symbol period. The idea is the one inspectrum made
/// familiar; here the result carries an uncertainty, so it can be set
/// against the automatic chip rate estimate.
///
/// Each cursor edge can be placed only to within `edgeResolution` (one
/// sample, or one screen pixel when zoomed out). Treating each edge as
/// uniform over that width gives a standard uncertainty of r/√12 per edge
/// (GUM 4.3.7), √2·r/√12 for the span, and that over N for one period: the
/// more cells the span covers, the better the period is known.
public struct SymbolCursors: Codable, Sendable, Equatable {
    /// Seconds from the start of the channel.
    public var start: Double
    public var end: Double
    /// Number of cells (symbols) between the edges, at least 1.
    public var cells: Int

    public init(start: Double, end: Double, cells: Int) {
        self.start = min(start, end)
        self.end = max(start, end)
        self.cells = max(cells, 1)
    }

    /// Cursors starting at `start` with `cells` cells of one period of
    /// `rate`, for example to begin from the automatic estimate.
    public init(start: Double, rate: Double, cells: Int) {
        let n = max(cells, 1)
        self.init(start: start, end: start + Double(n) / max(rate, .leastNonzeroMagnitude), cells: n)
    }

    public var span: Double { end - start }

    /// Time of each cell edge, start and end included (cells + 1 values).
    public var edges: [Double] {
        (0 ... cells).map { start + span * Double($0) / Double(cells) }
    }

    /// One period, seconds, with its standard uncertainty.
    public func period(edgeResolution: Double) -> Parameter {
        guard span > 0 else { return .notMeasured(reason: "the cursors have no width") }
        let edgeU = max(edgeResolution, 0) / 12.0.squareRoot()
        let spanU = 2.0.squareRoot() * edgeU
        return .measured(MeasuredValue(span / Double(cells), uncertainty: spanU / Double(cells), unit: .seconds))
    }

    /// Symbol rate, symbols per second, with its standard uncertainty
    /// (first-order propagation through 1/T).
    public func rate(edgeResolution: Double) -> Parameter {
        guard let period = period(edgeResolution: edgeResolution).value, period.value > 0 else {
            return .notMeasured(reason: "the cursors have no width")
        }
        let rate = 1 / period.value
        return .measured(MeasuredValue(rate, uncertainty: period.standardUncertainty * rate * rate, unit: .hertz))
    }

    /// How far the cursor rate is from another estimate, in combined
    /// standard uncertainties (|z| ≤ 2 agrees at about 95 %). Nil when
    /// either has no value or both uncertainties are zero.
    public func agreement(with other: Parameter, edgeResolution: Double) -> Double? {
        guard let mine = rate(edgeResolution: edgeResolution).value, let theirs = other.value else { return nil }
        let u = quadratureSum(mine.standardUncertainty, theirs.standardUncertainty)
        guard u > 0 else { return nil }
        return (mine.value - theirs.value) / u
    }
}

/// One IQ point, scaled to unit RMS.
public struct ConstellationPoint: Sendable, Equatable {
    public var i: Float
    public var q: Float

    public init(i: Float, q: Float) {
        self.i = i
        self.q = q
    }
}

/// Points for a constellation plot: IQ samples inside the bursts, with a
/// carrier offset turned out and scaled to unit RMS, thinned evenly.
public enum Constellation {
    public static func points(samples: [Float], sampleRate: Double, bursts: [Burst], offsetHz: Double = 0,
                              maximumPoints: Int = 2_000) -> [ConstellationPoint] {
        let count = samples.count / 2
        var ranges = bursts.map { max($0.start, 0) ..< min($0.end, count) }.filter { !$0.isEmpty }
        if ranges.isEmpty, count > 0 { ranges = [0 ..< count] }
        let total = ranges.reduce(0) { $0 + $1.count }
        guard total > 0, maximumPoints > 0 else { return [] }
        let step = max(total / maximumPoints, 1)
        var out: [ConstellationPoint] = []
        out.reserveCapacity(min(total, maximumPoints))
        var power: Double = 0
        var seen = 0
        for range in ranges {
            var n = range.lowerBound
            while n < range.upperBound {
                defer { n += 1; seen += 1 }
                guard seen % step == 0 else { continue }
                let i = Double(samples[2 * n]), q = Double(samples[2 * n + 1])
                let angle = -2 * Double.pi * offsetHz * Double(n) / sampleRate
                let c = cos(angle), s = sin(angle)
                let ri = i * c - q * s, rq = i * s + q * c
                power += ri * ri + rq * rq
                out.append(ConstellationPoint(i: Float(ri), q: Float(rq)))
            }
        }
        let rms = (power / Double(max(out.count, 1))).squareRoot()
        guard rms > 0 else { return out }
        let scale = Float(1 / rms)
        return out.map { ConstellationPoint(i: $0.i * scale, q: $0.q * scale) }
    }
}

// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTIonosphere

/// What the Ionosphere window's plot shows.
public enum IonospherePlotKind: String, CaseIterable, Identifiable, Sendable {
    case tec, waves, roti

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .tec: return "TEC Change"
        case .waves: return "Waves"
        case .roti: return "ROTI"
        }
    }

    /// Vertical ranges to choose from, by the highest value. ROTI's
    /// logarithmic scale always fits.
    public var fullScales: [Double] {
        switch self {
        case .tec: return [5, 10, 20, 50, 100, 200, 500]
        case .waves: return [0.2, 0.5, 1, 2, 3, 5, 10, 20, 50]
        case .roti: return []
        }
    }

    public var unit: String { self == .roti ? "TECU/min" : "TECU" }

    public var explanation: String {
        switch self {
        case .tec:
            return "Electrons between the station and each satellite, counted from the lowest value of each pass. Most of the "
                + "slow curve is the satellite's own motion: a low satellite is seen through more of the ionosphere."
        case .waves:
            return "The same with changes slower than about an hour taken away. Traveling waves show as ripples of 0.1 to 1 TECU "
                + "that repeat every 10 to 60 minutes. A solar flare is a small step on every satellite at once."
        case .roti:
            return "How unevenly TEC changes within five minutes, on a logarithmic scale. Quiet is below 0.1. Values above 0.5 on "
                + "several satellites point to irregularities that make signals fade. One satellite alone is often a reflection or a low pass."
        }
    }
}

/// The plot's lines and scales, without any drawing, so it can be tested.
struct IonospherePlot: Sendable {
    struct Point: Sendable, Equatable {
        var time: Double
        var value: Double
    }

    struct Line: Sendable, Identifiable {
        var satellite: GNSSSatellite
        /// Split where the line must not be joined.
        var runs: [[Point]]
        var id: String { satellite.description }
    }

    struct Nearest: Equatable {
        var satellite: String
        var point: Point
    }

    let kind: IonospherePlotKind
    let lines: [Line]
    /// Median over all satellites (ROTI only).
    let median: [Point]
    let time: ClosedRange<Double>
    let values: ClosedRange<Double>
    let valueTicks: [Double]
    /// Some values lie beyond a range set by hand.
    let isCut: Bool

    /// - Parameter fullScale: the highest value shown; nil fits the data.
    init?(_ result: TECResult, kind: IonospherePlotKind, fullScale: Double? = nil) {
        guard let range = result.timeRange else { return nil }
        self.kind = kind
        time = range.lowerBound ... max(range.upperBound, range.lowerBound + 60)
        lines = result.satellites.map { Line(satellite: $0.satellite, runs: Self.runs($0, kind: kind)) }.filter { !$0.runs.isEmpty }
        median = kind == .roti ? result.windows.filter { $0.satellites >= 3 }.map { Point(time: $0.time, value: $0.median) } : []

        let all = lines.flatMap { line in line.runs.flatMap { run in run.map(\.value) } }
        switch kind {
        case .tec:
            let top = fullScale ?? Self.fitted(max(all.max() ?? 0, 1))
            values = 0 ... top
            valueTicks = Self.ticks(0 ... top)
        case .waves:
            // Symmetric, so that zero stays in the middle.
            let top = fullScale ?? Self.fitted(max(all.map(abs).max() ?? 0, 0.2))
            values = -top ... top
            valueTicks = Self.ticks(-top ... top)
        case .roti:
            var top = 1.0
            while top < all.max() ?? 0 { top *= 10 }
            values = 0.01 ... top
            var ticks: [Double] = []
            var tick = 0.01
            while tick <= top * 1.001 {
                ticks.append(tick)
                tick *= 10
            }
            valueTicks = ticks
        }
        let shown = values
        isCut = kind != .roti && all.contains { !shown.contains($0) }
    }

    private static func runs(_ satellite: SatelliteTEC, kind: IonospherePlotKind) -> [[Point]] {
        var runs: [[Point]] = []
        var run: [Point] = []
        func end() {
            if !run.isEmpty { runs.append(run) }
            run = []
        }
        if kind == .roti {
            for p in satellite.roti {
                if let last = run.last, p.time - last.time > 301 { end() }
                run.append(Point(time: p.time, value: p.value))
            }
        } else {
            var stretch: Int?
            for p in satellite.points {
                if p.stretch != stretch { end() }
                stretch = p.stretch
                if let value = kind == .tec ? p.change : p.variation {
                    run.append(Point(time: p.time, value: value))
                } else {
                    end()
                }
            }
        }
        end()
        return runs
    }

    // MARK: Scales

    /// 0 at the left edge, 1 at the right.
    func x(_ t: Double) -> Double { (t - time.lowerBound) / (time.upperBound - time.lowerBound) }

    /// 0 at the bottom, 1 at the top. ROTI is on a logarithmic scale.
    func y(_ value: Double) -> Double {
        if kind == .roti {
            return log10(max(value, values.lowerBound) / values.lowerBound) / log10(values.upperBound / values.lowerBound)
        }
        return (value - values.lowerBound) / (values.upperBound - values.lowerBound)
    }

    /// The next 1, 2 or 5 times a power of ten.
    static func ceiling(_ value: Double) -> Double {
        guard value > 0, value.isFinite else { return 1 }
        let power = pow(10, log10(value).rounded(.down))
        for factor in [1.0, 2, 5] where value <= factor * power * 1.000_001 { return factor * power }
        return 10 * power
    }

    /// The next round value for the end of an axis, in finer steps than
    /// `ceiling` so that little of the plot is left empty.
    static func fitted(_ value: Double) -> Double {
        guard value > 0, value.isFinite else { return 1 }
        let power = pow(10, log10(value).rounded(.down))
        for factor in [1.0, 1.5, 2, 3, 4, 5, 6, 8] where value <= factor * power * 1.000_001 { return factor * power }
        return 10 * power
    }

    /// Three to eleven round values, one of them at the top end when a round
    /// step allows it.
    static func ticks(_ range: ClosedRange<Double>) -> [Double] {
        let smallest = ceiling((range.upperBound - range.lowerBound) / 10)
        let steps = [smallest, ceiling(smallest * 1.5), ceiling(smallest * 3)]
        let step = steps.first { abs((range.upperBound / $0).rounded() - range.upperBound / $0) < 1e-6 } ?? smallest
        let first = Int((range.lowerBound / step).rounded(.up)), last = Int((range.upperBound / step + 1e-6).rounded(.down))
        return (first ... max(first, last)).map { Double($0) * step }
    }

    /// Whole minutes, hours or days, at most 12 across.
    var timeTicks: [Double] {
        let total = time.upperBound - time.lowerBound
        let steps: [Double] = [10, 30, 60, 300, 600, 1_800, 3_600, 7_200, 10_800, 21_600, 43_200, 86_400]
        let step = steps.first { total / $0 <= 12 } ?? 864_000
        let first = (time.lowerBound / step).rounded(.up)
        return stride(from: first * step, through: time.upperBound, by: step).map { $0 }
    }

    static func text(value: Double) -> String {
        if value != 0, abs(value) < 0.1 { return String(format: "%.2f", value) }
        return abs(value) < 10 && value != value.rounded() ? String(format: "%.1f", value) : String(format: "%.0f", value)
    }

    // MARK: Pointing

    /// The point nearest the pointer within 16 points of it, `only` one
    /// satellite when given.
    func nearest(x: Double, y: Double, width: Double, height: Double, only: String? = nil) -> Nearest? {
        guard width > 0, height > 0 else { return nil }
        let reach = 16.0
        var best = reach * reach
        var found: Nearest?
        let seconds = (time.upperBound - time.lowerBound) / width
        let from = time.lowerBound + (x - reach) * seconds, to = time.lowerBound + (x + reach) * seconds
        for line in lines where only == nil || line.id == only {
            for run in line.runs {
                guard let first = run.first, let last = run.last, last.time >= from, first.time <= to else { continue }
                var low = 0, high = run.count
                while low < high {
                    let middle = (low + high) / 2
                    if run[middle].time < from { low = middle + 1 } else { high = middle }
                }
                while low < run.count, run[low].time <= to {
                    // Values cut off by the range are not drawn.
                    guard kind == .roti || values.contains(run[low].value) else {
                        low += 1
                        continue
                    }
                    let dx = self.x(run[low].time) * width - x, dy = (1 - self.y(run[low].value)) * height - y
                    let distance = dx * dx + dy * dy
                    if distance < best {
                        best = distance
                        found = Nearest(satellite: line.id, point: run[low])
                    }
                    low += 1
                }
            }
        }
        return found
    }
}

/// Text for times on a file's own time scale.
enum IonosphereTime {
    private static func pad(_ n: Int) -> String { (n < 10 ? "0" : "") + String(n) }

    static func clock(_ time: Double, seconds: Bool = false) -> String {
        let day = Int(time.rounded()) % 86_400
        return pad(day / 3_600) + ":" + pad(day / 60 % 60) + (seconds ? ":" + pad(day % 60) : "")
    }

    static func day(_ time: Double) -> String {
        Date(timeIntervalSince1970: time).formatted(.iso8601.year().month().day())
    }

    /// The name of the time scale and how far it is from UTC.
    static func help(_ system: String) -> String {
        switch system {
        case "GLO": return "Times are UTC, as in the file."
        case "BDT": return "Times are BeiDou time, as in the file: 4 seconds ahead of UTC since 2017."
        default: return "Times are GPS time, as in the file: 18 seconds ahead of UTC since 2017."
        }
    }

    static func name(_ system: String) -> String {
        switch system {
        case "GLO": return "UTC"
        case "BDT": return "BeiDou time"
        default: return "GPS time"
        }
    }
}

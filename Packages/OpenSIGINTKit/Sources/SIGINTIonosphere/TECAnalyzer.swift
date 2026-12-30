// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// Electron content along the path to one satellite at one time.
public struct TECPoint: Sendable, Equatable {
    /// Seconds since 1970 on the file's time scale.
    public var time: Double
    /// Electron content above the pass's lowest value, in TECU. The
    /// absolute amount can't be known without the satellite's and the
    /// receiver's own delays.
    public var change: Double
    /// What is left after a one-hour smooth curve is taken away: waves,
    /// flares and storm structure. Nil near the ends of a stretch.
    public var variation: Double?
    /// Points of one stretch were tracked without a break.
    public var stretch: Int
    /// Points of one pass may be joined across breaks.
    public var pass: Int
}

/// Rate of TEC index over one five-minute window.
public struct ROTIPoint: Sendable, Equatable {
    /// Middle of the window.
    public var time: Double
    /// TECU per minute.
    public var value: Double
}

/// One satellite's results.
public struct SatelliteTEC: Sendable, Equatable, Identifiable {
    public var satellite: GNSSSatellite
    public var pair: FrequencyPair
    public var points: [TECPoint]
    public var roti: [ROTIPoint]
    /// Times the count of cycles was lost within a pass.
    public var breaks: Int
    /// Scatter of a single value from one epoch to the next (k = 1), in
    /// TECU, nil when too little was tracked. An upper limit on the
    /// receiver's noise: real fast changes are in it too.
    public var noise: Double?

    public var id: String { satellite.description }
    public var highestROTI: ROTIPoint? { roti.max { $0.value < $1.value } }
    /// The ROTI that noise alone would give (k = 1).
    public var rotiFloor: Double? { noise.map { $0 * 2.0.squareRoot() / (TECAnalyzer.rotiStep / 60) } }
}

/// The whole file's results.
public struct TECResult: Sendable, Equatable {
    public struct Window: Sendable, Equatable {
        public var time: Double
        public var median: Double
        public var highest: Double
        public var satellites: Int
    }

    public struct Summary: Sendable, Equatable {
        public var median: Double
        /// 95% of the values are below this.
        public var upper: Double
        public var highest: Double
        public var highestTime: Double
        public var highestSatellite: GNSSSatellite
    }

    public var satellites: [SatelliteTEC] = []
    /// ROTI over all satellites, per five-minute window.
    public var windows: [Window] = []
    /// ROTI over the whole file, nil when none could be measured.
    public var summary: Summary?
    public var timeRange: ClosedRange<Double>?
    public var notes: [String] = []

    public init() {}
}

/// Turns dual-frequency carrier phase into electron content.
///
/// The ionosphere advances a carrier of frequency f by 40.308 TEC / f^2
/// meters, so the difference between two carriers is proportional to TEC
/// and everything the carriers share (distance, clocks, troposphere) drops
/// out. The phase counts from an unknown whole number of cycles, so only
/// changes within an unbroken stretch are exact.
public struct TECAnalyzer: Sendable {
    /// Leave out ROTI from signals weaker than this, in dB-Hz. It stands in
    /// for the usual elevation limit, which would need the satellites'
    /// orbits: low satellites are weak and reflections disturb them.
    public var minimumSignal = 38.0

    public init(minimumSignal: Double = 38) { self.minimumSignal = minimumSignal }

    /// e^2 / (8 pi^2 epsilon0 m), in m^3/s^2, times 1e16 electrons per m^2.
    static let constant = 40.3082e16
    /// ROTI from 30-second steps over five minutes, the usual definition
    /// (Pi and others, Geophysical Research Letters 24, 1997).
    static let rotiStep = 30.0
    static let rotiWindow = 300.0
    static let rotiMinimumSteps = 8
    /// ROTI from here up is commonly taken as a sign of irregularities a
    /// few kilometers across (Ma and Maruyama, Geophysical Research Letters
    /// 33, 2006).
    public static let disturbedROTI = 0.5
    /// A longer silence starts a new pass.
    static let passGap = 1_200.0
    /// Shorter stretches are mostly noise at the horizon.
    static let minimumStretch = 300.0
    static let trendHalfWidth = 1_800.0
    static let trendMinimumHalfWidth = 900.0

    /// Meters of difference between the two carriers per TECU.
    public static func metersPerTECU(_ pair: FrequencyPair) -> Double {
        constant * (1 / (pair.secondHz * pair.secondHz) - 1 / (pair.firstHz * pair.firstHz))
    }

    public func analyze(_ file: GNSSObservations) -> TECResult {
        var result = TECResult()
        result.notes = file.notes
        result.timeRange = file.timeRange
        let interval = file.interval ?? Self.rotiStep
        var noSignal = false
        for track in file.tracks {
            if track.signal.allSatisfy(\.isNaN) { noSignal = true }
            if let satellite = analyze(track, interval: interval) { result.satellites.append(satellite) }
        }
        if interval > Self.rotiStep {
            result.notes.append("ROTI needs a value at least every 30 seconds; this file has one every \(Int(interval.rounded())) seconds.")
        }
        if noSignal {
            result.notes.append("Some satellites have no signal strength in the file, so weak signals could not be left out of their ROTI.")
        }
        summarize(&result)
        return result
    }

    private func summarize(_ result: inout TECResult) {
        var windows: [Double: [Double]] = [:]
        var all: [Double] = []
        var highest: (ROTIPoint, GNSSSatellite)?
        for satellite in result.satellites {
            for point in satellite.roti {
                windows[point.time, default: []].append(point.value)
                all.append(point.value)
                if point.value > highest?.0.value ?? -1 { highest = (point, satellite.satellite) }
            }
        }
        result.windows = windows.map { (time: Double, values: [Double]) -> TECResult.Window in
            TECResult.Window(time: time, median: Self.quantile(values, 0.5), highest: values.max() ?? 0, satellites: values.count)
        }.sorted { $0.time < $1.time }
        if let highest {
            result.summary = TECResult.Summary(median: Self.quantile(all, 0.5), upper: Self.quantile(all, 0.95), highest: highest.0.value,
                                               highestTime: highest.0.time, highestSatellite: highest.1)
        }
    }

    // MARK: One satellite

    /// Epochs with both carriers.
    private struct Series {
        var time: [Double] = []
        /// From carrier phase, with an unknown offset per stretch.
        var tec: [Double] = []
        /// From the codes: noisy, but with one offset for the whole file.
        var codeTEC: [Double] = []
        /// Melbourne-Wübbena combination in cycles of the difference
        /// frequency: constant while no cycle is lost.
        var wideLane: [Double] = []
        var signal: [Double] = []
        var lost: [Bool] = []
    }

    private func series(_ track: SatelliteTrack) -> Series {
        let f1 = track.pair.firstHz, f2 = track.pair.secondHz
        let lambda1 = 299_792_458 / f1, lambda2 = 299_792_458 / f2
        let scale = Self.metersPerTECU(track.pair)
        let ratio = (f1 - f2) / (f1 + f2)
        var s = Series()
        var lost = false
        for i in track.times.indices {
            // A warning on an epoch that can't be used still counts.
            lost = lost || track.lostLock[i]
            guard !track.phase1[i].isNaN, !track.phase2[i].isNaN else { continue }
            s.time.append(track.times[i])
            s.tec.append((track.phase1[i] * lambda1 - track.phase2[i] * lambda2) / scale)
            s.codeTEC.append((track.code2[i] - track.code1[i]) / scale)
            s.wideLane.append(track.phase1[i] - track.phase2[i] - ratio * (track.code1[i] / lambda1 + track.code2[i] / lambda2))
            s.signal.append(track.signal[i])
            s.lost.append(lost)
            lost = false
        }
        return s
    }

    private func analyze(_ track: SatelliteTrack, interval: Double) -> SatelliteTEC? {
        let s = series(track)
        let all = Self.stretches(s, interval: interval)
        let kept = all.filter { s.time[$0.upperBound - 1] - s.time[$0.lowerBound] >= Self.minimumStretch && $0.count >= 6 }
        guard !kept.isEmpty else { return nil }

        var points: [TECPoint] = []
        var noises: [Double] = []
        var rates: [Int: [Double]] = [:]
        var breaks = 0, pass = 0
        var passStart = 0
        var offset = 0.0
        for (number, stretch) in kept.enumerated() {
            let picked = Self.thin(s, stretch, interval: interval)
            let level = Self.level(s, stretch)
            if number > 0 {
                let previous = kept[number - 1]
                if s.time[stretch.lowerBound] - s.time[previous.upperBound - 1] > Self.passGap {
                    Self.settle(&points, from: passStart)
                    passStart = points.count
                    pass += 1
                } else {
                    breaks += 1
                }
            }
            // Codes carry one offset through breaks. Without them the
            // stretches of a pass are joined end to end.
            if let level {
                offset = level
            } else {
                offset = points.count > passStart ? points[points.count - 1].change - s.tec[picked[0]] : -s.tec[picked[0]]
            }
            let trend = Self.variations(picked.map { s.time[$0] }, picked.map { s.tec[$0] })
            for (k, i) in picked.enumerated() {
                points.append(TECPoint(time: s.time[i], change: s.tec[i] + offset, variation: trend[k], stretch: number, pass: pass))
            }
            if let noise = Self.noise(s.tec[stretch]) { noises.append(noise) }
            if interval <= Self.rotiStep { rate(s, picked, into: &rates) }
        }
        Self.settle(&points, from: passStart)

        let roti = rates.compactMap { (window: Int, values: [Double]) -> ROTIPoint? in
            guard values.count >= Self.rotiMinimumSteps else { return nil }
            let mean = values.reduce(0, +) / Double(values.count)
            let variance = values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(values.count)
            return ROTIPoint(time: (Double(window) + 0.5) * Self.rotiWindow, value: variance.squareRoot())
        }.sorted { $0.time < $1.time }
        return SatelliteTEC(satellite: track.satellite, pair: track.pair, points: points, roti: roti, breaks: breaks,
                            noise: noises.isEmpty ? nil : Self.quantile(noises, 0.5))
    }

    /// Counts a pass's values from its lowest.
    private static func settle(_ points: inout [TECPoint], from start: Int) {
        guard let lowest = points[start...].map(\.change).min() else { return }
        for i in start ..< points.count { points[i].change -= lowest }
    }

    /// Epochs on the 30-second grid, or all of them when they are sparser.
    private static func thin(_ s: Series, _ stretch: Range<Int>, interval: Double) -> [Int] {
        guard interval < rotiStep else { return Array(stretch) }
        var picked: [Int] = []
        var last = -Double.infinity
        for i in stretch {
            let slot = (s.time[i] / rotiStep).rounded()
            if slot != last, abs(s.time[i] - slot * rotiStep) <= interval * 0.5 + 1e-6 {
                picked.append(i)
                last = slot
            }
        }
        return picked.isEmpty ? [stretch.lowerBound] : picked
    }

    private func rate(_ s: Series, _ picked: [Int], into rates: inout [Int: [Double]]) {
        for k in 1 ..< max(picked.count, 1) {
            let a = picked[k - 1], b = picked[k]
            let step = s.time[b] - s.time[a]
            // NaN (no signal strength in the file) passes.
            guard abs(step - Self.rotiStep) < 1, !(s.signal[a] < minimumSignal), !(s.signal[b] < minimumSignal) else { continue }
            let window = Int(((s.time[a] + s.time[b]) / 2 / Self.rotiWindow).rounded(.down))
            rates[window, default: []].append((s.tec[b] - s.tec[a]) / (step / 60))
        }
    }

    /// Offset that puts a stretch on the codes' scale: the median over it.
    private static func level(_ s: Series, _ stretch: Range<Int>) -> Double? {
        let differences = stretch.compactMap { i -> Double? in
            let d = s.codeTEC[i] - s.tec[i]
            return d.isNaN ? nil : d
        }
        return differences.count * 2 >= stretch.count ? quantile(differences, 0.5) : nil
    }

    /// Scatter per value from third differences, which a smooth curve
    /// leaves near zero and white noise raises by sqrt(1 + 9 + 9 + 1).
    static func noise(_ values: ArraySlice<Double>) -> Double? {
        guard values.count >= 12 else { return nil }
        let v = Array(values)
        let third = (3 ..< v.count).map { (i: Int) -> Double in abs(v[i] - 3 * v[i - 1] + 3 * v[i - 2] - v[i - 3]) }
        return quantile(third, 0.5) * 1.4826 / 20.0.squareRoot()
    }

    // MARK: Breaks

    /// Splits at gaps and wherever a cycle was lost.
    private static func stretches(_ s: Series, interval: Double) -> [Range<Int>] {
        var result: [Range<Int>] = []
        var start = 0
        for i in 0 ..< s.time.count {
            let isEnd = i + 1 == s.time.count
            if isEnd || s.lost[i + 1] || s.time[i + 1] - s.time[i] > 2.5 * interval {
                var from = start
                for slip in slips(s, start ..< (i + 1), interval: interval) {
                    result.append(from ..< slip)
                    from = slip
                }
                result.append(from ..< (i + 1))
                start = i + 1
            }
        }
        return result
    }

    /// Cycle slips the receiver did not report: indices where a new count
    /// starts. Two tests, because each is blind to slips the other sees:
    /// - TEC jumps in one step while the steps around it are small. During a
    ///   storm the steps around it are large too, and nothing is cut.
    /// - The wide-lane combination, which the ionosphere does not move,
    ///   settles at a new value (as in Blewitt, Geophysical Research Letters
    ///   17, 1990).
    private static func slips(_ s: Series, _ run: Range<Int>, interval: Double) -> [Int] {
        guard run.count >= 6 else { return [] }
        var found = Set<Int>()
        let steps = run.dropFirst().map { s.tec[$0] - s.tec[$0 - 1] } // steps[k] leads to run.lowerBound + k + 1
        func excess(_ k: Int) -> (size: Double, scale: Double) {
            let near = (max(0, k - 5) ... min(steps.count - 1, k + 5)).filter { $0 != k }.map { steps[$0] }
            let middle = quantile(near, 0.5)
            return (abs(steps[k] - middle), 1.4826 * quantile(near.map { abs($0 - middle) }, 0.5))
        }
        for k in steps.indices {
            // One lost cycle on both carriers moves TEC by 0.5 TECU (L1/L2).
            if abs(steps[k]) < 0.1 { continue }
            let e = excess(k)
            if e.size > max(0.4, 8 * e.scale) { found.insert(run.lowerBound + k + 1) }
        }

        let width = min(max(Int(300 / interval), 10), 60)
        guard run.count >= 2 * width, !run.contains(where: { s.wideLane[$0].isNaN }) else { return found.sorted() }
        // Values relative to the first keep the sums small.
        var sum = [0.0], squares = [0.0]
        for i in run {
            let v = s.wideLane[i] - s.wideLane[run.lowerBound]
            sum.append(sum[sum.count - 1] + v)
            squares.append(squares[squares.count - 1] + v * v)
        }
        let n = Double(width)
        func jump(_ k: Int) -> Double { // new value from offset k on
            let a = (sum[k] - sum[k - width]) / n, b = (sum[k + width] - sum[k]) / n
            let va = max((squares[k] - squares[k - width]) / n - a * a, 0), vb = max((squares[k + width] - squares[k]) / n - b * b, 0)
            let size = abs(b - a)
            // Six standard errors: a day has thousands of places to be wrong.
            return size > 0.7 && size > 6 * ((va + vb) / n).squareRoot() ? size : 0
        }
        var k = width
        while k <= run.count - width {
            guard jump(k) > 0 else {
                k += 1
                continue
            }
            let end = min(k + width, run.count - width)
            let peak = (k ... end).max { jump($0) < jump($1) } ?? k
            // The mean's step is only good to an epoch or two; the TEC step
            // beside it is sharper.
            let near = (max(1, peak - 2) ... min(run.count - 1, peak + 2)).max { excess($0 - 1).size < excess($1 - 1).size } ?? peak
            let index = run.lowerBound + near
            if !found.contains(where: { abs($0 - index) <= 3 }) { found.insert(index) }
            k = peak + width
        }
        return found.sorted()
    }

    // MARK: Slow trend

    /// Each value minus a parabola fitted to the hour around it, evaluated
    /// in the middle (Savitzky and Golay, 1964). It keeps changes faster
    /// than about an hour and takes away the satellite's motion and the
    /// daily cycle.
    static func variations(_ time: [Double], _ value: [Double]) -> [Double?] {
        guard let first = time.first, let last = time.last else { return [] }
        var from = 0
        return time.indices.map { i -> Double? in
            let half = min(trendHalfWidth, time[i] - first, last - time[i])
            guard half >= trendMinimumHalfWidth else { return nil }
            from = min(from, i)
            while from > 0, time[from - 1] >= time[i] - half { from -= 1 }
            while time[from] < time[i] - half { from += 1 }
            var n = 0.0, x1 = 0.0, x2 = 0.0, x3 = 0.0, x4 = 0.0, y0 = 0.0, y1 = 0.0, y2 = 0.0
            var j = from
            while j < time.count, time[j] <= time[i] + half {
                let x = (time[j] - time[i]) / half, y = value[j] - value[i], xx = x * x
                n += 1; x1 += x; x2 += xx; x3 += xx * x; x4 += xx * xx
                y0 += y; y1 += x * y; y2 += xx * y
                j += 1
            }
            // Cramer's rule for the constant term.
            let determinant: Double = n * (x2 * x4 - x3 * x3) - x1 * (x1 * x4 - x3 * x2) + x2 * (x1 * x3 - x2 * x2)
            guard n >= 10, abs(determinant) > 1e-9 else { return nil }
            let constant: Double = y0 * (x2 * x4 - x3 * x3) - x1 * (y1 * x4 - x3 * y2) + x2 * (y1 * x3 - x2 * y2)
            return -constant / determinant
        }
    }

    /// Linear interpolation between order statistics.
    static func quantile(_ values: [Double], _ q: Double) -> Double {
        guard !values.isEmpty else { return .nan }
        let sorted = values.sorted()
        let position = q * Double(sorted.count - 1)
        let low = Int(position)
        guard low + 1 < sorted.count else { return sorted[low] }
        return sorted[low] + (position - Double(low)) * (sorted[low + 1] - sorted[low])
    }
}

// MARK: Export

extension TECResult {
    /// One row per satellite and 30-second epoch. No position and no station
    /// name: neither is kept when the file is read.
    public func csv(timeSystem: String) -> String {
        var lines = ["time_\(timeSystem.lowercased()),satellite,frequencies,stretch,tec_change_tecu,variation_tecu,roti_tecu_per_min"]
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = TimeZone(identifier: "UTC")
        for satellite in satellites {
            var roti: [Int: Double] = [:]
            for point in satellite.roti { roti[Int((point.time / TECAnalyzer.rotiWindow).rounded(.down))] = point.value }
            for point in satellite.points {
                // The time scale is the file's, not always UTC, so no "Z".
                let time = formatter.string(from: Date(timeIntervalSince1970: point.time)).replacingOccurrences(of: "Z", with: "")
                let variation = point.variation.map { String(format: "%.3f", $0) } ?? ""
                let index = roti[Int((point.time / TECAnalyzer.rotiWindow).rounded(.down))].map { String(format: "%.3f", $0) } ?? ""
                lines.append("\(time),\(satellite.satellite),\(satellite.pair.name),\(point.stretch + 1)," + String(format: "%.3f", point.change)
                    + ",\(variation),\(index)")
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }
}

// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore
import SIGINTDetect
import SIGINTDisplay
import SIGINTMeasure
import SIGINTProfiles
import SIGINTSources

/// Sweep measurement from the display history alone, for a box whose raw
/// signal has left the IQ buffer.
///
/// Each line gives one ridge point: the column in the box that stands
/// furthest above that column's median over the box (so steady carriers do
/// not count). The points go through the same `SweepAnalyzer` as the raw
/// signal does. The resolution is coarse, a stored column (span / 4,096) and
/// one line, so the rate's uncertainty is larger than from IQ.
public enum DisplaySweepTrack {
    /// Ridge points of the lines (any order) inside `band`, oldest first.
    public static func ridge(lines: [HistoryLine], band: ClosedRange<Double>, thresholdDB: Float = 6) -> [RidgePoint] {
        guard let newest = lines.max(by: { $0.time < $1.time }), !newest.levels.isEmpty else { return [] }
        let span = newest.span
        let stored = newest.levels.count
        let used = lines.filter { $0.span == span && $0.levels.count == stored }.sorted { $0.time < $1.time }
        let perColumn = (span.upperBound - span.lowerBound) / Double(stored)
        let first = max(Int(((band.lowerBound - span.lowerBound) / perColumn).rounded(.up)), 0)
        let last = min(Int(((band.upperBound - span.lowerBound) / perColumn).rounded(.down)), stored - 1)
        guard last > first, used.count >= 4 else { return [] }
        var background = [Float](repeating: 0, count: last - first + 1)
        var column = [UInt8](repeating: 0, count: used.count)
        for c in first ... last {
            for (i, line) in used.enumerated() { column[i] = line.levels[c] }
            column.sort()
            background[c - first] = DisplayHistory.level(byte: column[column.count / 2])
        }
        var points: [RidgePoint] = []
        for line in used {
            var best = -1
            var bestExcess: Float = thresholdDB
            for c in first ... last {
                let excess = DisplayHistory.level(byte: line.levels[c]) - background[c - first]
                if excess >= bestExcess {
                    bestExcess = excess
                    best = c
                }
            }
            guard best >= 0 else { continue }
            let frequency = span.lowerBound + (Double(best) + 0.5) * perColumn
            points.append(RidgePoint(time: line.time, frequency: frequency, weight: pow(10, Double(bestExcess) / 10)))
        }
        // A line with no sweep in the box (between sweeps) still has some
        // noise column 6 dB up somewhere, at random. A sweep moves only a
        // little from line to line, so keep only runs of points that do.
        let maxStep = max((band.upperBound - band.lowerBound) * continuityFraction, 3 * perColumn)
        var kept: [RidgePoint] = []
        var run: [RidgePoint] = []
        func endRun() {
            if run.count >= minimumRun { kept += run }
            run.removeAll()
        }
        for point in points {
            if let last = run.last, abs(point.frequency - last.frequency) > maxStep { endRun() }
            run.append(point)
        }
        endRun()
        return kept
    }

    /// Largest move between neighbouring lines' ridge points, as a fraction
    /// of the box's width, that still counts as the same trace.
    static let continuityFraction = 0.1
    /// Fewest neighbouring points that make a trace.
    static let minimumRun = 3

    /// The points split into single sweeps: a new sweep starts where the
    /// frequency jumps (a sawtooth's flyback) by more than a quarter of the
    /// points' range.
    public static func sweeps(_ points: [RidgePoint]) -> [[RidgePoint]] {
        guard let low = points.map(\.frequency).min(), let high = points.map(\.frequency).max() else { return [] }
        let jump = (high - low) / 4
        var out: [[RidgePoint]] = [[]]
        for (i, point) in points.enumerated() {
            if i > 0 && abs(point.frequency - points[i - 1].frequency) > jump { out.append([]) }
            out[out.count - 1].append(point)
        }
        return out.filter { !$0.isEmpty }
    }

    /// How straight each sweep is: R² within each sweep of three or more
    /// points, averaged weighted by points, so a sawtooth's repeats do not
    /// count as curvature. Nil with no such sweep.
    public static func sweepLinearity(_ points: [RidgePoint]) -> (r2: Double, sweeps: Int)? {
        var total = 0.0, weight = 0.0, count = 0
        for sweep in sweeps(points) {
            guard let r2 = linearity(sweep) else { continue }
            total += r2 * Double(sweep.count)
            weight += Double(sweep.count)
            count += 1
        }
        return weight > 0 ? (total / weight, count) : nil
    }

    /// The least R² that is still called a sweep.
    static let minimumLinearity = 0.5

    /// R² of a straight line through the points (weighted equally), nil with fewer than three.
    public static func linearity(_ points: [RidgePoint]) -> Double? {
        guard points.count >= 3 else { return nil }
        let n = Double(points.count)
        let mt = points.reduce(0) { $0 + $1.time } / n
        let mf = points.reduce(0) { $0 + $1.frequency } / n
        var sxy = 0.0, sxx = 0.0, syy = 0.0
        for p in points {
            let dt = p.time - mt, df = p.frequency - mf
            sxy += dt * df
            sxx += dt * dt
            syy += df * df
        }
        guard sxx > 0, syy > 0 else { return nil }
        return sxy * sxy / (sxx * syy)
    }

    /// Measurement rows for a box from its display lines.
    public static func rows(lines: [HistoryLine], band: ClosedRange<Double>, receiver: ReceiverProfile?,
                            settings: ReceiverSettings?, antenna: AntennaProfile?) -> (rows: [MeasurementRow], notes: [String]) {
        let points = ridge(lines: lines, band: band)
        guard points.count >= 4, let newest = lines.max(by: { $0.time < $1.time }), let oldest = lines.min(by: { $0.time < $1.time })
        else {
            return ([], ["Sweep tracking: nothing stood 6 dB above the box's background in enough lines."])
        }
        let span = newest.span
        let resolution = (span.upperBound - span.lowerBound) / Double(max(newest.levels.count, 1))
        let interval = (newest.time - oldest.time) / Double(max(lines.count - 1, 1))
        let profile = receiver ?? ReceiverProfile.conservativeDefault(sampleRate: newest.sampleRate)
        var used = settings ?? ReceiverSettings(sampleRate: newest.sampleRate, centerFrequencyHz: newest.centerFrequency ?? 0)
        used.sampleRate = newest.sampleRate
        used.centerFrequencyHz = newest.centerFrequency ?? used.centerFrequencyHz
        let accuracy = ProfileAccuracy(receiver: profile, settings: used, antenna: antenna)
        let sweep = SweepAnalyzer().analyze(ridges: [points], band: band, observation: oldest.time ... newest.time,
                                            frequencyResolution: resolution, timeResolution: max(interval, 1e-3),
                                            accuracy: accuracy)
        // The strongest point of a voice signal wanders too. Without a line
        // through it that fits, its rate and repeat are made-up numbers.
        let fit = sweepLinearity(points)
        guard let rate = sweep.rate.value, rate.standardUncertainty < 0.5 * abs(rate.value), (fit?.r2 ?? 1) >= minimumLinearity else {
            return ([], ["Sweep tracking: the strongest frequency in the box moves, but not along a steady sweep."])
        }
        let signal = "Display track"
        var rows: [MeasurementRow] = []
        func add(_ name: String, _ parameter: Parameter, note: String = "") {
            let formatted = RegionMeasurement.format(parameter)
            rows.append(MeasurementRow(signal: signal, name: name, value: formatted.value, uncertainty: formatted.uncertainty,
                                       note: formatted.reason ?? note))
        }
        add("Sweep rate", sweep.rate, note: sweep.shape.rawValue)
        add("Sweep start", sweep.start)
        add("Sweep stop", sweep.stop)
        add("Sweep span", sweep.span)
        add("Sweep repeat", sweep.repetitionInterval, note: counted(sweep.sweeps, "sweep"))
        if let fit {
            let within = fit.sweeps > 1 ? "within each of \(fit.sweeps) sweeps; " : ""
            rows.append(MeasurementRow(signal: signal, name: "Linearity (R²)", value: String(format: "%.4f", fit.r2), uncertainty: "",
                                       note: "\(points.count) ridge points, \(within)1 is a straight line"))
        }
        let notes = [String(format: "Sweep tracking used the display data: %.0f Hz columns, %.0f ms lines. Raw IQ gives finer results while the box is still in the buffer.",
                            resolution, interval * 1_000)]
        return (rows, notes)
    }
}

/// A sweep track of a box, for showing beside the selection.
public struct SweepTrackResult: Sendable, Equatable {
    public var region: WaterfallRegion
    public var rows: [MeasurementRow]
    public var notes: [String]

    /// One line: rate, start to stop.
    public var summary: String {
        func value(_ name: String) -> MeasurementRow? { rows.first { $0.name == name } }
        guard let rate = value("Sweep rate"), rate.value != "not measured" else {
            return notes.first ?? "No sweep found."
        }
        var text = "Sweep " + rate.value + (rate.uncertainty.isEmpty ? "" : " ± " + rate.uncertainty)
        if let start = value("Sweep start"), let stop = value("Sweep stop") { text += ", " + start.value + " → " + stop.value }
        if let r2 = value("Linearity (R²)") { text += ", R² " + r2.value }
        return text + " (display data)"
    }
}

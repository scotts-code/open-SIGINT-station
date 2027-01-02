// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

public enum SweepDirection: String, Sendable, Codable, Equatable {
    case up, down
}

/// A sweep that repeats at a steady rate, measured as a whole (by adding
/// the repeats together, say) rather than sweep by sweep. This is what a
/// finder of weak repeating sweeps hands to identification.
public struct RepeatingSweepMeasurement: Sendable, Codable, Equatable {
    /// Middle of the sweep, Hz.
    public var centerFrequency: Parameter
    /// Highest minus lowest frequency of one sweep, Hz.
    public var span: Parameter
    /// Sweeps per second, Hz.
    public var repetitionFrequency: Parameter
    /// Nil when it was not determined.
    public var direction: SweepDirection?
    /// How long the train of sweeps lasted, s. `atLeast` when the capture
    /// began or ended during it.
    public var burstDuration: Parameter
    /// Share of each repeat the signal is on, 0 to 1. About 1 for FMCW.
    public var duty: Parameter
    /// Silence between one burst and the next on the same frequency, s.
    public var pause: Parameter = .notMeasured(reason: "no second burst measured")
    /// Every sweep is the same as the others, so they carry no data. Nil
    /// when not checked.
    public var repeatsIdentical: Bool?
    /// Copies of the sweep arrive a little later, as over several paths
    /// through the ionosphere. Nil when not checked.
    public var delayedCopies: Bool?

    public init(centerFrequency: Parameter, span: Parameter, repetitionFrequency: Parameter, direction: SweepDirection? = nil,
                burstDuration: Parameter = .notMeasured(reason: "burst length not measured"),
                duty: Parameter = .notMeasured(reason: "gaps between sweeps not measured"),
                repeatsIdentical: Bool? = nil, delayedCopies: Bool? = nil) {
        self.centerFrequency = centerFrequency
        self.span = span
        self.repetitionFrequency = repetitionFrequency
        self.direction = direction
        self.burstDuration = burstDuration
        self.duty = duty
        self.repeatsIdentical = repeatsIdentical
        self.delayedCopies = delayedCopies
    }

    /// Sweeps in the burst: its duration times the repetition rate.
    public var sweepsInBurst: Parameter {
        guard let d = burstDuration.value else { return burstDuration }
        guard let f = repetitionFrequency.value else { return repetitionFrequency }
        let a = d.standardUncertainty * f.value, b = f.standardUncertainty * d.value
        return .measured(MeasuredValue(d.value * f.value, uncertainty: (a * a + b * b).squareRoot(), unit: .count, bound: d.bound))
    }
}

public extension RepeatingSweepMeasurement {
    /// The repeating sweep in a measurement report, or nil when the report
    /// holds neither a repeating sweep nor a train of pulses. Pulses count
    /// because some radars send FM pulses with gaps instead of continuous
    /// sweeps; their width is then the occupied bandwidth.
    init?(_ report: SignalReport) {
        // The time a report covers is where the signal was detected, which
        // the capture may have cut short.
        let seen = report.lastSeen - report.firstSeen
        let burst: Parameter = seen > 0
            ? .measured(MeasuredValue(seen, uncertainty: 0.02 * seen, unit: .seconds, bound: .atLeast))
            : .notMeasured(reason: "burst length not measured")
        if let sweep = report.sweep, sweep.shape == .sawtooth, sweep.repetitionFrequency.value != nil {
            var direction: SweepDirection?
            if let rate = sweep.rate.value, abs(rate.value) > 2 * rate.standardUncertainty { direction = rate.value > 0 ? .up : .down }
            self.init(centerFrequency: report.centerFrequency, span: sweep.span, repetitionFrequency: sweep.repetitionFrequency,
                      direction: direction, burstDuration: burst)
        } else if let pulses = report.pulses, pulses.pri.meanPRF.value != nil {
            var direction: SweepDirection?
            if let rate = pulses.intrapulseChirpRate.value, abs(rate.value) > 2 * rate.standardUncertainty { direction = rate.value > 0 ? .up : .down }
            self.init(centerFrequency: report.centerFrequency,
                      span: report.bandwidth?.occupied99 ?? .notMeasured(reason: "no bandwidth measurement"),
                      repetitionFrequency: pulses.pri.meanPRF, direction: direction, burstDuration: burst, duty: pulses.pri.dutyCycle)
        } else {
            return nil
        }
    }
}

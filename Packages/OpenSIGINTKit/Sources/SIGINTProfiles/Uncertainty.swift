// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// The unit of a measured value. Values are always in SI units.
public enum MeasurementUnit: String, Codable, Sendable {
    case hertz
    case seconds
    case decibels
    case hertzPerSecond
}

/// The uncertainty of one measurement, built up from named contributions
/// so a measurement report can say what limits it (requirement A-06).
///
/// Contributions are standard uncertainties (one standard deviation) and
/// independent, so they combine as the root sum of squares (JCGM 100:2008,
/// the GUM, 5.1.2).
public struct Uncertainty: Codable, Sendable, Equatable {
    public struct Contribution: Codable, Sendable, Equatable {
        public var name: String
        public var standard: Double

        public init(name: String, standard: Double) {
            self.name = name
            self.standard = standard
        }
    }

    public var unit: MeasurementUnit
    /// Combined standard uncertainty.
    public var standard: Double
    /// The finest step the measurement can report (for example one sample
    /// period or one FFT bin), if there is one.
    public var resolution: Double?
    public var contributions: [Contribution]

    public init(unit: MeasurementUnit, contributions: [Contribution], resolution: Double? = nil) {
        self.unit = unit
        self.contributions = contributions
        self.resolution = resolution
        standard = contributions.reduce(0) { $0 + $1.standard * $1.standard }.squareRoot()
    }

    /// Expanded uncertainty U = k u. k = 2 gives about 95% coverage for a
    /// normal distribution (GUM 6.2).
    public func expanded(k: Double = 2) -> Double {
        k * standard
    }

    /// The largest contribution: what limits this measurement.
    public var dominant: Contribution? {
        contributions.max { $0.standard < $1.standard }
    }
}

/// Whether a parameter can be measured with this receiver and settings, and
/// how well; or why not (requirements R-02 and A-06).
public enum MeasurementAssessment: Sendable, Equatable {
    case measurable(Uncertainty)
    case notMeasurable(NotMeasurableReason)

    public var uncertainty: Uncertainty? {
        if case .measurable(let uncertainty) = self { return uncertainty }
        return nil
    }

    public var reason: NotMeasurableReason? {
        if case .notMeasurable(let reason) = self { return reason }
        return nil
    }

    public var isMeasurable: Bool { uncertainty != nil }
}

/// Why a parameter cannot be measured. `description` is the sentence shown
/// in a measurement report, for example "PW below 4 samples at 2 MS/s".
public enum NotMeasurableReason: Sendable, Equatable, CustomStringConvertible {
    /// Fewer samples than the measurement needs.
    case tooFewSamples(parameter: String, samples: Double, required: Double, sampleRate: Double)
    /// A time feature faster than the receiver's analog bandwidth can show.
    case fasterThanReceiver(parameter: String, value: Double, limit: Double)
    /// Wider than the usable instantaneous bandwidth.
    case widerThanBandwidth(parameter: String, bandwidthHz: Double, usableHz: Double)
    case outsideTuningRange(frequencyHz: Double)
    /// Not enough repetitions observed, such as scans.
    case tooFewRepetitions(parameter: String, observed: Int, required: Int)
    /// Amplitude-based measurements need fixed gain (A-05).
    case gainNotFixed(parameter: String)
    /// Absolute amplitude needs a receiver and antenna calibration (AN-04).
    case notCalibrated(parameter: String)
    case invalidInput(String)

    public var description: String {
        switch self {
        case .tooFewSamples(let parameter, let samples, let required, let rate):
            return String(format: "%@ below %.0f samples at %@ (%.1f samples)", parameter, required, Self.rate(rate), samples)
        case .fasterThanReceiver(let parameter, let value, let limit):
            return String(format: "%@ of %@ is faster than the receiver can show (about %@ at this bandwidth)", parameter, Self.time(value), Self.time(limit))
        case .widerThanBandwidth(let parameter, let bandwidth, let usable):
            return String(format: "%@ of %.0f Hz is wider than the usable bandwidth of %.0f Hz; retune or sweep", parameter, bandwidth, usable)
        case .outsideTuningRange(let frequency):
            return String(format: "%.0f Hz is outside the receiver's tuning range", frequency)
        case .tooFewRepetitions(let parameter, let observed, let required):
            return "\(parameter) needs at least \(required) repetitions; \(observed) observed"
        case .gainNotFixed(let parameter):
            return "\(parameter) needs fixed gain; AGC is on"
        case .notCalibrated(let parameter):
            return "\(parameter) needs a receiver amplitude calibration and an antenna factor; reported relative (dBFS) only"
        case .invalidInput(let text):
            return text
        }
    }

    static func rate(_ rate: Double) -> String {
        if rate >= 1e6 { return String(format: "%g MS/s", (rate / 1e3).rounded() / 1e3) }
        if rate >= 1e3 { return String(format: "%g kS/s", (rate).rounded() / 1e3) }
        return String(format: "%g S/s", rate)
    }

    static func time(_ seconds: Double) -> String {
        if seconds >= 1e-3 { return String(format: "%.3g ms", seconds * 1e3) }
        if seconds >= 1e-6 { return String(format: "%.3g us", seconds * 1e6) }
        return String(format: "%.3g ns", seconds * 1e9)
    }
}

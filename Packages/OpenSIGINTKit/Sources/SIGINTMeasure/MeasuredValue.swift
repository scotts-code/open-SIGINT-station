// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// The unit of a measured value. Values are always stored in SI units
/// (hertz, seconds) or in decibels; formatting for display is the UI's job.
public enum ParameterUnit: String, Sendable, Codable, Equatable {
    case hertz
    case seconds
    case hertzPerSecond
    case decibels
    case dBFS
    case percent
    case ratio
    case count
    case meters
    case degrees
}

/// Whether a value is the measurement itself or only a limit on it.
public enum MeasurementBound: String, Sendable, Codable, Equatable {
    /// The value is the estimate.
    case estimate
    /// The true value is at most this (for example a bandwidth narrower than
    /// the resolution bandwidth).
    case atMost
    /// The true value is at least this (for example a scan period longer than
    /// the observation).
    case atLeast
}

/// A measured value with its standard uncertainty.
///
/// `standardUncertainty` is one standard deviation (coverage factor k = 1),
/// as in the GUM (JCGM 100:2008, 2.3.1). Multiply by 2 for roughly 95%
/// coverage.
public struct MeasuredValue: Sendable, Codable, Equatable {
    public var value: Double
    public var standardUncertainty: Double
    public var unit: ParameterUnit
    public var bound: MeasurementBound

    public init(_ value: Double, uncertainty: Double, unit: ParameterUnit, bound: MeasurementBound = .estimate) {
        self.value = value
        standardUncertainty = uncertainty
        self.unit = unit
        self.bound = bound
    }

    /// Expanded uncertainty U = k u (GUM 6.2.1).
    public func expanded(k: Double = 2) -> Double { k * standardUncertainty }

    /// True when `truth` lies within k standard uncertainties of the value.
    public func agrees(with truth: Double, k: Double = 3) -> Bool {
        switch bound {
        case .estimate: return abs(value - truth) <= k * standardUncertainty
        case .atMost: return truth <= value + k * standardUncertainty
        case .atLeast: return truth >= value - k * standardUncertainty
        }
    }
}

/// One parameter of a measurement report: either a value with its
/// uncertainty, or the reason it could not be measured (requirement A-06).
public enum Parameter: Sendable, Codable, Equatable {
    case measured(MeasuredValue)
    case notMeasured(reason: String)

    public var value: MeasuredValue? {
        if case let .measured(v) = self { return v }
        return nil
    }

    public var reason: String? {
        if case let .notMeasured(r) = self { return r }
        return nil
    }
}

/// Quadrature sum of independent standard uncertainties (GUM 5.1.2 with unit
/// sensitivity coefficients).
public func quadratureSum(_ terms: Double...) -> Double {
    quadratureSum(terms)
}

public func quadratureSum(_ terms: [Double]) -> Double {
    (terms.reduce(0) { $0 + $1 * $1 }).squareRoot()
}

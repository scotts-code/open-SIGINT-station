// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// What the receiver allows for one parameter: a standard uncertainty and
/// resolution, or the reason it cannot be measured.
public enum Assessment: Sendable, Equatable {
    case measurable(standard: Double, resolution: Double)
    case notMeasurable(reason: String)

    public var standard: Double? {
        if case let .measurable(s, _) = self { return s }
        return nil
    }
}

/// The receiver-derived accuracy limits that the measurement code needs
/// (requirements R-01, R-02).
///
/// The measurement code combines these theoretical limits with what the data
/// show (the scatter of repeated estimates, a GUM Type A evaluation), so a
/// signal that behaves worse than the theory, for example through jitter or
/// modulation, gets the larger uncertainty.
///
/// `MeasurementLimits` implements this from a handful of receiver numbers.
/// The receiver-profile module's `AccuracyModel` is the full implementation;
/// an adapter makes it conform once both are in the package.
public protocol AccuracyModeling: Sendable {
    /// Complex samples per second of the data being measured.
    var sampleRate: Double { get }
    /// The same receiver seen through a resampled channel (band selection
    /// decimates), so time resolution follows the data actually measured.
    func withSampleRate(_ sampleRate: Double) -> Self
    /// Standard uncertainty of an absolute frequency from the reference
    /// oscillator alone, in hertz.
    func referenceUncertainty(atHz frequency: Double) -> Double
    /// Relative standard uncertainty of the sample clock (seconds per second).
    var relativeClockUncertainty: Double { get }

    func frequency(atHz frequency: Double, snrDB: Double, samples: Int) -> Assessment
    func timeOfArrival(snrDB: Double, riseTime: Double?) -> Assessment
    func pulseWidth(_ width: Double, snrDB: Double, riseTime: Double?) -> Assessment
    func riseTime(_ time: Double, snrDB: Double) -> Assessment
    func bandwidth(_ bandwidth: Double, resolutionHz: Double) -> Assessment
    func amplitude(snrDB: Double, samples: Int) -> Assessment
    func scanPeriod(_ period: Double, scans: Int) -> Assessment
    func isPossibleSpur(atHz frequency: Double) -> Bool
}

// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTMeasure
import SIGINTProfiles

/// Feeds the receiver-profile accuracy model (SIGINTProfiles' `AccuracyModel`)
/// to the measurement code, so every uncertainty follows the receiver,
/// antenna and settings actually in use (requirements R-01, R-02).
///
/// Most methods pass straight through. Three are adapted:
/// - `withSampleRate` changes the settings' sample rate, so a decimated
///   channel gets the coarser time resolution (and the narrower receiver
///   bandwidth, hence slower receiver rise time) it really has;
/// - `bandwidth` uses the resolution of the spectrum actually measured,
///   which can differ from the settings' FFT size, but keeps the profile's
///   check that the band fits the usable bandwidth;
/// - `scanPeriod` is given the number of scans seen rather than the
///   observation time, because the scan analyzer counts whole beam hits.
public struct ProfileAccuracy: AccuracyModeling {
    public var model: AccuracyModel

    public init(_ model: AccuracyModel) { self.model = model }

    public init(receiver: ReceiverProfile, settings: ReceiverSettings, antenna: AntennaProfile? = nil) {
        model = AccuracyModel(receiver: receiver, settings: settings, antenna: antenna)
    }

    public var sampleRate: Double { model.sampleRate }

    public func withSampleRate(_ sampleRate: Double) -> ProfileAccuracy {
        var settings = model.settings
        settings.sampleRate = sampleRate
        return ProfileAccuracy(AccuracyModel(receiver: model.receiver, settings: settings, antenna: model.antenna))
    }

    private var ppm: Double { model.receiver.referenceStandardUncertaintyPPM }

    public func referenceUncertainty(atHz frequency: Double) -> Double { ppm * 1e-6 * abs(frequency) }

    public var relativeClockUncertainty: Double { ppm * 1e-6 }

    public func frequency(atHz frequency: Double, snrDB: Double, samples: Int) -> Assessment {
        Self.convert(model.frequency(atHz: frequency, snrDB: snrDB, samples: samples))
    }

    public func timeOfArrival(snrDB: Double, riseTime: Double?) -> Assessment {
        guard snrDB >= 6 else {
            return .notMeasurable(reason: String(format: "SNR %.1f dB is below the 6 dB needed for edge timing", snrDB))
        }
        return Self.convert(model.timeOfArrival(snrDB: snrDB, riseTime: riseTime))
    }

    public func pulseWidth(_ width: Double, snrDB: Double, riseTime: Double?) -> Assessment {
        Self.convert(model.pulseWidth(width, snrDB: snrDB, riseTime: riseTime))
    }

    public func riseTime(_ time: Double, snrDB: Double) -> Assessment {
        guard snrDB >= 23 else {
            return .notMeasurable(reason: String(format: "rise time needs 23 dB SNR, have %.1f dB", snrDB))
        }
        return Self.convert(model.riseTime(time, snrDB: snrDB))
    }

    public func bandwidth(_ bandwidth: Double, resolutionHz: Double) -> Assessment {
        if case let .notMeasurable(reason) = model.bandwidth(bandwidth) { return .notMeasurable(reason: reason.description) }
        guard resolutionHz > 0 else { return .notMeasurable(reason: "no resolution bandwidth") }
        return .measurable(standard: resolutionHz / 6.0.squareRoot(), resolution: resolutionHz)
    }

    public func amplitude(snrDB: Double, samples: Int) -> Assessment {
        Self.convert(model.amplitude(snrDB: snrDB, samples: samples))
    }

    public func scanPeriod(_ period: Double, scans: Int) -> Assessment {
        guard model.settings.gain.isFixed else {
            return .notMeasurable(reason: "scan period needs fixed gain; AGC changes amplitudes between scans")
        }
        guard scans >= AccuracyModel.minimumScans else {
            return .notMeasurable(reason: "scan period needs at least three scans, saw \(scans)")
        }
        return .measurable(standard: abs(period) * relativeClockUncertainty, resolution: 1 / sampleRate)
    }

    public func isPossibleSpur(atHz frequency: Double) -> Bool {
        model.possibleSpur(atHz: frequency) != nil
    }

    static func convert(_ a: MeasurementAssessment) -> Assessment {
        switch a {
        case let .measurable(u): return .measurable(standard: u.standard, resolution: u.resolution ?? 0)
        case let .notMeasurable(reason): return .notMeasurable(reason: reason.description)
        }
    }
}

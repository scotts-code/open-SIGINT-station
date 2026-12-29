// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// The clock a receiver's frequencies and sample times come from: its own
/// oscillator, an external one (such as a 10 MHz GPS-disciplined
/// oscillator), or the same clock as another receiver.
///
/// It sets the frequency accuracy in `AccuracyModel` (every frequency and
/// every rate), which also bounds how finely carriers can be told apart by
/// their frequency offset, and it is written into recordings.
public struct FrequencyReference: Codable, Sendable, Equatable {
    public enum Source: String, Codable, Sendable, CaseIterable {
        /// The receiver's own TCXO or crystal.
        case internalOscillator
        /// A reference fed into the receiver's clock input.
        case external
        /// The same clock as another receiver (for example two tuners, or
        /// two receivers fed by one distribution amplifier).
        case shared

        public var label: String {
            switch self {
            case .internalOscillator: return "Internal oscillator"
            case .external: return "External reference"
            case .shared: return "Shared with another receiver"
            }
        }
    }

    /// GPS lock, for a disciplined reference that reports it.
    public enum LockStatus: String, Codable, Sendable, CaseIterable {
        case unknown, locked, holdover, unlocked

        public var label: String {
            switch self {
            case .unknown: return "Unknown"
            case .locked: return "GPS locked"
            case .holdover: return "Holdover"
            case .unlocked: return "Not locked"
            }
        }
    }

    public var source: Source
    /// What it is, for example "Internal TCXO" or "GPSDO, 10 MHz".
    public var label: String
    /// Frequency of the reference signal the receiver takes, in hertz (the
    /// RSPduo takes 24 MHz; most rigs and GPSDOs use 10 MHz).
    public var clockFrequencyHz: Double?
    /// Rated accuracy bound, in parts per million (for example 0.5 for the
    /// RSPduo's TCXO). Treated as the half-width of a uniform distribution.
    public var ratedAccuracyPPM: Double
    /// Rated drift or aging, in ppm per day, if known. It grows the
    /// uncertainty of a ppm correction as the correction gets older.
    public var ratedDriftPPMPerDay: Double?
    /// True for a GPS-disciplined reference.
    public var gpsDisciplined: Bool
    /// Rated accuracy when GPS locked, in ppm (for example 5e-6 for 5e-12).
    public var lockedAccuracyPPM: Double?
    /// Rated accuracy in holdover, in ppm.
    public var holdoverAccuracyPPM: Double?
    public var lockStatus: LockStatus
    /// For `.shared`: the receiver profile whose reference this is.
    public var sharedWithReceiverID: String?
    /// A measured offset to correct, from a known signal such as WWV.
    public var correction: PPMCorrection?

    public init(source: Source, label: String, clockFrequencyHz: Double? = nil, ratedAccuracyPPM: Double,
                ratedDriftPPMPerDay: Double? = nil, gpsDisciplined: Bool = false, lockedAccuracyPPM: Double? = nil,
                holdoverAccuracyPPM: Double? = nil, lockStatus: LockStatus = .unknown, sharedWithReceiverID: String? = nil,
                correction: PPMCorrection? = nil) {
        self.source = source
        self.label = label
        self.clockFrequencyHz = clockFrequencyHz
        self.ratedAccuracyPPM = ratedAccuracyPPM
        self.ratedDriftPPMPerDay = ratedDriftPPMPerDay
        self.gpsDisciplined = gpsDisciplined
        self.lockedAccuracyPPM = lockedAccuracyPPM
        self.holdoverAccuracyPPM = holdoverAccuracyPPM
        self.lockStatus = lockStatus
        self.sharedWithReceiverID = sharedWithReceiverID
        self.correction = correction
    }

    /// True while a disciplined reference is locked, when its rating, not a
    /// manual correction, sets the accuracy.
    public var isLocked: Bool { gpsDisciplined && lockStatus == .locked }

    /// The offset to take out of every frequency, in ppm (positive means the
    /// receiver reads high). Zero while GPS locked.
    public var offsetPPM: Double {
        isLocked ? 0 : (correction?.offsetPPM ?? 0)
    }

    /// Standard uncertainty of frequencies after the correction, in ppm, at
    /// a given time (the correction ages).
    ///
    /// - GPS locked: the locked rating as a uniform bound, / sqrt(3).
    /// - Holdover: the holdover rating, / sqrt(3).
    /// - Corrected: the correction's own uncertainty plus drift since it was
    ///   made, the drift bound (rate x age) taken as uniform, / sqrt(3).
    /// - Otherwise the rated bound / sqrt(3) (GUM 4.3.7).
    public func standardUncertaintyPPM(at date: Date = Date()) -> Double {
        let root3 = 3.0.squareRoot()
        if isLocked { return (lockedAccuracyPPM ?? ratedAccuracyPPM) / root3 }
        if gpsDisciplined, lockStatus == .holdover, let holdover = holdoverAccuracyPPM { return holdover / root3 }
        if let correction {
            var drift = 0.0
            if let rate = ratedDriftPPMPerDay, let when = correction.date {
                drift = rate * max(0, date.timeIntervalSince(when)) / 86_400 / root3
            }
            let u = (correction.uncertaintyPPM * correction.uncertaintyPPM + drift * drift).squareRoot()
            // A correction can never make things worse than the rating.
            return min(u, ratedAccuracyPPM / root3)
        }
        return ratedAccuracyPPM / root3
    }

    /// The smallest difference in carrier frequency at `frequencyHz` that
    /// can be called real between two measurements at about two standard
    /// uncertainties (k = 2), with the reference as the only limit: two
    /// independent readings, so 2 sqrt(2) u f. For carriers measured in the
    /// same capture the reference error is common and cancels, so this
    /// applies to comparisons across captures, days or receivers.
    public func minimumSeparationHz(atHz frequencyHz: Double, at date: Date = Date()) -> Double {
        2 * 2.0.squareRoot() * standardUncertaintyPPM(at: date) * 1e-6 * abs(frequencyHz)
    }

    // MARK: Common references

    /// A receiver's own oscillator.
    public static func internalOscillator(ppm: Double, label: String = "Internal TCXO",
                                          driftPPMPerDay: Double? = nil) -> FrequencyReference {
        FrequencyReference(source: .internalOscillator, label: label, ratedAccuracyPPM: ppm, ratedDriftPPMPerDay: driftPPMPerDay)
    }

    /// A GPS-disciplined oscillator. The defaults are typical of hobby
    /// GPSDOs: around 1e-11 locked (1e-5 ppm) and 1e-8 a day in holdover
    /// (0.01 ppm); replace them with the unit's datasheet figures.
    public static func gpsdo(clockFrequencyHz: Double = 10e6, label: String = "GPSDO",
                             lockedPPM: Double = 1e-5, holdoverPPM: Double = 0.01,
                             freeRunningPPM: Double = 0.1, lockStatus: LockStatus = .unknown) -> FrequencyReference {
        FrequencyReference(source: .external, label: label, clockFrequencyHz: clockFrequencyHz, ratedAccuracyPPM: freeRunningPPM,
                           gpsDisciplined: true, lockedAccuracyPPM: lockedPPM, holdoverAccuracyPPM: holdoverPPM, lockStatus: lockStatus)
    }

    /// The same clock as another receiver profile.
    public static func shared(with receiverID: String) -> FrequencyReference {
        FrequencyReference(source: .shared, label: "Shared clock", ratedAccuracyPPM: 0, sharedWithReceiverID: receiverID)
    }
}

/// A frequency offset measured against a signal of known frequency.
///
/// Measure with no correction applied: tune the known carrier, measure its
/// frequency, and the difference is the receiver's error.
public struct PPMCorrection: Codable, Sendable, Equatable {
    /// What it was measured against, for example "WWV 10 MHz".
    public var signal: String
    public var knownFrequencyHz: Double
    public var measuredFrequencyHz: Double
    /// Standard uncertainty of the measurement itself (estimator noise and
    /// propagation), in hertz.
    public var measurementUncertaintyHz: Double
    public var date: Date?

    public init(signal: String, knownFrequencyHz: Double, measuredFrequencyHz: Double,
                measurementUncertaintyHz: Double, date: Date? = nil) {
        self.signal = signal
        self.knownFrequencyHz = knownFrequencyHz
        self.measuredFrequencyHz = measuredFrequencyHz
        self.measurementUncertaintyHz = measurementUncertaintyHz
        self.date = date
    }

    /// Positive when the receiver reads high.
    public var offsetPPM: Double {
        (measuredFrequencyHz - knownFrequencyHz) / knownFrequencyHz * 1e6
    }

    public var uncertaintyPPM: Double {
        measurementUncertaintyHz / abs(knownFrequencyHz) * 1e6
    }

    /// Corrects a frequency read by the receiver.
    public func correct(_ frequencyHz: Double) -> Double {
        frequencyHz / (1 + offsetPPM * 1e-6)
    }

    /// Builds a correction from a known signal, combining the frequency
    /// estimator's uncertainty with the signal's path uncertainty.
    public static func measure(against signal: KnownReferenceSignal, measuredFrequencyHz: Double,
                               estimatorUncertaintyHz: Double, date: Date? = Date()) -> PPMCorrection {
        let path = signal.pathUncertaintyHz
        return PPMCorrection(signal: signal.name, knownFrequencyHz: signal.frequencyHz, measuredFrequencyHz: measuredFrequencyHz,
                             measurementUncertaintyHz: (estimatorUncertaintyHz * estimatorUncertaintyHz + path * path).squareRoot(),
                             date: date)
    }
}

/// A transmitter whose carrier frequency is known well enough to calibrate
/// against.
public struct KnownReferenceSignal: Codable, Sendable, Hashable, Identifiable {
    public var id: String { name }
    public var name: String
    public var frequencyHz: Double
    /// Standard uncertainty added by the path, in hertz. Sky-wave HF
    /// signals pick up ionospheric Doppler shifts, typically a fraction of
    /// a hertz and up to about a hertz near sunrise and sunset; 0.3 Hz is a
    /// planning figure. Averaging over minutes, at midday, helps.
    public var pathUncertaintyHz: Double
    public var notes: String?

    public init(name: String, frequencyHz: Double, pathUncertaintyHz: Double, notes: String? = nil) {
        self.name = name
        self.frequencyHz = frequencyHz
        self.pathUncertaintyHz = pathUncertaintyHz
        self.notes = notes
    }

    static let skyWave = 0.3

    /// Standard-frequency stations. Their carriers are traceable to
    /// national time standards far beyond what a receiver can see (NIST
    /// WWV/WWVH: https://www.nist.gov/time-distribution/radio-station/wwv;
    /// NRC CHU: https://nrc.canada.ca/en/certifications-evaluations-standards/canadas-official-time/nrc-shortwave-station-broadcasts-chu).
    public static let standards: [KnownReferenceSignal] = {
        var list: [KnownReferenceSignal] = []
        for mhz in [2.5, 5, 10, 15, 20, 25] {
            list.append(KnownReferenceSignal(name: "WWV \(format(mhz)) MHz", frequencyHz: mhz * 1e6, pathUncertaintyHz: skyWave))
        }
        for mhz in [2.5, 5, 10, 15] {
            list.append(KnownReferenceSignal(name: "WWVH \(format(mhz)) MHz", frequencyHz: mhz * 1e6, pathUncertaintyHz: skyWave))
        }
        for mhz in [3.330, 7.850, 14.670] {
            list.append(KnownReferenceSignal(name: "CHU \(format(mhz)) MHz", frequencyHz: mhz * 1e6, pathUncertaintyHz: skyWave,
                                             notes: "Upper sideband with full carrier; measure the carrier."))
        }
        return list
    }()

    private static func format(_ mhz: Double) -> String {
        mhz == mhz.rounded() ? String(Int(mhz)) : String(format: "%g", mhz)
    }
}

extension ReceiverProfile {
    /// The profile's frequency reference, or one built from its rated
    /// oscillator accuracy.
    public var effectiveFrequencyReference: FrequencyReference {
        frequencyReference ?? .internalOscillator(ppm: referenceAccuracyPPM, label: "Internal oscillator (rated)")
    }
}

extension FrequencyReference {
    /// The RSPduo's own 0.5 ppm TCXO (datasheet v0.5).
    public static let rspduoInternal = FrequencyReference.internalOscillator(ppm: 0.5, label: "Internal 0.5 ppm TCXO")

    /// The RSPduo on a 24 MHz external clock from a GPSDO (or a 10 MHz
    /// GPSDO through a 24 MHz synthesizer).
    public static func rspduoGPSDO(lockStatus: LockStatus = .unknown) -> FrequencyReference {
        .gpsdo(clockFrequencyHz: ReceiverProfile.rspduoExternalClockHz, label: "GPSDO, 24 MHz into the clock input", lockStatus: lockStatus)
    }
}

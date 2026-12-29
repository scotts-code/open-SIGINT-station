// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// What a receiver can do, as the measurement engine needs to know it
/// (requirement R-01). Every source (USB receiver, network receiver or file)
/// declares one, and every measurement's uncertainty is derived from it
/// (R-02) by `AccuracyModel`.
///
/// Profiles are plain JSON. They ship for known receivers (see
/// `ReceiverProfile.rspduo`), can be refined by a calibration run (R-03),
/// and an unknown receiver starts from `conservativeDefault` (R-04).
/// Profiles saved by the user hold serial numbers and are git-ignored.
public struct ReceiverProfile: Codable, Sendable, Equatable, Identifiable {
    /// The layout version this code writes. Files with a newer version are
    /// refused rather than misread.
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    /// A stable identifier, used as the file name: letters, digits, `.`, `_`
    /// and `-` only.
    public var id: String
    public var name: String
    public var manufacturer: String?
    public var model: String?
    /// Private: never written into recordings unless asked.
    public var serialNumber: String?

    /// Tuning coverage; several ranges describe gaps.
    public var frequencyRanges: [FrequencyRange]
    /// Antenna inputs, each with its own coverage.
    public var inputs: [ReceiverInput]
    /// Ways the receiver can run, such as single- and dual-tuner modes.
    public var operatingModes: [OperatingMode]
    /// Fraction of the sample rate that is usable after the anti-alias and
    /// decimation filters roll off (for example 0.8).
    public var usableBandwidthFraction: Double
    /// Nominal ADC resolution.
    public var adcBits: Int
    /// Resolution that applies at higher sample rates, where some receivers
    /// trade bits for speed. Each step applies above its sample rate.
    public var adcBitsAboveSampleRate: [ADCStep]
    /// Measured effective number of bits; overrides the nominal figure.
    public var measuredENOB: Double?
    /// Reference oscillator accuracy bound, in parts per million.
    public var referenceAccuracyPPM: Double
    public var supportsExternalReference: Bool
    public var supportsPPS: Bool
    public var timestampSource: TimestampSource
    /// Uncertainty added when the host timestamps sample blocks (USB and
    /// network buffering), as a standard deviation in seconds.
    public var timestampJitterSeconds: Double
    public var gainControl: GainControl
    /// Number of phase-coherent channels (sharing one clock and LO).
    public var coherentChannels: Int
    /// Typical noise figure against frequency, in dB (informational).
    public var noiseFigureDB: [FrequencyPoint]
    /// Known internal spurs, measured once per receiver.
    public var spurs: [Spur]
    public var calibration: ReceiverCalibration?
    /// Filters built into the receiver that the user switches, such as
    /// broadcast notches. nil in profiles saved before they existed.
    public var switchableFilters: [ReceiverFilter]?
    /// The clock the receiver runs from. When set it replaces
    /// `referenceAccuracyPPM` and `calibration`'s frequency offset.
    public var frequencyReference: FrequencyReference?
    public var notes: String?
    /// How the I/Q samples reach the host, and what driver that needs.
    /// Absent in profiles written before these fields existed.
    public var iqInterfaces: [IQInterface]?
    /// Where the figures in this profile come from.
    public var sources: [ProfileSource]?
    /// Figures that are assumptions or estimates rather than published
    /// specifications, one sentence each, naming the field. Measurement
    /// reports should treat limits derived from these as provisional.
    public var uncertainValues: [String]?
    /// What the source delivers: I/Q samples, power sweeps or both. nil
    /// means I/Q only, as for every profile written before sweeps existed.
    public var dataProducts: [DataProduct]?
    /// Sweep limits, for a source that delivers power sweeps.
    public var sweepCapability: SweepCapability?
    /// The receiver's external reference clock input, if it has one.
    public var externalClockInput: ClockInput?

    public init(
        id: String, name: String, manufacturer: String? = nil, model: String? = nil, serialNumber: String? = nil,
        frequencyRanges: [FrequencyRange], inputs: [ReceiverInput], operatingModes: [OperatingMode],
        usableBandwidthFraction: Double, adcBits: Int, adcBitsAboveSampleRate: [ADCStep] = [], measuredENOB: Double? = nil,
        referenceAccuracyPPM: Double, supportsExternalReference: Bool = false, supportsPPS: Bool = false,
        timestampSource: TimestampSource = .hostClock, timestampJitterSeconds: Double = 0.005,
        gainControl: GainControl, coherentChannels: Int = 1, noiseFigureDB: [FrequencyPoint] = [],
        spurs: [Spur] = [], calibration: ReceiverCalibration? = nil, switchableFilters: [ReceiverFilter]? = nil,
        frequencyReference: FrequencyReference? = nil, notes: String? = nil,
        iqInterfaces: [IQInterface]? = nil, sources: [ProfileSource]? = nil, uncertainValues: [String]? = nil,
        dataProducts: [DataProduct]? = nil, sweepCapability: SweepCapability? = nil, externalClockInput: ClockInput? = nil
    ) {
        schemaVersion = Self.currentSchemaVersion
        self.id = id
        self.name = name
        self.manufacturer = manufacturer
        self.model = model
        self.serialNumber = serialNumber
        self.frequencyRanges = frequencyRanges
        self.inputs = inputs
        self.operatingModes = operatingModes
        self.usableBandwidthFraction = usableBandwidthFraction
        self.adcBits = adcBits
        self.adcBitsAboveSampleRate = adcBitsAboveSampleRate
        self.measuredENOB = measuredENOB
        self.referenceAccuracyPPM = referenceAccuracyPPM
        self.supportsExternalReference = supportsExternalReference
        self.supportsPPS = supportsPPS
        self.timestampSource = timestampSource
        self.timestampJitterSeconds = timestampJitterSeconds
        self.gainControl = gainControl
        self.coherentChannels = coherentChannels
        self.noiseFigureDB = noiseFigureDB
        self.spurs = spurs
        self.calibration = calibration
        self.switchableFilters = switchableFilters
        self.frequencyReference = frequencyReference
        self.notes = notes
        self.iqInterfaces = iqInterfaces
        self.sources = sources
        self.uncertainValues = uncertainValues
        self.dataProducts = dataProducts
        self.sweepCapability = sweepCapability
        self.externalClockInput = externalClockInput
    }

    // MARK: Derived limits

    public func input(named name: String) -> ReceiverInput? {
        inputs.first { $0.name == name }
    }

    public func mode(named name: String?) -> OperatingMode? {
        guard let name else { return operatingModes.first }
        return operatingModes.first { $0.name == name }
    }

    /// True if any tuning range covers the frequency.
    public func covers(_ frequencyHz: Double) -> Bool {
        frequencyRanges.contains { $0.contains(frequencyHz) }
    }

    /// Effective bits at a sample rate: the measured ENOB if known, else the
    /// nominal resolution in force at that rate.
    public func effectiveBits(sampleRate: Double) -> Double {
        if let measuredENOB { return measuredENOB }
        let step = adcBitsAboveSampleRate
            .sorted { $0.sampleRate < $1.sampleRate }
            .last { sampleRate > $0.sampleRate }
        return Double(step?.bits ?? adcBits)
    }

    /// Ideal quantization-limited dynamic range for a full-scale sine:
    /// 6.02 N + 1.76 dB (W. Kester, "Taking the Mystery out of the Infamous
    /// Formula SNR = 6.02N + 1.76dB", Analog Devices MT-001).
    public func dynamicRangeDB(sampleRate: Double) -> Double {
        6.02 * effectiveBits(sampleRate: sampleRate) + 1.76
    }

    /// Usable instantaneous bandwidth at a sample rate in a mode: the sample
    /// rate times the usable fraction, capped by the mode's widest filter.
    public func usableBandwidth(sampleRate: Double, modeName: String? = nil) -> Double {
        var bandwidth = sampleRate * usableBandwidthFraction
        if let cap = mode(named: modeName)?.maxBandwidthHz { bandwidth = min(bandwidth, cap) }
        return bandwidth
    }

    /// Frequency error of the reference, as a standard uncertainty in ppm.
    ///
    /// Uncalibrated, the specified bound `referenceAccuracyPPM` is treated as
    /// the half-width of a uniform distribution, so the standard uncertainty
    /// is bound / sqrt(3) (JCGM 100:2008, the GUM, 4.3.7). After a
    /// calibration the measured offset is corrected and its residual, a
    /// standard uncertainty, is used instead.
    ///
    /// A `frequencyReference` that says more than the internal rating (an
    /// external or disciplined clock, or a ppm correction) takes precedence:
    /// its rating, lock state and correction decide
    /// (`FrequencyReference.standardUncertaintyPPM`).
    public var referenceStandardUncertaintyPPM: Double {
        if let reference = decisiveReference { return reference.standardUncertaintyPPM() }
        if let calibration { return calibration.residualPPM }
        if let frequencyReference { return frequencyReference.standardUncertaintyPPM() }
        return referenceAccuracyPPM / 3.0.squareRoot()
    }

    /// Known frequency offset to correct, in ppm (0 if uncalibrated).
    public var referenceOffsetPPM: Double {
        if let reference = decisiveReference { return reference.offsetPPM }
        return calibration?.frequencyOffsetPPM ?? 0
    }

    /// The frequency reference when it overrides the older `calibration`
    /// fields: anything but a plain, uncorrected internal oscillator.
    public var decisiveReference: FrequencyReference? {
        guard let frequencyReference else { return nil }
        if frequencyReference.source == .internalOscillator, frequencyReference.correction == nil { return nil }
        return frequencyReference
    }
}

/// One antenna input of a receiver.
public struct ReceiverInput: Codable, Sendable, Equatable {
    public var name: String
    public var range: FrequencyRange
    /// Nominal impedance in ohms, for information.
    public var impedanceOhms: Double?
    public var notes: String?

    public init(name: String, range: FrequencyRange, impedanceOhms: Double? = nil, notes: String? = nil) {
        self.name = name
        self.range = range
        self.impedanceOhms = impedanceOhms
        self.notes = notes
    }
}

/// A way the receiver can run, with its sample-rate limits.
public struct OperatingMode: Codable, Sendable, Equatable {
    public var name: String
    /// Channels delivered at once in this mode.
    public var channels: Int
    public var sampleRates: SampleRateSupport
    /// Widest analog filter in this mode, if narrower than the sample rate allows.
    public var maxBandwidthHz: Double?

    public init(name: String, channels: Int, sampleRates: SampleRateSupport, maxBandwidthHz: Double? = nil) {
        self.name = name
        self.channels = channels
        self.sampleRates = sampleRates
        self.maxBandwidthHz = maxBandwidthHz
    }
}

/// The sample rates a mode accepts.
public enum SampleRateSupport: Codable, Sendable, Equatable {
    case discrete([Double])
    case range(minimum: Double, maximum: Double)

    public func supports(_ rate: Double) -> Bool {
        switch self {
        case .discrete(let rates): return rates.contains { abs($0 - rate) <= 1e-6 * rate }
        case .range(let low, let high): return rate >= low && rate <= high
        }
    }

    public var maximum: Double {
        switch self {
        case .discrete(let rates): return rates.max() ?? 0
        case .range(_, let high): return high
        }
    }

    private enum CodingKeys: String, CodingKey { case rates, minimum, maximum }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let rates = try c.decodeIfPresent([Double].self, forKey: .rates) {
            self = .discrete(rates)
        } else {
            self = .range(minimum: try c.decode(Double.self, forKey: .minimum), maximum: try c.decode(Double.self, forKey: .maximum))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .discrete(let rates): try c.encode(rates, forKey: .rates)
        case .range(let low, let high):
            try c.encode(low, forKey: .minimum)
            try c.encode(high, forKey: .maximum)
        }
    }
}

/// ADC resolution that applies above a sample rate.
public struct ADCStep: Codable, Sendable, Equatable {
    public var sampleRate: Double
    public var bits: Int

    public init(sampleRate: Double, bits: Int) {
        self.sampleRate = sampleRate
        self.bits = bits
    }
}

/// Where sample timestamps come from, and how good that is.
public enum TimestampSource: String, Codable, Sendable, CaseIterable {
    /// The host clock with no known synchronization.
    case hostClock
    /// The host clock disciplined by NTP.
    case ntp
    /// A GPS pulse-per-second input on the receiver.
    case gpsPPS

    /// Typical standard uncertainty of absolute time, in seconds. These are
    /// planning figures, to be replaced by measurement: an unsynchronised
    /// clock can drift by around a second a day; NTP over the internet is
    /// usually good to a few milliseconds (D. Mills, "Computer Network Time
    /// Synchronization", 2nd ed., 2011); GPS PPS to well under a microsecond.
    public var typicalUncertaintySeconds: Double {
        switch self {
        case .hostClock: return 1
        case .ntp: return 0.01
        case .gpsPPS: return 1e-6
        }
    }
}

/// How gain can be set.
public struct GainControl: Codable, Sendable, Equatable {
    public var hasAGC: Bool
    /// Range of manual gain (or gain reduction), in dB, if manual gain exists.
    public var manualGainRangeDB: ValueRange?
    public var notes: String?

    public init(hasAGC: Bool, manualGainRangeDB: ValueRange? = nil, notes: String? = nil) {
        self.hasAGC = hasAGC
        self.manualGainRangeDB = manualGainRangeDB
        self.notes = notes
    }
}

/// A numeric range, such as a gain range in dB.
public struct ValueRange: Codable, Sendable, Equatable {
    public var minimum: Double
    public var maximum: Double

    public init(minimum: Double, maximum: Double) {
        self.minimum = minimum
        self.maximum = maximum
    }
}

/// A known internal spur.
public struct Spur: Codable, Sendable, Equatable {
    /// Absolute frequency of the spur.
    public var frequencyHz: Double
    public var levelDBFS: Double?
    public var notes: String?

    public init(frequencyHz: Double, levelDBFS: Double? = nil, notes: String? = nil) {
        self.frequencyHz = frequencyHz
        self.levelDBFS = levelDBFS
        self.notes = notes
    }
}

/// Results of a calibration run (R-03, A-09).
public struct ReceiverCalibration: Codable, Sendable, Equatable {
    /// Measured reference offset: positive means the receiver reads
    /// frequencies high. Corrected before reporting.
    public var frequencyOffsetPPM: Double
    /// Standard uncertainty of the offset after correction, in ppm.
    public var residualPPM: Double
    /// What it was calibrated against, for example "WWV 10 MHz".
    public var reference: String?
    public var date: Date?
    /// Power at the input, in dBm, that reads 0 dBFS, against frequency.
    /// Present only after an amplitude calibration.
    public var fullScaleDBm: [FrequencyPoint]
    /// Standard uncertainty of that amplitude calibration, in dB.
    public var amplitudeUncertaintyDB: Double?

    public init(frequencyOffsetPPM: Double, residualPPM: Double, reference: String? = nil, date: Date? = nil,
                fullScaleDBm: [FrequencyPoint] = [], amplitudeUncertaintyDB: Double? = nil) {
        self.frequencyOffsetPPM = frequencyOffsetPPM
        self.residualPPM = residualPPM
        self.reference = reference
        self.date = date
        self.fullScaleDBm = fullScaleDBm
        self.amplitudeUncertaintyDB = amplitudeUncertaintyDB
    }
}

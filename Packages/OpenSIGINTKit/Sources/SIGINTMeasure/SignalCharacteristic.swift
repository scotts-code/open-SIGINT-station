// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore

/// The characteristic dictionary: every external characteristic of a signal
/// the app stores, under the one name used in every file it writes.
///
/// `Docs/signal-characteristics-format.md` is the guide to these names, and
/// a test checks that the guide lists them all. A name never changes its
/// meaning once released: a different definition gets a different name.
///
/// PRF, duty cycle and C/N0 are not here on purpose. They follow from other
/// characteristics, so they are worked out for display and never stored.
public enum SignalCharacteristic: String, Sendable, Codable, CaseIterable, Comparable {
    case centerFrequency = "center_frequency"
    case frequencyDrift = "frequency_drift"
    case occupiedBandwidth = "occupied_bandwidth"
    case bandwidth3dB = "bandwidth_3db"
    case bandwidth26dB = "bandwidth_26db"
    case power
    case peakPower = "peak_power"
    case snr
    case duration
    case modulation
    case modulationOrder = "modulation_order"
    case symbolRate = "symbol_rate"
    case toneSpacing = "tone_spacing"
    case peakDeviation = "peak_deviation"
    case burstPeriod = "burst_period"
    case pulseWidth = "pulse_width"
    case riseTime = "rise_time"
    case fallTime = "fall_time"
    case pri
    case priPattern = "pri_pattern"
    case intrapulse
    case chirpRate = "chirp_rate"
    case sweepSpan = "sweep_span"
    case sweepRate = "sweep_rate"
    case sweepRepetitionFrequency = "sweep_repetition_frequency"
    case scanType = "scan_type"
    case scanPeriod = "scan_period"
    case bearing
    case polarization

    /// The unit of the value; nil for a characteristic that is a name, such
    /// as a modulation.
    public var unit: CharacteristicUnit? {
        switch self {
        case .centerFrequency, .occupiedBandwidth, .bandwidth3dB, .bandwidth26dB, .toneSpacing, .peakDeviation,
             .sweepSpan, .sweepRepetitionFrequency:
            return .hertz
        case .frequencyDrift, .chirpRate, .sweepRate: return .hertzPerSecond
        case .power, .peakPower: return .dBFS
        case .snr: return .decibels
        case .duration, .burstPeriod, .pulseWidth, .riseTime, .fallTime, .pri, .scanPeriod: return .seconds
        case .modulationOrder: return .one
        case .symbolRate: return .perSecond
        case .bearing: return .degrees
        case .modulation, .priPattern, .intrapulse, .scanType, .polarization: return nil
        }
    }

    /// What the value means, in one line.
    public var definition: String {
        switch self {
        case .centerFrequency: return "Carrier, or the center of the occupied band if there is no carrier"
        case .frequencyDrift: return "Slope of the carrier frequency over the observation"
        case .occupiedBandwidth: return "Holds 99% of the power, with 0.5% left out on each side (ITU-R SM.443)"
        case .bandwidth3dB: return "Between the outermost points 3 dB below the spectrum's peak"
        case .bandwidth26dB: return "Between the outermost points 26 dB below the spectrum's peak"
        case .power: return "Mean power while on (for pulses, the median pulse-top power)"
        case .peakPower: return "Highest power while on"
        case .snr: return "Power while on over the noise in the bandwidth it was measured in"
        case .duration: return "On time of one transmission"
        case .modulation: return "Modulation, under the SigMF signal extension's names where they exist"
        case .modulationOrder: return "Number of tones or phase states"
        case .symbolRate: return "Symbols, or chips, per second"
        case .toneSpacing: return "Between adjacent FSK tones"
        case .peakDeviation: return "Greatest FM swing from the carrier"
        case .burstPeriod: return "Start to start of repeating bursts"
        case .pulseWidth: return "Between the 50% points of the pulse-top amplitude (-6 dB, not -3 dB)"
        case .riseTime: return "From 10% to 90% of the pulse-top amplitude"
        case .fallTime: return "From 90% to 10% of the pulse-top amplitude"
        case .pri: return "Pulse repetition interval: mean time between leading edges"
        case .priPattern: return "How the pulse repetition interval changes from pulse to pulse"
        case .intrapulse: return "Modulation inside each pulse"
        case .chirpRate: return "Slope of the frequency inside a pulse; negative is downward"
        case .sweepSpan: return "Highest minus lowest frequency of a sweep"
        case .sweepRate: return "Slope of a sweep; negative is downward (magnitude only for a triangle)"
        case .sweepRepetitionFrequency: return "Sweeps per second"
        case .scanType: return "How the beam moves past the receiver, from pulse level over time"
        case .scanPeriod: return "Time for one scan of the beam"
        case .bearing: return "Direction the signal came from, clockwise from true north"
        case .polarization: return "Polarization of the received wave, not of the receiving antenna"
        }
    }

    /// Whether the app fills this characteristic in.
    public var status: Status {
        switch self {
        case .frequencyDrift, .peakPower, .peakDeviation, .toneSpacing: return .planned
        case .bearing, .polarization: return .reserved
        default: return .measured
        }
    }

    public enum Status: String, Sendable, Codable {
        /// The app measures it.
        case measured
        /// Defined, but no measurement fills it in yet.
        case planned
        /// Needs hardware the app does not support; the name is held for it.
        case reserved
    }

    /// Dictionary order, which is the order the guide lists them in.
    public static func < (a: SignalCharacteristic, b: SignalCharacteristic) -> Bool {
        a.position < b.position
    }

    private var position: Int { Self.allCases.firstIndex(of: self) ?? 0 }
}

/// Unit symbols as written in files: SI base units and decibels only.
public enum CharacteristicUnit: String, Sendable, Codable {
    case hertz = "Hz"
    case seconds = "s"
    case hertzPerSecond = "Hz/s"
    case perSecond = "1/s"
    case decibels = "dB"
    case dBFS
    case degrees = "deg"
    /// A plain number, such as a count.
    case one = "1"
}

/// The value of one characteristic in an observation: a measured number, a
/// name from a fixed list, or the reason it was not measured. Never a bare
/// null, so a reader always knows why something is missing.
public struct CharacteristicValue: Sendable, Equatable {
    public enum Content: Sendable, Equatable {
        /// `uncertainty` is one standard uncertainty (k = 1), in `unit`.
        case number(Double, uncertainty: Double, unit: CharacteristicUnit, bound: MeasurementBound)
        case name(String)
        case notMeasured(reason: String)
    }

    public var content: Content
    /// Further values that belong to this one, such as the PRIs of a stagger.
    /// Keys are snake_case and end in their unit.
    public var details: [String: JSONValue]

    public init(_ content: Content, details: [String: JSONValue] = [:]) {
        self.content = content
        self.details = details
    }

    /// A measurement under its dictionary unit. A number that is not finite
    /// has no place in JSON, so it counts as not measured.
    public init(_ parameter: Parameter, as characteristic: SignalCharacteristic, details: [String: JSONValue] = [:]) {
        switch parameter {
        case let .notMeasured(reason):
            self.init(.notMeasured(reason: reason))
        case let .measured(m):
            guard let unit = characteristic.unit, m.value.isFinite, m.standardUncertainty.isFinite else {
                self.init(.notMeasured(reason: "the measurement did not give a usable number"))
                return
            }
            self.init(.number(m.value, uncertainty: m.standardUncertainty, unit: unit, bound: m.bound), details: details)
        }
    }

    /// The number, when it is one.
    public var number: Double? {
        if case let .number(value, _, _, _) = content { return value }
        return nil
    }

    /// The name, when it is one.
    public var name: String? {
        if case let .name(name) = content { return name }
        return nil
    }

    /// Why there is no value, when there is none.
    public var notMeasuredReason: String? {
        if case let .notMeasured(reason) = content { return reason }
        return nil
    }
}

extension CharacteristicValue: Codable {
    private static let reservedKeys: Set<String> = ["value", "u", "unit", "bound", "not_measured"]

    public init(from decoder: Decoder) throws {
        let fields = try [String: JSONValue](from: decoder)
        details = fields.filter { !Self.reservedKeys.contains($0.key) }
        if let reason = fields["not_measured"]?.stringValue {
            content = .notMeasured(reason: reason)
        } else if let name = fields["value"]?.stringValue {
            content = .name(name)
        } else if let value = fields["value"]?.doubleValue, let u = fields["u"]?.doubleValue,
                  let unit = fields["unit"]?.stringValue.flatMap(CharacteristicUnit.init(rawValue:)),
                  let bound = fields["bound"]?.stringValue.flatMap(MeasurementBound.init(rawValue:)) {
            content = .number(value, uncertainty: u, unit: unit, bound: bound)
        } else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                                                    debugDescription: "Neither a number with u, unit and bound, nor a name, nor not_measured"))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var fields = details.filter { !Self.reservedKeys.contains($0.key) }
        switch content {
        case let .number(value, uncertainty, unit, bound):
            fields["value"] = .double(value)
            fields["u"] = .double(uncertainty)
            fields["unit"] = .string(unit.rawValue)
            fields["bound"] = .string(bound.rawValue)
        case let .name(name): fields["value"] = .string(name)
        case let .notMeasured(reason): fields["not_measured"] = .string(reason)
        }
        try fields.encode(to: encoder)
    }
}

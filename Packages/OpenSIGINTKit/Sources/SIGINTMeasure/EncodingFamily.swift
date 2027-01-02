// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// How a signal carries what it sends: the broad kind of modulation. This is
/// the app's one list; the signal library, the Decode menu, the inspector and
/// the signal catalog all group by it. What a signal is used for, how bits
/// become symbols (PCM, NRZ, Manchester) and whether it rides inside an FM
/// channel are kept apart from it (see `EncodingMeasurement`).
public enum EncodingFamily: String, CaseIterable, Sendable, Codable {
    case carrier
    case onOff = "on_off"
    case frequencyShift = "frequency_shift"
    case phaseShift = "phase_shift"
    case chirp
    case manyCarriers = "many_carriers"
    case pulses
    case analog
    /// A symbol rate, but no clear modulation.
    case unclear

    public var name: String {
        switch self {
        case .carrier: return "Unmodulated carrier"
        case .onOff: return "On-off keying (OOK)"
        case .frequencyShift: return "Frequency shift keying (FSK)"
        case .phaseShift: return "Phase shift keying (PSK)"
        case .chirp: return "Chirp"
        case .manyCarriers: return "Multicarrier (OFDM)"
        case .pulses: return "Pulsed"
        case .analog: return "Analog"
        case .unclear: return "Digital, modulation undetermined"
        }
    }

    /// What the term means, in plain words.
    public var explanation: String {
        switch self {
        case .carrier: return "One steady frequency that carries nothing."
        case .onOff: return "The signal is switched on and off, as in Morse code."
        case .frequencyShift: return "The frequency steps between fixed tones."
        case .phaseShift: return "The phase steps between fixed values."
        case .chirp: return "The frequency slides steadily."
        case .manyCarriers: return "Many evenly spaced carriers are sent at once."
        case .pulses: return "Short pulses, whose timing carries the information."
        case .analog: return "The level or the frequency varies smoothly, as with voice or pictures."
        case .unclear: return "Symbols follow a steady clock, but how they are modulated could not be told."
        }
    }
}

/// Modulation of the main carrier, for data sent on a subcarrier inside it.
/// Single sideband is left out: tones sent through it look the same on the
/// air as tones sent directly.
public enum CarrierModulation: String, Sendable, Codable {
    case fm, am

    public var name: String { self == .fm ? "FM" : "AM" }
}

/// How a signal is modulated, as measured, and what shows it. No content.
public struct EncodingMeasurement: Sendable, Codable, Equatable {
    public enum Certainty: Int, Sendable, Codable, Comparable {
        /// Nothing fits well enough to name.
        case none
        case probable
        case clear

        public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
    }

    /// nil when no modulation could be told.
    public var family: EncodingFamily?
    public var certainty: Certainty
    public var carrierModulation: CarrierModulation?
    /// Tones or phases; more than one value when they can't be told apart.
    public var orders: [Int]
    /// Tone spacing (FSK) or carrier spacing (OFDM).
    public var spacing: MeasuredValue?
    /// Symbols a second.
    public var symbolRate: MeasuredValue?
    /// Lowest tone: the audio frequency inside FM, otherwise hertz from the
    /// input's 0 Hz.
    public var lowestTone: MeasuredValue?
    /// Hertz per second, for chirps; negative for falling ones.
    public var slope: MeasuredValue?
    /// The bits follow HDLC's rule: flags, and never more than six ones in a row between them.
    public var hasHDLCFraming: Bool
    /// Where the signal lies, hertz from the input's 0 Hz and seconds from its start.
    public var band: ClosedRange<Double>
    public var time: ClosedRange<Double>
    /// In the signal's own band.
    public var snrDB: Double?
    public var evidence: [String]

    public init(family: EncodingFamily?, certainty: Certainty, carrierModulation: CarrierModulation? = nil, orders: [Int] = [],
                spacing: MeasuredValue? = nil, symbolRate: MeasuredValue? = nil, lowestTone: MeasuredValue? = nil, slope: MeasuredValue? = nil,
                hasHDLCFraming: Bool = false, band: ClosedRange<Double> = 0 ... 0, time: ClosedRange<Double> = 0 ... 0, snrDB: Double? = nil,
                evidence: [String] = []) {
        self.family = family
        self.certainty = certainty
        self.carrierModulation = carrierModulation
        self.orders = orders
        self.spacing = spacing
        self.symbolRate = symbolRate
        self.lowestTone = lowestTone
        self.slope = slope
        self.hasHDLCFraming = hasHDLCFraming
        self.band = band
        self.time = time
        self.snrDB = snrDB
        self.evidence = evidence
    }

    public var width: Double { band.upperBound - band.lowerBound }

    /// The modulation in short, with its order: "2-tone FSK".
    public var shortModulation: String? {
        guard let family else { return nil }
        let count = orders.map(String.init).joined(separator: " or ")
        switch family {
        case .frequencyShift: return count.isEmpty ? "FSK" : count + "-tone FSK"
        case .phaseShift: return count.isEmpty ? "PSK" : count + "-phase PSK"
        default: return family.name
        }
    }

    /// What was measured, in the usual order: "2-tone FSK, 850 Hz shift, 75 baud".
    /// Two tones have a shift; more are so far apart.
    public var summary: String {
        guard let name = shortModulation else { return "Modulation not determined" }
        var parts = [name]
        if let spacing {
            let text = Self.hertz(spacing.value)
            if family == .frequencyShift { parts.append(text + (orders == [2] ? " shift" : " apart")) } else { parts.append("carriers \(text) apart") }
        }
        if let symbolRate { parts.append(Self.number(symbolRate.value) + " baud") }
        if let slope { parts.append(Self.slope(slope.value)) }
        if let carrierModulation { parts.append("on an \(carrierModulation.name) carrier") }
        return parts.joined(separator: ", ")
    }

    /// Three or four figures, with a comma for thousands.
    public static func number(_ value: Double) -> String {
        let size = abs(value)
        guard size >= 1_000 else {
            let text = String(format: size < 10 ? "%.2f" : size < 100 ? "%.1f" : "%.0f", value)
            guard text.contains(".") else { return text }
            return String(text.reversed().drop { $0 == "0" }.drop { $0 == "." }.reversed())
        }
        // To the nearest 10 above 1,000: the measurement is no better.
        let whole = Int((value / 10).rounded()) * 10
        return (whole < 0 ? "-" : "") + "\(abs(whole) / 1_000)," + String(format: "%03d", abs(whole) % 1_000)
    }

    public static func hertz(_ value: Double) -> String {
        abs(value) >= 10_000 ? String(format: "%.1f kHz", value / 1_000) : number(value) + " Hz"
    }

    static func slope(_ value: Double) -> String {
        let way = value < 0 ? "falling " : "rising ", size = abs(value)
        if size >= 1e6 { return way + String(format: "%.1f MHz per second", size / 1e6) }
        return way + String(format: "%.0f kHz per second", size / 1e3)
    }
}

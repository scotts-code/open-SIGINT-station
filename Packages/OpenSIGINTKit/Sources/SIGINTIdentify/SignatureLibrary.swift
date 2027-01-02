// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTMeasure

/// A measured external that a signature can constrain. Every case maps to
/// one field of a `SignalReport`, so a signature can only ask for what the
/// measurement pipeline actually measures (requirement A-07). Values are in
/// SI units: hertz, seconds, hertz per second.
public enum SignatureParameter: String, Sendable, Codable, Equatable, CaseIterable {
    /// Carrier or center frequency, Hz.
    case centerFrequency
    /// -3 dB bandwidth, Hz.
    case bandwidth3dB
    /// -26 dB bandwidth, Hz.
    case bandwidth26dB
    /// 99% occupied bandwidth (ITU-R SM.328), Hz.
    case occupiedBandwidth
    /// Frequency span of one sweep, Hz. For FMCW radars this is the
    /// "bandwidth" that signal guides quote.
    case sweepSpan
    /// Sweep slope, Hz/s, as a magnitude.
    case sweepRate
    /// Sweeps per second, Hz ("sweep rate" in signal guides).
    case sweepRepetitionFrequency
    /// Pulse width between 50% points, s.
    case pulseWidth
    /// Mean pulse repetition interval, s.
    case pri
    /// Mean pulse repetition frequency, Hz.
    case prf
    /// Pulse width divided by PRI.
    case dutyCycle
    /// Linear FM inside each pulse, Hz/s, as a magnitude.
    case intrapulseChirpRate
    /// Antenna scan period, s.
    case scanPeriod

    public var unit: ParameterUnit {
        switch self {
        case .centerFrequency, .bandwidth3dB, .bandwidth26dB, .occupiedBandwidth, .sweepSpan,
             .sweepRepetitionFrequency, .prf:
            return .hertz
        case .sweepRate, .intrapulseChirpRate: return .hertzPerSecond
        case .pulseWidth, .pri, .scanPeriod: return .seconds
        case .dutyCycle: return .ratio
        }
    }

    /// Plain-language name for match reasoning.
    public var displayName: String {
        switch self {
        case .centerFrequency: return "center frequency"
        case .bandwidth3dB: return "-3 dB bandwidth"
        case .bandwidth26dB: return "-26 dB bandwidth"
        case .occupiedBandwidth: return "99% occupied bandwidth"
        case .sweepSpan: return "sweep span"
        case .sweepRate: return "sweep slope"
        case .sweepRepetitionFrequency: return "sweeps per second"
        case .pulseWidth: return "pulse width"
        case .pri: return "PRI"
        case .prf: return "PRF"
        case .dutyCycle: return "duty cycle"
        case .intrapulseChirpRate: return "intrapulse chirp rate"
        case .scanPeriod: return "scan period"
        }
    }
}

/// A closed range of allowed values.
public struct ValueRange: Sendable, Codable, Equatable {
    public var min: Double
    public var max: Double

    public init(_ min: Double, _ max: Double) {
        self.min = Swift.min(min, max)
        self.max = Swift.max(min, max)
    }

    public func contains(_ v: Double) -> Bool { v >= min && v <= max }
    public var width: Double { max - min }
}

/// What a signature expects of one parameter: a set of ranges, or a set of
/// nominal values with a tolerance. The tolerance is the library's own
/// uncertainty about the value (how precisely the source states it, and
/// how much real transmitters vary), not the receiver's: the matcher adds
/// the measurement uncertainty on top.
public struct ParameterConstraint: Sendable, Codable, Equatable {
    public var parameter: SignatureParameter
    /// Allowed ranges. Used as given.
    public var ranges: [ValueRange]
    /// Nominal values, each widened by `relativeTolerance` x value plus
    /// `absoluteTolerance`.
    public var values: [Double]
    public var relativeTolerance: Double
    public var absoluteTolerance: Double
    /// A required parameter that is measured and disagrees rejects the
    /// signature. An optional one only lowers the score.
    public var required: Bool
    /// Where the figure comes from or why it is set this way.
    public var note: String?

    public init(_ parameter: SignatureParameter, ranges: [ValueRange] = [], values: [Double] = [],
                relativeTolerance: Double = 0, absoluteTolerance: Double = 0, required: Bool = true, note: String? = nil) {
        self.parameter = parameter
        self.ranges = ranges
        self.values = values
        self.relativeTolerance = relativeTolerance
        self.absoluteTolerance = absoluteTolerance
        self.required = required
        self.note = note
    }

    /// Every allowed interval: the ranges, then each nominal value widened
    /// by its tolerance.
    public var intervals: [ValueRange] {
        var all = ranges
        for v in values {
            let half = abs(v) * relativeTolerance + absoluteTolerance
            all.append(ValueRange(v - half, v + half))
        }
        return all
    }

    enum CodingKeys: String, CodingKey {
        case parameter, ranges, values, relativeTolerance, absoluteTolerance, required, note
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        parameter = try c.decode(SignatureParameter.self, forKey: .parameter)
        ranges = try c.decodeIfPresent([ValueRange].self, forKey: .ranges) ?? []
        values = try c.decodeIfPresent([Double].self, forKey: .values) ?? []
        relativeTolerance = try c.decodeIfPresent(Double.self, forKey: .relativeTolerance) ?? 0
        absoluteTolerance = try c.decodeIfPresent(Double.self, forKey: .absoluteTolerance) ?? 0
        required = try c.decodeIfPresent(Bool.self, forKey: .required) ?? true
        note = try c.decodeIfPresent(String.self, forKey: .note)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(parameter, forKey: .parameter)
        if !ranges.isEmpty { try c.encode(ranges, forKey: .ranges) }
        if !values.isEmpty { try c.encode(values, forKey: .values) }
        if relativeTolerance != 0 { try c.encode(relativeTolerance, forKey: .relativeTolerance) }
        if absoluteTolerance != 0 { try c.encode(absoluteTolerance, forKey: .absoluteTolerance) }
        if !required { try c.encode(required, forKey: .required) }
        try c.encodeIfPresent(note, forKey: .note)
    }
}

/// Where a signature's figures come from.
public struct SourceReference: Sendable, Codable, Equatable {
    public var title: String
    public var url: String?
    /// The date the source was read, ISO 8601 (yyyy-mm-dd).
    public var retrieved: String?

    public init(title: String, url: String? = nil, retrieved: String? = nil) {
        self.title = title
        self.url = url
        self.retrieved = retrieved
    }
}

/// One known signal type, described only by externals the pipeline
/// measures.
public struct Signature: Sendable, Codable, Equatable, Identifiable {
    /// Stable identifier, lower-case with dashes, unique in its library.
    public var id: String
    public var name: String
    /// Broad class, for grouping in the UI: "oth-radar", "ionosonde",
    /// "radar", "digital-mode", "broadcast", "time-signal" and so on.
    public var category: String
    public var summary: String
    /// Signal families (from the shape classifier) this signal can show.
    /// Empty means any.
    public var families: [SignalFamily]
    /// Allowed sweep shapes, when the signal sweeps. Empty means any.
    public var sweepShapes: [SweepShape]
    /// Allowed PRI patterns, when the signal is pulsed. Empty means any.
    public var priPatterns: [PRIPattern]
    public var constraints: [ParameterConstraint]
    /// Operating modes whose parameters go together (a bandwidth that is
    /// only used with one sweep rate, say). Each variant's constraints
    /// replace the base constraint on the same parameter. The matcher
    /// tries every variant and keeps the best.
    public var variants: [SignatureVariant]
    /// Features the pipeline does not measure yet (an intro tone, a
    /// modulation type), shown to the user as things to check by eye or
    /// ear. They never affect the score.
    public var unmeasuredFeatures: [String]
    /// Identifier of a decoder that can go further once this signal is
    /// identified, such as "ft8".
    public var decoder: String?
    /// Identifier of a recognizer that can confirm this signal from its
    /// waveform. The externals of such a signal fit too many others (a
    /// voice is as wide as a modem), so it is only named once confirmed.
    public var recognizer: String?
    public var sources: [SourceReference]

    public init(id: String, name: String, category: String, summary: String, families: [SignalFamily] = [],
                sweepShapes: [SweepShape] = [], priPatterns: [PRIPattern] = [], constraints: [ParameterConstraint],
                variants: [SignatureVariant] = [], unmeasuredFeatures: [String] = [], decoder: String? = nil, recognizer: String? = nil,
                sources: [SourceReference] = []) {
        self.id = id
        self.name = name
        self.category = category
        self.summary = summary
        self.families = families
        self.sweepShapes = sweepShapes
        self.priPatterns = priPatterns
        self.constraints = constraints
        self.variants = variants
        self.unmeasuredFeatures = unmeasuredFeatures
        self.decoder = decoder
        self.recognizer = recognizer
        self.sources = sources
    }

    enum CodingKeys: String, CodingKey {
        case id, name, category, summary, families, sweepShapes, priPatterns, constraints, variants, unmeasuredFeatures, decoder, recognizer, sources
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        category = try c.decode(String.self, forKey: .category)
        summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? ""
        families = try c.decodeIfPresent([SignalFamily].self, forKey: .families) ?? []
        sweepShapes = try c.decodeIfPresent([SweepShape].self, forKey: .sweepShapes) ?? []
        priPatterns = try c.decodeIfPresent([PRIPattern].self, forKey: .priPatterns) ?? []
        constraints = try c.decode([ParameterConstraint].self, forKey: .constraints)
        variants = try c.decodeIfPresent([SignatureVariant].self, forKey: .variants) ?? []
        unmeasuredFeatures = try c.decodeIfPresent([String].self, forKey: .unmeasuredFeatures) ?? []
        self.decoder = try c.decodeIfPresent(String.self, forKey: .decoder)
        recognizer = try c.decodeIfPresent(String.self, forKey: .recognizer)
        sources = try c.decodeIfPresent([SourceReference].self, forKey: .sources) ?? []
    }

    public func constraint(for parameter: SignatureParameter) -> ParameterConstraint? {
        constraints.first { $0.parameter == parameter }
    }

    /// The constraint sets the matcher tries: the base set alone when there
    /// are no variants, otherwise one set per variant.
    public var constraintSets: [(variant: SignatureVariant?, constraints: [ParameterConstraint])] {
        if variants.isEmpty { return [(nil, constraints)] }
        var sets: [(variant: SignatureVariant?, constraints: [ParameterConstraint])] = []
        for v in variants {
            var set: [ParameterConstraint] = constraints.filter { c in !v.constraints.contains { $0.parameter == c.parameter } }
            set += v.constraints
            sets.append((v, set))
        }
        return sets
    }
}

/// One operating mode of a signature.
public struct SignatureVariant: Sendable, Codable, Equatable {
    public var id: String
    public var name: String
    public var constraints: [ParameterConstraint]

    public init(id: String, name: String, constraints: [ParameterConstraint]) {
        self.id = id
        self.name = name
        self.constraints = constraints
    }
}

/// A signature library file: `{"format": "oss-signature-library",
/// "version": 1, ...}`. Users can add their own libraries alongside the
/// bundled one; Docs/phase4-identification.md describes the format.
public struct SignatureLibrary: Sendable, Codable, Equatable {
    public static let formatName = "oss-signature-library"
    public static let currentVersion = 1

    public var format: String
    public var version: Int
    public var name: String
    public var summary: String
    public var signatures: [Signature]

    public init(name: String, summary: String = "", signatures: [Signature]) {
        format = Self.formatName
        version = Self.currentVersion
        self.name = name
        self.summary = summary
        self.signatures = signatures
    }

    public enum LoadError: Error, Equatable, CustomStringConvertible {
        case wrongFormat(String)
        case unsupportedVersion(Int)
        case invalid([String])
        case missingResource(String)

        public var description: String {
            switch self {
            case let .wrongFormat(f): return "not a signature library (format \"\(f)\")"
            case let .unsupportedVersion(v): return "signature library version \(v) is newer than this app supports"
            case let .invalid(problems): return "invalid signature library: " + problems.joined(separator: "; ")
            case let .missingResource(name): return "bundled resource \(name) is missing"
            }
        }
    }

    /// Decodes and validates a library.
    public static func load(from data: Data) throws -> SignatureLibrary {
        let library = try JSONDecoder().decode(SignatureLibrary.self, from: data)
        guard library.format == formatName else { throw LoadError.wrongFormat(library.format) }
        guard library.version <= currentVersion else { throw LoadError.unsupportedVersion(library.version) }
        let problems = library.validate()
        guard problems.isEmpty else { throw LoadError.invalid(problems) }
        return library
    }

    /// The files that make up the bundled library.
    static let bundledFiles = ["signatures-hf", "signatures-othr", "signatures-vhf-up"]

    /// The library that ships with the app: HF and over-the-horizon
    /// signals, time signals and amateur digital modes, plus US signals
    /// from VHF to 7 GHz.
    public static func bundled() throws -> SignatureLibrary {
        var result = SignatureLibrary(name: "open-SIGINT-station signatures", signatures: [])
        for file in bundledFiles {
            guard let url = Bundle.module.url(forResource: file, withExtension: "json") else {
                throw LoadError.missingResource("\(file).json")
            }
            let part = try load(from: Data(contentsOf: url))
            result.summary += (result.summary.isEmpty ? "" : " ") + part.summary
            result.signatures += part.signatures
        }
        let problems = result.validate()
        guard problems.isEmpty else { throw LoadError.invalid(problems) }
        return result
    }

    /// Problems that make the library unusable: duplicate identifiers,
    /// constraints with nothing allowed, negative tolerances, parameters
    /// given twice in one signature.
    public func validate() -> [String] {
        var problems: [String] = []
        var seen = Set<String>()
        for s in signatures {
            if s.id.isEmpty { problems.append("a signature has an empty id") }
            if !seen.insert(s.id).inserted { problems.append("duplicate id \(s.id)") }
            if s.constraints.isEmpty && s.variants.isEmpty { problems.append("\(s.id): no constraints") }
            var variantIDs = Set<String>()
            for v in s.variants where !variantIDs.insert(v.id).inserted {
                problems.append("\(s.id): duplicate variant \(v.id)")
            }
            var groups: [(String, [ParameterConstraint])] = [(s.id, s.constraints)]
            for v in s.variants { groups.append(("\(s.id)/\(v.id)", v.constraints)) }
            for (name, constraints) in groups {
                var parameters = Set<SignatureParameter>()
                for c in constraints {
                    if !parameters.insert(c.parameter).inserted { problems.append("\(name): \(c.parameter.rawValue) given twice") }
                    if c.intervals.isEmpty { problems.append("\(name): \(c.parameter.rawValue) allows nothing") }
                    if c.relativeTolerance < 0 || c.absoluteTolerance < 0 {
                        problems.append("\(name): \(c.parameter.rawValue) has a negative tolerance")
                    }
                }
            }
        }
        return problems
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }

    /// This library with `other`'s signatures added; a signature in
    /// `other` replaces one here with the same id.
    public func merging(_ other: SignatureLibrary) -> SignatureLibrary {
        var result = self
        for s in other.signatures {
            if let i = result.signatures.firstIndex(where: { $0.id == s.id }) {
                result.signatures[i] = s
            } else {
                result.signatures.append(s)
            }
        }
        return result
    }
}

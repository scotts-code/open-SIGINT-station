// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTIdentify
import SIGINTMeasure
import SIGINTOperations

/// What the inspector shows about one measured signal's likely identity.
/// Built from the measurement report after measuring, never instead of it.
public struct SignalMatches: Sendable, Equatable {
    public var identification: Identification
    /// Some signature in the library is used at the measured frequency
    /// (nil when the frequency was not measured).
    public var libraryCoversFrequency: Bool?
    /// Signatures compared.
    public var librarySize: Int
    /// What came of checking the waveform for the types that fit but need it.
    public var checks: [RecognitionCheck] = []

    /// The type the waveform confirmed.
    public var confirmed: RecognitionCheck? { checks.first(where: \.isConfirmed) }

    /// The checks worth showing: once a type is confirmed, that the signal is
    /// not another says nothing more.
    public var shownChecks: [RecognitionCheck] { confirmed.map { [$0] } ?? checks }

    /// Candidates listed at first; the rest are counted.
    public static let shownCandidates = 3

    /// The name to put beside the signal, worded as strongly as the
    /// evidence allows and no more.
    public var headline: String {
        if let confirmed { return confirmed.fullName }
        let candidates = identification.candidates
        switch identification.status {
        case .identified:
            return "Likely " + Self.name(candidates[0])
        case .ambiguous:
            var names: [String] = []
            for match in matches.prefix(Self.shownCandidates) { names.append(Self.name(match)) }
            let more = matches.count - names.count
            return "Likely " + names.joined(separator: " or ") + (more > 0 ? " or \(more) more" : "")
        case .possible where onlyFrequencyFits:
            return unnamed
        case .possible:
            let more = candidates.count - 1
            return "Possibly " + Self.name(candidates[0]) + (more > 0 ? " or \(more) more" : "")
        case .unidentified:
            return unnamed
        }
    }

    /// What a signal that fits no library entry is called: by its shape
    /// where that says something, with the names the Detections list uses.
    private var unnamed: String {
        let report = identification.report
        if report.family == .impulsive { return "Impulse noise" }
        if report.shapeName == "narrowband FM" { return "Narrowband FM" }
        if report.shapeName == "carrier" { return "Narrow carrier" }
        return RegionMeasurement.isBursty(report) ? "Bursty signal" : "Unknown"
    }

    /// One sentence saying why the headline is worded as it is.
    public var summary: String {
        if let confirmed { return confirmed.headline }
        switch identification.status {
        case .identified:
            return "One known signal fits the measurements."
        case .ambiguous:
            return "\(matches.count) known signals fit equally well on what was measured."
        case .possible where onlyFrequencyFits:
            return "Some known signals are used at this frequency, but nothing else was measured well enough to suggest one."
        case .possible:
            return "Nothing measured rules this out, but too little was measured, or not precisely enough, to call it a match."
        case .unidentified:
            if libraryCoversFrequency == false {
                return "The signal library has no entry at this frequency yet. It holds \(counted(librarySize, "signal"))."
            }
            return "None of the \(librarySize) signals in the library fits what was measured."
        }
    }

    /// The first candidate has nothing but its frequency going for it: a
    /// band is full of other things, so that is no reason to name it.
    var onlyFrequencyFits: Bool {
        guard let first = identification.candidates.first else { return false }
        return !first.evidence.contains { $0.outcome == .consistent && $0.informative && $0.parameter != SignatureParameter.centerFrequency.rawValue }
    }

    /// Candidates every measured value supports.
    public var matches: [SignatureMatch] { identification.candidates.filter { $0.verdict == .match } }

    public static func name(_ match: SignatureMatch) -> String {
        match.variant.map { "\(match.name) (\($0))" } ?? match.name
    }

    /// How well one candidate fits, in counts rather than a percentage: the
    /// score is not a probability that the name is right.
    public static func fit(_ match: SignatureMatch) -> String {
        let numeric = match.evidence.filter { SignatureParameter(rawValue: $0.parameter) != nil }
        let measured = numeric.filter { $0.outcome != .notMeasured }
        let supporting = numeric.filter { $0.outcome == .consistent && $0.informative }
        var text = "\(supporting.count) of \(counted(numeric.count, "value")) confirmed"
        let coarse = measured.filter { $0.outcome == .marginal || ($0.outcome == .consistent && !$0.informative) }.count
        let missing = numeric.count - measured.count
        let against = measured.filter { $0.outcome == .inconsistent }.count
        if coarse > 0 { text += ", \(coarse) inconclusive" }
        if missing > 0 { text += ", \(missing) not measured" }
        if against > 0 { text += ", \(against) disagreeing" }
        return text
    }
}

/// Compares measured signals with the bundled signature library.
public enum SignalMatching {
    /// The library and US allocation table, read once.
    static let bundled = Result { try Identifier.bundled() }

    /// Matches for each report, by report id.
    /// - Parameter centerKnown: false when the capture's center frequency is
    ///   unknown. The reports then hold offsets, which must not be compared
    ///   with real frequencies.
    public static func matches(for reports: [SignalReport], centerKnown: Bool) throws -> [Int: SignalMatches] {
        try matches(for: reports, centerKnown: centerKnown, using: bundled.get())
    }

    static func matches(for reports: [SignalReport], centerKnown: Bool, using identifier: Identifier) -> [Int: SignalMatches] {
        var result: [Int: SignalMatches] = [:]
        for report in reports {
            var report = report
            if !centerKnown {
                report.centerFrequency = .notMeasured(reason: "the capture's center frequency is not known")
            }
            result[report.id] = SignalMatches(identification: identifier.identify(report),
                                              libraryCoversFrequency: covers(report.centerFrequency, identifier.matcher),
                                              librarySize: identifier.matcher.library.signatures.count)
        }
        return result
    }

    private static func covers(_ frequency: Parameter, _ matcher: SignatureMatcher) -> Bool? {
        guard frequency.value != nil else { return nil }
        for signature in matcher.library.signatures {
            for set in signature.constraintSets {
                guard let constraint = set.constraints.first(where: { $0.parameter == .centerFrequency }) else { return true }
                if matcher.compare(frequency, with: constraint).outcome != .inconsistent { return true }
            }
        }
        return false
    }
}

#if canImport(Observation)
/// A live decoder that can read a matched signal further.
public enum LiveDecoder: String, Sendable, CaseIterable {
    case ft8, ft4, wspr, radiosonde

    public var name: String {
        switch self {
        case .ft8: return "FT8"
        case .ft4: return "FT4"
        case .wspr: return "WSPR"
        case .radiosonde: return "Weather Balloons"
        }
    }

    var setting: WritableKeyPath<DecoderSettings, Bool> {
        switch self {
        case .ft8: return \.ft8Live
        case .ft4: return \.ft4Live
        case .wspr: return \.wsprLive
        case .radiosonde: return \.sondeLive
        }
    }
}

extension SignalMatches {
    /// Live decoders for the candidates still standing, best first.
    /// A signature may name a decoder the app does not have (HFDL): those
    /// are left out.
    public var decoders: [LiveDecoder] {
        var found: [LiveDecoder] = []
        for candidate in identification.candidates {
            if let decoder = candidate.decoder.flatMap(LiveDecoder.init(rawValue:)), !found.contains(decoder) { found.append(decoder) }
        }
        return found
    }
}

extension DecoderController {
    public func isLive(_ decoder: LiveDecoder) -> Bool { settings[keyPath: decoder.setting] }

    /// Turns a live decoder on, as its switch in the Decode menu does.
    public func turnOn(_ decoder: LiveDecoder) { settings[keyPath: decoder.setting] = true }
}

extension StationController {
    /// Opens an inspector on the selection and measures it as soon as the
    /// signal is cut out, so its likely matches show without a click.
    @discardableResult
    public func openIdentified(for region: WaterfallRegion) -> Int {
        let id = openInspector(for: region)
        inspector(id: id)?.measuresWhenLoaded = true
        return id
    }
}
#endif

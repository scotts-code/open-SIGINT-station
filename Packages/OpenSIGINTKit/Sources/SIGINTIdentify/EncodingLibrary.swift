// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTMeasure

/// One protocol (or kind of signal), with the figures that tell it from
/// others of the same modulation.
public struct EncodingMember: Sendable, Codable, Equatable, Identifiable {
    /// What a successful decode proves.
    public enum Check: String, Sendable, Codable {
        /// The message carries a checksum: reading one confirms the protocol.
        case crc
        /// Error correction that noise and other signals rarely fit.
        case code
        /// Nothing: text or a picture that appears is not proof by itself.
        case none
    }

    public var id: String
    public var name: String
    public var family: EncodingFamily
    /// Other kinds of modulation it can measure as, being short or unusual.
    /// Worth its decoder then, but not named as probable.
    public var looksLike: [EncodingFamily]?
    /// What the main carrier may be modulated with; "" when the data is sent
    /// directly. Missing: directly only.
    public var carrierModulation: [String]?
    /// Tones or phases.
    public var orders: [Int]?
    /// Hertz between tones, or between carriers.
    public var spacing: [Double]?
    /// Symbols a second.
    public var symbolRate: [Double]?
    /// Hertz per second, as magnitudes, or the range they lie in.
    public var slopes: [Double]?
    public var slopeRange: [Double]?
    /// Least and greatest width, hertz.
    public var width: [Double]?
    /// How bits become symbols: NRZI, Manchester. PCM belongs here.
    public var lineCode: String?
    /// "hdlc" for frames between HDLC flags.
    public var framing: String?
    /// Length of one transmission, seconds, when it is fixed.
    public var seconds: Double?
    /// Where it is usually found, hertz, and whether it is found nowhere else.
    public var bands: [[Double]]?
    public var onlyInBands: Bool?
    public var check: Check?
    /// Ids of the decoder, the recognizer and the signature library's entry, where there are any.
    public var decoder: String?
    public var recognizer: String?
    public var signature: String?
    /// What it is for. A label, never measured.
    public var use: String
    /// Where the figures come from.
    public var source: String

    enum CodingKeys: String, CodingKey {
        case id, name, family, orders, spacing, slopes, width, framing, seconds, bands, check, decoder, recognizer, signature, use, source
        case carrierModulation = "carrier_modulation", symbolRate = "symbol_rate", slopeRange = "slope_range", lineCode = "line_code"
        case onlyInBands = "only_in_bands", looksLike = "looks_like"
    }

    /// Whether any part of `band` (hertz) is where this protocol is usually found; nil when that is not known.
    public func isUsual(at band: ClosedRange<Double>) -> Bool? {
        bands.map { $0.contains { $0[0] <= band.upperBound && $0[1] >= band.lowerBound } }
    }
}

/// How far an answer goes. More exact answers (the class of radio, one
/// transmitter) can follow `confirmedProtocol` once they can be measured.
public enum IdentityLevel: Int, Sendable, Codable, Comparable {
    case unknown
    case modulation
    case probableProtocol
    case confirmedProtocol

    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

/// A protocol that fits the measurements, and why.
public struct EncodingMatch: Sendable, Equatable, Identifiable {
    public var member: EncodingMember
    /// For ranking only: higher fits better.
    public var score: Double
    /// Figures that were measured and agree.
    public var agreeing: [String]
    public var id: String { member.id }
}

/// The app's one list of protocols by modulation (Docs/signal-decode.md).
public struct EncodingLibrary: Sendable, Codable, Equatable {
    public static let formatName = "oss-encoding-library"
    public static let currentVersion = 1

    public var format: String
    public var version: Int
    public var summary: String
    public var members: [EncodingMember]

    public static func load(from data: Data) throws -> EncodingLibrary {
        let library = try JSONDecoder().decode(EncodingLibrary.self, from: data)
        guard library.format == formatName else { throw SignatureLibrary.LoadError.wrongFormat(library.format) }
        guard library.version <= currentVersion else { throw SignatureLibrary.LoadError.unsupportedVersion(library.version) }
        let problems = library.problems()
        guard problems.isEmpty else { throw SignatureLibrary.LoadError.invalid(problems) }
        return library
    }

    /// The list that ships with the app.
    public static let bundled: Result<EncodingLibrary, any Error> = Result {
        guard let url = Bundle.module.url(forResource: "encodings", withExtension: "json") else {
            throw SignatureLibrary.LoadError.missingResource("encodings.json")
        }
        return try load(from: Data(contentsOf: url))
    }

    func problems() -> [String] {
        var found: [String] = [], seen: Set<String> = []
        for member in members {
            if !seen.insert(member.id).inserted { found.append("\(member.id) is listed twice") }
            for range in (member.bands ?? []) + [member.width, member.slopeRange].compactMap({ $0 }) where range.count != 2 || range[0] > range[1] {
                found.append("\(member.id) has a range that is not two rising values")
            }
            if let wrong = (member.carrierModulation ?? []).first(where: { $0 != "" && CarrierModulation(rawValue: $0) == nil }) {
                found.append("\(member.id) has an unknown carrier modulation \"\(wrong)\"")
            }
            for value in (member.spacing ?? []) + (member.symbolRate ?? []) + (member.slopes ?? []) where value <= 0 {
                found.append("\(member.id) has a figure that is not above 0")
            }
        }
        return found
    }

    /// The family of a decoder's protocol, for grouping decoders.
    public func family(ofDecoder id: String) -> EncodingFamily? { members.first { $0.decoder == id }?.family }

    /// The protocols that fit a measurement, best first. Every figure that was
    /// measured must agree with the protocol's; the rest don't count.
    /// - Parameter band: where the signal lies, in real hertz.
    public func matches(for measured: EncodingMeasurement, at band: ClosedRange<Double>) -> [EncodingMatch] {
        guard let family = measured.family, family != .unclear else { return [] }
        // Fast pulses look like on-off keying.
        return members.filter { $0.family == family || (family == .onOff && $0.family == .pulses) || $0.looksLike?.contains(family) == true }.compactMap { Self.match($0, measured, band) }.sorted {
            $0.score != $1.score ? $0.score > $1.score : $0.member.name < $1.member.name
        }
    }

    /// Where the modulation could not be told: the protocols usually found
    /// just here whose width fits, narrowest use of the spectrum first.
    public func usual(at band: ClosedRange<Double>, width: Double) -> [EncodingMember] {
        func span(_ m: EncodingMember) -> Double { (m.bands ?? []).reduce(0) { $0 + $1[1] - $1[0] } }
        return members.filter { m in
            guard m.isUsual(at: band) == true, span(m) < 5e6 else { return false }
            if let limits = m.width, !(limits[0] / 1.5 ... limits[1] * 1.5).contains(width) { return false }
            if let count = m.orders?.max(), let spacing = m.spacing?.max(), m.family == .frequencyShift, (m.carrierModulation ?? []).isEmpty {
                return width < 3 * Double(count + 1) * spacing && width > 0.3 * Double(count) * spacing
            }
            return true
        }.sorted { span($0) < span($1) }
    }

    private static func match(_ member: EncodingMember, _ measured: EncodingMeasurement, _ band: ClosedRange<Double>) -> EncodingMatch? {
        let usual = member.isUsual(at: band)
        if usual == false, member.onlyInBands == true { return nil }
        // None of its own figures were measured.
        if member.looksLike?.contains(measured.family ?? .unclear) == true { return EncodingMatch(member: member, score: 0.1, agreeing: ["frequency"]) }
        guard (member.carrierModulation ?? [""]).contains(measured.carrierModulation?.rawValue ?? "")
            // An AM or FM signal is what an analog entry without a word on it may be.
            || (member.family == .analog && member.carrierModulation == nil) else { return nil }
        var score = 0.0, agreeing: [String] = []
        // How near the nearest listed value is: 1 exact, 0 at the limit, nil beyond it.
        func nearness(_ value: MeasuredValue, _ listed: [Double], least: Double) -> Double? {
            let off = listed.map { abs(value.value - $0) / max(least * $0, 3 * value.standardUncertainty) }.min() ?? 0
            return off <= 1 ? 1 - off : nil
        }
        if let orders = member.orders, !measured.orders.isEmpty {
            // Some tones may not have been sent while the box was recorded.
            let fits = measured.orders.contains { n in
                orders.contains(n) || (member.family == .frequencyShift && n > 2 && orders.contains { $0 > n && 2 * n > $0 })
            }
            guard fits else { return nil }
            if measured.orders.count == 1, orders.contains(measured.orders[0]) { score += 1 }
            agreeing.append(member.family == .phaseShift ? "phases" : "number of tones")
        }
        if let listed = member.spacing, let value = measured.spacing {
            guard let near = nearness(value, listed, least: 0.06) else { return nil }
            score += 1 + near
            agreeing.append("spacing")
        }
        if let listed = member.symbolRate, let value = measured.symbolRate {
            guard let near = nearness(value, listed, least: 0.05) else { return nil }
            score += 1 + near
            agreeing.append("symbol rate")
        }
        if let value = measured.slope {
            if let listed = member.slopes {
                guard let near = nearness(MeasuredValue(abs(value.value), uncertainty: value.standardUncertainty, unit: value.unit), listed, least: 0.06)
                else { return nil }
                score += 1 + near
                agreeing.append("slope")
            } else if let range = member.slopeRange {
                guard (range[0] ... range[1]).contains(abs(value.value)) else { return nil }
                score += 1
                agreeing.append("slope")
            }
        }
        if let limits = member.width {
            guard (limits[0] / 1.5 ... limits[1] * 1.5).contains(measured.width) else { return nil }
            score += 0.3
            agreeing.append("width")
        }
        if measured.hasHDLCFraming {
            guard member.framing == "hdlc" else { return nil }
            score += 1
            agreeing.append("HDLC framing")
        }
        if usual == true {
            // Its own channel says more than a whole amateur band.
            let narrow = (member.bands ?? []).contains { $0[1] - $0[0] < 1e5 && $0[0] <= band.upperBound && $0[1] >= band.lowerBound }
            score += narrow ? 1 : 0.6
            agreeing.append("frequency")
        } else if usual == false {
            score -= 0.5
        }
        return EncodingMatch(member: member, score: score, agreeing: agreeing)
    }
}

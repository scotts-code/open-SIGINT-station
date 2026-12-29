// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTMeasure

/// A radio service allocated in a band, as the allocation tables name
/// them ("Amateur", "Aeronautical mobile (R)", "Broadcasting").
public struct AllocatedService: Sendable, Codable, Equatable {
    public enum Status: String, Sendable, Codable, Equatable {
        /// Capital letters in the tables: protected.
        case primary
        /// Lower case in the tables: must not interfere with primary users.
        case secondary
    }

    public var name: String
    public var status: Status

    public init(_ name: String, _ status: Status = .primary) {
        self.name = name
        self.status = status
    }
}

/// One band of a frequency allocation table.
public struct FrequencyAllocation: Sendable, Codable, Equatable {
    public var lowerHz: Double
    public var upperHz: Double
    public var services: [AllocatedService]
    /// Typical users and channel plans in the band ("WWV and WWVH",
    /// "HFDL ground stations"), for the user's orientation.
    public var uses: String?
    /// The footnote or rule the entry rests on, such as "RR 5.132A".
    public var reference: String?

    public init(_ lowerHz: Double, _ upperHz: Double, _ services: [AllocatedService], uses: String? = nil, reference: String? = nil) {
        self.lowerHz = lowerHz
        self.upperHz = upperHz
        self.services = services
        self.uses = uses
        self.reference = reference
    }

    public func overlaps(_ lo: Double, _ hi: Double) -> Bool { lo <= upperHz && hi >= lowerHz }
    public func contains(_ lo: Double, _ hi: Double) -> Bool { lo >= lowerHz && hi <= upperHz }

    public var label: String {
        var primary: [String] = []
        for s in services { primary.append(s.status == .primary ? s.name.uppercased() : s.name.lowercased()) }
        return primary.joined(separator: ", ")
    }
}

/// A known emitter near the station, entered by the user (requirement
/// F-07: "and known local emitters"). Kept in the user's own settings,
/// never in the repository, because it can reveal where the station is.
public struct LocalEmitter: Sendable, Codable, Equatable {
    public var name: String
    public var frequencyHz: Double
    /// How far from `frequencyHz` a detection may be and still be this
    /// emitter.
    public var toleranceHz: Double
    public var note: String?

    public init(name: String, frequencyHz: Double, toleranceHz: Double, note: String? = nil) {
        self.name = name
        self.frequencyHz = frequencyHz
        self.toleranceHz = toleranceHz
        self.note = note
    }
}

/// What the allocation table says about one detection.
public struct AllocationLookup: Sendable, Codable, Equatable {
    public enum Fit: String, Sendable, Codable, Equatable {
        /// The whole emission, with its uncertainty, lies in one band.
        case withinBand
        /// It straddles a band edge, or its uncertainty does.
        case acrossBands
        /// No band of the table covers it.
        case notInTable
        /// The report has no center frequency.
        case noFrequency
    }

    public var fit: Fit
    public var allocations: [FrequencyAllocation]
    public var localEmitters: [LocalEmitter]
    /// One sentence for the user.
    public var explanation: String
}

/// A frequency allocation table file: `{"format": "oss-allocation-table",
/// "version": 1, ...}`. The bundled table is a simplified extract of the US
/// table; see `Docs/phase4-identification.md`.
public struct AllocationTable: Sendable, Codable, Equatable {
    public static let formatName = "oss-allocation-table"
    public static let currentVersion = 1

    public var format: String
    public var version: Int
    public var name: String
    /// The authority and edition the extract follows.
    public var authority: String
    public var summary: String
    public var entries: [FrequencyAllocation]

    public init(name: String, authority: String, summary: String = "", entries: [FrequencyAllocation]) {
        format = Self.formatName
        version = Self.currentVersion
        self.name = name
        self.authority = authority
        self.summary = summary
        self.entries = entries
    }

    public static func load(from data: Data) throws -> AllocationTable {
        let table = try JSONDecoder().decode(AllocationTable.self, from: data)
        guard table.format == formatName else { throw SignatureLibrary.LoadError.wrongFormat(table.format) }
        guard table.version <= currentVersion else { throw SignatureLibrary.LoadError.unsupportedVersion(table.version) }
        let problems = table.validate()
        guard problems.isEmpty else { throw SignatureLibrary.LoadError.invalid(problems) }
        return table
    }

    /// The bundled US extract.
    public static func bundledUS() throws -> AllocationTable {
        guard let url = Bundle.module.url(forResource: "allocations-us", withExtension: "json") else {
            throw SignatureLibrary.LoadError.missingResource("allocations-us.json")
        }
        return try load(from: Data(contentsOf: url))
    }

    public func validate() -> [String] {
        var problems: [String] = []
        for e in entries {
            if !(e.lowerHz < e.upperHz) { problems.append("band \(e.lowerHz)-\(e.upperHz) Hz is empty") }
            if e.services.isEmpty { problems.append("band \(e.lowerHz)-\(e.upperHz) Hz has no service") }
        }
        return problems
    }

    /// The bands an emission touches. The emission spans its bandwidth
    /// (the 99% occupied bandwidth, else -26 dB, else -3 dB, else zero)
    /// widened by `k` standard uncertainties of the center frequency.
    public func lookup(_ report: SignalReport, localEmitters: [LocalEmitter] = [], k: Double = 2) -> AllocationLookup {
        guard let f = report.centerFrequency.value else {
            return AllocationLookup(fit: .noFrequency, allocations: [], localEmitters: [],
                                    explanation: "no center frequency: \(report.centerFrequency.reason ?? "not measured")")
        }
        let width = Self.width(of: report)
        return lookup(centerHz: f.value, halfWidthHz: width / 2 + k * f.standardUncertainty, localEmitters: localEmitters)
    }

    public func lookup(centerHz: Double, halfWidthHz: Double = 0, localEmitters: [LocalEmitter] = []) -> AllocationLookup {
        let lo = centerHz - halfWidthHz
        let hi = centerHz + halfWidthHz
        let hits = entries.filter { $0.overlaps(lo, hi) }.sorted { $0.lowerHz < $1.lowerHz }
        let locals = localEmitters.filter { abs($0.frequencyHz - centerHz) <= $0.toleranceHz + halfWidthHz }
        let fit: AllocationLookup.Fit
        if hits.isEmpty {
            fit = .notInTable
        } else if hits.count == 1 && hits[0].contains(lo, hi) {
            fit = .withinBand
        } else {
            fit = .acrossBands
        }
        // Enough digits to tell the two ends apart.
        let digits = hi > lo && lo > 0 ? min(max(4, Int(log10(hi / (hi - lo)).rounded(.up)) + 1), 12) : 9
        let span = SignatureMatcher.format(lo, .hertz, digits: digits)
            + (hi > lo ? " to " + SignatureMatcher.format(hi, .hertz, digits: digits) : "")
        var sentence: String
        switch fit {
        case .withinBand:
            sentence = "\(span) lies in \(Self.describe(hits[0])) (\(authority))"
        case .acrossBands:
            var names: [String] = []
            for h in hits { names.append(Self.describe(h)) }
            sentence = "\(span) touches " + names.joined(separator: "; ") + " (\(authority))"
        case .notInTable:
            sentence = "\(span) is not covered by \(name)"
        case .noFrequency:
            sentence = ""
        }
        if !locals.isEmpty {
            var names: [String] = []
            for l in locals { names.append(l.name) }
            sentence += "; known local emitter: " + names.joined(separator: ", ")
        }
        return AllocationLookup(fit: fit, allocations: hits, localEmitters: locals, explanation: sentence)
    }

    static func describe(_ e: FrequencyAllocation) -> String {
        var s = SignatureMatcher.format(e.lowerHz, .hertz) + "-" + SignatureMatcher.format(e.upperHz, .hertz) + " " + e.label
        if let u = e.uses { s += " (\(u))" }
        return s
    }

    static func width(of r: SignalReport) -> Double {
        if let sweep = r.sweep, let span = sweep.span.value { return abs(span.value) }
        if let b = r.bandwidth {
            if let v = b.occupied99.value { return v.value }
            if let v = b.minus26dB.value { return v.value }
            if let v = b.minus3dB.value { return v.value }
        }
        return 0
    }
}

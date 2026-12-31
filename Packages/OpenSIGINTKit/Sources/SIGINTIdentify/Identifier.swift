// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTMeasure

/// The identification of one emission: built on its measurement report,
/// never instead of it. The report travels with the result, so every label
/// can be traced back to the measured parameters, and an emission nothing
/// fits is logged as unidentified with its full parameter set
/// (requirement A-08).
public struct Identification: Sendable, Codable, Equatable, Identifiable {
    public enum Status: String, Sendable, Codable, Equatable {
        /// One signature matches.
        case identified
        /// Several signatures match and the measured externals cannot
        /// separate them.
        case ambiguous
        /// Nothing contradicts some signatures, but too little was measured
        /// to call it.
        case possible
        /// Nothing fits: "unidentified, here are its parameters".
        case unidentified
    }

    public var id: Int { report.id }
    public var status: Status
    /// Short label for the waterfall and the signal log.
    public var label: String
    /// Matching and possible candidates, best first. Rejections are kept
    /// separately so the UI can show why the obvious guesses failed.
    public var candidates: [SignatureMatch]
    public var rejected: [SignatureMatch]
    /// Signals that fit but take a look at the waveform to tell from others
    /// (`Signature.recognizer`). They count for nothing in `status`.
    public var unconfirmed: [SignatureMatch]
    /// For an ambiguous result: what, if measured or measured better,
    /// would tell the top candidates apart.
    public var separatingParameters: [String]
    public var allocation: AllocationLookup?
    /// The full measurement report the identification rests on.
    public var report: SignalReport
}

/// Measurement report in, identification out: frequency-plan lookup
/// (F-07), signature matching (F-08, A-07) and the unidentified log
/// (A-08).
public struct Identifier: Sendable {
    public var matcher: SignatureMatcher
    public var allocations: AllocationTable?
    public var localEmitters: [LocalEmitter]
    /// How many rejected candidates to keep for display.
    public var keptRejections = 5

    public init(library: SignatureLibrary, allocations: AllocationTable? = nil, localEmitters: [LocalEmitter] = []) {
        matcher = SignatureMatcher(library: library)
        self.allocations = allocations
        self.localEmitters = localEmitters
    }

    /// The bundled library and US allocation table.
    public static func bundled() throws -> Identifier {
        try Identifier(library: .bundled(), allocations: .bundledUS())
    }

    public func identify(_ report: SignalReport) -> Identification {
        let compared = matcher.candidates(for: report)
        let unconfirmed = compared.filter { $0.recognizer != nil && $0.verdict != .rejected }
        let all = compared.filter { $0.recognizer == nil || $0.verdict == .rejected }
        let matches = all.filter { $0.verdict == .match }
        let possibles = all.filter { $0.verdict == .possible }
        var rejected = all.filter { $0.verdict == .rejected }
        // Rejections nearest to fitting first: signals of this band before
        // those that only live elsewhere, then fewest conflicts, best score.
        rejected.sort { a, b in
            let aElsewhere = Self.isElsewhere(a), bElsewhere = Self.isElsewhere(b)
            if aElsewhere != bElsewhere { return bElsewhere }
            return a.conflicts.count != b.conflicts.count ? a.conflicts.count < b.conflicts.count : a.score > b.score
        }
        let allocation = allocations?.lookup(report, localEmitters: localEmitters)

        let status: Identification.Status
        let label: String
        var separating: [String] = []
        let candidates: [SignatureMatch]
        if matches.count == 1 {
            status = .identified
            label = Self.name(matches[0])
            candidates = matches + possibles
        } else if matches.count > 1 {
            status = .ambiguous
            var names: [String] = []
            for m in matches.prefix(3) { names.append(Self.name(m)) }
            label = names.joined(separator: " or ")
            separating = Self.separatingParameters(matches[0], matches[1], library: matcher.library)
            candidates = matches + possibles
        } else if !possibles.isEmpty {
            status = .possible
            label = "unidentified (possibly \(Self.name(possibles[0])))"
            candidates = possibles
        } else {
            status = .unidentified
            label = "unidentified " + report.family.rawValue
            candidates = []
        }
        return Identification(status: status, label: label, candidates: candidates,
                              rejected: Array(rejected.prefix(keptRejections)), unconfirmed: unconfirmed, separatingParameters: separating,
                              allocation: allocation, report: report)
    }

    public func identify(_ reports: [SignalReport]) -> [Identification] {
        var out: [Identification] = []
        for r in reports { out.append(identify(r)) }
        return out
    }

    /// Ruled out by its frequency, whatever else fits.
    static func isElsewhere(_ m: SignatureMatch) -> Bool {
        m.conflicts.contains { $0.parameter == SignatureParameter.centerFrequency.rawValue }
    }

    static func name(_ m: SignatureMatch) -> String {
        m.variant.map { "\(m.name), \($0)" } ?? m.name
    }

    /// Parameters on which the two candidates' allowed values do not
    /// overlap, with whether each was measured: measuring them (or
    /// measuring them more precisely) would separate the candidates.
    static func separatingParameters(_ a: SignatureMatch, _ b: SignatureMatch, library: SignatureLibrary) -> [String] {
        guard let sa = library.signatures.first(where: { $0.id == a.signatureID }),
              let sb = library.signatures.first(where: { $0.id == b.signatureID }) else { return [] }
        var out: [String] = []
        for p in SignatureParameter.allCases {
            guard let ca = constraint(p, sa, a.variant), let cb = constraint(p, sb, b.variant) else { continue }
            let overlap = ca.intervals.contains { i in cb.intervals.contains { j in i.min <= j.max && j.min <= i.max } }
            if !overlap {
                let evidence = a.evidence.first { $0.parameter == p.rawValue }
                let state = evidence?.outcome == .notMeasured ? "not measured" : "measure more precisely"
                out.append("\(p.displayName) (\(state))")
            }
        }
        if out.isEmpty {
            out.append("none of the measured externals: check \(Set(sa.unmeasuredFeatures + sb.unmeasuredFeatures).sorted().joined(separator: "; "))")
        }
        return out
    }

    static func constraint(_ p: SignatureParameter, _ s: Signature, _ variantName: String?) -> ParameterConstraint? {
        for set in s.constraintSets where set.variant?.name == variantName {
            return set.constraints.first { $0.parameter == p }
        }
        return s.constraint(for: p)
    }
}

/// The log of identifications, in the order made. It keeps every
/// unidentified emission with its full report (A-08), and exports as JSON
/// for the signal log and for sharing.
public struct IdentificationLog: Sendable, Codable, Equatable {
    public struct Entry: Sendable, Codable, Equatable {
        /// Seconds since 1970 when the identification was made.
        public var time: Double
        public var identification: Identification
    }

    public var entries: [Entry] = []

    public init() {}

    public mutating func append(_ identification: Identification, at time: Date = Date()) {
        entries.append(Entry(time: time.timeIntervalSince1970, identification: identification))
    }

    public var unidentified: [Entry] { entries.filter { $0.identification.status == .unidentified } }

    public func jsonData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }
}

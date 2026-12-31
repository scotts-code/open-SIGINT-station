// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTMeasure

/// How one measured parameter compares with what a signature expects.
public enum EvidenceOutcome: String, Sendable, Codable, Equatable {
    /// Within 2 combined standard uncertainties of an allowed value.
    case consistent
    /// Between 2 and 3 standard uncertainties away: neither confirms nor
    /// rules out.
    case marginal
    /// More than 3 standard uncertainties away.
    case inconsistent
    /// The report does not have this parameter; the reason says why.
    case notMeasured
}

/// The reasoning for one parameter of one candidate (requirement A-07).
public struct ParameterEvidence: Sendable, Codable, Equatable {
    /// The parameter's name: a `SignatureParameter` raw value, or "family",
    /// "sweepShape" or "priPattern".
    public var parameter: String
    public var expected: String
    public var measured: MeasuredValue?
    public var outcome: EvidenceOutcome
    /// Distance from the nearest allowed value in standard uncertainties;
    /// 0 when inside an allowed range.
    public var deviation: Double?
    /// The chance of a deviation at least this large if the signature is
    /// right: 2 Phi(-deviation). 1 inside a range.
    public var compatibility: Double?
    /// True when the measurement is precise enough to tell this signature
    /// from others: an estimate (not a limit) whose 95% interval is no
    /// wider than the allowed interval it falls in.
    public var informative: Bool
    public var required: Bool
    /// One sentence for the user.
    public var explanation: String
}

/// The result of comparing one report with one signature.
public struct SignatureMatch: Sendable, Codable, Equatable {
    public enum Verdict: String, Sendable, Codable, Equatable {
        /// Every measured required parameter agrees and is precise enough
        /// to confirm it, and enough parameters were measured.
        case match
        /// Nothing disagrees, but too little was measured to say more.
        case possible
        /// A required parameter disagrees.
        case rejected
    }

    public var signatureID: String
    public var name: String
    public var category: String
    /// The variant that fitted best, when the signature has variants.
    public var variant: String?
    public var verdict: Verdict
    /// Geometric mean of the compatibilities of the evaluated parameters.
    public var score: Double
    /// Measured numeric parameters over constrained numeric parameters.
    public var coverage: Double
    public var informativeCount: Int
    public var evidence: [ParameterEvidence]
    /// Things to check that the pipeline does not measure.
    public var unmeasuredFeatures: [String]
    public var decoder: String?
    /// See `Signature.recognizer`.
    public var recognizer: String?

    /// The parameters that ruled the candidate out.
    public var conflicts: [ParameterEvidence] { evidence.filter { $0.outcome == .inconsistent } }
}

/// Compares measurement reports with a signature library (requirements
/// F-08, A-07). It only ever reads measured externals from the report, and
/// it weighs every comparison by the measurement's own uncertainty: a
/// parameter measured too coarsely to tell signatures apart is marked as
/// uninformative instead of counting as support.
public struct SignatureMatcher: Sendable {
    public var library: SignatureLibrary
    /// Deviation, in combined standard uncertainties, up to which a
    /// parameter counts as consistent.
    public var consistentSigma = 2.0
    /// Deviation beyond which it counts as inconsistent.
    public var inconsistentSigma = 3.0
    /// Informative, consistent parameters a match needs (or all of them,
    /// for a signature that constrains fewer, such as a time station
    /// defined by its exact carrier frequencies).
    public var minimumInformative = 2
    /// Share of a signature's constrained parameters that must be measured
    /// for a match.
    public var minimumCoverage = 0.5

    public init(library: SignatureLibrary) {
        self.library = library
    }

    /// Every signature compared with the report, best first: matches, then
    /// possibles, then rejections.
    public func candidates(for report: SignalReport) -> [SignatureMatch] {
        var all: [SignatureMatch] = []
        for signature in library.signatures { all.append(evaluate(signature, against: report)) }
        return all.sorted(by: Self.ranksBefore)
    }

    static func rank(_ v: SignatureMatch.Verdict) -> Int {
        switch v {
        case .match: return 0
        case .possible: return 1
        case .rejected: return 2
        }
    }

    static func ranksBefore(_ a: SignatureMatch, _ b: SignatureMatch) -> Bool {
        if rank(a.verdict) != rank(b.verdict) { return rank(a.verdict) < rank(b.verdict) }
        if a.informativeCount != b.informativeCount { return a.informativeCount > b.informativeCount }
        if a.score != b.score { return a.score > b.score }
        return a.signatureID < b.signatureID
    }

    /// One signature against one report, trying each variant.
    public func evaluate(_ signature: Signature, against report: SignalReport) -> SignatureMatch {
        var best: SignatureMatch?
        for set in signature.constraintSets {
            let m = evaluate(signature, variant: set.variant, constraints: set.constraints, against: report)
            if best == nil || Self.ranksBefore(m, best!) { best = m }
        }
        return best!
    }

    func evaluate(_ signature: Signature, variant: SignatureVariant?, constraints: [ParameterConstraint],
                  against report: SignalReport) -> SignatureMatch {
        var evidence: [ParameterEvidence] = []
        if let e = familyEvidence(signature, report) { evidence.append(e) }
        if let e = sweepShapeEvidence(signature, report) { evidence.append(e) }
        if let e = priPatternEvidence(signature, report) { evidence.append(e) }
        var numeric: [ParameterEvidence] = []
        for c in constraints { numeric.append(compare(report.parameter(c.parameter), with: c)) }
        evidence += numeric

        let evaluated = evidence.filter { $0.outcome != .notMeasured }
        let rejected = evidence.contains { $0.outcome == .inconsistent && $0.required }
        // Only numeric parameters count towards support and coverage: a
        // family or shape agreeing says little on its own.
        let informative = numeric.filter { $0.informative && $0.outcome == .consistent }.count
        let numericEvaluated = numeric.filter { $0.outcome != .notMeasured }.count
        // A match must be confirmed by every measured required parameter:
        // one that agrees only because its uncertainty is wide leaves the
        // candidate possible, not matched.
        let unconfirmed = numeric.contains { $0.required && $0.outcome != .notMeasured && !($0.informative && $0.outcome == .consistent) }
        var logSum = 0.0
        for e in evaluated { logSum += log(max(e.compatibility ?? 1, 1e-12)) }
        let score = evaluated.isEmpty ? 0 : exp(logSum / Double(evaluated.count))
        let coverage = numeric.isEmpty ? 0 : Double(numericEvaluated) / Double(numeric.count)

        let verdict: SignatureMatch.Verdict
        if rejected {
            verdict = .rejected
        } else if informative >= min(minimumInformative, numeric.count) && coverage >= minimumCoverage && !unconfirmed {
            verdict = .match
        } else {
            verdict = .possible
        }
        return SignatureMatch(signatureID: signature.id, name: signature.name, category: signature.category,
                              variant: variant?.name, verdict: verdict, score: score, coverage: coverage,
                              informativeCount: informative, evidence: evidence,
                              unmeasuredFeatures: signature.unmeasuredFeatures, decoder: signature.decoder,
                              recognizer: signature.recognizer)
    }

    // MARK: - Categorical evidence

    func familyEvidence(_ s: Signature, _ r: SignalReport) -> ParameterEvidence? {
        guard !s.families.isEmpty else { return nil }
        let expected = s.families.map(\.rawValue).joined(separator: " or ")
        if r.family == .unknown {
            return ParameterEvidence(parameter: "family", expected: expected, measured: nil, outcome: .notMeasured,
                                     deviation: nil, compatibility: nil, informative: false, required: true,
                                     explanation: "signal family not determined: \(r.familyReason)")
        }
        let ok = s.families.contains(r.family)
        return ParameterEvidence(parameter: "family", expected: expected, measured: nil,
                                 outcome: ok ? .consistent : .inconsistent, deviation: nil, compatibility: ok ? 1 : 0,
                                 informative: false, required: true,
                                 explanation: ok ? "family \(r.family.rawValue) as expected (\(r.familyReason))"
                                     : "family is \(r.family.rawValue) (\(r.familyReason)), expected \(expected)")
    }

    func sweepShapeEvidence(_ s: Signature, _ r: SignalReport) -> ParameterEvidence? {
        guard !s.sweepShapes.isEmpty, let sweep = r.sweep else { return nil }
        let expected = s.sweepShapes.map(\.rawValue).joined(separator: " or ")
        let ok = s.sweepShapes.contains(sweep.shape)
        return ParameterEvidence(parameter: "sweepShape", expected: expected, measured: nil,
                                 outcome: ok ? .consistent : .inconsistent, deviation: nil, compatibility: ok ? 1 : 0,
                                 informative: false, required: true,
                                 explanation: ok ? "\(sweep.shape.rawValue) sweep as expected"
                                     : "\(sweep.shape.rawValue) sweep, expected \(expected)")
    }

    func priPatternEvidence(_ s: Signature, _ r: SignalReport) -> ParameterEvidence? {
        guard !s.priPatterns.isEmpty, let pri = r.pulses?.pri else { return nil }
        let expected = s.priPatterns.map(\.rawValue).joined(separator: " or ")
        let ok = s.priPatterns.contains(pri.pattern)
        return ParameterEvidence(parameter: "priPattern", expected: expected, measured: nil,
                                 outcome: ok ? .consistent : .inconsistent, deviation: nil, compatibility: ok ? 1 : 0,
                                 informative: false, required: true,
                                 explanation: ok ? "\(pri.pattern.rawValue) PRI as expected"
                                     : "\(pri.pattern.rawValue) PRI, expected \(expected)")
    }

    // MARK: - Numeric evidence

    /// Compares one measured parameter with a constraint, using the
    /// measurement's standard uncertainty.
    public func compare(_ measured: Parameter, with c: ParameterConstraint) -> ParameterEvidence {
        let expected = Self.describe(c)
        guard let m = measured.value else {
            return ParameterEvidence(parameter: c.parameter.rawValue, expected: expected, measured: nil,
                                     outcome: .notMeasured, deviation: nil, compatibility: nil, informative: false,
                                     required: c.required,
                                     explanation: "\(c.parameter.displayName) not measured: \(measured.reason ?? "no reason given")")
        }
        var bestDeviation = Double.infinity
        var bestInterval: ValueRange?
        for interval in c.intervals {
            let d = Self.deviation(of: m, from: interval)
            if d < bestDeviation {
                bestDeviation = d
                bestInterval = interval
            }
        }
        let outcome: EvidenceOutcome
        if bestDeviation <= consistentSigma {
            outcome = .consistent
        } else if bestDeviation <= inconsistentSigma {
            outcome = .marginal
        } else {
            outcome = .inconsistent
        }
        let compatibility = bestDeviation.isFinite ? erfc(bestDeviation / 2.0.squareRoot()) : 0
        // An estimate is informative when its 95% interval is no wider than
        // the allowed interval; a limit only ever rules out, never
        // confirms.
        var informative = false
        if m.bound == .estimate, let i = bestInterval {
            informative = 2 * m.expanded(k: 2) <= i.width
        }

        let shown = Self.format(m.value, c.parameter.unit, digits: Self.digits(c.parameter)) + " \u{00B1} " + Self.format(m.standardUncertainty, c.parameter.unit)
        let limit = m.bound == .atMost ? "at most " : m.bound == .atLeast ? "at least " : ""
        // A long list of bands says less than the one that was closest.
        var allowed = expected
        if c.values.isEmpty, c.ranges.count > 3, let i = bestInterval {
            allowed = Self.describe(ParameterConstraint(c.parameter, ranges: [i])) + " (the closest of \(c.ranges.count) ranges)"
        }
        var sentence = "\(c.parameter.displayName) \(limit)\(shown), expected \(allowed)"
        switch outcome {
        case .consistent:
            sentence += bestDeviation == 0 ? ": inside" : String(format: ": %.1f sigma from the nearest allowed value", bestDeviation)
            if !informative { sentence += ", but too coarse to tell signatures apart" }
        case .marginal:
            sentence += String(format: ": %.1f sigma away, neither confirms nor rules out", bestDeviation)
        case .inconsistent:
            sentence += bestDeviation.isFinite ? String(format: ": %.1f sigma away", bestDeviation) : ": outside, exactly measured"
            if !c.required { sentence += " (optional parameter, lowers the score only)" }
        case .notMeasured:
            break
        }
        if let note = c.note { sentence += " [\(note)]" }
        return ParameterEvidence(parameter: c.parameter.rawValue, expected: expected, measured: m, outcome: outcome,
                                 deviation: bestDeviation.isFinite ? bestDeviation : nil, compatibility: compatibility,
                                 informative: informative, required: c.required, explanation: sentence)
    }

    /// Distance from `m` to the interval in standard uncertainties, 0 if
    /// they overlap. A limit (`atMost`, `atLeast`) only counts the side it
    /// bounds.
    static func deviation(of m: MeasuredValue, from i: ValueRange) -> Double {
        let gap: Double
        switch m.bound {
        case .estimate: gap = max(0, i.min - m.value, m.value - i.max)
        case .atMost: gap = max(0, i.min - m.value)
        case .atLeast: gap = max(0, m.value - i.max)
        }
        if gap == 0 { return 0 }
        guard m.standardUncertainty > 0 else { return .infinity }
        return gap / m.standardUncertainty
    }

    static func describe(_ c: ParameterConstraint) -> String {
        var parts: [String] = []
        for r in c.ranges { parts.append(format(r.min, c.parameter.unit, digits: digits(c.parameter)) + " to " + format(r.max, c.parameter.unit, digits: digits(c.parameter))) }
        if !c.values.isEmpty {
            var list: [String] = []
            for v in c.values { list.append(format(v, c.parameter.unit, digits: digits(c.parameter))) }
            var tol = ""
            if c.relativeTolerance > 0 { tol += String(format: " \u{00B1}%g%%", c.relativeTolerance * 100) }
            if c.absoluteTolerance > 0 { tol += " \u{00B1}" + format(c.absoluteTolerance, c.parameter.unit) }
            parts.append(list.joined(separator: ", ") + tol)
        }
        return parts.joined(separator: " or ")
    }

    /// Significant digits worth showing: carriers are compared to within
    /// hertz, so four digits would hide why one is off its frequency.
    static func digits(_ p: SignatureParameter) -> Int { p == .centerFrequency ? 8 : 4 }

    /// Engineering format with SI prefixes, for reasoning text.
    public static func format(_ v: Double, _ unit: ParameterUnit, digits: Int = 4) -> String {
        let symbol: String
        switch unit {
        case .hertz: symbol = "Hz"
        case .seconds: symbol = "s"
        case .hertzPerSecond: symbol = "Hz/s"
        case .decibels: return String(format: "%.1f dB", v)
        case .dBFS: return String(format: "%.1f dBFS", v)
        case .percent: return String(format: "%.2f%%", v)
        case .ratio, .count: return String(format: "%.3g", v)
        case .meters: symbol = "m"
        case .degrees: return String(format: "%.2f\u{00B0}", v)
        }
        let a = abs(v)
        let prefixes: [(Double, String)] = [(1e9, "G"), (1e6, "M"), (1e3, "k"), (1, ""), (1e-3, "m"), (1e-6, "\u{00B5}"), (1e-9, "n")]
        for (scale, p) in prefixes where a >= scale {
            return String(format: "%.\(digits)g ", v / scale) + p + symbol
        }
        return a == 0 ? "0 " + symbol : String(format: "%.3g ", v) + symbol
    }
}

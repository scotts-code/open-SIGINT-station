// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTMeasure

/// What is published about one over-the-horizon radar beyond its
/// signature: the `othr` block of an entry in `signatures-othr.json`.
/// Signature libraries ignore it.
///
/// A signature's `values` are figures somebody measured or listed. The
/// published ranges here say what the radar can be set to. A measurement
/// that is only inside a wide range says little, because most radars'
/// ranges overlap, so the two are kept apart.
public struct OTHRDetails: Sendable, Codable, Equatable {
    public enum Structure: String, Sendable, Codable { case continuous, pulsed }
    public enum FrequencyBasis: String, Sendable, Codable {
        /// The radar's published operating range.
        case published
        /// Only where listeners have heard it.
        case heard
    }

    public var country: String
    public var structures: [Structure]?
    public var structureNote: String?
    public var direction: SweepDirection?
    public var directionNote: String?
    public var frequencyBasis: FrequencyBasis?
    public var publishedSpan: ValueRange?
    public var publishedSpanNote: String?
    public var publishedRate: ValueRange?
    public var publishedRateNote: String?
    /// Bursts of a few seconds, or on the same frequency for minutes to hours.
    public enum Transmission: String, Sendable, Codable { case bursts, steady }
    public var transmission: Transmission?
    public var transmissionNote: String?
    /// Silence between bursts on one frequency, s.
    public var pause: Double?
    public var pauseNote: String?
    /// Sweep lengths are whole multiples of this, s.
    public var sweepStep: Double?
    public var sweepStepNote: String?
    public var burstPairs: Bool?
    public var burstPairsNote: String?
    /// Burst lengths listed, s.
    public var burstSeconds: [Double]?
    public var burstSweeps: [Double]?
    public var burstNote: String?
    /// Characteristics nobody was found to have published.
    public var unknown: [String]
}

/// One radar the ranking knows.
public struct OTHRProfile: Sendable, Equatable {
    public var signature: Signature
    public var details: OTHRDetails
}

/// How one characteristic of a measured sweep compares with one radar.
public struct OTHREvidence: Sendable, Codable, Equatable {
    public enum Outcome: String, Sendable, Codable {
        /// Agrees with a specific published figure.
        case fits
        /// Allowed, but would be for many radars, or measured too coarsely.
        case allowed
        /// Not a published figure, though the lists may be incomplete.
        case unlisted
        /// Outside what the radar is known to do.
        case conflicts
        /// Not measured, or not published.
        case unknown
    }

    public var characteristic: String
    public var outcome: Outcome
    /// One sentence for the user.
    public var explanation: String
}

public struct OTHRCandidate: Sendable, Codable, Equatable, Identifiable {
    public enum Level: Int, Sendable, Codable, Comparable {
        /// Width agrees with a published figure, and so does the rate, or
        /// the pause between bursts when the rate is in the published range.
        case good
        /// One of them does; the other is unlisted or not known.
        case partial
        /// Nothing rules it out, and nothing specific supports it.
        case weak
        case ruledOut

        public static func < (a: Level, b: Level) -> Bool { a.rawValue < b.rawValue }

        public var label: String {
            switch self {
            case .good: return "fits"
            case .partial: return "partly fits"
            case .weak: return "not ruled out"
            case .ruledOut: return "does not fit"
            }
        }
    }

    public var id: String
    public var name: String
    public var country: String
    public var level: Level
    /// Orders candidates within a level. Not a probability.
    var points: Double
    public var evidence: [OTHREvidence]
}

/// The likeliest over-the-horizon radars for a measured repeating HF
/// sweep. "Unknown" is a normal result: published details are incomplete
/// and radars change their settings. Distance and direction are not
/// considered, because these signals can travel around the world.
public struct OTHRRanking: Sendable, Codable, Equatable {
    /// Every radar compared, best first, those ruled out last.
    public var candidates: [OTHRCandidate]
    /// Things other than an over-the-horizon radar that repeat a sweep.
    public var others: [OTHREvidence]
    /// False when only the bursts were seen, as on a waterfall.
    public var sweepsMeasured: Bool

    public var standing: [OTHRCandidate] { candidates.filter { $0.level != .ruledOut } }
    public var ruledOut: [OTHRCandidate] { candidates.filter { $0.level == .ruledOut } }

    public var headline: String {
        let good = candidates.filter { $0.level == .good }
        if !good.isEmpty { return "Likely " + good.prefix(3).map(\.name).joined(separator: " or ") }
        if let first = candidates.first, first.level == .partial { return "Unknown repeating sweep, closest to " + first.name }
        return sweepsMeasured ? "Unknown repeating sweep" : "Unknown bursts"
    }

    public var summary: String {
        if !sweepsMeasured {
            return "Only the burst pattern was measured. It can support a radar or count against one, but naming one also needs the sweeps, from raw I/Q."
        }
        switch candidates.first?.level {
        case .good:
            return "Its width, and its sweep rate or the pause between its bursts, agree with published figures. Another source could use the same settings."
        case .partial:
            return "No radar's published figures agree on both width and sweep rate. It may be a radar with unpublished settings, or not a radar."
        default:
            return "No radar's published figures point to one. It may be a radar with unpublished settings, or not a radar."
        }
    }

    public static let distanceNote = "Distance is not counted against any radar, because these signals can travel around the world."
}

/// Ranks known over-the-horizon radars against a measured repeating sweep.
public struct OTHRRanker: Sendable {
    public var profiles: [OTHRProfile]

    /// What is ranked at all: HF signals about as wide as these radars
    /// use, repeating at rates they use. Ocean radars sweep more slowly.
    static let frequencies = ValueRange(3e6, 40e6)
    static let spans = ValueRange(2_000, 400_000)
    static let rates = ValueRange(3.5, 1_000)
    /// A figure this many times away from every listed one is not a missing
    /// list entry but a different radar.
    static let farFactor = 1.5
    /// A measurement whose 95% interval is wider than this share of its
    /// value cannot confirm a specific figure.
    static let coarseShare = 0.1

    public init(profiles: [OTHRProfile]) {
        self.profiles = profiles
    }

    /// The radars that ship with the app.
    public static func bundled() throws -> OTHRRanker {
        guard let url = Bundle.module.url(forResource: "signatures-othr", withExtension: "json") else {
            throw SignatureLibrary.LoadError.missingResource("signatures-othr.json")
        }
        let data = try Data(contentsOf: url)
        struct Extras: Decodable {
            struct Entry: Decodable { var id: String; var othr: OTHRDetails }
            var signatures: [Entry]
        }
        let library = try SignatureLibrary.load(from: data)
        let extras = try JSONDecoder().decode(Extras.self, from: data)
        var details: [String: OTHRDetails] = [:]
        for entry in extras.signatures { details[entry.id] = entry.othr }
        var profiles: [OTHRProfile] = []
        for signature in library.signatures {
            if let d = details[signature.id] { profiles.append(OTHRProfile(signature: signature, details: d)) }
        }
        return OTHRRanker(profiles: profiles)
    }

    /// The ranking for a report, or nil when it is not a repeating HF
    /// sweep of the kind these radars send.
    public func rank(_ report: SignalReport) -> OTHRRanking? {
        guard let sweep = RepeatingSweepMeasurement(report) else { return nil }
        // Plain pulses, with no FM seen on them, are not sweeps.
        if report.sweep == nil, sweep.direction == nil { return nil }
        return rank(sweep)
    }

    /// The ranking for bursts seen on a waterfall alone, with no sweep
    /// measured. It never names a radar.
    public func rank(_ schedule: BurstSchedule) -> OTHRRanking? {
        guard !schedule.blocks.isEmpty else { return nil }
        let reason = "the sweeps are too fast to see on a waterfall"
        return rank(RepeatingSweepMeasurement(centerFrequency: schedule.blocks[0].centerFrequency, span: schedule.width,
                                              repetitionFrequency: .notMeasured(reason: reason)), schedule: schedule)
    }

    public func rank(_ sweep: RepeatingSweepMeasurement, schedule: BurstSchedule? = nil) -> OTHRRanking? {
        guard let f = sweep.centerFrequency.value, Self.frequencies.contains(f.value) else { return nil }
        if let rate = sweep.repetitionFrequency.value {
            if !Self.rates.contains(rate.value) { return nil }
        } else if schedule == nil {
            return nil
        }
        if let span = sweep.span.value, !Self.spans.contains(span.value) { return nil }
        var candidates: [OTHRCandidate] = []
        for p in profiles { candidates.append(compare(sweep, schedule, with: p)) }
        candidates.sort { a, b in
            if a.level != b.level { return a.level < b.level }
            if a.points != b.points { return a.points > b.points }
            return a.id < b.id
        }
        return OTHRRanking(candidates: candidates, others: others(sweep, schedule), sweepsMeasured: sweep.repetitionFrequency.value != nil)
    }

    // MARK: - One radar

    func compare(_ sweep: RepeatingSweepMeasurement, _ schedule: BurstSchedule?, with profile: OTHRProfile) -> OTHRCandidate {
        var best: OTHRCandidate?
        for set in profile.signature.constraintSets {
            let c = compare(sweep, schedule, with: profile, variant: set.variant?.name, constraints: set.constraints)
            if let b = best, (b.level, -b.points) <= (c.level, -c.points) { continue }
            best = c
        }
        return best!
    }

    private func compare(_ sweep: RepeatingSweepMeasurement, _ schedule: BurstSchedule?, with profile: OTHRProfile, variant: String?,
                         constraints: [ParameterConstraint]) -> OTHRCandidate {
        let d = profile.details
        func constraint(_ choices: SignatureParameter...) -> ParameterConstraint? {
            constraints.first { choices.contains($0.parameter) }
        }
        let width = figure("Sweep width", sweep.span, listed: constraint(.sweepSpan, .occupiedBandwidth), published: d.publishedSpan, unit: .hertz)
        let rate = figure("Sweeps per second", sweep.repetitionFrequency, listed: constraint(.sweepRepetitionFrequency, .prf),
                          published: d.publishedRate, unit: .count)
        var evidence = [width, rate, direction(sweep, d), structure(sweep, d)]
        if let e = burst(sweep, d) { evidence.append(e) }
        if let schedule { evidence += pattern(schedule, d) }
        let pause = self.pause(sweep, d)
        if let pause { evidence.append(pause) }
        if let e = step(sweep, d) { evidence.append(e) }
        evidence.append(frequency(sweep, constraint(.centerFrequency), d))

        let level: OTHRCandidate.Level
        if evidence.contains(where: { $0.outcome == .conflicts }) || (width.outcome == .unlisted && rate.outcome == .unlisted) {
            level = .ruledOut
        } else if width.outcome == .fits && (rate.outcome == .fits || (rate.outcome == .allowed && pause?.outcome == .fits)) {
            level = .good
        } else if width.outcome == .fits || rate.outcome == .fits {
            level = .partial
        } else {
            level = .weak
        }
        var points = 0.0
        for e in evidence {
            switch e.outcome {
            case .fits: points += e.characteristic == width.characteristic || e.characteristic == rate.characteristic ? 3 : 1
            case .allowed: points += 0.5
            case .unlisted: points -= 1
            case .conflicts: points -= 6
            case .unknown: break
            }
        }
        let name = variant.map { "\(profile.signature.name) (\($0))" } ?? profile.signature.name
        return OTHRCandidate(id: profile.signature.id, name: name, country: d.country, level: level, points: points, evidence: evidence)
    }

    /// A width or rate against the figures listed and the range published.
    private func figure(_ name: String, _ measured: Parameter, listed: ParameterConstraint?, published: ValueRange?,
                        unit: ParameterUnit) -> OTHREvidence {
        guard let m = measured.value else {
            return OTHREvidence(characteristic: name, outcome: .unknown, explanation: "\(name) not measured: \(measured.reason ?? "no reason given").")
        }
        let limit = m.bound == .atLeast ? "at least " : m.bound == .atMost ? "at most " : ""
        let shown = "\(name): \(limit)\(Self.text(m.value, unit))"
        func result(_ outcome: OTHREvidence.Outcome, _ words: String) -> OTHREvidence {
            OTHREvidence(characteristic: name, outcome: outcome, explanation: "\(shown). \(words)")
        }
        guard let listed else { return result(.unknown, "No published figure was found.") }

        // The nearest listed figure, by ratio, among those the source gives.
        var agrees = false
        var nearest = "", farRatio = Double.infinity
        for i in listed.intervals {
            if SignatureMatcher.deviation(of: m, from: i) <= 2 { agrees = true }
            let ratio = m.value < i.min ? i.min / m.value : m.value > i.max ? m.value / i.max : 1
            if ratio < farRatio { (farRatio, nearest) = (ratio, "") }
        }
        var nominal: [(Double, String)] = listed.values.map { ($0, Self.text($0, unit)) }
        for r in listed.ranges { nominal.append(((r.min * r.max).squareRoot(), Self.text(r.min, unit) + " to " + Self.text(r.max, unit))) }
        nominal.sort { abs(log($0.0 / m.value)) < abs(log($1.0 / m.value)) }
        nearest = nominal.first?.1 ?? ""

        if agrees {
            if m.bound != .estimate || 2 * m.expanded() > Self.coarseShare * 2 * m.value {
                return result(.allowed, "Published figures include \(nearest), but this was not measured closely enough to confirm it.")
            }
            return result(.fits, "Published figures include \(nearest).")
        }
        if let published {
            let range = "\(Self.text(published.min, unit)) to \(Self.text(published.max, unit))"
            if SignatureMatcher.deviation(of: m, from: published) <= 2 {
                return result(.allowed, "Inside the published range of \(range), but not one of the figures listed. The closest is \(nearest).")
            }
            return result(.conflicts, "Outside the published range of \(range).")
        }
        if farRatio > Self.farFactor { return result(.conflicts, "Far from every published figure. The closest is \(nearest).") }
        return result(.unlisted, "Not a published figure. The closest is \(nearest).")
    }

    private func direction(_ sweep: RepeatingSweepMeasurement, _ d: OTHRDetails) -> OTHREvidence {
        let name = "Direction"
        guard let seen = sweep.direction else { return OTHREvidence(characteristic: name, outcome: .unknown, explanation: "Sweep direction not measured.") }
        guard let known = d.direction else {
            return OTHREvidence(characteristic: name, outcome: .unknown, explanation: "Sweeps \(seen.rawValue). No published direction was found.")
        }
        return known == seen
            ? OTHREvidence(characteristic: name, outcome: .allowed, explanation: "Sweeps \(seen.rawValue), as published.")
            : OTHREvidence(characteristic: name, outcome: .conflicts, explanation: "Sweeps \(seen.rawValue). This radar is reported to sweep \(known.rawValue).")
    }

    private func structure(_ sweep: RepeatingSweepMeasurement, _ d: OTHRDetails) -> OTHREvidence {
        let name = "Gaps"
        guard let duty = sweep.duty.value else {
            return OTHREvidence(characteristic: name, outcome: .unknown, explanation: "Gaps between sweeps not measured.")
        }
        // Continuous sweeps lose a little at the fly-back, and pulsed
        // radars listen for at least half the time or nearly so.
        let u = 2 * duty.standardUncertainty
        let seen: OTHRDetails.Structure
        if duty.value - u > 0.8 {
            seen = .continuous
        } else if duty.value + u < 0.8 {
            seen = .pulsed
        } else {
            return OTHREvidence(characteristic: name, outcome: .unknown, explanation: "Gaps between sweeps not measured closely enough.")
        }
        let words = seen == .continuous ? "No gaps between sweeps" : "Gaps between sweeps"
        guard let known = d.structures else {
            return OTHREvidence(characteristic: name, outcome: .unknown, explanation: "\(words). Whether this radar leaves gaps was not found.")
        }
        if known.contains(seen) { return OTHREvidence(characteristic: name, outcome: .allowed, explanation: "\(words), as published.") }
        return OTHREvidence(characteristic: name, outcome: .conflicts,
                            explanation: seen == .continuous ? "No gaps between sweeps. This radar sends separate pulses."
                                : "Gaps between sweeps. This radar sweeps without gaps.")
    }

    /// The pause between bursts. Few signals share one to a few
    /// milliseconds, so agreement is specific; a different pause may only
    /// mean something else was sent in between.
    private func pause(_ sweep: RepeatingSweepMeasurement, _ d: OTHRDetails) -> OTHREvidence? {
        guard let listed = d.pause, let m = sweep.pause.value, m.bound == .estimate else { return nil }
        let name = "Pause"
        let shown = String(format: "%.0f ms between bursts", m.value * 1_000)
        let close = abs(m.value - listed) <= 0.002 + 2 * m.standardUncertainty
        if close, m.standardUncertainty <= 0.005 {
            return OTHREvidence(characteristic: name, outcome: .fits, explanation: "\(shown), as published.")
        }
        return OTHREvidence(characteristic: name, outcome: close ? .allowed : .unknown,
                            explanation: "\(shown). \(String(format: "%.0f ms", listed * 1_000)) is published\(close ? ", but this was not measured closely enough to confirm it" : "").")
    }

    /// Whether the sweep length is a whole number of the radar's time
    /// steps. One length in twenty or so would be by chance.
    private func step(_ sweep: RepeatingSweepMeasurement, _ d: OTHRDetails) -> OTHREvidence? {
        guard let step = d.sweepStep, let rate = sweep.repetitionFrequency.value, rate.bound == .estimate else { return nil }
        let length = 1 / rate.value, u = rate.standardUncertainty / (rate.value * rate.value)
        guard u <= step / 40 else { return nil }
        let off = abs(length - (length / step).rounded() * step)
        let shown = String(format: "%.1f ms sweeps", length * 1_000), unit = String(format: "%.1f ms", step * 1_000)
        return off <= 2 * u
            ? OTHREvidence(characteristic: "Sweep length", outcome: .allowed, explanation: "\(shown): a whole multiple of \(unit), as every listed length is.")
            : OTHREvidence(characteristic: "Sweep length", outcome: .unlisted, explanation: "\(shown): not a whole multiple of \(unit), as every listed length is.")
    }

    /// Sweeps in the burst. Only ever supports: burst lengths are the least
    /// complete part of what is published.
    private func burst(_ sweep: RepeatingSweepMeasurement, _ d: OTHRDetails) -> OTHREvidence? {
        guard let listed = d.burstSweeps, let n = sweep.sweepsInBurst.value else { return nil }
        let name = "Burst"
        let list = listed.map { String(format: "%g", $0) }.joined(separator: ", ")
        let shown = String(format: "About %.0f sweeps", n.value)
        if n.bound != .estimate {
            return OTHREvidence(characteristic: name, outcome: .unknown,
                                explanation: String(format: "At least %.0f sweeps seen. Published bursts have %@.", n.value, list))
        }
        // One sweep either way is an edge effect.
        let half = max(1, 2 * n.standardUncertainty)
        if half < 0.15 * n.value, let match = listed.first(where: { abs($0 - n.value) <= half }) {
            return OTHREvidence(characteristic: name, outcome: .fits, explanation: String(format: "%@ in the burst. Bursts of %g are published.", shown, match))
        }
        return OTHREvidence(characteristic: name, outcome: .unknown, explanation: "\(shown) in the burst. Published bursts have \(list), but others may be used.")
    }

    /// The burst pattern: bursts or steady, how long, in pairs or not.
    /// It never rules a radar out, since schedules change with its task.
    private func pattern(_ schedule: BurstSchedule, _ d: OTHRDetails) -> [OTHREvidence] {
        var out: [OTHREvidence] = []
        if let known = d.transmission {
            out.append(known == .bursts
                ? OTHREvidence(characteristic: "On and off", outcome: .allowed, explanation: "Short bursts, as published.")
                : OTHREvidence(characteristic: "On and off", outcome: .unlisted, explanation: "Short bursts. This radar usually stays on one frequency for a long time."))
        }
        let timed = schedule.blocks.compactMap { $0.duration.value }.filter { $0.bound == .estimate }
        if let listed = d.burstSeconds, !timed.isEmpty {
            let fitting = timed.filter { m in listed.contains { abs($0 - m.value) <= 2 * m.standardUncertainty } }.count
            out.append(OTHREvidence(characteristic: "Burst length", outcome: 2 * fitting >= timed.count ? .allowed : .unlisted,
                                    explanation: "\(fitting) of \(timed.count) bursts last as long as a listed one (\(listed.map { String(format: "%.3g", $0) }.joined(separator: ", ")) s)."))
        }
        if d.burstPairs == true, schedule.pairs.count > 0 {
            out.append(OTHREvidence(characteristic: "Pairs", outcome: .allowed,
                                    explanation: "\(schedule.pairs.count) pairs of bursts on the same frequency. This radar often sends pairs."))
        }
        return out
    }

    /// Other sources of repeated sweeps, and what the measurement says of
    /// each.
    private func others(_ sweep: RepeatingSweepMeasurement, _ schedule: BurstSchedule?) -> [OTHREvidence] {
        let rate = sweep.repetitionFrequency.value
        var out: [OTHREvidence] = []
        out.append(OTHREvidence(characteristic: "Ionospheric sounder", outcome: .unlisted,
                                explanation: "Chirp sounders cross the whole HF range in one slow sweep instead of repeating a narrow one. Some radars do send short repeated sweeps to sound their path."))
        if let rate {
            out.append(OTHREvidence(characteristic: "Ocean radar", outcome: rate.value > 5 ? .conflicts : .unlisted,
                                    explanation: "Coastal current-mapping radars sweep about 1 to 4 times a second and stay on."))
        } else {
            out.append(OTHREvidence(characteristic: "Ocean radar", outcome: .unlisted, explanation: "Coastal current-mapping radars stay on one frequency instead of sending short bursts."))
        }
        switch sweep.repeatsIdentical {
        case true?:
            out.append(OTHREvidence(characteristic: "Data link using sweeps", outcome: .unlisted,
                                    explanation: "Every sweep is the same, so they carry no data. A test signal sent to check a path could still look like this."))
        case false?:
            out.append(OTHREvidence(characteristic: "Data link using sweeps", outcome: .allowed, explanation: "The sweeps differ from each other, as they would if they carried data."))
        case nil:
            out.append(OTHREvidence(characteristic: "Data link using sweeps", outcome: .unknown, explanation: "Whether every sweep is the same was not measured. Sweeps that carry data differ."))
        }
        if sweep.delayedCopies == true {
            out.append(OTHREvidence(characteristic: "Local interference", outcome: .unlisted,
                                    explanation: "Delayed copies were found, which fits a distant signal arriving by several paths."))
        } else {
            out.append(OTHREvidence(characteristic: "Local interference", outcome: .unknown,
                                    explanation: "Not ruled out. If it is still there with the antenna disconnected, it is local."))
        }
        return out
    }

    private func frequency(_ sweep: RepeatingSweepMeasurement, _ c: ParameterConstraint?, _ d: OTHRDetails) -> OTHREvidence {
        let name = "Frequency"
        guard let m = sweep.centerFrequency.value, let r = c?.ranges.first else {
            return OTHREvidence(characteristic: name, outcome: .unknown, explanation: "No published frequency range was found.")
        }
        let shown = "Frequency: \(SignatureMatcher.format(m.value, .hertz))"
        let range = "\(SignatureMatcher.format(r.min, .hertz)) to \(SignatureMatcher.format(r.max, .hertz))"
        let inside = SignatureMatcher.deviation(of: m, from: r) <= 3
        if d.frequencyBasis == .heard {
            return inside ? OTHREvidence(characteristic: name, outcome: .allowed, explanation: "\(shown). Heard from \(range).")
                : OTHREvidence(characteristic: name, outcome: .unlisted, explanation: "\(shown). Reports are only from \(range), but it may be used elsewhere.")
        }
        return inside ? OTHREvidence(characteristic: name, outcome: .allowed, explanation: "\(shown). Inside its range of \(range).")
            : OTHREvidence(characteristic: name, outcome: .conflicts, explanation: "\(shown). Outside its range of \(range).")
    }

    static func text(_ v: Double, _ unit: ParameterUnit) -> String {
        unit == .hertz ? SignatureMatcher.format(v, .hertz, digits: 3) : String(format: "%.4g", v)
    }
}

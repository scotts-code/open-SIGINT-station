// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import SIGINTIdentify
import SIGINTMeasure

/// The radar table, read once.
enum OTHRRankings {
    static let bundled = Result { try OTHRRanker.bundled() }

    /// Nil for anything but a repeating HF sweep.
    static func ranking(for report: SignalReport) -> OTHRRanking? {
        (try? bundled.get())?.rank(report)
    }

    /// The same for a sweep measured by adding its repeats together.
    static func ranking(for sweep: RepeatingSweepMeasurement) -> OTHRRanking? {
        (try? bundled.get())?.rank(sweep)
    }
}

#if canImport(SwiftUI) && canImport(CoreGraphics)
import SwiftUI

/// Likely sources of a repeating HF sweep: over-the-horizon radars first,
/// each opening to what fits and what doesn't, then other explanations.
/// Shows nothing for other signals.
struct OTHRRankingView: View {
    let report: SignalReport

    var body: some View {
        if let ranking = OTHRRankings.ranking(for: report) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Over-the-horizon radar?").font(.caption.weight(.semibold))
                Text(ranking.headline).fontWeight(.medium)
                OTHRRankingDetails(ranking: ranking, capability: capability)
            }
            .font(.caption)
            .padding(.top, 4)
        }
    }

    private var capability: String? {
        guard let sweep = RepeatingSweepMeasurement(report) else { return nil }
        return SweepCapability(sweep)?.summary
    }
}

/// A ranking below its headline: each radar with what fits and what
/// doesn't, then other explanations and what the sweep could measure.
struct OTHRRankingDetails: View {
    let ranking: OTHRRanking
    let capability: String?
    @State private var showsRuledOut = false
    @State private var showsOthers = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            line(ranking.summary)
            ForEach(ranking.standing) { candidate in
                OTHRCandidateRow(candidate: candidate, startsOpen: candidate.id == ranking.standing.first?.id)
            }
            DisclosureGroup("Other explanations", isExpanded: $showsOthers) {
                OTHREvidenceList(evidence: ranking.others, showsNames: true)
            }
            if !ranking.ruledOut.isEmpty {
                DisclosureGroup("Radars that don't fit (\(ranking.ruledOut.count))", isExpanded: $showsRuledOut) {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(ranking.ruledOut) { OTHRCandidateRow(candidate: $0, startsOpen: false) }
                    }
                }
            }
            line(OTHRRanking.distanceNote)
            if let capability { line(capability) }
        }
    }

    private func line(_ text: String) -> some View {
        Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

private struct OTHRCandidateRow: View {
    let candidate: OTHRCandidate
    @State private var isOpen: Bool

    init(candidate: OTHRCandidate, startsOpen: Bool) {
        self.candidate = candidate
        _isOpen = State(initialValue: startsOpen)
    }

    var body: some View {
        DisclosureGroup(isExpanded: $isOpen) {
            OTHREvidenceList(evidence: candidate.evidence, showsNames: false)
        } label: {
            HStack(spacing: 8) {
                Text(candidate.name).fontWeight(.medium)
                Text(candidate.level.label).foregroundStyle(candidate.level == .good ? Color.green : Color.secondary)
                Text(candidate.country).foregroundStyle(.secondary)
            }
        }
    }
}

private struct OTHREvidenceList: View {
    let evidence: [OTHREvidence]
    let showsNames: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(evidence, id: \.characteristic) { item in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    symbol(item.outcome).frame(width: 14)
                    Text(showsNames ? "\(item.characteristic): \(item.explanation)" : item.explanation)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func symbol(_ outcome: OTHREvidence.Outcome) -> some View {
        let name: String, color: Color, words: String
        switch outcome {
        case .fits: (name, color, words) = ("checkmark.circle", .green, "Fits")
        case .allowed: (name, color, words) = ("circle", .secondary, "Possible")
        case .unlisted: (name, color, words) = ("questionmark.circle", .orange, "Counts against it")
        case .conflicts: (name, color, words) = ("xmark.circle", .red, "Does not fit")
        case .unknown: (name, color, words) = ("minus.circle", .secondary, "Not known")
        }
        return Image(systemName: name).foregroundStyle(color).accessibilityLabel(words)
    }
}
#endif

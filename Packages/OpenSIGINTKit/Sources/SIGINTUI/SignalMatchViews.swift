// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(SwiftUI) && canImport(CoreGraphics)
import SIGINTDecode
import SIGINTIdentify
import SwiftUI

/// The known signals that fit one measured signal, under its measurements:
/// ranked candidates, each opening to the evidence for and against it.
struct SignalMatchesView: View {
    let matches: SignalMatches
    let signalID: Int
    let inspector: InspectorController
    @Environment(StationController.self) private var station
    @State private var showsAll = false
    @State private var showsRejected = false

    var body: some View {
        let result = matches.identification
        let shown = showsAll ? result.candidates : Array(result.candidates.prefix(SignalMatches.shownCandidates))
        VStack(alignment: .leading, spacing: 4) {
            Text("Likely matches").font(.caption.weight(.semibold))
            if matches.confirmed == nil { line(matches.summary) }
            ForEach(matches.shownChecks) { check in
                Label(check.headline, systemImage: check.isConfirmed ? "checkmark.circle" : "info.circle")
                    .foregroundStyle(check.isConfirmed ? Color.green : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(check.details, id: \.self) { line($0) }
            }
            if result.report.possibleSpur {
                Label("The receiver makes a spurious signal of its own at this frequency, so this may not be on the air.",
                      systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
            ForEach(shown, id: \.signatureID) { match in
                CandidateRow(match: match, catalog: station.signalCatalog, startsOpen: match.signatureID == result.candidates.first?.signatureID)
            }
            if result.candidates.count > SignalMatches.shownCandidates {
                Button(showsAll ? "Show Fewer" : "Show \(result.candidates.count - SignalMatches.shownCandidates) More") { showsAll.toggle() }
                    .buttonStyle(.borderless)
            }
            if !result.separatingParameters.isEmpty {
                line("To tell the first two apart: " + result.separatingParameters.joined(separator: "; ") + ".")
            }
            if let allocation = result.allocation, allocation.fit == .withinBand || allocation.fit == .acrossBands {
                line("Frequency plan: " + allocation.explanation + ".")
            }
            if !result.rejected.isEmpty {
                DisclosureGroup("Closest signals ruled out", isExpanded: $showsRejected) {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(result.rejected, id: \.signatureID) { match in
                            Text(SignalMatches.name(match) + ": " + match.conflicts.map(\.explanation).joined(separator: "; "))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            ForEach(matches.decoders, id: \.self) { decoder in
                TrialView(decoder: decoder, signalID: signalID, inspector: inspector)
                DecoderOffer(decoder: decoder, station: station)
            }
        }
        .font(.caption)
    }

    private func line(_ text: String) -> some View {
        Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

/// One candidate: its name and fit, opening to the evidence.
private struct CandidateRow: View {
    let match: SignatureMatch
    let catalog: SignalCatalog
    @State private var isOpen: Bool

    init(match: SignatureMatch, catalog: SignalCatalog, startsOpen: Bool) {
        self.match = match
        self.catalog = catalog
        _isOpen = State(initialValue: startsOpen)
    }

    var body: some View {
        DisclosureGroup(isExpanded: $isOpen) {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(match.evidence, id: \.parameter) { evidence in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        symbol(evidence).frame(width: 14)
                        Text(evidence.explanation).fixedSize(horizontal: false, vertical: true)
                    }
                }
                if !match.unmeasuredFeatures.isEmpty {
                    Text("Check by eye or ear: " + match.unmeasuredFeatures.joined(separator: "; ") + ".")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                AboutSignalButton(catalog: catalog, type: match.signatureID).controlSize(.small)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            HStack(spacing: 8) {
                Text(SignalMatches.name(match)).fontWeight(.medium)
                Text(match.verdict == .match ? "fits" : "possible")
                    .foregroundStyle(match.verdict == .match ? Color.green : Color.orange)
                Text(SignalMatches.fit(match)).foregroundStyle(.secondary)
            }
        }
    }

    private func symbol(_ evidence: ParameterEvidence) -> some View {
        let name: String, color: Color, words: String
        switch evidence.outcome {
        case .consistent where evidence.informative || SignatureParameter(rawValue: evidence.parameter) == nil:
            (name, color, words) = ("checkmark.circle", .green, "Agrees")
        case .consistent, .marginal:
            (name, color, words) = ("questionmark.circle", .orange, "Inconclusive")
        case .inconsistent:
            (name, color, words) = ("xmark.circle", .red, "Disagrees")
        case .notMeasured:
            (name, color, words) = ("minus.circle", .secondary, "Not measured")
        }
        return Image(systemName: name).foregroundStyle(color).accessibilityLabel(words)
    }
}

/// Tries a decoder on the signal and says what came of it.
private struct TrialView: View {
    let decoder: LiveDecoder
    let signalID: Int
    let inspector: InspectorController

    var body: some View {
        let key = InspectorController.TrialKey(signalID: signalID, decoder: decoder)
        let running = inspector.tryingDecoders.contains(key)
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Button("Try \(decoder.name) Decode") { Task { await inspector.tryDecoder(decoder, signalID: signalID) } }
                    .disabled(running)
                    .help("Runs the \(decoder.name) decoder on this signal at the protocol's own bandwidth. Your listening filter stays as it is.")
                if running { ProgressView().controlSize(.small) }
            }
            if let trial = inspector.trials[key] {
                Label(trial.headline, systemImage: trial.succeeded ? "checkmark.circle" : "exclamationmark.circle")
                    .foregroundStyle(trial.succeeded ? Color.green : Color.orange)
                    .fixedSize(horizontal: false, vertical: true)
                if case let .tried(result) = trial.outcome {
                    ForEach(Array(result.messages.enumerated()), id: \.offset) { _, message in
                        DecodedText(message).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    }
                }
                ForEach(trial.details, id: \.self) { line in
                    Text(line).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .controlSize(.small)
    }
}

/// Offers to turn on the live decoder that can read a matched signal.
private struct DecoderOffer: View {
    let decoder: LiveDecoder
    let station: StationController
    @Environment(\.openWindow) private var openWindow

    /// The Decoders window may be on another tab, such as HD Radio.
    private func showLog() {
        station.decoders.tab = "log"
        openWindow(id: DecoderWindow.windowID)
    }

    var body: some View {
        HStack(spacing: 8) {
            if station.receiver == nil {
                Text("\(decoder.name) can be decoded: choose Decode > Decode Recording.").foregroundStyle(.secondary)
            } else if station.decoders.isLive(decoder) {
                Text("Live \(decoder.name) decoding is on.").foregroundStyle(.secondary)
                Button("Show Messages") { showLog() }
            } else {
                Button("Turn On Live \(decoder.name)") {
                    station.decoders.turnOn(decoder)
                    showLog()
                }
                .help("Decodes \(decoder.name) on its standard frequencies inside the capture, as the Decode menu does.")
            }
        }
        .controlSize(.small)
    }
}
#endif

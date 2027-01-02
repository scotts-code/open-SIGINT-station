// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(SwiftUI) && canImport(Observation)
import SIGINTIdentify
import SIGINTMeasure
import SwiftUI

/// Decode, in the inspector's toolbar. It becomes Stop while it runs.
struct DecodeButton: View {
    let inspector: InspectorController

    var body: some View {
        if inspector.decoding.isRunning {
            Button("Stop") { inspector.stopDecoding() }
                .help("Stops decoding. What was found so far stays.")
        } else {
            Button("Decode") { Task { await inspector.decode() } }
                .help("Works out how this signal is modulated, then tries only the decoders that fit, until one is confirmed. With a signal picked in the list or on the plots, it decodes that one. The result stays in this window.")
        }
    }
}

/// What Decode found, at the top of the inspector.
struct DecodeSection: View {
    let inspector: InspectorController

    var body: some View {
        let result = inspector.decoding
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: symbol(result)).foregroundStyle(color(result))
                Text(result.headline).font(.headline).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                if result.isRunning { ProgressView().controlSize(.small) }
                Spacer(minLength: 0)
            }
            if case let .blocked(reasons) = result.stage {
                Text(reasons.joined(separator: "; ")).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let measurement = result.measurement { modulation(measurement, result) }
            protocols(result)
            ForEach(result.attempts) { DecodeAttemptView(attempt: $0) }
            if result.canTryOthers {
                HStack {
                    Button("Try the Others") { Task { await inspector.tryOtherDecoders() } }
                        .help("Runs the decoders the measurements ruled out, over the whole box, in case the measurement was wrong.")
                    Text(result.others == 1 ? "1 more decoder is allowed here." : "\(result.others) more decoders are allowed here.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .controlSize(.small)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
    }

    private func modulation(_ m: EncodingMeasurement, _ result: SignalDecode) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Modulation").font(.callout.bold())
            Text((family(m, result)?.name ?? m.summary) + (m.family != nil && result.confirmed == nil && m.certainty == .probable ? " (probable)" : ""))
                .font(.callout).textSelection(.enabled)
            ForEach(facts(m, result), id: \.self) { Text($0) }
                .font(.caption).foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func family(_ m: EncodingMeasurement, _ result: SignalDecode) -> EncodingFamily? { result.confirmedFamily ?? m.family }

    private func facts(_ m: EncodingMeasurement, _ result: SignalDecode) -> [String] {
        var lines: [String] = []
        if let family = family(m, result) { lines.append(family.explanation) }
        if let confirmed = result.confirmedFamily, confirmed != m.family {
            lines.append("It measured as \(m.summary), but the decoder proved \(result.confirmed ?? "the protocol").")
        } else {
            lines += m.evidence
        }
        if m.hasHDLCFraming { lines.append("The bits come in HDLC frames, as in packet radio.") }
        if let place = result.placeText { lines.append(place + ".") }
        return lines
    }

    @ViewBuilder private func protocols(_ result: SignalDecode) -> some View {
        if result.confirmed == nil, !result.probable.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                Text(result.untried.isEmpty ? "Protocols with these figures" : "Probable protocols").font(.callout.bold())
                ForEach(result.probable) { (match: EncodingMatch) in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(match.member.name).font(.callout)
                        Text(SignalDecode.reason(match) + (result.readNothing(match.member) ? ", but its decoder read nothing" : "")).font(.caption).foregroundStyle(.secondary)
                    }
                    .help(match.member.use)
                }
            }
        } else if result.confirmed == nil, !result.usual.isEmpty {
            Text("Usually found here, at about this width: " + result.usual.prefix(4).map(\.name).joined(separator: ", ") + ".")
                .font(.callout).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func symbol(_ result: SignalDecode) -> String {
        if result.isRunning { return "waveform" }
        if case .blocked = result.stage { return "hand.raised" }
        switch result.level {
        case .confirmedProtocol: return "checkmark.seal.fill"
        case .probableProtocol: return "questionmark.circle"
        default: return "waveform"
        }
    }

    private func color(_ result: SignalDecode) -> Color { result.level == .confirmedProtocol ? .green : .secondary }
}

/// One decoder that was run: what it read, or why it found nothing.
private struct DecodeAttemptView: View {
    let attempt: SignalDecode.Attempt

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(attempt.name): \(verdict)").font(.callout.bold())
            Text(attempt.text).font(.caption).foregroundStyle(.secondary)
            ForEach(Array(attempt.lines.enumerated()), id: \.offset) { Text($0.element) }
                .font(.callout.monospaced())
                .textSelection(.enabled)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var verdict: String {
        switch attempt.result {
        case .confirmed: return "confirmed"
        case .unproven: return "read, but not proven"
        case .nothing: return "nothing found"
        }
    }
}
#endif

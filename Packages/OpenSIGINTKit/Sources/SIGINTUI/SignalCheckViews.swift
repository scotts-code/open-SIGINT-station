// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(MetalKit) && canImport(SwiftUI)
import SIGINTCore
import SIGINTDisplay
import SIGINTMeasure
import SwiftUI

/// What Check Signal found, at the foot of the marker list.
struct SignalCheckSummary: View {
    static let help = "Moves the receiver a few kilohertz for about two seconds, watches how the line at the marker moves, and goes back. Listening and decoding are interrupted meanwhile."

    let controller: StationController
    let marker: MeasureMarker

    var body: some View {
        let check = controller.signalCheck
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Check Signal, marker \(marker.name)").font(.subheadline.bold())
                Spacer()
                if check.isRunning {
                    Button("Stop") { check.cancel() }
                } else {
                    Button("Check Again") { check.check(marker: marker.id) }
                        .disabled(controller.receiver == nil)
                        .help(Self.help)
                }
            }
            if check.isRunning {
                ProgressView(value: check.progress)
            } else if let outcome = check.outcome {
                switch outcome {
                case .stopped(let text): Text(text)
                case .unsure(let text):
                    Text("Can't tell").bold()
                    Text(text)
                case .found(let finding):
                    VerdictText(verdict: finding.verdict)
                    SightingTable(finding: finding)
                    if let pattern = check.pattern { save(pattern) }
                }
            }
        }
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private func save(_ pattern: ClockPattern) -> some View {
        if controller.interference.patterns.contains(where: { $0.id == pattern.id }) {
            Label("Labeled automatically between \(InterferenceFormat.range(pattern))", systemImage: "checkmark.circle.fill")
            Text("Lines with the same cause show \u{201C}Made by the receiver\u{201D}. To stop, use Remove in Analysis > Interference > Interference Window.")
                .font(.caption).foregroundStyle(.secondary)
        } else {
            Button("Label This Line Automatically") { controller.signalCheck.savePattern() }
                .help("Checks once more with a larger move of the receiver first, which takes about a second.")
            Text("The app will label it, and others with the same cause, \u{201C}Made by the receiver\u{201D} whenever you tune between \(InterferenceFormat.range(pattern)). Nothing is hidden. Remove it any time in the Interference window.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

private struct VerdictText: View {
    let verdict: SignalVerdict

    var body: some View {
        Label(verdict.title, systemImage: verdict.isFalse ? "nosign" : "antenna.radiowaves.left.and.right").bold()
        Text(verdict.explanation)
        if let advice = verdict.advice { Text(advice).foregroundStyle(.secondary) }
    }
}

/// The receiver's center and the line at each step.
private struct SightingTable: View {
    let finding: SignalCheckController.Finding

    var body: some View {
        Grid(alignment: .trailing, horizontalSpacing: 16, verticalSpacing: 2) {
            GridRow {
                Text("Receiver center")
                Text("Line")
            }
            .foregroundStyle(.secondary)
            ForEach(Array(finding.sightings.enumerated()), id: \.offset) { _, sighting in
                GridRow {
                    Text(FrequencyFormatting.string(hertz: sighting.center, decimals: 6))
                    Text(FrequencyFormatting.string(hertz: sighting.frequency, decimals: 6))
                }
            }
        }
        .font(.caption.monospacedDigit())
        .textSelection(.enabled)
    }
}

/// Two markers placed at different tunings, compared.
struct MovementSummary: View {
    let reference: String
    let other: String
    let movement: MarkerMovement

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("If \(reference) and \(other) mark the same line").font(.subheadline.bold())
            Text(movement.summary).monospacedDigit()
            if let verdict = movement.verdict {
                VerdictText(verdict: verdict)
            } else {
                Text("Can't tell").bold()
                Text("One line doesn't move like that. Mark its peak exactly, retune by more, and mark it again.")
            }
        }
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// "Made by the receiver" over each line a saved pattern accounts for. Only
/// a label: the line itself stays, since a station can be there too.
struct MadeLineMarks: View {
    let controller: StationController

    var body: some View {
        let interference = controller.interference
        if !interference.madeLines.isEmpty, interference.madeLinesCenter == controller.captureCenter {
            GeometryReader { geometry in
                ForEach(interference.madeLines.filter { controller.viewport.visible.contains($0.frequency) }) { line in
                    let x = CGFloat(controller.viewport.fraction(of: line.frequency)) * geometry.size.width
                    Text("Made by the receiver")
                        .font(.caption2)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(RoundedRectangle(cornerRadius: 3).fill(Color.black.opacity(0.75)))
                        .overlay(RoundedRectangle(cornerRadius: 3).stroke(Color.gray, lineWidth: 1))
                        .fixedSize()
                        .position(x: min(max(x, 100), max(geometry.size.width - 100, 100)),
                                  y: geometry.size.height * CGFloat(controller.spectrumFraction) * 0.3)
                }
            }
            .allowsHitTesting(false)
        }
    }
}

/// The saved patterns of the receiver in use, in the Interference window.
struct PatternList: View {
    let controller: StationController

    var body: some View {
        let patterns = controller.interference.patterns
        if !patterns.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text("Lines labeled automatically").font(.headline)
                Text("Made by the receiver itself, as found with Check Signal. They are labeled, never hidden.")
                    .font(.callout).foregroundStyle(.secondary)
                ForEach(patterns) { pattern in
                    HStack {
                        Text(InterferenceFormat.pattern(pattern)).monospacedDigit()
                        Spacer()
                        Button("Remove") { controller.interference.delete(pattern) }
                            .controlSize(.small)
                            .help("Confirmed at \(FrequencyFormatting.string(hertz: pattern.confirmedFrequency, decimals: 3)). Remove stops the labels.")
                    }
                }
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.08)))
        }
    }
}
#endif

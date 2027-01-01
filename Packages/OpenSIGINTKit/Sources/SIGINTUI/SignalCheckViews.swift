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
                if check.isRunning, !check.isHunting {
                    Button("Stop") { check.cancel() }
                } else {
                    Button("Check Again") { check.check(marker: marker.id) }
                        .disabled(controller.receiver == nil || check.isHunting)
                        .help(Self.help)
                }
            }
            if check.isRunning, !check.isHunting {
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

/// The birdie hunt: with the antenna unplugged, step across a range and
/// list what the receiver makes itself.
struct BirdieHuntView: View {
    let controller: StationController
    @Binding var low: Double
    @Binding var high: Double

    var body: some View {
        let check = controller.signalCheck
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Birdies are lines the receiver makes by itself. With no antenna connected, everything you see is a birdie, also those that keep their frequency like a real station.")
                    .foregroundStyle(.secondary)
                Text("1. Unplug the antenna cable at the receiver. If you have a 50 Ω terminator, put it on the input instead.")
                Text("2. Choose a range. Use the gain you normally use.")
                HStack {
                    TextField("From", value: $low, format: .number.precision(.fractionLength(0 ... 3))).frame(width: 90)
                    Text("to")
                    TextField("To", value: $high, format: .number.precision(.fractionLength(0 ... 3))).frame(width: 90)
                    Text("MHz")
                    Text(duration).foregroundStyle(.secondary)
                }
                .disabled(check.isHunting)
                HStack {
                    if check.isHunting {
                        Button("Stop") { check.cancel() }
                    } else {
                        Button("Start Hunt") { check.startHunt(min(low, high) * 1e6 ... max(low, high) * 1e6) }
                            .disabled(check.isRunning || low == high)
                            .help("Steps the receiver across the range, then goes back to where it was. Listening and decoding are interrupted meanwhile.")
                    }
                    if let hunt = check.hunt, hunt.isRunning {
                        ProgressView(value: Double(hunt.done), total: Double(max(hunt.steps, 1))).frame(maxWidth: 260)
                        Text("\(hunt.done) of \(hunt.steps)").monospacedDigit()
                    }
                }
                if let hunt = check.hunt { BirdieResults(controller: controller, hunt: hunt) }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear {
            guard low == high else { return }
            let center = (controller.displayedSettings?.centerFrequencyHz ?? 225e6) / 1e6
            low = max((center - 10).rounded(), 0)
            high = (center + 10).rounded()
        }
    }

    private var duration: String {
        let steps = controller.signalCheck.huntCenters(min(low, high) * 1e6 ... max(low, high) * 1e6).count
        guard steps > 0 else { return "" }
        let seconds = Double(steps) * BirdieHunt.secondsPerStep
        return seconds < 90 ? String(format: "about %.0f seconds", max(seconds, 2)) : String(format: "about %.0f minutes", (seconds / 60).rounded(.up))
    }
}

private struct BirdieResults: View {
    let controller: StationController
    let hunt: BirdieHunt

    var body: some View {
        let result = hunt.result
        VStack(alignment: .leading, spacing: 8) {
            if let problem = hunt.problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
            if hunt.finished || !result.isEmpty {
                Divider()
                Text("Found").font(.headline)
                ForEach(result.patterns) { pattern in
                    Text("Pattern: \(InterferenceFormat.pattern(pattern))")
                }
                if !result.steady.isEmpty {
                    Text("\(result.steady.count) lines that keep their frequency:")
                    Text(result.steady.map { FrequencyFormatting.string(hertz: $0.frequency, decimals: 3) }.joined(separator: ", "))
                        .font(.callout.monospacedDigit()).textSelection(.enabled)
                }
                if result.fixed > 0 { Text("\(result.fixed) that keep their place on the display, made after tuning") }
                if result.other > 0 { Text("\(result.other) mirror images and other false copies") }
                if hunt.finished, result.isEmpty { Text("Nothing to label. The receiver is clean here at this gain.") }
            }
            if !hunt.isRunning, !result.isEmpty {
                Text("Were you hearing stations? Then the antenna was still connected, or a strong station got in without it. Don't save those.")
                    .foregroundStyle(.secondary)
                if hunt.saved {
                    Label("Saved. These lines are now labeled \u{201C}Made by the receiver\u{201D}.", systemImage: "checkmark.circle.fill")
                } else {
                    Button("Save Birdies") { controller.signalCheck.saveHunt() }
                        .help("Labels these lines wherever you tune. Nothing is hidden, and saved ones can be deleted.")
                }
            }
        }
    }
}

/// What the receiver in use makes itself, as cards of the noise source list.
struct ReceiverSourceCards: View {
    let controller: StationController

    var body: some View {
        let interference = controller.interference
        ForEach(interference.patterns) { pattern in
            card("Made by the receiver: \(InterferenceFormat.pattern(pattern))",
                 "Found with Check Signal or a birdie hunt at \(FrequencyFormatting.string(hertz: pattern.confirmedFrequency, decimals: 3)). Its lines are labeled automatically, never hidden.") {
                Button("Remove") { interference.delete(pattern) }.help("Stops labeling these lines.")
            }
        }
        if interference.ownLineCount > 0 {
            card("Made by the receiver: \(interference.ownLineCount) single lines",
                 "Learned with the antenna unplugged, in a site noise survey or a birdie hunt.") {
                Button("Forget") { interference.forgetOwnLines() }.help("Forgets all of these lines. Survey or hunt again to relearn them.")
            }
        }
    }

    private func card(_ title: String, _ detail: String, @ViewBuilder button: () -> some View) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(detail).font(.callout).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer()
            button().controlSize(.small)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.08)))
    }
}
#endif

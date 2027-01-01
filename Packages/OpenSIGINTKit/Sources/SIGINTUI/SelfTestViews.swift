// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(SwiftUI) && canImport(MetalKit)
import SwiftUI
#if os(macOS)
import AppKit
#endif

/// The Self-Test window: starts the test, shows each check as it runs, and
/// copies the report.
struct SelfTestWindow: View {
    static let windowID = "self-test"
    let controller: StationController

    var body: some View {
        let test = controller.selfTest
        VStack(alignment: .leading, spacing: 0) {
            SelfTestHeader(test: test).padding(12)
            Divider()
            List(test.rows) { row in
                SelfTestRow(test: test, row: row)
            }
            Divider()
            SelfTestFooter(test: test).padding(12)
        }
        .navigationTitle("Self-Test")
    }
}

/// What the test does and what it is doing now.
private struct SelfTestHeader: View {
    let test: SelfTestController

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if test.isRunning {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(test.activity).lineLimit(1)
                    Spacer()
                    if let started = test.startedAt {
                        Text(started, style: .timer).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                if let prompt = test.prompt {
                    SelfTestPromptView(test: test, prompt: prompt)
                } else {
                    Text("Leave the controls and the mouse alone until it finishes. Changing the receiver ends the test.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            } else if let report = test.report {
                Text(report.headline).font(.headline)
                if let partial = report.partialText {
                    Text(partial + ".").font(.callout).foregroundStyle(.secondary)
                }
                if let stopped = report.stopped {
                    Text("Stopped early: \(stopped)").font(.callout).foregroundStyle(.orange)
                }
                ForEach(test.changes, id: \.self) { change in
                    Text(change).font(.callout).foregroundStyle(.secondary)
                }
            } else if test.part == .guided {
                Text("Takes you through five short steps at the radio, in about five minutes.").font(.headline)
                Text("""
                    You listen to a station, watch the waterfall, unplug the antenna and the USB cable in turn, and put the Mac to sleep. \
                    Any step can be skipped. Live decoders pause, the bias-T stays off, and your settings come back at the end.
                    """)
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Checks the receiver and the app by itself, in about three minutes.").font(.headline)
                Text("""
                    Keep the main window in view with Listen Zoom open, and connect an antenna if you can: some checks need a \
                    strong station. The 30-minute run is extra: tick it to add it. Nothing plays through the speakers, live \
                    decoders pause, the bias-T stays off, and your settings come back at the end.
                    """)
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
    }
}

/// What the test asks for, with a button for each answer.
private struct SelfTestPromptView: View {
    let test: SelfTestController
    let prompt: SelfTestPrompt

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(prompt.title).font(.title3.weight(.semibold))
            Text(prompt.message).fixedSize(horizontal: false, vertical: true)
            HStack {
                ForEach(prompt.choices) { choice in
                    Button(choice.title) { test.answer(choice.id) }
                        .accessibilityIdentifier("self-test.answer.\(choice.id)")
                }
                Spacer()
                Button("Skip This Step") { test.skipStep() }
                    .help("The step is reported as not tested, or as not finished if it was half done.")
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(0.12)))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("self-test.prompt")
    }
}

private struct SelfTestRow: View {
    let test: SelfTestController
    let row: SelfTestController.Row

    private var result: SelfTestResult { row.result }

    /// How it went, and whether that was in the last run.
    private var status: String {
        switch row.source {
        case .lastRun: return result.outcome.title
        case .earlierRun: return "\(result.outcome.title), earlier run"
        case .none: return test.isRunning ? "Not in this run" : ""
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Toggle("Include \(result.check.title)", isOn: Binding(get: { !test.unticked.contains(result.check) },
                                                                  set: { test.setTicked(result.check, $0) }))
                .labelsHidden()
                #if os(macOS)
                .toggleStyle(.checkbox)
                #endif
                .disabled(test.isRunning)
                .help("Include this check when you press the Run button below.")
                .accessibilityIdentifier("self-test.\(result.check.rawValue).include")
            icon.frame(width: 18).opacity(row.source == .earlierRun ? 0.5 : 1)
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(result.check.title).fontWeight(.medium)
                    Spacer()
                    Text(status).font(.callout).foregroundStyle(.secondary)
                    if !test.isRunning {
                        Button(row.source == .none ? "Run" : "Run Again") { test.start(only: result.check) }
                            .controlSize(.small)
                            .disabled(test.unavailableReason != nil)
                            .help("Runs only this check. The other results stay in the list.")
                            .accessibilityIdentifier("self-test.\(result.check.rawValue).run")
                    }
                }
                Text(result.summary.isEmpty ? result.check.purpose : result.summary)
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if !result.details.isEmpty {
                    DisclosureGroup("Measurements") {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(result.details, id: \.self) { detail in
                                Text(detail).font(.caption).textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .font(.caption)
                }
            }
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("self-test.\(result.check.rawValue)")
    }

    @ViewBuilder private var icon: some View {
        switch result.outcome {
        case .waiting: Image(systemName: "circle").foregroundStyle(.tertiary)
        case .running: ProgressView().controlSize(.small)
        case .passed: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed: Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
        case .attention: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
        case .notTested: Image(systemName: "minus.circle").foregroundStyle(.secondary)
        }
    }
}

private struct SelfTestFooter: View {
    @Bindable var test: SelfTestController

    var body: some View {
        let reason = test.isRunning ? nil : test.unavailableReason ?? (test.plan.isEmpty ? "Tick at least one check." : nil)
        VStack(alignment: .leading, spacing: 8) {
            // All choices in view: in a pop-up button the guided one was missed.
            Picker("Checks:", selection: $test.part) {
                ForEach(SelfTestPart.allCases) { part in
                    Text(part.choiceTitle).tag(part)
                }
            }
            #if os(macOS)
            .pickerStyle(.radioGroup)
            #endif
            .disabled(test.isRunning)
            .help("By itself needs nobody at the controls. Guided asks you to listen, look, and unplug cables.")
            .accessibilityIdentifier("self-test.part")
            if let note = test.part.note {
                Text(note).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                // Beside the button it holds back, or nobody finds it.
                if let reason {
                    Label(reason, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("self-test.reason")
                }
                Spacer()
                if !test.plansAll, !test.isRunning {
                    Button("Tick All") { test.tickAll() }
                        .help("Ticks every check again. The 30-minute run stays as it is.")
                }
                #if os(macOS)
                Button("Copy Report") {
                    guard let report = test.report else { return }
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(report.text(changes: test.changes), forType: .string)
                }
                .disabled(test.report == nil)
                .help("Copies the last run's results as text. It holds no serial number, station or location.")
                #endif
                if test.isRunning {
                    Button("Stop Test", role: .cancel) { test.stop() }
                } else {
                    Button(test.plansAll ? test.part.runTitle : SelfTestPart.runTitle(count: test.plan.count)) { test.start() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(reason != nil)
                }
            }
        }
        // Too wide for the window, it would be cut off at both sides.
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
    }
}
#endif

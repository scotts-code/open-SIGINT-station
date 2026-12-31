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
            List(test.results) { result in
                SelfTestRow(result: result)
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
                    strong station. Nothing plays through the speakers, live decoders pause, the bias-T stays off, and your settings \
                    come back at the end.
                    """)
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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
    let result: SelfTestResult

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            icon.frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(result.check.title).fontWeight(.medium)
                    Spacer()
                    Text(result.outcome.title).font(.callout).foregroundStyle(.secondary)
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
        let reason = test.isRunning ? nil : test.unavailableReason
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
            .fixedSize()
            .disabled(test.isRunning)
            .help("By itself needs nobody at the controls. Guided asks you to listen, look, and unplug cables.")
            .accessibilityIdentifier("self-test.part")
            Toggle("Also run for 30 minutes", isOn: $test.includeEndurance)
                .disabled(test.isRunning || test.part == .guided)
                .help("Adds a last check that streams with your own settings for 30 minutes and looks for lost samples.")
            HStack {
                // Beside the button it holds back, or nobody finds it.
                if let reason {
                    Label(reason, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("self-test.reason")
                }
                Spacer()
                #if os(macOS)
                Button("Copy Report") {
                    guard let report = test.report else { return }
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(report.text(changes: test.changes), forType: .string)
                }
                .disabled(test.report == nil)
                .help("Copies the results as text. It holds no serial number, station or location.")
                #endif
                if test.isRunning {
                    Button("Stop Test", role: .cancel) { test.stop() }
                } else {
                    Button(test.part.runTitle) { test.start() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(reason != nil)
                }
            }
        }
    }
}
#endif

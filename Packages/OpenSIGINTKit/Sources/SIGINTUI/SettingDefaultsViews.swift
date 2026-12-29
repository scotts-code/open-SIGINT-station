// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(MetalKit) && canImport(SwiftUI)
import SwiftUI

/// The curved arrow beside the filter width: back to the nominal width for
/// the mode. Dimmed while the filter is already there, so nothing moves.
struct FilterResetButton: View {
    let controller: StationController
    /// Drawn with an outline (the Listen Zoom header, where every button
    /// shows where to press) instead of borderless (the sidebar).
    var outlined = false

    var body: some View {
        let button = Button { controller.resetFilterWidth() } label: { Image(systemName: "arrow.counterclockwise") }
            .disabled(controller.isFilterAtDefault)
            .accessibilityLabel("Reset filter to \(controller.defaultFilterText)")
            .help("Reset filter\nBack to \(controller.defaultFilterText), the usual filter width for \(controller.audio.demod.mode.name) (⌥⌘0).")
        if outlined {
            button.buttonStyle(.bordered)
        } else {
            button.buttonStyle(.borderless)
        }
    }
}

/// "Reset" for one group of settings. It only shows while something in the
/// group is changed; its tooltip lists what would go back.
struct AreaResetButton: View {
    let controller: StationController
    let area: SettingArea
    var title = "Reset"

    var body: some View {
        let changes = controller.changedSettings(in: area)
        if !changes.isEmpty {
            Button(title) { controller.resetToDefaults(changes) }
                .buttonStyle(.borderless)
                .font(.caption)
                .help("Put these back to their defaults:\n" + changes.map(\.summary).joined(separator: "\n"))
                .accessibilityLabel("Reset \(area.title) settings to defaults")
        }
    }
}

/// Every setting that is not at its default, with its value now and its
/// default: reset one, a group or all of them.
struct ResetSettingsSheet: View {
    let controller: StationController
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let changes = controller.changedSettings
        VStack(alignment: .leading, spacing: 12) {
            Text("Reset Settings to Defaults").font(.headline)
            if changes.isEmpty {
                Text("Every setting is at its default.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 120)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(SettingArea.allCases) { area in
                            group(area, changes.filter { $0.area == area })
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(minHeight: 120, maxHeight: 380)
            }
            Text("Frequency, mode, volume, antenna input, sample rate, bias-T, markers, profiles, the save folder and saved files are never changed here. The system log keeps the old values.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Reset All") {
                    controller.resetToDefaults(changes)
                    dismiss()
                }
                .disabled(changes.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 480)
    }

    @ViewBuilder
    private func group(_ area: SettingArea, _ changes: [ChangedSetting]) -> some View {
        if !changes.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(area.title).font(.subheadline.bold())
                    Spacer()
                    Button("Reset Group") { controller.resetToDefaults(changes) }
                        .controlSize(.small)
                }
                ForEach(changes) { change in
                    row(change)
                }
            }
        }
    }

    private func row(_ change: ChangedSetting) -> some View {
        HStack(spacing: 6) {
            Text(change.name)
            Spacer(minLength: 12)
            Text(change.current).monospacedDigit()
            Image(systemName: "arrow.right").font(.caption).foregroundStyle(.secondary)
            Text(change.standard).monospacedDigit().foregroundStyle(.secondary)
            Button { controller.resetToDefaults([change]) } label: { Image(systemName: "arrow.counterclockwise") }
                .buttonStyle(.borderless)
                .accessibilityLabel("Reset \(change.name) to \(change.standard)")
                .help("Reset only this one.")
        }
        .lineLimit(1)
    }
}
#endif

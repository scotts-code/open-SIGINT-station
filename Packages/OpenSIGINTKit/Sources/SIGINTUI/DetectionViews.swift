// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(MetalKit) && canImport(SwiftUI)
import SIGINTCore
import SIGINTDisplay
import SwiftUI

// MARK: Menu items

/// The Detection menu's items: the master switch, each detector and the
/// marks. The menu bar's Detection menu and the Events header's menu share
/// them, so they always agree.
public struct DetectionMenuItems: View {
    let controller: StationController

    public init(controller: StationController) { self.controller = controller }

    public var body: some View {
        Toggle("Detect Events Automatically", isOn: binding(\.detectionEnabled))
            .keyboardShortcut("d", modifiers: [.command, .shift])
        Toggle("Broadband Impulses", isOn: binding(\.detectImpulses))
            .disabled(!controller.historySettings.detectionEnabled)
        Toggle("New Carriers", isOn: binding(\.detectCarriers))
            .disabled(!controller.historySettings.detectionEnabled)
        Divider()
        Toggle("Show Event Marks on Waterfall", isOn: binding(\.showEventMarks))
            .keyboardShortcut("e", modifiers: [.command, .shift])
        Toggle("Show Event Ticks on History Bar", isOn: binding(\.showHistoryTicks))
        Toggle("Show Recording Annotations on Waterfall", isOn: binding(\.showRecordingAnnotations))
    }

    private func binding(_ path: WritableKeyPath<HistorySettings, Bool>) -> Binding<Bool> {
        let controller = controller
        return Binding(
            get: { controller.historySettings[keyPath: path] },
            set: { controller.historySettings[keyPath: path] = $0 }
        )
    }
}

/// Adds the Detection menu to the menu bar.
public struct DetectionCommands: Commands {
    let controller: StationController

    public init(controller: StationController) { self.controller = controller }

    public var body: some Commands {
        CommandMenu("Detection") {
            DetectionMenuItems(controller: controller)
        }
    }
}

// MARK: Settings

/// Detection settings: what to look for and how sensitive each detector is.
/// Opened from the gear on the Events header.
struct DetectionSettingsView: View {
    @Bindable var controller: StationController

    var body: some View {
        let on = controller.historySettings.detectionEnabled
        VStack(alignment: .leading, spacing: 10) {
            Toggle("Detect events automatically", isOn: $controller.historySettings.detectionEnabled)
                .font(.headline)
                .help("Off: no events are detected and the detector uses no processing time. Marks already made stay.")
            Group {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Broadband impulses", isOn: $controller.historySettings.detectImpulses)
                        .help("The whole noise floor jumps for a moment: lightning, an electric fence, a switch or motor nearby.")
                    NumberSlider(title: "Rise above baseline", value: impulseThreshold, range: 1 ... 20, step: 0.5, unit: "dB", decimals: 1, help: "Lower catches smaller impulses but marks more noise; higher marks only strong ones.")
                        .disabled(!controller.historySettings.detectImpulses)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("New carriers", isOn: $controller.historySettings.detectCarriers)
                        .help("A signal appears where the band had been quiet. Signals present from the start are not marked.")
                    NumberSlider(title: "Above background", value: carrierThreshold, range: 3 ... 40, step: 1, unit: "dB", decimals: 0, help: "Lower catches weak signals but marks fading; higher marks only clear ones.")
                    NumberSlider(title: "Lasting at least", value: $controller.historySettings.carrierSeconds,
                                 range: 0.2 ... 10, step: 0.1, unit: "s", decimals: 1,
                                 help: "Shorter catches brief bursts; longer ignores them and marks only steady signals.")
                    NumberSlider(title: "Narrowest", value: carrierWidthKHz, range: 0 ... 100, step: 0.5, unit: "kHz", decimals: 1, help: "Ignores carriers narrower than this, for example narrow birdies. 0 marks any width.")
                }
                .disabled(!controller.historySettings.detectCarriers)
                Text("Sweeps are not detected automatically yet: Shift-drag a box over one and use Track Sweep.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .disabled(!on)
            Divider()
            Toggle("Show event marks on the waterfall", isOn: $controller.historySettings.showEventMarks)
            Toggle("Show event ticks on the history bar", isOn: $controller.historySettings.showHistoryTicks)
            Divider()
            AutoSaveRows(controller: controller)
            AreaResetButton(controller: controller, area: .detection, title: "Reset to Defaults")
        }
        .padding(14)
        .frame(width: 340)
    }

    private var impulseThreshold: Binding<Double> {
        Binding(get: { Double(controller.historySettings.impulseThresholdDB) },
                set: { controller.historySettings.impulseThresholdDB = Float($0) })
    }

    private var carrierThreshold: Binding<Double> {
        Binding(get: { Double(controller.historySettings.carrierThresholdDB) },
                set: { controller.historySettings.carrierThresholdDB = Float($0) })
    }

    private var carrierWidthKHz: Binding<Double> {
        Binding(get: { controller.historySettings.carrierMinimumBandwidthHz / 1_000 },
                set: { controller.historySettings.carrierMinimumBandwidthHz = $0 * 1_000 })
    }
}

#endif

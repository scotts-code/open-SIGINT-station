// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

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
                    ThresholdRow(title: "Rise above baseline", unit: "dB", value: impulseThreshold, range: 1 ... 20, step: 0.5,
                                 help: "Lower catches smaller impulses but marks more noise; higher marks only strong ones.")
                        .disabled(!controller.historySettings.detectImpulses)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("New carriers", isOn: $controller.historySettings.detectCarriers)
                        .help("A signal appears where the band had been quiet. Signals present from the start are not marked.")
                    ThresholdRow(title: "Above background", unit: "dB", value: carrierThreshold, range: 3 ... 40, step: 1,
                                 help: "Lower catches weak signals but marks fading; higher marks only clear ones.")
                    ThresholdRow(title: "Lasting at least", unit: "s", value: $controller.historySettings.carrierSeconds,
                                 range: 0.2 ... 10, step: 0.1,
                                 help: "Shorter catches brief bursts; longer ignores them and marks only steady signals.")
                    ThresholdRow(title: "At least", unit: "kHz", value: carrierWidthKHz, range: 0 ... 100, step: 0.5,
                                 help: "Ignores carriers narrower than this, for example narrow birdies. 0 marks any width.")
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

/// A slider with an editable number beside it.
private struct ThresholdRow: View {
    let title: String
    let unit: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let help: String

    var body: some View {
        HStack(spacing: 6) {
            Text(title).font(.caption).frame(width: 110, alignment: .leading)
            Slider(value: $value, in: range, step: step)
            TextField(title, value: clamped, format: .number.precision(.fractionLength(0 ... 1)))
                .textFieldStyle(.roundedBorder)
                .frame(width: 52)
                .multilineTextAlignment(.trailing)
                .labelsHidden()
            Text(unit).font(.caption).foregroundStyle(.secondary).frame(width: 26, alignment: .leading)
        }
        .help(help)
    }

    private var clamped: Binding<Double> {
        let range = range
        return Binding(get: { value }, set: { value = min(max($0, range.lowerBound), range.upperBound) })
    }
}
#endif

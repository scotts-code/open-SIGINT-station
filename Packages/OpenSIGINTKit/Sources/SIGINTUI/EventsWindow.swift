// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(MetalKit) && canImport(SwiftUI)
import SIGINTCore
import SIGINTDisplay
import SwiftUI

extension SpectrumEvent {
    /// For sorting by kind.
    var kindName: String { kind.name }
}

/// Every event in a resizable, sortable table, for monitoring beside the
/// station window. Click a column header to sort; select a row to jump to
/// the event on the waterfall.
struct EventsWindow: View {
    static let windowID = "events"
    @Bindable var controller: StationController
    @State private var sortOrder = [KeyPathComparator(\SpectrumEvent.startTime, order: .reverse)]
    @State private var selection: SpectrumEvent.ID?

    var body: some View {
        let events = controller.shownEvents.sorted(using: sortOrder)
        VStack(spacing: 0) {
            HStack {
                Text("\(events.count) events").font(.headline)
                if !controller.historySettings.detectionEnabled {
                    Text("detection off").font(.caption).foregroundStyle(.orange)
                }
                Spacer()
                Toggle("Impulses", isOn: shownBinding(.impulse))
                Toggle("New carriers", isOn: shownBinding(.newCarrier))
            }
            .padding(8)
            Table(events, selection: $selection, sortOrder: $sortOrder) {
                TableColumn("Time", value: \.startTime) { event in
                    HStack(spacing: 4) {
                        Circle().fill(event.kind.color).frame(width: 7, height: 7)
                        Text(HistoryFormat.clock(event.startTime)).monospacedDigit()
                        if event.isOpen { Text("now").foregroundStyle(.orange) }
                    }
                }
                .width(min: 90, ideal: 110)
                TableColumn("Kind", value: \.kindName)
                    .width(min: 80, ideal: 120)
                TableColumn("Frequency", value: \.centerFrequency) { event in
                    Text(FrequencyFormatting.string(hertz: event.centerFrequency, decimals: 3)).monospacedDigit()
                }
                .width(min: 90, ideal: 110)
                TableColumn("Width", value: \.bandwidth) { event in
                    Text(FrequencyFormatting.string(hertz: event.bandwidth)).monospacedDigit()
                }
                .width(min: 70, ideal: 90)
                TableColumn("Above", value: \.peakExcessDB) { event in
                    Text(String(format: "%+.0f dB", event.peakExcessDB)).monospacedDigit()
                }
                .width(min: 55, ideal: 65)
                TableColumn("Duration", value: \.duration) { event in
                    Text(HistoryFormat.seconds(event.duration)).monospacedDigit()
                }
                .width(min: 60, ideal: 75)
                TableColumn("Data") { event in
                    Text(badge(controller.iqState(of: event)))
                        .foregroundStyle(controller.iqState(of: event) == .displayOnly ? Color.secondary : Color.green)
                }
                .width(min: 50, ideal: 60)
            }
            Text("Events older than the waterfall depth (\(controller.historySettings.depth.name)) are dropped with the history.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(6)
        }
        .navigationTitle("Events")
        .onChange(of: selection) {
            guard let id = selection, let event = controller.shownEvents.first(where: { $0.id == id }) else { return }
            controller.show(event)
        }
        .onChange(of: controller.selectedEventID) {
            if selection != controller.selectedEventID { selection = controller.selectedEventID }
        }
    }

    private func badge(_ state: IQCoverage.State) -> String {
        switch state {
        case .full: return "IQ"
        case .partial: return "part IQ"
        case .displayOnly: return "display"
        }
    }

    private func shownBinding(_ kind: SpectrumEventKind) -> Binding<Bool> {
        Binding(
            get: { controller.historySettings.shownKinds.contains(kind) },
            set: { on in
                if on { controller.historySettings.shownKinds.insert(kind) } else { controller.historySettings.shownKinds.remove(kind) }
            }
        )
    }
}
#endif

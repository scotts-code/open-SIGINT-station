// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(MetalKit) && canImport(SwiftUI)
import SIGINTCore
import SIGINTDisplay
import SIGINTSources
import SIGINTStation
import SwiftUI
#if os(macOS)
import AppKit
#endif

// MARK: Formatting

enum HistoryFormat {
    private static let clockFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    /// Local time of day of a history time (seconds since 2001-01-01).
    static func clock(_ time: Double) -> String {
        clockFormatter.string(from: Date(timeIntervalSinceReferenceDate: time))
    }

    /// "2 min 14 s ago", "8 s ago".
    static func ago(_ seconds: Double) -> String {
        let s = Int(max(seconds, 0).rounded())
        if s < 60 { return "\(s) s ago" }
        if s < 3_600 { return "\(s / 60) min \(s % 60) s ago" }
        return "\(s / 3_600) h \((s % 3_600) / 60) min ago"
    }

    static func seconds(_ value: Double) -> String {
        if value >= 60 { return String(format: "%.0f min", value / 60) }
        if value >= 10 { return String(format: "%.0f s", value) }
        if value >= 1 { return String(format: "%.1f s", value) }
        return String(format: "%.0f ms", value * 1_000)
    }

    /// Several lines for a popup: what the event is, when, where, how strong,
    /// and whether its raw signal is still held.
    static func describe(_ event: SpectrumEvent, iq: IQCoverage.State, clock: String) -> String {
        var lines: [String] = []
        switch event.kind {
        case .impulse:
            lines.append("Broadband impulse: the band's median level rose")
        case .newCarrier:
            lines.append("New carrier: a steady signal appeared")
        case .burstySignal:
            if event.bursts?.fillsSpan == true {
                lines.append("Bursts across the span: one signal wider than it, or noise, " + bursts(event))
                lines.append("A higher sample rate can show whether they have an edge")
            } else {
                lines.append("Bursty signal: one signal going on and off, " + bursts(event))
            }
        }
        lines.append("At \(clock), lasting \(seconds(event.duration))")
        lines.append(FrequencyFormatting.string(hertz: event.frequency.lowerBound, decimals: 3) + " to "
                     + FrequencyFormatting.string(hertz: event.frequency.upperBound, decimals: 3))
        lines.append(String(format: "+%.1f dB over the background, peak %.1f dBFS", event.peakExcessDB, event.peakLevelDB))
        switch iq {
        case .full: lines.append("Raw IQ held: shift-drag or click it in Events to inspect")
        case .partial: lines.append("Raw IQ held for part of it")
        case .displayOnly: lines.append("Display data only (raw IQ gone)")
        }
        return lines.joined(separator: "\n")
    }

    static func eventDetail(_ event: SpectrumEvent) -> String {
        let width = FrequencyFormatting.string(hertz: event.bandwidth)
        let excess = String(format: "+%.0f dB", event.peakExcessDB)
        switch event.kind {
        case .impulse:
            return "\(width) wide, \(seconds(event.duration)), \(excess)"
        case .newCarrier:
            return "\(FrequencyFormatting.string(hertz: event.centerFrequency, decimals: 3)), \(width), \(excess)"
        case .burstySignal:
            return "\(FrequencyFormatting.string(hertz: event.centerFrequency, decimals: 3)), \(width), \(bursts(event)), \(excess)"
        }
    }

    /// "14 bursts, on 35% of the time".
    static func bursts(_ event: SpectrumEvent) -> String {
        "\(event.bursts?.count ?? 0) bursts" + (event.onShare.map { String(format: ", on %.0f%% of the time", $0 * 100) } ?? "")
    }
}

extension SpectrumEventKind {
    /// Bright colors that stand out on any color map (drawn over a dark halo).
    var color: Color {
        switch self {
        case .impulse: return .orange
        case .newCarrier: return Color(red: 1, green: 0.3, blue: 1)
        case .burstySignal: return .yellow
        }
    }
}

// MARK: Sidebar: waterfall

/// The waterfall's look, how far back it reaches, and the intensity trace.
struct WaterfallSection: View {
    @Bindable var controller: StationController

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(SidebarSection.waterfall.title).font(.headline)
                Spacer()
                AreaResetButton(controller: controller, area: .waterfall)
            }
            liveRow
            lookRows
            depthRows
            // On a Mac these are in Settings > Display.
            #if !os(macOS)
            Toggle("History follows tuning", isOn: $controller.waterfall.historyFollowsTuning)
                .help("On: after a retune, older waterfall lines slide sideways to stay under their own frequencies, so a signal stays in one column. Off: the classic screen-fixed waterfall of hardware radios, where older lines stay where they were drawn and only lines since the last retune match the frequency scale.")
            Toggle("Tint bands and boxes on the waterfall", isOn: $controller.historySettings.tintOverlays)
                .help("Off: the analysis band, boxes and zones are outlines, so the waterfall colors inside them are unchanged.")
            #endif
            traceRows
        }
    }

    @ViewBuilder private var lookRows: some View {
        ColorSettingsRow(settings: .main(controller))
        NumberSlider(title: "Lines/s", value: $controller.waterfall.rowsPerSecond, range: 5 ... 60, step: 1,
                     help: "Waterfall lines per second. Faster shows short bursts in more detail but scrolls history off sooner.")
    }

    @ViewBuilder private var liveRow: some View {
        if let anchor = controller.historyAnchor, let clock = controller.clockText(ofLine: anchor) {
            HStack {
                Text("Paused at \(clock)")
                    .font(.caption)
                    .foregroundStyle(.orange)
                Spacer()
                Button("Live") { controller.goLive() }
            }
        } else {
            Text("Live. Scroll up over the waterfall to go back.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var depthRows: some View {
        let rate = controller.waterfall.rowsPerSecond
        let bytes = DisplayHistory.estimatedBytes(seconds: controller.historySettings.depth.seconds, linesPerSecond: rate)
        return VStack(alignment: .leading, spacing: 2) {
            Picker("Waterfall depth", selection: $controller.historySettings.depth) {
                ForEach(HistoryDepth.allCases) { depth in Text(depth.name).tag(depth) }
            }
            Text("About \(formattedBytes(bytes)) at \(Int(rate)) lines/s, display data only")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var traceRows: some View {
        VStack(alignment: .leading, spacing: 4) {
            Picker("Intensity trace", selection: $controller.historySettings.traceSide) {
                ForEach(TraceSide.allCases) { side in Text(side.name).tag(side) }
            }
            .help("A strip beside the waterfall with the level of each line. Click its header to choose what it shows and how much it is smoothed.")
            if controller.historySettings.traceSide != .off {
                if controller.historySettings.traceMetric == .occupancy {
                    Stepper(String(format: "Above baseline by %.1f dB", controller.historySettings.occupancyThresholdDB),
                            value: $controller.historySettings.occupancyThresholdDB, in: 0.5 ... 20, step: 0.5)
                }
                // Two lines kept whatever it says, so the controls below
                // don't move as the estimate comes and goes.
                Text(periodicityText).font(.caption).foregroundStyle(.secondary)
                    .lineLimit(2, reservesSpace: true)
            }
        }
    }

    private var periodicityText: String {
        guard let estimate = controller.periodicity, estimate.strength >= 0.15, estimate.cycles >= 3 else {
            return "No clear repetition in the lines on screen."
        }
        return String(format: "Repeats about every %@ (strength %.2f, %.0f cycles on screen).",
                      HistoryFormat.seconds(estimate.period), estimate.strength, estimate.cycles)
    }
}

// MARK: Sidebar: raw signal

/// How much raw I/Q is kept in memory, and the boxes that hold a copy.
struct RawBufferRows: View {
    @Bindable var controller: StationController

    var body: some View {
        iqRows
        Text("Shift-drag on the waterfall to select a time and frequency box.")
            .font(.caption).foregroundStyle(.secondary)
        selectionRow
    }

    /// Hidden boxes still take space, so it shows here too.
    @ViewBuilder private var selectionRow: some View {
        if !controller.selections.isEmpty {
            HStack {
                SelectionsMenu(controller: controller).fixedSize()
                let bytes = controller.heldSignalBytes
                Text("\(controller.selections.count) take \(StationController.megabytes(bytes.disk + bytes.memory))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var iqRows: some View {
        let rate = controller.captureRate
        let seconds = controller.historySettings.iqSeconds
        let perSample = controller.capture.storage.bytesPerSample
        let bytes = Int(seconds * rate) * perSample
        let reach = controller.iqReach
        return VStack(alignment: .leading, spacing: 2) {
            Picker("Raw I/Q buffer", selection: $controller.historySettings.iqSeconds) {
                ForEach(HistorySettings.iqChoices, id: \.self) { value in Text(HistoryFormat.seconds(value)).tag(value) }
            }
            if rate > 0 {
                Text("About \(formattedBytes(bytes)) at \(FrequencyFormatting.sampleRate(rate)) (\(formattedBytes(Int(Double(perSample) * rate))) per second)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if reach < seconds - 0.5 {
                    Text("Capped at \(HistoryFormat.seconds(reach)) to leave memory for the rest of this Mac.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
            #if os(macOS)
            HStack {
                Text("Kept while paused: " + pausedLimitText)
                Spacer()
                OpenSettingsButton(controller: controller, title: "Change…", tab: .files).controlSize(.small)
            }
            .help(Self.pausedHelp)
            #else
            Picker("Kept while paused", selection: $controller.historySettings.pausedLimitGB) {
                ForEach(HistorySettings.pausedChoices, id: \.self) { value in
                    Text(value > 0 ? "Up to " + HistorySettings.pausedLimitText(value) : "Off").tag(value)
                }
            }
            .help(Self.pausedHelp)
            #endif
            if let kept = controller.pausedSignalText {
                Text(kept).font(.caption).foregroundStyle(.secondary)
            }
            if let reason = controller.pausedShortfallText {
                Text(reason).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var pausedLimitText: String {
        let limit = controller.historySettings.pausedLimitGB
        return limit > 0 ? "up to " + HistorySettings.pausedLimitText(limit) : "off"
    }

    private static let pausedHelp = "While the waterfall is paused, its raw signal is kept past the raw I/Q buffer, so a box drawn later still works. "
        + "It goes to a temporary file, never more than this limit, and always leaves 10 GB of the drive free. Live frees it."
}

/// Saving the raw signal around each detected event, in the Detection
/// settings.
struct AutoSaveRows: View {
    @Bindable var controller: StationController

    var body: some View {
        autoSaveRows
    }

    private var autoSaveRows: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle("Auto-save I/Q around events", isOn: $controller.historySettings.autoSave)
            if controller.historySettings.autoSave {
                Stepper("Before: \(HistoryFormat.seconds(controller.historySettings.autoSaveBefore))",
                        value: $controller.historySettings.autoSaveBefore, in: 0.5 ... 10, step: 0.5)
                Stepper("After: \(HistoryFormat.seconds(controller.historySettings.autoSaveAfter))",
                        value: $controller.historySettings.autoSaveAfter, in: 0.5 ... 10, step: 0.5)
                Toggle("Impulses", isOn: kindBinding(.impulse, in: \.autoSaveKinds))
                Toggle("New carriers", isOn: kindBinding(.newCarrier, in: \.autoSaveKinds))
                Text(autoSaveNote).font(.caption).foregroundStyle(.secondary)
                    .lineLimit(3, reservesSpace: true)
            }
        }
    }

    private var autoSaveNote: String {
        let seconds = controller.historySettings.autoSaveBefore + controller.historySettings.autoSaveAfter
        let bytes = Int(seconds * controller.captureRate * 8)
        var text = "About \(formattedBytes(bytes)) per event, at most \(HistorySettings.maximumAutoSavesPerHour) an hour."
        if let url = controller.detections.lastEventSave {
            text += " Saved \(controller.detections.eventSaveCount), last: \(url.lastPathComponent)"
        }
        return text
    }

    private func kindBinding(_ kind: SpectrumEventKind,
                             in path: WritableKeyPath<HistorySettings, Set<SpectrumEventKind>>) -> Binding<Bool> {
        Binding(
            get: { controller.historySettings[keyPath: path].contains(kind) },
            set: { on in
                if on { controller.historySettings[keyPath: path].insert(kind) } else { controller.historySettings[keyPath: path].remove(kind) }
            }
        )
    }
}

// MARK: Sidebar: analysis

/// Background zones: signal-free segments the trace, impulse marks and
/// modulation spectrum can watch instead of the whole band.
struct BackgroundZoneRows: View {
    @Bindable var controller: StationController

    var body: some View {
        zoneRows
    }

    private var zoneRows: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle("Use background zones", isOn: $controller.historySettings.useBackgroundZones)
                .help("When on, the trace, impulse marks and modulation spectrum look only at the zones, so strong signals cannot mask a small broadband rise.")
            ForEach(controller.historySettings.backgroundZones, id: \.self) { zone in
                HStack {
                    Text(FrequencyFormatting.string(hertz: zone.lowerBound) + " – " + FrequencyFormatting.string(hertz: zone.upperBound))
                        .font(.caption)
                        .monospacedDigit()
                    Spacer()
                    Button {
                        controller.removeBackgroundZone(zone)
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Remove zone")
                }
            }
            // Two rows: the sidebar is too narrow for all the buttons on one,
            // and squeezed buttons cut their titles short.
            Button("Pick Quiet Zones") { controller.pickQuietZones() }
                .help("Finds the steadiest, lowest segments in the lines on screen, away from carriers and the band edges.")
                .controlSize(.small)
                .fixedSize()
            HStack {
                Button("Add Selection") { controller.addSelectionAsBackgroundZone() }
                    .disabled(controller.selection == nil)
                    .help("Shift-drag a box over a quiet stretch first.")
                Button("Add Markers") { controller.addMarkersAsBackgroundZone() }
                    .disabled(controller.markerRange == nil)
                    .help("Adds the band between the two markers in the readout.")
                if !controller.historySettings.backgroundZones.isEmpty {
                    Button("Clear") { controller.clearBackgroundZones() }
                }
            }
            .controlSize(.small)
            .fixedSize()
        }
    }
}

/// Opens the live inspector on the analysis band.
struct InspectBandButton: View {
    let controller: StationController
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Inspect Band Live") {
            openWindow(id: InspectorScene.windowID, value: controller.openLiveInspector())
        }
        .help("Opens a window with a zoomed live view of the analysis band (without one, of the active box or what is on screen), its modulation spectrum and measurements.")
    }
}

// MARK: Sidebar: events

/// The marked events, newest first, with buttons to step through them.
struct EventsSection: View {
    @Bindable var controller: StationController
    @State private var showingDetection = false
    @Environment(\.openWindow) private var openWindow
    @State private var showingInventory = false
    /// Rows shown in the sidebar; the rest are in the Detections window.
    static let sidebarRows = 6

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // The title stays where the folded section shows it, on a row of
            // its own so the buttons can't squeeze it.
            HStack {
                Text(SidebarSection.events.title).font(.headline)
                Text("(\(listCount))").foregroundStyle(.secondary)
                Spacer()
            }
            .lineLimit(1)
            Picker("List", selection: $controller.historySettings.eventListMode) {
                ForEach(EventListMode.allCases) { mode in Text(mode.name).tag(mode) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            if controller.historySettings.eventListMode == .events {
                eventsList
            } else {
                carriersList
            }
        }
    }

    /// How many the list below the title has.
    private var listCount: Int {
        if controller.historySettings.eventListMode == .events { return controller.shownEvents.count }
        let interference = controller.interference
        return interference.ungrouped(controller.sortedCarriers(by: controller.carrierSort)).count + interference.groupedCombs.count
    }

    private var carriersList: some View {
        // A comb's lines are one item, not a carrier each.
        let combs = controller.interference.groupedCombs
        let all = controller.interference.ungrouped(controller.sortedCarriers(by: controller.carrierSort))
        // Combs take rows too, so the list keeps its height.
        let shown = Array(all.prefix(max(Self.sidebarRows - combs.count, 0)))
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                if !controller.historySettings.inventoryEnabled {
                    Text("tracking off").font(.caption).foregroundStyle(.orange)
                }
                Spacer()
                Button { openWindow(id: EventsWindow.windowID) } label: { Image(systemName: "macwindow.on.rectangle") }
                    .help("Open the Detections window: carriers on now, events and the carrier log, in sortable tables")
                    .accessibilityLabel("Open Detections window")
                Button { showingInventory.toggle() } label: { Image(systemName: "gearshape") }
                    .help("Carrier tracking: sensitivity, on and off times, forgetting, and automatic saving")
                    .accessibilityLabel("Carrier settings")
                    .popover(isPresented: $showingInventory, arrowEdge: .trailing) {
                        InventorySettingsView(controller: controller)
                    }
            }
            Text("New, returning or changed; ⋯ to listen, save or analyze.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            // A row of its own, labelled, as in the events list: beside the
            // note it pushed the section wider than the sidebar, which hid
            // the gear above and the pop-up button's arrows.
            HStack {
                Text("Sort")
                Picker("Sort", selection: $controller.carrierSort) {
                    ForEach(CarrierSort.allCases) { sort in Text(sort.name).tag(sort) }
                }
                .labelsHidden()
                .fixedSize()
                .help("Order of the list")
                Spacer()
            }
            .font(.caption)
            // A steady height whatever the list holds: always room for
            // sidebarRows rows (each a fixed height), inside a light outline
            // so the empty part reads as the list, and the line under it
            // always there. Live updates then never move the controls.
            VStack(alignment: .leading, spacing: 0) {
                ForEach(combs) { CombRow(controller: controller, item: $0) }
                if all.isEmpty, combs.isEmpty {
                    Text(controller.historySettings.inventoryEnabled ? "No carriers above the floor." : "Carrier tracking is off.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(4)
                }
                ForEach(shown) { carrier in
                    CarrierRow(controller: controller, carrier: carrier)
                }
                ForEach(0 ..< max(Self.sidebarRows - combs.count - shown.count - (all.isEmpty && combs.isEmpty ? 1 : 0), 0), id: \.self) { _ in
                    ListRowPlaceholder()
                }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.secondary.opacity(0.25)))
            Button(all.count > shown.count ? "\(all.count - shown.count) more in the Detections window…" : "All carriers in the Detections window…") {
                openWindow(id: EventsWindow.windowID)
            }
            .buttonStyle(.borderless)
            .font(.caption)
        }
    }

    private var eventsList: some View {
        let all = controller.historySettings.eventSort.sorted(controller.shownEvents)
        let events = Array(all.prefix(Self.sidebarRows))
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                if !controller.historySettings.detectionEnabled {
                    Text("detection off").font(.caption).foregroundStyle(.orange)
                }
                Spacer()
                Button { openWindow(id: EventsWindow.windowID) } label: { Image(systemName: "macwindow.on.rectangle") }
                    .help("Open the Detections window: every event in a sortable table, for monitoring")
                    .accessibilityLabel("Open Detections window")
                Button { showingDetection.toggle() } label: { Image(systemName: "gearshape") }
                    .help("Detection: what to look for, how sensitive, and where marks are shown")
                    .accessibilityLabel("Detection settings")
                    .popover(isPresented: $showingDetection, arrowEdge: .trailing) {
                        DetectionSettingsView(controller: controller)
                    }
                // The list is newest first, so up is newer and down is older.
                Button { controller.stepEvent(forward: true) } label: { Image(systemName: "chevron.up") }
                    .help("Newer event (up the list)")
                    .accessibilityLabel("Newer event")
                Button { controller.stepEvent(forward: false) } label: { Image(systemName: "chevron.down") }
                    .help("Older event (down the list)")
                    .accessibilityLabel("Older event")
            }
            // The checkboxes keep their titles on one line (a wrapped title
            // puts its box out of line with the others), so the sort menu
            // gets a row of its own.
            HStack {
                Toggle("Impulses, bursty signals", isOn: shownBinding(.impulse))
                    .fixedSize()
                Toggle("New carriers", isOn: shownBinding(.newCarrier))
                    .fixedSize()
                Spacer()
            }
            .font(.caption)
            HStack {
                Text("Sort")
                Picker("Sort", selection: $controller.historySettings.eventSort) {
                    ForEach(EventSort.allCases) { sort in Text(sort.name).tag(sort) }
                }
                .labelsHidden()
                .fixedSize()
                .help("Order of the list")
                Spacer()
                Button("Clear") { controller.clearEvents() }
                    .controlSize(.small)
                    .fixedSize()
                    .disabled(all.isEmpty)
                    .accessibilityLabel("Clear events list")
                    .help("Empties this list and takes its marks off the waterfall. Recordings and saved files are not deleted. Undo (⌘Z) brings the events back.")
            }
            .font(.caption)
            // Two lines kept, said or not, so nothing below moves.
            Text(controller.repetition(of: .impulse).map(repetitionText) ?? "No repeating impulses yet.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2, reservesSpace: true)
            Text("Events older than the waterfall depth (\(controller.historySettings.depth.name)) are dropped with the history.")
                .font(.caption2)
                .foregroundStyle(.secondary)
            // Steady height, as in the carriers list.
            VStack(alignment: .leading, spacing: 0) {
                if events.isEmpty {
                    Text("Nothing marked yet.").font(.caption).foregroundStyle(.secondary).padding(4)
                }
                ForEach(events) { event in
                    EventRow(event: event, clock: controller.clockText(startOf: event), selected: event.id == controller.selectedEventID,
                             iq: controller.iqState(of: event)) {
                        controller.show(event)
                    }
                    .contextMenu {
                        if event.isOneSignal { SaveSignalAsMemoryButton(controller: controller, signal: event.frequency) }
                    }
                }
                ForEach(0 ..< max(Self.sidebarRows - events.count - (events.isEmpty ? 1 : 0), 0), id: \.self) { _ in
                    ListRowPlaceholder()
                }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.secondary.opacity(0.25)))
            Button(all.count > events.count ? "\(all.count - events.count) more in the Detections window…" : "All events in the Detections window…") {
                openWindow(id: EventsWindow.windowID)
            }
            .buttonStyle(.borderless)
            .font(.caption)
        }
    }

    private func repetitionText(_ summary: RepetitionSummary) -> String {
        String(format: "Impulses: %d, every %@ (spread %@), %@ to %@ long.", summary.count,
               HistoryFormat.seconds(summary.medianInterval), HistoryFormat.seconds(summary.spread),
               HistoryFormat.seconds(summary.shortestDuration), HistoryFormat.seconds(summary.longestDuration))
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

/// An empty slot the height of an event or carrier row (a caption line,
/// two caption2 lines, the rows' padding), so a short list keeps its height.
struct ListRowPlaceholder: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(" ").font(.caption)
            Text(" ").font(.caption2).lineLimit(2, reservesSpace: true)
        }
        .padding(4)
        .hidden()
        .accessibilityHidden(true)
    }
}

private struct EventRow: View {
    let event: SpectrumEvent
    /// When it began.
    let clock: String
    let selected: Bool
    let iq: IQCoverage.State
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 6) {
                Circle().fill(event.kind.color).frame(width: 8, height: 8).padding(.top, 4)
                VStack(alignment: .leading, spacing: 1) {
                    HStack {
                        Text(clock).monospacedDigit()
                        Text(event.name)
                        if event.isOpen { Text("now").foregroundStyle(.orange) }
                    }
                    .font(.caption)
                    Text(HistoryFormat.eventDetail(event)).font(.caption2).foregroundStyle(.secondary)
                        .lineLimit(2, reservesSpace: true)
                }
                Spacer(minLength: 4)
                Text(badge).font(.caption2).foregroundStyle(iq == .displayOnly ? Color.secondary : Color.green)
            }
            .padding(4)
            .background(selected ? Color.accentColor.opacity(0.15) : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var badge: String {
        switch iq {
        case .full: return "IQ"
        case .partial: return "part IQ"
        case .displayOnly: return "display"
        }
    }
}

// MARK: Beside the waterfall

/// The intensity trace, drawn row by row beside the waterfall.
struct IntensityTraceStrip: View {
    let controller: StationController
    static let width: CGFloat = 70

    var body: some View {
        // Redrawn with the waterfall from the per-line values, so it scrolls
        // with it line by line instead of in jumps.
        FollowsWaterfall(redraw: controller.waterfallRedraw) { redraw in
            Canvas { context, size in
                let _ = redraw.count
                draw(context, size: size)
            }
        }
        .overlay(alignment: .topLeading) { metricMenu }
        .frame(width: Self.width)
        .background(Color(white: 0.07))
    }

    /// The header: click to change what the trace shows.
    private var metricMenu: some View {
        Menu {
            Picker("Shows", selection: Binding(get: { controller.historySettings.traceMetric },
                                               set: { controller.historySettings.traceMetric = $0 })) {
                ForEach(IntensityMetric.allCases) { metric in Text(metric.name).tag(metric) }
            }
            .pickerStyle(.inline)
            Picker("Smoothing", selection: Binding(get: { controller.historySettings.traceSmoothing },
                                                   set: { controller.historySettings.traceSmoothing = $0 })) {
                Text("Off").tag(1)
                ForEach([3, 5, 9, 15], id: \.self) { n in Text("\(n) lines").tag(n) }
            }
            Picker("Side", selection: Binding(get: { controller.historySettings.traceSide },
                                              set: { controller.historySettings.traceSide = $0 })) {
                ForEach(TraceSide.allCases) { side in Text(side.name).tag(side) }
            }
            Toggle("Background zones only", isOn: Binding(get: { controller.historySettings.useBackgroundZones },
                                                          set: { controller.historySettings.useBackgroundZones = $0 }))
                .disabled(controller.historySettings.backgroundZones.isEmpty)
        } label: {
            HStack(spacing: 2) {
                Text(Self.header(controller.historySettings.traceMetric))
                Image(systemName: "chevron.down").font(.system(size: 7, weight: .bold))
            }
            .font(.caption2)
            .foregroundStyle(Color.white.opacity(0.85))
        }
        // The borderless style draws its label in the system's text color,
        // black on this dark strip in light appearance; a plain button keeps
        // the label's own.
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .padding(.leading, 4)
        .padding(.top, 3)
        .help("What the trace shows, its smoothing and side. Now it looks at " + controller.chosenBandName
            + ". An analysis band comes first, then the active box, then everything on screen.")
    }

    static func header(_ metric: IntensityMetric) -> String {
        switch metric {
        case .median: return "Median"
        case .occupancy: return "Occupancy"
        case .totalPower: return "Total"
        }
    }

    private func draw(_ context: GraphicsContext, size: CGSize) {
        let split = CGFloat(controller.barGeometry(height: Double(size.height)).waterfallTop)
        let metric = controller.historySettings.traceMetric
        guard let top = controller.topEdgeLine else { return }
        let scale = controller.timeScale
        let rows = scale.shownRows(of: controller.history.capacity)
        // Up to 16 of a row's lines, its newest among them.
        let between = max(scale.linesPerRow / 16, 1)
        let ring = controller.traceRing
        // Values top (newest) down, with their segments.
        var values = [Float](repeating: .nan, count: rows)
        var segments = [Int](repeating: Int.min, count: rows)
        for i in 0 ..< rows {
            var sum: Float = 0, count: Float = 0
            for number in stride(from: top - i * scale.linesPerRow, to: top - (i + 1) * scale.linesPerRow, by: -between) {
                guard let entry = ring.value(line: number), count == 0 || entry.segment == segments[i] else { continue }
                sum += entry.value
                count += 1
                segments[i] = entry.segment
            }
            if count > 0 { values[i] = sum / count }
        }
        // Each settings segment against its own median.
        var baselines: [Int: Float] = [:]
        if metric != .occupancy {
            var bySegment: [Int: [Float]] = [:]
            for i in 0 ..< rows where values[i].isFinite { bySegment[segments[i], default: []].append(values[i]) }
            for (segment, list) in bySegment {
                let sorted = list.sorted()
                baselines[segment] = sorted[sorted.count / 2]
            }
        }
        var rises = [Float](repeating: .nan, count: rows)
        for i in 0 ..< rows where values[i].isFinite { rises[i] = values[i] - (baselines[segments[i]] ?? 0) }
        rises = Self.smoothed(rises, segments: segments, lines: controller.historySettings.traceSmoothing)
        let finite = rises.filter { $0.isFinite }
        guard let lowest = finite.min(), let highest = finite.max() else { return }
        let range = max(highest - lowest, metric == .occupancy ? 5 : 1)
        let topText = String(format: "%+.1f %@", lowest + range, metric.unit)
        context.draw(Text(topText).font(.caption2.monospacedDigit()).foregroundColor(.white.opacity(0.6)),
                     at: CGPoint(x: 4, y: split - 4), anchor: .bottomLeading)
        let height = size.height - split
        let rowHeight = height / CGFloat(rows)
        var path = Path()
        var started = false
        for i in 0 ..< rows {
            guard rises[i].isFinite else { started = false; continue }
            if i > 0 && segments[i] != segments[i - 1] { started = false }
            let x = 4 + CGFloat((rises[i] - lowest) / range) * (size.width - 8)
            let y = split + (CGFloat(i) + 0.5) * rowHeight
            if started { path.addLine(to: CGPoint(x: x, y: y)) } else { path.move(to: CGPoint(x: x, y: y)); started = true }
        }
        context.stroke(path, with: .color(Color(red: 1, green: 0.8, blue: 0.3)), lineWidth: 1)
        // Settings changes.
        for i in 1 ..< rows where segments[i] != segments[i - 1] && segments[i] != Int.min && segments[i - 1] != Int.min {
            var mark = Path()
            let y = split + CGFloat(i) * rowHeight
            mark.move(to: CGPoint(x: 0, y: y))
            mark.addLine(to: CGPoint(x: size.width, y: y))
            context.stroke(mark, with: .color(Color.white.opacity(0.7)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
        }
    }

    /// Moving average over `lines` lines, not across a settings change.
    static func smoothed(_ values: [Float], segments: [Int], lines: Int) -> [Float] {
        guard lines > 1 else { return values }
        let half = lines / 2
        var out = values
        for i in values.indices where values[i].isFinite {
            var sum: Float = 0
            var count: Float = 0
            for j in max(0, i - half) ... min(values.count - 1, i + half) where values[j].isFinite && segments[j] == segments[i] {
                sum += values[j]
                count += 1
            }
            out[i] = sum / count
        }
        return out
    }
}

/// The whole history as a thin bar: where the view is, and where events are.
/// Drag or click to move through time.
struct HistoryBar: View {
    let controller: StationController
    static let width: CGFloat = 22
    /// Dragging the handle this close to the top goes back to live.
    static let snapPoints: CGFloat = 10
    @State private var hovering = false
    @State private var dragging = false
    @State private var pendingTick: SpectrumEvent?

    /// The event whose tick is within 4 points of a height on the bar.
    private func tick(at y: CGFloat, split: CGFloat, height: CGFloat) -> SpectrumEvent? {
        let history = controller.displayHistory
        guard let oldest = history.oldestNumber, let newest = history.newestNumber, newest > oldest else { return nil }
        let span = CGFloat(newest - oldest)
        var best: SpectrumEvent?
        var bestDistance: CGFloat = 4
        for event in controller.barEvents {
            let tickY = split + CGFloat(newest - event.lastLine) / span * height
            let distance = abs(tickY - y)
            if distance <= bestDistance {
                bestDistance = distance
                best = event
            }
        }
        return best
    }

    /// The settings-change line within 4 points of a height on the bar.
    private func changeLine(at y: CGFloat, split: CGFloat, height: CGFloat) -> Int? {
        let history = controller.displayHistory
        guard let oldest = history.oldestNumber, let newest = history.newestNumber, newest > oldest else { return nil }
        let span = CGFloat(newest - oldest)
        var best: Int?
        var bestDistance: CGFloat = 4
        for line in controller.settingsChanges where line >= oldest {
            let distance = abs(split + CGFloat(newest - line) / span * height - y)
            if distance <= bestDistance {
                bestDistance = distance
                best = line
            }
        }
        return best
    }

    var body: some View {
        GeometryReader { geometry in
            let split = CGFloat(controller.barGeometry(height: Double(geometry.size.height)).waterfallTop)
            let height = max(geometry.size.height - split, 1)
            ZStack(alignment: .topLeading) {
                Canvas { context, size in draw(context, size: size, split: split) }
                // The whole column takes the drag, the part beside the
                // spectrum too, so the handle can always be pulled to the top.
                Color.clear
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            // A click on an event tick jumps to it; anything
                            // else moves the view.
                            if !dragging, let event = tick(at: value.startLocation.y, split: split, height: height) {
                                if abs(value.translation.height) < 3 {
                                    pendingTick = event
                                    return
                                }
                            }
                            pendingTick = nil
                            dragging = true
                            move(toY: value.location.y - split, height: height)
                        }
                        .onEnded { _ in
                            if let event = pendingTick { controller.show(event) }
                            pendingTick = nil
                            dragging = false
                        })
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let point):
                            hovering = true
                            let fraction = Double((point.y - split) / height)
                            if let event = tick(at: point.y, split: split, height: height) {
                                controller.barHoverEvent = (event.id, fraction)
                                controller.barHoverChange = nil
                            } else {
                                controller.barHoverEvent = nil
                                let change = changeLine(at: point.y, split: split, height: height)
                                if controller.barHoverChange?.line != change {
                                    controller.barHoverChange = change.map { ($0, fraction) }
                                }
                            }
                        case .ended:
                            hovering = false
                            controller.barHoverEvent = nil
                            controller.barHoverChange = nil
                        }
                    }
                if !controller.isFollowingLive {
                    Button {
                        controller.goLive()
                    } label: {
                        Image(systemName: "arrow.up.to.line")
                            .font(.system(size: 11, weight: .bold))
                            .frame(width: Self.width - 2, height: 20)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.white)
                    .background(RoundedRectangle(cornerRadius: 3).fill(Color.accentColor))
                    .position(x: Self.width / 2, y: max(split - 14, 12))
                    .help("Back to live")
                }
            }
        }
        .frame(width: Self.width)
        .background(Color(white: 0.16))
        .help("Whole history: green where raw IQ is still held, near black for display data only (no raw IQ). Orange ticks are impulses, magenta ticks new carriers, white lines settings changes (a retune, or a new FFT size, rate or gain): hover one to see when and what. Click a tick to jump to it. Drag the handle to move back in time; drag it to the top to go live.")
    }

    private func move(toY y: CGFloat, height: CGFloat) {
        let history = controller.displayHistory
        guard let oldest = history.oldestNumber, let newest = history.newestNumber else { return }
        if y <= Self.snapPoints {
            controller.goLive()
            return
        }
        let f = min(max(Double(y / height), 0), 1)
        // Newest at the top, oldest at the bottom; the grabbed point becomes
        // the middle of the view.
        let line = newest - Int(f * Double(newest - oldest))
        controller.showHistory(topLine: line + controller.linesOnScreen / 2)
    }

    private func draw(_ context: GraphicsContext, size: CGSize, split: CGFloat) {
        let history = controller.displayHistory
        let height = size.height - split
        // Track.
        let track = CGRect(x: 2, y: split, width: size.width - 4, height: height)
        context.fill(Path(roundedRect: track, cornerRadius: 3), with: .color(Color(white: 0.24)))
        guard let oldest = history.oldestNumber, let newest = history.newestNumber, newest > oldest,
              let top = controller.topLineNumber else { return }
        let span = CGFloat(newest - oldest)
        func y(_ line: Int) -> CGFloat { split + CGFloat(newest - line) / span * height }
        // Two zones over the whole history: green where the raw IQ still
        // reaches, near black below (display data only), so the difference
        // is plain at a glance.
        let iqEnd = controller.oldestLineWithIQ().map { min(max(y($0), split), size.height) } ?? split
        if iqEnd < size.height {
            context.fill(Path(roundedRect: CGRect(x: 2, y: iqEnd, width: size.width - 4, height: size.height - iqEnd), cornerRadius: 3),
                         with: .color(Color(white: 0.07)))
        }
        context.fill(Path(roundedRect: CGRect(x: 2, y: split, width: size.width - 4, height: iqEnd - split), cornerRadius: 3),
                     with: .color(Color.green.opacity(0.35)))
        if iqEnd < size.height - 1 {
            var edge = Path()
            edge.move(to: CGPoint(x: 0, y: iqEnd))
            edge.addLine(to: CGPoint(x: size.width, y: iqEnd))
            context.stroke(edge, with: .color(Color.green), lineWidth: 2)
        }
        for event in controller.barEvents {
            let mark = Path(CGRect(x: 3, y: y(event.lastLine) - 1, width: size.width - 6, height: 2))
            context.fill(mark, with: .color(event.kind.color.opacity(event.id == controller.selectedEventID ? 1 : 0.7)))
        }
        for line in controller.settingsChanges where line >= oldest {
            let mark = Path(CGRect(x: 2, y: y(line), width: size.width - 4, height: 1))
            context.fill(mark, with: .color(Color.white.opacity(0.6)))
        }
        // Handle: what the waterfall shows, at least 14 points tall.
        let bottom = top - controller.linesOnScreen
        // Kept on the track: before the history fills the screen, the
        // screen's oldest line lies below the track's end.
        let place = HistoryBarHandle.frame(topY: Double(y(top)), bottomY: Double(y(bottom)),
                                           trackTop: Double(split), trackBottom: Double(size.height))
        let handle = CGRect(x: 1, y: CGFloat(place.top), width: size.width - 2, height: CGFloat(place.height))
        let active = hovering || dragging
        let fill = controller.isFollowingLive ? Color.green : Color.accentColor
        context.fill(Path(roundedRect: handle, cornerRadius: 3), with: .color(fill.opacity(active ? 0.85 : 0.6)))
        context.stroke(Path(roundedRect: handle, cornerRadius: 3), with: .color(.white), lineWidth: active ? 2 : 1)
        // Grip lines.
        let middle = handle.midY
        for dy in [-3.0, 0.0, 3.0] {
            var grip = Path()
            grip.move(to: CGPoint(x: handle.minX + 5, y: middle + CGFloat(dy)))
            grip.addLine(to: CGPoint(x: handle.maxX - 5, y: middle + CGFloat(dy)))
            context.stroke(grip, with: .color(Color.white.opacity(0.9)), lineWidth: 1)
        }
    }
}

// MARK: Scroll wheel (macOS)

#if os(macOS)
/// Catches vertical scrolling over its area (horizontal scrolling is left
/// for tuning) and reports it in points; positive scrolls back in time.
struct VerticalScrollCatcher: NSViewRepresentable {
    let onScroll: (_ points: CGFloat, _ precise: Bool) -> Void
    /// ⌥⌘-scroll: steps of time zoom (positive: more time on screen) and
    /// the pointer's height, 0 at the top.
    var onTimeZoom: (_ steps: Int, _ fraction: Double) -> Void = { _, _ in }

    func makeNSView(context: Context) -> CatcherView {
        let view = CatcherView()
        view.onScroll = onScroll
        view.onTimeZoom = onTimeZoom
        return view
    }

    func updateNSView(_ view: CatcherView, context: Context) {
        view.onScroll = onScroll
        view.onTimeZoom = onTimeZoom
    }

    final class CatcherView: NSView {
        var onScroll: ((CGFloat, Bool) -> Void)?
        var onTimeZoom: ((Int, Double) -> Void)?
        private var zoomTravel: CGFloat = 0
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                // Return a Bool out of the isolated part, not the event (not Sendable).
                let consumed = MainActor.assumeIsolated { () -> Bool in
                    guard let self, let window = self.window, event.window === window else { return false }
                    // ⌘-scroll zooms and ⌥ is for measurement; leave those to their handlers.
                    let held = event.modifierFlags.intersection([.command, .option])
                    let point = self.convert(event.locationInWindow, from: nil)
                    if held == [.command, .option], self.bounds.contains(point) {
                        self.zoomTime(event, at: point)
                        return true
                    }
                    guard held.isEmpty else { return false }
                    guard self.bounds.contains(point), abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX) else { return false }
                    // Swiping up (content moving up) shows older lines.
                    self.add(-event.scrollingDeltaY, precise: event.hasPreciseScrollingDeltas)
                    return true
                }
                return consumed ? nil : event
            }
        }

        /// One step for a wheel notch, or for 40 points on a trackpad.
        /// Scrolling up shows less time, as it zooms in with ⌘.
        private func zoomTime(_ event: NSEvent, at point: NSPoint) {
            if event.phase == .began { zoomTravel = 0 }
            var steps = 0
            if event.hasPreciseScrollingDeltas {
                zoomTravel -= event.scrollingDeltaY
                steps = Int((zoomTravel / 40).rounded(.towardZero))
                zoomTravel -= CGFloat(steps) * 40
            } else if event.scrollingDeltaY != 0 {
                steps = event.scrollingDeltaY > 0 ? -1 : 1
            }
            guard steps != 0 else { return }
            let down = isFlipped ? point.y : bounds.height - point.y
            onTimeZoom?(steps, Double(down / max(bounds.height, 1)))
        }

        private var pending: CGFloat = 0
        private var pendingPrecise = true
        private var scheduled = false

        /// Sums scroll events (a trackpad sends over a hundred a second) and
        /// reports them once a frame, so the view moves once per frame
        /// instead of the whole display being invalidated per event.
        private func add(_ points: CGFloat, precise: Bool) {
            if precise != pendingPrecise && pending != 0 { flush() }
            pending += points
            pendingPrecise = precise
            guard !scheduled else { return }
            scheduled = true
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(16))
                self?.flush()
            }
        }

        private func flush() {
            scheduled = false
            let amount = pending
            pending = 0
            if amount != 0 { onScroll?(amount, pendingPrecise) }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
#endif
#endif

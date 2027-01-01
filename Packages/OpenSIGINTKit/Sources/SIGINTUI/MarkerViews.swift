// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(SwiftUI)
import SIGINTCore
import SIGINTDisplay
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

// MARK: Marker chip

/// The readout of the two markers being compared, at the bottom left of the
/// spectrum. A click anywhere on it but the ⓧ opens the marker list. What
/// can be clicked is at the left end and the changing text to its right, so
/// nothing under the pointer, nor the open list, moves with the numbers.
struct MarkerChip: View {
    @Bindable var controller: StationController

    var body: some View {
        HStack(spacing: 8) {
            Button { controller.showingMarkerList.toggle() } label: {
                HStack(spacing: 5) {
                    // The markers' color, as an accent only: text in it is hard to read.
                    Image(systemName: "diamond.fill")
                        .font(.system(size: 7))
                        .foregroundStyle(.pink)
                    Label("\(controller.markers.count)", systemImage: "list.bullet")
                }
                .padding(.vertical, 3)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .fixedSize()
            .help("The marker list: rename, lock, delete, pick the reference.")
            .accessibilityLabel("Marker list, \(controller.markers.count) markers")
            .popover(isPresented: $controller.showingMarkerList, arrowEdge: .bottom) {
                // Stays open over other apps, and while markers are added
                // and dragged, until it is closed on purpose.
                MarkerList(controller: controller)
                    .interactiveDismissDisabled()
            }
            ClearMarkersMenu(controller: controller)
            Button { controller.showingMarkerList.toggle() } label: {
                MarkerChipText(controller: controller)
                    .padding(.vertical, 3)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Click for the marker list.")
        }
        .font(.caption.monospacedDigit())
        // Fixed colors, since the display is dark in light appearance too.
        .foregroundStyle(.white)
        .lineLimit(1)
        .padding(.horizontal, 8)
        .background(Color(white: 0.12), in: Capsule())
        .overlay(Capsule().stroke(Color.pink.opacity(0.8), lineWidth: 1))
        // With the last marker cleared, the list doesn't come back with the next.
        .onDisappear { controller.showingMarkerList = false }
    }
}

/// The chip's changing text, in a space as wide as the widest it can be for
/// these markers. Its own view, so a new reading redraws only this.
private struct MarkerChipText: View {
    let controller: StationController

    var body: some View {
        if let readout = controller.markerReadout {
            ZStack(alignment: .leading) {
                ForEach(Array(controller.markerReadoutForms.enumerated()), id: \.offset) { _, form in
                    Text(form).bold().hidden().accessibilityHidden(true)
                }
                Text(readout).bold()
            }
        } else if let only = controller.markers.first {
            Text(only.title)
        }
    }
}

/// The chip's ⓧ. Its own view, so that nothing rebuilds its menu while it is
/// open: a menu rebuilt under the pointer can't be clicked.
private struct ClearMarkersMenu: View {
    let controller: StationController

    var body: some View {
        Menu { ClearMarkerItems(controller: controller) } label: {
            Image(systemName: "xmark.circle.fill").foregroundStyle(.white, .pink)
        }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Clear the markers you are not measuring, or all of them.")
    }
}

// MARK: Marker list

/// Every marker: name (editable), frequency (editable), whether it is kept
/// between launches, and which one the readout measures from.
struct MarkerList: View {
    @Bindable var controller: StationController

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("Markers").font(.headline)
                Spacer()
                Button { controller.showingMarkerList = false } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .help("Close the list (Esc).")
                .accessibilityLabel("Close")
            }
            Text("⌥-click to add, drag a line to move it. Clear Others leaves the two you are measuring (Ⓡ and ◉), those with a kept bar, and locked ones. Use any marker in a frequency field with its \(Image(systemName: "mappin.and.ellipse")) button.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if controller.markers.isEmpty {
                Text("No markers.").foregroundStyle(.secondary)
            }
            ForEach(controller.markers) { marker in
                MarkerRow(controller: controller, marker: marker)
            }
            if let measurement = controller.pairMeasurement {
                Divider()
                MeasurementSummary(measurement: measurement)
            } else if let readout = controller.markerReadout {
                Divider()
                Text(readout).font(.callout.monospacedDigit()).bold()
            }
            if !controller.measurementBars.isEmpty {
                Divider()
                Text("Kept measurement bars").font(.subheadline.bold())
                ForEach(controller.measurementBars) { bar in
                    KeptBarRow(controller: controller, bar: bar)
                }
            }
            HStack {
                Toggle("Snap to peaks", isOn: Binding(get: { controller.displayChoices.snapMarkersToPeaks },
                                                      set: { controller.setSnapMarkersToPeaks($0) }))
                    .help("⌥-click puts the marker on the strongest signal within a few points.")
                Toggle("Show bar", isOn: Binding(get: { controller.displayChoices.showMarkerBar },
                                                 set: { controller.setShowsMarkerBar($0) }))
                    .help("Draw the measurement bar between the two markers in the readout. Kept bars always show.")
                Spacer()
                Button("Keep Bar") { controller.keepMeasurementBar() }
                    .disabled(!canKeep)
                    .help("Keep a measurement bar between these two markers while you place and compare others.")
            }
            #if os(macOS)
            .toggleStyle(.checkbox)
            #endif
            HStack {
                ClearMarkerItems(controller: controller, short: true)
                Spacer()
                if controller.markerRange != nil {
                    Menu("Use Pair") { MarkerPairActions(controller: controller) }
                        .fixedSize()
                }
            }
            // Last, so that nothing above moves as results come and go.
            if let pair = controller.markerPair, let movement = controller.movement(from: pair.reference, to: pair.other) {
                Divider()
                MovementSummary(reference: pair.reference.name, other: pair.other.name, movement: movement)
            }
            if let id = controller.signalCheck.markerID, let marker = controller.marker(id: id) {
                Divider()
                SignalCheckSummary(controller: controller, marker: marker)
            }
        }
        .padding(12)
        .frame(width: 440)
        // Plain text on an opaque background: the chip this opens from is
        // white on black, and the popover would take that over and let the
        // waterfall through. (`Color.primary`, since `.primary` means the
        // inherited white.)
        .foregroundStyle(Color.primary)
        // The chip's one-line limit would cut the help text short.
        .lineLimit(nil)
        .presentationBackground(.background)
    }

    private var canKeep: Bool {
        guard let pair = controller.markerPair else { return false }
        return !controller.hasMeasurementBar(pair.reference.id, pair.other.id)
    }
}

/// A measurement's lines: the deltas, then each marker's levels and the
/// band between them.
struct MeasurementSummary: View {
    let measurement: MarkerMeasurement

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(measurement.headline).bold()
            Text(measurement.detail(for: measurement.from))
            Text(measurement.detail(for: measurement.to))
            if let between = measurement.betweenDetail { Text(between) }
        }
        .font(.callout.monospacedDigit())
        .textSelection(.enabled)
        .help("Peak: the strongest bin. Average: the mean level across the signal's band (bins over the noise by 6 dB). Total: the power in the band between the markers. Averaged over the last second and refreshed twice a second.")
    }
}

private struct KeptBarRow: View {
    let controller: StationController
    let bar: MeasurementBar

    var body: some View {
        HStack(alignment: .top) {
            if let measurement = controller.measurement(from: bar.fromID, to: bar.toID) {
                MeasurementSummary(measurement: measurement)
            }
            Spacer()
            Button { copy() } label: { Image(systemName: "doc.on.doc") }
                .buttonStyle(.borderless)
                .help("Copy this measurement.")
            Button { controller.removeMeasurementBar(id: bar.id) } label: { Image(systemName: "xmark.circle") }
                .buttonStyle(.borderless)
                .help("Remove this bar (the markers stay).")
        }
    }

    private func copy() {
        guard let text = controller.measurement(from: bar.fromID, to: bar.toID)?.text else { return }
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
    }
}

private struct MarkerRow: View {
    let controller: StationController
    let marker: MeasureMarker
    @State private var name = ""
    @State private var megahertz: Double = 0

    var body: some View {
        HStack(spacing: 6) {
            Button { controller.setReferenceMarker(isReference ? nil : marker.id) } label: {
                Image(systemName: isReference ? "r.circle.fill" : "r.circle")
                    .foregroundStyle(isReference ? Color.pink : Color.secondary)
            }
            .buttonStyle(.borderless)
            .help(isReference ? "The readout measures from this marker. Click to go back to the one placed before."
                              : "Measure the readout from this marker.")
            Button { controller.selectMarker(marker.id) } label: {
                Image(systemName: isActive ? "smallcircle.filled.circle.fill" : "smallcircle.filled.circle")
                    .foregroundStyle(isActive ? Color.pink : Color.secondary)
            }
            .buttonStyle(.borderless)
            .help("Measure the readout to this marker.")
            TextField("Name", text: $name)
                .frame(width: 90)
                .disabled(marker.locked)
                .onSubmit { controller.renameMarker(id: marker.id, to: name) }
            TextField("MHz", value: $megahertz, format: .number.precision(.fractionLength(0 ... 6)))
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .frame(width: 110)
                .disabled(marker.locked)
                .onSubmit { controller.setMarkerFrequency(id: marker.id, to: megahertz * 1e6) }
            Text("MHz").foregroundStyle(.secondary)
            Toggle(isOn: Binding(get: { marker.locked }, set: { controller.setMarkerLocked(id: marker.id, $0) })) {
                Image(systemName: marker.locked ? "lock.fill" : "lock.open")
            }
            .toggleStyle(.button)
            .help(marker.locked ? "Locked: it can't be moved, changed or cleared. Click to unlock." : "Lock this marker, so it can't be moved, changed or cleared.")
            Menu {
                Button("Check Signal") { controller.signalCheck.check(marker: marker.id) }
                    .disabled(controller.receiver == nil)
                    .help(SignalCheckSummary.help)
                Divider()
                Button("Tune Here") { controller.tune(to: marker.frequency) }
                    .disabled(controller.receiver == nil)
                Button("Listen Here") { controller.listenSuggested(at: marker.frequency) }
                Button("Zoom In Here") { controller.zoomIn(at: marker.frequency) }
                Divider()
                Button("Delete", role: .destructive) { controller.removeMarker(id: marker.id) }
                    .disabled(marker.locked)
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
        .onAppear(perform: sync)
        .onChange(of: marker) { sync() }
    }

    private var isReference: Bool { controller.markerPair?.reference.id == marker.id }
    private var isActive: Bool { controller.markerPair?.other.id == marker.id }

    private func sync() {
        name = marker.name
        megahertz = marker.frequency / 1e6
    }
}

// MARK: Menus

/// Clearing markers: the ones not in use, or all of them, and taking that
/// back. `short` titles are for the buttons in the marker list.
struct ClearMarkerItems: View {
    let controller: StationController
    var short = false

    var body: some View {
        Button(short ? "Clear Others" : "Clear Other Markers") { controller.clearOtherMarkers() }
            .disabled(!controller.hasOtherMarkers)
            .help("Clears the markers you are not measuring. The two in the readout, those with a kept bar, and locked ones stay.")
        Button(allTitle) { controller.clearMarkers() }
            .disabled(!controller.markers.contains { !$0.locked })
            .help("Clears every marker that is not locked, including the ones you are measuring. Undo brings them back.")
        if controller.canRestoreMarkers {
            Button(short ? "Undo Clear" : "Undo Clear Markers") { controller.restoreClearedMarkers() }
                .help("Brings back the markers cleared last.")
        }
    }

    private var allTitle: String {
        let but = controller.markers.contains(where: \.locked) ? " but Locked" : ""
        return (short ? "Clear All" : "Clear All Markers") + but
    }
}

/// Marker commands for the display's context menu.
struct MarkerMenuItems: View {
    let controller: StationController

    var body: some View {
        if controller.markerRange != nil {
            Menu("Use Markers " + pairName) { MarkerPairActions(controller: controller) }
        }
        MeasurementBarMenuItems(controller: controller)
        Button("Marker List…") { controller.showingMarkerList = true }
        Menu("Clear Markers") { ClearMarkerItems(controller: controller) }
            .disabled(controller.markers.isEmpty && !controller.canRestoreMarkers)
    }

    private var pairName: String {
        guard let pair = controller.markerPair else { return "" }
        return pair.reference.name + "–" + pair.other.name
    }
}

/// Spectrum-analyzer style peak search for the active marker.
struct PeakSearchMenuItems: View {
    let controller: StationController
    /// Shows the keyboard shortcuts (the Analysis menu only, so the
    /// context menu doesn't claim them twice).
    var shortcuts = false

    var body: some View {
        Section("Peaks on Screen") { searches }
        #if !os(macOS)
        Toggle("Snap Markers to Peaks", isOn: Binding(get: { controller.displayChoices.snapMarkersToPeaks },
                                                      set: { controller.setSnapMarkersToPeaks($0) }))
        #endif
    }

    @ViewBuilder private var searches: some View {
        Button("Marker to Highest Peak on Screen") { controller.markerToHighestPeak() }
            .keyboardShortcut(shortcuts ? KeyboardShortcut("p", modifiers: [.command, .shift]) : nil)
            .help("Moves the active marker (or places one) on the strongest signal on screen: zoomed in, only the part you see is searched.")
        Button("Marker to Next Peak Left") { controller.markerToNextPeak(.left) }
            .keyboardShortcut(shortcuts ? KeyboardShortcut(.leftArrow, modifiers: [.command, .control]) : nil)
        Button("Marker to Next Peak Right") { controller.markerToNextPeak(.right) }
            .keyboardShortcut(shortcuts ? KeyboardShortcut(.rightArrow, modifiers: [.command, .control]) : nil)
        Button("Add Marker at Next Peak") { controller.addMarkerAtNextPeak() }
            .help("A new marker on the next peak, measured from the active one.")
        Button("Measure Two Strongest Peaks on Screen") { controller.measureTwoStrongestPeaks() }
            .help("Markers on the two strongest signals on screen, with a kept measurement bar between them.")
    }
}

/// Measurement bar commands.
struct MeasurementBarMenuItems: View {
    let controller: StationController

    var body: some View {
        Button("Keep Measurement Bar") { controller.keepMeasurementBar() }
            .disabled(!canKeep)
        Toggle("Show Measurement Bar", isOn: Binding(get: { controller.displayChoices.showMarkerBar },
                                                     set: { controller.setShowsMarkerBar($0) }))
        Button("Clear Measurement Bars") { controller.clearMeasurementBars() }
            .disabled(controller.measurementBars.isEmpty)
    }

    private var canKeep: Bool {
        guard let pair = controller.markerPair else { return false }
        return !controller.hasMeasurementBar(pair.reference.id, pair.other.id)
    }
}

/// What can be done with the band between the readout's two markers.
struct MarkerPairActions: View {
    let controller: StationController

    var body: some View {
        Button("Set Analysis Band") { controller.setAnalysisBandFromMarkers() }
        Button("Add as Background Zone") { controller.addMarkersAsBackgroundZone() }
        Button("Select on Screen") { controller.selectBetweenMarkers() }
            .help("Selects the lines on screen between the markers, ready to save, inspect or decode.")
        Button("Zoom to Markers") { controller.zoomToMarkers() }
    }
}

// MARK: Frequency fields

/// A small menu beside a frequency field that fills it from a marker. It
/// shows only when there are markers. `apply` gets the frequency in Hz.
///
/// It reads the station from the environment, so it works in every window
/// that has it (`.environment(controller)`), and is left out where there is
/// none.
public struct MarkerFrequencyMenu: View {
    @Environment(StationController.self) private var station: StationController?
    let apply: (Double) -> Void

    public init(apply: @escaping (Double) -> Void) {
        self.apply = apply
    }

    public var body: some View {
        if let station, !station.markers.isEmpty {
            Menu {
                Section("Use marker") {
                    ForEach(station.markers) { marker in
                        Button(marker.title) { apply(marker.frequency) }
                    }
                }
            } label: {
                Image(systemName: "mappin.and.ellipse")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("Set from a marker")
            .help("Set this frequency from a marker: opens a list of your markers.")
        }
    }
}

/// A small menu beside a pair of band-edge fields that fills both edges
/// from markers, or one edge at a time. `apply` gets lower and upper edges
/// in Hz (nil leaves that edge as it is).
public struct MarkerRangeMenu: View {
    @Environment(StationController.self) private var station: StationController?
    let apply: (Double?, Double?) -> Void

    public init(apply: @escaping (Double?, Double?) -> Void) {
        self.apply = apply
    }

    public var body: some View {
        if let station, !station.markers.isEmpty {
            Menu {
                if let pair = station.markerPair, let range = station.markerRange {
                    Button("Between \(pair.reference.name) and \(pair.other.name)  " + Self.describe(range)) {
                        apply(range.lowerBound, range.upperBound)
                    }
                }
                if station.markers.count > 2, let span = station.markerSpan {
                    Button("Lowest to highest marker  " + Self.describe(span)) {
                        apply(span.lowerBound, span.upperBound)
                    }
                }
                Menu("Lower Edge") {
                    ForEach(station.markers) { marker in
                        Button(marker.title) { apply(marker.frequency, nil) }
                    }
                }
                Menu("Upper Edge") {
                    ForEach(station.markers) { marker in
                        Button(marker.title) { apply(nil, marker.frequency) }
                    }
                }
            } label: {
                Image(systemName: "mappin.and.ellipse")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Set the band edges from markers.")
        }
    }

    static func describe(_ range: ClosedRange<Double>) -> String {
        FrequencyFormatting.string(hertz: range.lowerBound, decimals: 3) + " – "
            + FrequencyFormatting.string(hertz: range.upperBound, decimals: 3)
    }
}
#endif

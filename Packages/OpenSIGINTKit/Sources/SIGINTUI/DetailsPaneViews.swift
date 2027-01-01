// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(MetalKit) && canImport(SwiftUI)
import SIGINTCore
import SIGINTDisplay
import SwiftUI

// The details pane, at the right of the main window: what the active box
// holds and what can be done with it. What it shows is in
// StationController+Details.swift.

struct DetailsPane: View {
    let controller: StationController
    let width: CGFloat

    private static let margin: CGFloat = 12

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("Details").font(.headline)
                Spacer(minLength: 0)
                if controller.selectedCarrier == nil, let target = controller.detailsTarget {
                    OpenDetailsButton(controller: controller).disabled(!controller.hasRawSignal(target.region))
                }
            }
            .frame(height: 24)
            .padding(.horizontal, Self.margin)
            .padding(.vertical, 8)
            Divider()
            if let carrier = controller.selectedCarrier {
                ScrollView {
                    CarrierDetails(controller: controller, carrier: carrier)
                        .frame(width: width - 2 * Self.margin, alignment: .leading)
                        .padding(Self.margin)
                }
                .id("carrier \(carrier.id)")
            } else if let box = controller.activeSelection, !box.isHidden {
                ScrollView {
                    BoxDetails(controller: controller, selection: box, width: width - 2 * Self.margin)
                        .frame(width: width - 2 * Self.margin, alignment: .leading)
                        .padding(Self.margin)
                }
                // Each box starts at its top.
                .id(box.id)
            } else {
                empty
            }
        }
    }

    private var empty: some View {
        VStack(spacing: 6) {
            Text("Nothing selected").font(.headline)
            Text("⇧-drag a box on the waterfall, click a box's name there, or click a detection in the sidebar's Signals tab.")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

private struct OpenDetailsButton: View {
    let controller: StationController
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Open in New Window") {
            if let id = controller.openDetailsInWindow() { openWindow(id: InspectorScene.windowID, value: id) }
        }
        .controlSize(.small)
        .help("Opens this box in an inspector window (⌘I), with its plots, traces, bits and every measurement.")
    }
}

// MARK: A box

private struct BoxDetails: View {
    let controller: StationController
    let selection: WaterfallSelection
    let width: CGFloat

    var body: some View {
        let region = selection.region
        let hasIQ = controller.hasRawSignal(region)
        let inspector = controller.detailsInspector
        VStack(alignment: .leading, spacing: 14) {
            header(hasIQ: hasIQ)
            if let inspector { DetailsPicture(controller: controller, inspector: inspector) }
            if controller.detailsWait {
                Button("Show Close-Up") { controller.updateDetails(asked: true) }
                    .help("This box holds a lot of signal. Cutting it out takes a while and much memory, so it waits for you.")
            }
            DetailsGrid(facts: facts(of: region), signal: inspector?.detailsSignal)
            if let inspector { DetailsSignals(inspector: inspector) }
            if let track = controller.sweepTrack, track.region == region {
                Text(track.summary).font(.caption.monospacedDigit()).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let result = controller.decoders.boxResults[selection.id] {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Decoded from this box").font(.headline)
                    BoxResultView(controller: controller, selection: selection.id, result: result, width: width - 12)
                        // Its light text is made for a dark ground.
                        .environment(\.colorScheme, .dark)
                }
            }
            BoxDetailsButtons(controller: controller, selection: selection, inspector: inspector, hasIQ: hasIQ)
        }
    }

    /// Led by the detection it was made from, if it was.
    private func facts(of region: WaterfallRegion) -> [DetailsFact] {
        let detected = controller.detectedEvent(inBox: selection.id).map { event in
            DetailsFact(name: "Detected", value: event.name + ", " + HistoryFormat.eventDetail(event) + (event.isOpen ? ", on now" : ""))
        }
        return (detected.map { [$0] } ?? []) + controller.detailsFacts(of: region)
    }

    private func header(hasIQ: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                SelectionBadge(controller: controller, id: selection.id)
                Label(hasIQ ? "Raw signal kept" : "Picture only", systemImage: hasIQ ? "checkmark.circle" : "exclamationmark.triangle")
                    .lineLimit(1)
                Spacer(minLength: 0)
                Button { controller.hideSelection(id: selection.id) } label: { Image(systemName: "xmark") }
                    .accessibilityLabel("Hide \(selection.name)")
                    .help("Hides \(selection.name) and keeps its raw signal (Esc). Analysis > Selections shows it again or discards it.")
                    .keyboardShortcut(.cancelAction)
            }
            Text(controller.signalSummary(of: selection) + (hasIQ ? "" : " Track Sweep still works; a longer Raw I/Q buffer keeps the signal for full analysis."))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: A carrier

/// A carrier picked in the sidebar's list, followed while it is on.
private struct CarrierDetails: View {
    let controller: StationController
    let carrier: TrackedCarrier

    var body: some View {
        let info = controller.carrierInfo[carrier.id]
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Label("Carrier", systemImage: "waveform").font(.headline)
                Text(carrier.isOn ? "On now" : "Off").foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Button { controller.selectCarrier(nil) } label: { Image(systemName: "xmark") }
                    .accessibilityLabel("Deselect the carrier")
                    .help("Lets go of this carrier (Esc). It stays in the list.")
                    .keyboardShortcut(.cancelAction)
            }
            DetailsGrid(facts: facts(info), signal: nil)
            if let reason = info?.estimate?.reason {
                Text(reason).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if controller.interference.ownCarriers.contains(carrier.id) {
                Label("The receiver makes this one itself, so it is not on the air.", systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
            }
            buttons
            if let marker = controller.selectedCarrierCheck { SignalCheckSummary(controller: controller, marker: marker) }
        }
    }

    private func facts(_ info: CarrierInfo?) -> [DetailsFact] {
        var facts = [DetailsFact(name: "Center", value: FrequencyFormatting.string(hertz: carrier.centerFrequency, decimals: 4)),
                     DetailsFact(name: "Width", value: FrequencyFormatting.string(hertz: carrier.bandwidth)),
                     DetailsFact(name: "SNR", value: String(format: "%.0f dB", carrier.snrDB)),
                     DetailsFact(name: "Kind", value: CarrierFormat.modulation(info))]
        let rate = CarrierFormat.symbolRate(info), user = CarrierFormat.user(info)
        if !rate.isEmpty { facts.append(DetailsFact(name: "Rate", value: rate)) }
        if !user.isEmpty { facts.append(DetailsFact(name: "User", value: user)) }
        facts.append(DetailsFact(name: "First seen", value: HistoryFormat.clock(carrier.firstSeen)))
        facts.append(DetailsFact(name: "On for", value: HistoryFormat.seconds(carrier.duration)))
        facts.append(DetailsFact(name: "Status", value: CarrierFormat.status(carrier, slot: controller.carrierSlots[carrier.slotID])))
        return facts
    }

    private var buttons: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Button("Listen") { controller.listen(to: carrier) }
                    .help("Listens to it, with the mode and filter that suit it.")
                Button("Show Close-Up") { controller.showSelectedCarrierCloseUp() }
                    .help("Draws a box around it on the waterfall, over its last 20 seconds at most, and shows that here.")
            }
            HStack(spacing: 6) {
                SaveSignalAsMemoryButton(controller: controller, signal: carrier.frequency, estimate: controller.carrierInfo[carrier.id]?.estimate)
                Button("Add Marker") { controller.placeSpectrumMarker(frequency: carrier.centerFrequency) }
                    .help("Puts a marker on its center.")
            }
            HStack(spacing: 6) {
                Button("Check Signal") { controller.checkSelectedCarrier() }
                    .disabled(controller.receiver == nil || controller.signalCheck.isRunning || !carrier.isOn)
                    .help("Tells whether the receiver makes it itself. " + SignalCheckSummary.help + " Puts a marker on it if it has none.")
                Menu("More") {
                    Button("Save I/Q and Waterfall Picture") { controller.saveCarrierData(carrier) }
                        .disabled(controller.carrierInfo[carrier.id]?.saveRequested == true)
                }
                .fixedSize()
            }
        }
        .controlSize(.small)
    }
}

// MARK: Parts of a box

/// The box close up, with the measured signals marked. A click picks one.
private struct DetailsPicture: View {
    let controller: StationController
    let inspector: InspectorController
    @State private var cache = PictureCache()

    private static let height: CGFloat = 130

    var body: some View {
        let colors = inspector.look.colors(main: controller.waterfall.colorMap)
        let image = cache.image(number: inspector.pictureNumber, lines: inspector.shownLines, scale: inspector.colorScale, colors: colors)
        let band = inspector.pictureBand, time = inspector.pictureTime
        let signals = inspector.signals, picked = inspector.selectedSignalID
        VStack(spacing: 2) {
            GeometryReader { geometry in
                Canvas { context, size in
                    context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black))
                    guard let image else { return }
                    context.draw(Image(decorative: image, scale: 1).interpolation(.medium), in: CGRect(origin: .zero, size: size))
                    SignalMarks.drawWaterfall(context, size: size, signals: signals, band: band, time: time, highlighted: picked)
                }
                .contentShape(Rectangle())
                .gesture(SpatialTapGesture().onEnded { pick(at: $0.location, size: geometry.size, band: band, time: time) })
            }
            .frame(height: Self.height)
            .overlay {
                if image == nil {
                    Text(inspector.isWorking ? "Cutting the box out of the raw signal…" : inspector.notes.first ?? "")
                        .font(.caption)
                        .foregroundStyle(Color.white)
                        .padding(8)
                }
            }
            InspectorFrequencyAxis(band: band, center: nil).frame(height: InspectorFrequencyAxis.height)
        }
        .accessibilityElement()
        .accessibilityLabel("The box close up, newest at the top. The signals are listed below.")
        .help("The box close up, newest at the top. Click a signal to see its measurements below.")
    }

    private func pick(at point: CGPoint, size: CGSize, band: ClosedRange<Double>, time: ClosedRange<Double>) {
        guard size.width > 0, size.height > 0 else { return }
        let span = band.upperBound - band.lowerBound, seconds = time.upperBound - time.lowerBound
        inspector.selectSignal(atFrequency: band.lowerBound + Double(point.x / size.width) * span,
                               time: time.upperBound - Double(point.y / size.height) * seconds,
                               frequencySlack: 4 * span / Double(size.width), timeSlack: 4 * seconds / Double(size.height))
    }
}

/// Names and values in two columns.
private struct DetailsGrid: View {
    let facts: [DetailsFact]
    let signal: SignalListItem?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(facts) { fact in row(fact.name, fact.value) }
            if let signal {
                row("SNR", signal.snr)
                row("Level", signal.power)
            }
        }
        .monospacedDigit()
        .textSelection(.enabled)
    }

    private func row(_ name: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(name).foregroundStyle(.secondary).frame(width: 68, alignment: .leading)
            Text(value).fontWeight(.medium).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The signals found, and what the chosen one may be.
private struct DetailsSignals: View {
    let inspector: InspectorController

    /// More would push the rest of the pane away.
    private static let most = 6

    var body: some View {
        let signals = inspector.sortedSignals.filter { $0.signalID != nil }
        let chosen = inspector.detailsSignal
        VStack(alignment: .leading, spacing: 8) {
            if inspector.isMeasuring {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Finding and measuring the signals…").foregroundStyle(.secondary)
                }
                .font(.caption)
            }
            if signals.count > 1 {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(signals.prefix(Self.most)) { item in row(item, chosen: item.id == chosen?.id) }
                    if signals.count > Self.most {
                        Text("\(signals.count - Self.most) more in the inspector window.").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if let id = chosen?.signalID, let matches = inspector.matches[id] {
                if signals.count > 1, let chosen { Text(chosen.label).font(.headline) }
                SignalMatchesView(matches: matches, signalID: id, inspector: inspector)
            }
        }
    }

    private func row(_ item: SignalListItem, chosen: Bool) -> some View {
        Button { inspector.selectedSignalID = item.signalID } label: {
            HStack(spacing: 6) {
                // A tick, so the choice doesn't rest on the color.
                Image(systemName: "checkmark").font(.caption2).opacity(chosen ? 1 : 0).frame(width: 10)
                if let id = item.signalID { SignalSwatch(id: id) }
                Text(item.label).lineLimit(1)
                Spacer(minLength: 4)
                Text(item.frequency).monospacedDigit().lineLimit(1)
            }
            .font(.caption)
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(chosen ? "shown" : "")
        .help("\(item.label): \(item.frequency), \(item.width) wide, SNR \(item.snr)")
    }
}

/// What the box's tool bar on the waterfall offers while the pane is closed.
private struct BoxDetailsButtons: View {
    let controller: StationController
    let selection: WaterfallSelection
    let inspector: InspectorController?
    let hasIQ: Bool

    var body: some View {
        let region = selection.region
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Button("Listen") { controller.listenToDetails() }
                    .help("Listens live at this band: moves the listening frequency here, turns audio on, and picks the mode and filter that suit the signal.")
                Button(inspector?.hasMeasured == true ? "Measure Again" : "Measure") { if let inspector { Task { await inspector.measure() } } }
                    .disabled(inspector?.extract == nil || inspector?.isMeasuring == true)
                    .help("Finds and measures the signals in this box and lists what each may be. A box that isn't very large is measured by itself.")
                DecodeBoxMenu(controller: controller).disabled(!hasIQ)
            }
            HStack(spacing: 6) {
                SaveSignalButton(controller: controller, region: region,
                                 help: "Saves the raw I/Q inside the box, its frequencies and times only, as a SigMF recording.") { await controller.saveSelection() }
                    .disabled(!hasIQ && controller.savedFile(of: region) == nil)
                RadarAnalysisButton(controller: controller, id: selection.id)
                Menu("More") { SelectionMoreItems(controller: controller, region: region) }.fixedSize()
            }
            Button("Discard Selection", role: .destructive) { controller.removeSelection(id: selection.id) }
                .help("Removes \(selection.name) and its raw signal for good, and frees \(StationController.megabytes(selection.heldBytes)). Files you saved from it stay.")
        }
        .controlSize(.small)
    }
}
#endif

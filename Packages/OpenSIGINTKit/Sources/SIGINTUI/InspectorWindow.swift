// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(SwiftUI) && canImport(CoreGraphics)
import CoreGraphics
import SIGINTAnalysis
import SIGINTCore
import SIGINTDetect
import SIGINTDisplay
import SwiftUI
#if os(macOS)
import AppKit
#endif

/// The inspector windows: add this scene next to the main window group.
/// Each window shows one `InspectorController`, by id.
/// The inspector windows, the Events, Scan, Radar Analysis, Propagation
/// Timeline, System Log and Mouse and Keyboard Controls windows.
public struct InspectorScene: Scene {
    public static let windowID = "inspector"
    let controller: StationController

    public init(controller: StationController) {
        self.controller = controller
    }

    public var body: some Scene {
        WindowGroup("Inspector", id: Self.windowID, for: Int.self) { $id in
            InspectorView(station: controller, id: id ?? 0)
                .environment(controller)
                #if os(macOS)
                .frame(minWidth: 640, minHeight: 520)
                .background(NotRestoredWindow())
                #endif
        }
        #if os(macOS)
        .defaultSize(width: 900, height: 760)
        #endif

        // The Detections window lives with the inspectors so the app needs no
        // extra scene of its own.
        WindowGroup("Detections", id: EventsWindow.windowID) {
            EventsWindow(controller: controller)
                .secondaryWindow()
                .environment(controller)
                #if os(macOS)
                .frame(minWidth: 560, minHeight: 300)
                #endif
        }
        #if os(macOS)
        .defaultSize(width: 760, height: 520)
        #endif

        // The scan window: plan, progress and results.
        WindowGroup("Scan", id: ScanWindow.windowID) {
            ScanWindow(controller: controller)
                .secondaryWindow()
                .environment(controller)
                #if os(macOS)
                .frame(minWidth: 760, minHeight: 480)
                #endif
        }
        #if os(macOS)
        .defaultSize(width: 980, height: 720)
        #endif

        // The Radar Analysis windows, one for each box and one for the
        // newest signal, here for the same reason.
        WindowGroup("Radar Analysis", id: RadarWindow.windowID, for: Int.self) { $id in
            RadarWindow(controller: controller, id: id ?? 0)
                .secondaryWindow()
                .environment(controller)
                #if os(macOS)
                .frame(minWidth: 900, minHeight: 520)
                #endif
        }
        #if os(macOS)
        .defaultSize(width: 1_180, height: 760)
        #endif

        // The propagation timeline, here for the same reason.
        WindowGroup("Propagation Timeline", id: PropagationWindow.windowID) {
            PropagationWindow(controller: controller)
                .secondaryWindow()
                .environment(controller)
                #if os(macOS)
                .frame(minWidth: 640, minHeight: 480)
                #endif
        }
        #if os(macOS)
        .defaultSize(width: 980, height: 760)
        #endif

        // Receiver > Self-Test…, here for the same reason.
        WindowGroup("Self-Test", id: SelfTestWindow.windowID) {
            SelfTestWindow(controller: controller)
                .secondaryWindow()
                #if os(macOS)
                .frame(minWidth: 560, minHeight: 460)
                #endif
        }
        #if os(macOS)
        .defaultSize(width: 620, height: 720)
        #endif

        // The event log, in its own window so the station stays usable
        // while it is open.
        WindowGroup("System Log", id: EventLogWindow.windowID) {
            EventLogWindow(controller: controller)
                .secondaryWindow()
                #if os(macOS)
                .frame(minWidth: 520, minHeight: 280)
                #endif
        }
        #if os(macOS)
        .defaultSize(width: 760, height: 460)
        #endif

        // The Help menu's windows, as one: a scene body takes ten at most.
        Group {
            // Help > Signal Catalog: one window, since other windows open it at
            // a page.
            #if os(macOS)
            Window("Signal Catalog", id: SignalCatalogWindow.windowID) {
                SignalCatalogWindow(catalog: controller.signalCatalog)
                    .secondaryWindow()
                    .frame(minWidth: 700, minHeight: 420)
            }
            .defaultSize(width: 1_080, height: 780)
            #else
            WindowGroup("Signal Catalog", id: SignalCatalogWindow.windowID) {
                SignalCatalogWindow(catalog: controller.signalCatalog)
            }
            #endif

            // Help > Mouse and Keyboard Controls, read from the bundled
            // Docs/controls.md.
            WindowGroup("Mouse and Keyboard Controls", id: ControlsHelpWindow.windowID) {
                ControlsHelpWindow()
                    .secondaryWindow()
                    #if os(macOS)
                    .frame(minWidth: 640, minHeight: 400)
                    #endif
            }
            #if os(macOS)
            .defaultSize(width: 1_000, height: 720)
            #endif

            // Help > Third-Party Notices.
            WindowGroup("Third-Party Notices", id: ThirdPartyNoticesWindow.windowID) {
                ThirdPartyNoticesWindow()
                    .secondaryWindow()
                    #if os(macOS)
                    .frame(minWidth: 560, minHeight: 360)
                    #endif
            }
            #if os(macOS)
            .defaultSize(width: 680, height: 720)
            #endif
        }
    }
}

/// One inspector window's content.
struct InspectorView: View {
    let station: StationController
    let id: Int
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        if let inspector = station.inspector(id: id) {
            InspectorContent(station: station, inspector: inspector)
                .navigationTitle(inspector.title)
                .onDisappear { station.closeInspector(id: id) }
        } else {
            Text("This inspector is closed. Open a new one from a selection, or with Inspect Band Live in the sidebar's Signals tab.")
                .foregroundStyle(.secondary)
                .padding()
                // macOS can bring back a window from the last run, whose
                // inspector is gone: close it rather than show it empty.
                .task { dismiss() }
        }
    }
}

#if os(macOS)
/// Keeps macOS from reopening this window at the next launch: an inspector
/// lives only as long as the app runs. A saved analysis reopens its own.
private struct NotRestoredWindow: NSViewRepresentable {
    final class Marker: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.isRestorable = false
        }
    }

    func makeNSView(context: Context) -> Marker { Marker() }
    func updateNSView(_ view: Marker, context: Context) {}
}
#endif

private struct InspectorContent: View {
    let station: StationController
    @Bindable var inspector: InspectorController
    @State private var referenceText = ""
    /// Room for the plots, points.
    @State private var contentWidth: CGFloat = 612

    private static let fftSizes = [256, 512, 1_024, 2_048, 4_096, 8_192, 16_384]

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            if inspector.tab == .signal && (inspector.hasMeasured || inspector.isMeasuring) {
                // The measurements get their own pane, so scrolling a long
                // table never pushes the plots out of view. The split view
                // divider sets how much room each gets.
                #if os(macOS)
                VSplitView {
                    mainScroll.frame(minHeight: 220)
                    MeasurementPane(inspector: inspector)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .frame(minHeight: 140, idealHeight: 280)
                }
                #else
                mainScroll
                Divider()
                MeasurementPane(inspector: inspector)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .frame(height: 280)
                #endif
            } else {
                mainScroll
            }
        }
    }

    private var mainScroll: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header
                Picker("View", selection: $inspector.tab) {
                    ForEach(InspectorTab.allCases) { tab in Text(tab.rawValue).tag(tab) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 420)
                if inspector.decoding.stage != .idle { DecodeSection(inspector: inspector) }
                switch inspector.tab {
                case .signal: signalContent
                case .traces: TracesPanel(inspector: inspector)
                case .bits: BitsPanel(station: station, inspector: inspector)
                case .background: BackgroundPanel(station: station, inspector: inspector)
                }
                // Measurement and extraction notes; the Background tab has its own.
                if !inspector.notes.isEmpty && inspector.tab != .background {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(inspector.notes, id: \.self) { note in
                            Text(note).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            // Never wider than the window (0, not the plots' own width), so
            // the plots shrink with it.
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .background {
                GeometryReader { geometry in
                    Color.clear.onChange(of: geometry.size.width, initial: true) { contentWidth = geometry.size.width }
                }
            }
            .padding(14)
        }
    }

    @ViewBuilder private var signalContent: some View {
        if inspector.isRefined { RefinedBar(station: station, inspector: inspector) }
        // In line with the waterfall when that fills the window.
        InspectorSpectrum(inspector: inspector)
            .frame(height: 140)
            .padding(.leading, axisWidth)
        InspectorColorControls(station: station, inspector: inspector)
        if inspector.source == .region { InspectorZoomControls(inspector: inspector) }
        waterfallWithAxis
        if inspector.source == .region {
            Text(inspector.signals.isEmpty
                 ? "Click the waterfall for straight cuts through a point, or drag a line at any angle to profile along it (hold ⌥ to keep it flat or upright). ⇧-drag a smaller box to use only that part. Pinch to zoom. Measure marks each signal in its own colour."
                 : "Click a coloured signal to open it in the list. Click elsewhere for straight cuts through a point, or drag a line at any angle (⌥: flat or upright). ⇧-drag a smaller box to use only that part. Pinch to zoom.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            Text("Freeze or Snapshot to measure, mark signals and slice the waterfall.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        if let slice = inspector.slice, inspector.source == .region {
            SlicePanel(inspector: inspector, slice: slice)
        }
        RepeatsSection(inspector: inspector, colorMap: inspector.look.colorMap ?? station.waterfall.colorMap)
        if !inspector.envelope.isEmpty {
            Text("Power over time").font(.headline)
            EnvelopePlot(values: inspector.envelope, interval: inspector.envelopeInterval)
                .frame(height: 120)
        }
        modulationSection
    }

    // MARK: Parts

    private var axisWidth: CGFloat { inspector.source == .region ? InspectorTimeAxis.width : 0 }

    private var waterfallWithAxis: some View {
        let size = PictureSize.fitting(aspect: inspector.pictureAspect, width: Double(contentWidth - axisWidth))
        let center = inspector.scaleCenter
        let start = inspector.extract?.startTime ?? 0, shown = inspector.pictureTime
        let clock = inspector.look.scales == .actual ? HistoryFormat.clock : nil
        let timeTicks: (CGFloat) -> [InspectorTimeTick] = {
            InspectorMath.timeTicks(start: start, shown: shown, height: Double($0), clock: clock)
        }
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top, spacing: 0) {
                if inspector.source == .region {
                    InspectorTimeAxis(ticks: timeTicks)
                        .frame(width: axisWidth, height: size.height)
                }
                InspectorWaterfall(inspector: inspector, colors: inspector.look.colors(main: station.waterfall.colorMap), timeTicks: timeTicks)
                    .frame(width: size.width, height: size.height)
                    .onChange(of: size, initial: true) { inspector.pictureRatio = size.width / size.height }
            }
            InspectorFrequencyAxis(band: inspector.pictureBand, center: center?.frequency)
                .frame(width: size.width, height: InspectorFrequencyAxis.height)
                .padding(.leading, axisWidth)
            if let center {
                Text("0 is the center of \(center.signal.map { "signal \($0)" } ?? "the box"), \(FrequencyFormatting.string(hertz: center.frequency, decimals: 4))")
                    .font(.caption).monospacedDigit().foregroundStyle(.secondary).padding(.leading, axisWidth)
            }
            if let note = size.note {
                Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            Picker("FFT", selection: $inspector.shownFFTSize) {
                // A closer view can suit a size that isn't in the list.
                ForEach(Set(Self.fftSizes + [inspector.shownFFTSize]).sorted(), id: \.self) { size in Text("\(size)").tag(size) }
            }
            .frame(width: 130)
            .help("FFT size\nLarger separates frequencies better, smaller separates moments better. Zooming in picks the size that suits the closer view; you can pick another.")
            if inspector.source == .live {
                Toggle("Freeze", isOn: $inspector.frozen)
                Toggle("Follow band", isOn: $inspector.followsAnalysisBand)
                    .help("Keeps to the analysis band, or without one to the active box or what is on screen, as those change.")
                Button("Snapshot") { Task { await inspector.snapshot() } }
                    .help("Keeps the last 5 seconds as a region you can measure and save.")
            }
            Spacer()
            Button("Listen") { inspector.listen() }
                .help("Listen\nListens live at this band: moves the listening frequency here, turns audio on, "
                      + "and picks the mode and filter that suit the signal.")
            PlaySavedButton(inspector: inspector)
            Button("Measure") { Task { await inspector.measure() } }
                .help("Finds and measures the signals in this box and lists what each may be. Identify in the main window opens an inspector and does this for you.")
            DecodeButton(inspector: inspector)
            if let id = inspector.selectionID {
                if inspector.isRefined {
                    Button("Radar Analysis") {}
                        .disabled(true)
                        .help("Radar Analysis works on whole selections. Use Turn Part into New Selection first to analyze only this part.")
                } else {
                    RadarAnalysisButton(controller: station, id: id)
                }
            }
            SaveSignalButton(controller: station, region: inspector.source == .region ? inspector.extract?.region : nil,
                             help: "Saves the raw I/Q of this region as a SigMF recording.") { await inspector.save() }
        }
        .padding(10)
    }

    private var header: some View {
        HStack {
            if let id = inspector.selectionID { SelectionBadge(controller: station, id: id) }
            VStack(alignment: .leading, spacing: 2) {
                Text(inspector.title).font(.headline)
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
                if let warning = inspector.signalWarning {
                    Text(warning)
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                        .help("What the waterfall shows in the missing part is not in this inspector. To keep more signal, raise the buffer under Raw Signal in the sidebar's Signals tab, or draw the box sooner.")
                }
            }
            Spacer()
            if inspector.isWorking { ProgressView().controlSize(.small) }
        }
    }

    private var subtitle: String {
        var parts: [String] = []
        if inspector.channelRate > 0 { parts.append("cut out at \(FrequencyFormatting.sampleRate(inspector.channelRate))") }
        if inspector.channelRate > 0 {
            let bin = inspector.channelRate / Double(inspector.shownFFTSize)
            parts.append(String(format: "%.1f Hz bins", bin))
        }
        if let extract = inspector.extract {
            parts.append("\(extract.startText()), \(HistoryFormat.seconds(extract.duration))")
            // Only the file that holds what is shown now, not a larger or smaller part.
            if let file = station.savedFile(of: extract.region) { parts.append("saved as \(file.lastPathComponent)") }
        }
        return parts.joined(separator: " · ")
    }

    private var modulationSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Modulation spectrum").font(.headline)
            Text("How the band's level rises and falls: peaks at 60 Hz and its harmonics point to mains-powered noise.")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Picker("Level", selection: $inspector.modulationLevel) {
                    ForEach(ModulationSpectrum.Level.allCases) { level in Text(level.name).tag(level) }
                }
                .frame(width: 240)
                if inspector.source == .live {
                    Picker("Length", selection: $inspector.modulationSeconds) {
                        ForEach([5.0, 10.0, 20.0, 30.0, 60.0], id: \.self) { s in Text(HistoryFormat.seconds(s)).tag(s) }
                    }
                    .frame(width: 140)
                }
                Button("Compute") { Task { await inspector.computeModulation() } }
                Picker("Compare with", selection: $inspector.referenceName) {
                    Text("Nothing").tag(String?.none)
                    ForEach(station.modulationReferences.references) { reference in
                        Text(reference.name).tag(Optional(reference.name))
                    }
                }
                .frame(width: 220)
            }
            if let modulation = inspector.modulation {
                ModulationPlot(spectrum: modulation, reference: station.modulationReferences.reference(named: inspector.referenceName))
                    .frame(height: 180)
                Text(peakText(modulation)).font(.caption).monospacedDigit()
                HStack {
                    TextField("Reference name, such as Home, mains off", text: $referenceText)
                        .frame(width: 260)
                    Button("Save as Reference") {
                        let name = referenceText.trimmingCharacters(in: .whitespaces)
                        station.modulationReferences.add(ModulationReference(name: name.isEmpty ? HistoryFormat.clock(Date().timeIntervalSinceReferenceDate) : name,
                                                                             spectrum: modulation))
                        referenceText = ""
                    }
                }
            }
        }
    }

    private func peakText(_ spectrum: ModulationSpectrum) -> String {
        var parts: [String] = []
        for base in [60.0, 120.0, 180.0, 50.0, 100.0] where base < spectrum.envelopeRate / 2 {
            if let found = spectrum.excess(near: base, tolerance: max(spectrum.resolution * 1.5, 0.5)) {
                parts.append(String(format: "%.0f Hz: %+.1f dB", base, found.excessDB))
            }
        }
        var text = "Above the floor at " + parts.joined(separator: ", ") + "."
        let peaks = spectrum.peaks()
        if !peaks.isEmpty {
            let list = peaks.prefix(5).map { peak -> String in
                let mains = peak.mains.map { " (\($0))" } ?? ""
                return String(format: "%.2f Hz %+.1f dB", peak.frequency, peak.excessDB) + mains
            }
            text += " Strongest peaks: " + list.joined(separator: ", ") + "."
        } else {
            text += " No peak stands 6 dB above the floor."
        }
        text += String(format: " %.2f Hz resolution, %d segments over %@.", spectrum.resolution, spectrum.segments,
                       HistoryFormat.seconds(spectrum.duration))
        return text
    }
}

// MARK: Plots

private struct InspectorSpectrum: View {
    let inspector: InspectorController

    var body: some View {
        // Read the inspector here, not inside the Canvas closure: SwiftUI only
        // tracks what body reads, so a region whose pictures arrive after the
        // window opens would otherwise stay black until something else
        // rebuilt the view (such as switching tabs).
        let values = inspector.spectrum
        let scale = inspector.scale
        let band = inspector.pictureBand
        // Until a closer view is ready, the spectrum there is stays at its
        // own frequencies.
        let drawn = inspector.linesBand
        let signals = inspector.signals
        let highlighted = inspector.highlightedSignalID
        GeometryReader { geometry in
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black))
            SignalMarks.drawSpectrum(context, size: size, signals: signals, band: band, highlighted: highlighted)
            guard values.count > 1 else { return }
            let columns = min(values.count, max(Int(size.width), 2))
            let reduced = WaterfallHistory.decimate(values, binRange: 0 ... Double(values.count), columns: columns)
            var path = Path()
            for (i, value) in reduced.enumerated() {
                let frequency = drawn.lowerBound + Double(i) / Double(max(columns - 1, 1)) * (drawn.upperBound - drawn.lowerBound)
                let x = SignalMarks.x(frequency, band: band, width: size.width)
                let y = size.height - CGFloat(scale.level(value)) * size.height
                if i == 0 { path.move(to: CGPoint(x: x, y: y)) } else { path.addLine(to: CGPoint(x: x, y: y)) }
            }
            context.stroke(path, with: .color(Color(red: 0.35, green: 0.85, blue: 1)), lineWidth: 1)
            let low = FrequencyFormatting.string(hertz: band.lowerBound, decimals: 4)
            let high = FrequencyFormatting.string(hertz: band.upperBound, decimals: 4)
            context.draw(Text(low).font(.caption2).foregroundColor(.white.opacity(0.7)), at: CGPoint(x: 4, y: size.height - 2),
                         anchor: .bottomLeading)
            context.draw(Text(high).font(.caption2).foregroundColor(.white.opacity(0.7)),
                         at: CGPoint(x: size.width - 4, y: size.height - 2), anchor: .bottomTrailing)
        }
        .contentShape(Rectangle())
        .gesture(SpatialTapGesture().onEnded { value in
            // Pick the signal at the clicked frequency.
            guard !signals.isEmpty, geometry.size.width > 0 else { return }
            let span = band.upperBound - band.lowerBound
            let frequency = band.lowerBound + Double(value.location.x / geometry.size.width) * span
            inspector.selectSignal(atFrequency: frequency, time: nil, frequencySlack: 3 * span / Double(geometry.size.width))
        })
        }
    }
}

private struct InspectorWaterfall: View {
    let inspector: InspectorController
    let colors: WaterfallColors
    let timeTicks: (CGFloat) -> [InspectorTimeTick]
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var dragStart: CGPoint?
    /// The smaller box being drawn, nil while drawing a slice line.
    @State private var drawnBox: CGRect?
    @State private var cache = PictureCache()
    @State private var boxCache = PictureCache()
    /// The view when a pinch began.
    @State private var pinchStart: PictureZoom?
    @State private var pointer = InspectorPointer()

    var body: some View {
        // Read in body so SwiftUI redraws when the lines arrive (see InspectorSpectrum).
        let lines = inspector.shownLines
        let scale = inspector.colorScale
        let isRegion = inspector.source == .region
        let signals = inspector.signals
        let highlighted = inspector.highlightedSignalID
        let band = inspector.pictureBand
        let time = inspector.pictureTime
        let zoom = inspector.zoom, linesZoom = inspector.linesZoom
        let center = inspector.scaleCenter?.frequency
        let grid: ((CGFloat) -> [InspectorFrequencyTick])? = !inspector.look.showsGrid ? nil : { width in
            InspectorMath.frequencyTicks(band: band, center: center, maximumLabels: InspectorFrequencyAxis.maximumLabels(width: width))
        }
        let slice = inspector.slice
        // Built once per change of lines or colors, not on every redraw, so
        // drawing on it or resizing the window only rescales the picture.
        let image = cache.image(number: inspector.pictureNumber, lines: lines, scale: scale, colors: colors)
        // Until a closer view is ready, the whole box's picture fills in.
        let boxImage = linesZoom == zoom ? nil
            : boxCache.image(number: inspector.boxPictureNumber, lines: inspector.shownBoxLines, scale: scale, colors: colors)
        GeometryReader { geometry in
            Canvas { context, size in
                context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black))
                guard let image else { return }
                let rows = CGFloat(InspectorController.maximumLines)
                let drawn = CGFloat(lines.count) / rows * size.height
                let picture = Image(decorative: image, scale: 1).interpolation(.medium)
                if isRegion {
                    if let boxImage {
                        context.draw(Image(decorative: boxImage, scale: 1).interpolation(.medium), in: Self.place(of: .whole, in: zoom, size: size))
                    }
                    context.draw(picture, in: Self.place(of: linesZoom, in: zoom, size: size))
                } else {
                    context.draw(picture, in: CGRect(x: 0, y: 0, width: size.width, height: drawn))
                }
                guard isRegion else { return }
                if let grid { InspectorGrid.draw(context, size: size, times: timeTicks(size.height), frequencies: grid(size.width),
                                                      increasedContrast: contrast == .increased) }
                SignalMarks.drawWaterfall(context, size: size, signals: signals, band: band, time: time,
                                          highlighted: highlighted)
                if let slice { SignalMarks.drawSlice(context, size: size, slice: zoom.onPicture(slice), rows: lines.count) }
                if let drawnBox {
                    context.fill(Path(drawnBox), with: .color(.white.opacity(0.12)))
                    context.stroke(Path(drawnBox), with: .color(.yellow), lineWidth: 1.5)
                }
            }
            .clipped()
            .contentShape(Rectangle())
            .overlay { if isRegion { InspectorPointerView(inspector: inspector, pointer: pointer, size: geometry.size) } }
            .onContinuousHover { phase in
                switch phase {
                case let .active(place): pointer.location = place
                case .ended: if pointer.line == nil { pointer.location = nil }
                }
            }
            .gesture(isRegion ? slicing(size: geometry.size, band: band, time: time) : nil)
            .simultaneousGesture(isRegion ? pinching : nil)
            #if os(macOS)
            .background(InspectorScrollCatcher(onZoom: { frequency, time, place in
                inspector.zoomPicture(frequency: frequency, time: time, atX: place.x, y: place.y)
            }, onMove: { right, down in
                inspector.movePicture(right: right, down: down)
            }, onEscape: {
                guard !inspector.zoom.isWhole else { return false }
                inspector.setZoom(.whole)
                return true
            }))
            #endif
        }
        .overlay {
            // Say why it is black while a region is still being cut out.
            if lines.isEmpty && isRegion && inspector.isWorking {
                Text("Cutting the region out of the raw signal…")
                    .font(.callout)
                    .foregroundStyle(.white.opacity(0.7))
            }
        }
    }

    /// Where a part of the box is drawn when `zoom` fills the picture.
    private static func place(of part: PictureZoom, in zoom: PictureZoom, size: CGSize) -> CGRect {
        let left = zoom.pictureX(part.frequency.lowerBound), right = zoom.pictureX(part.frequency.upperBound)
        let top = zoom.pictureY(1 - part.time.upperBound), bottom = zoom.pictureY(1 - part.time.lowerBound)
        return CGRect(x: left * size.width, y: top * size.height, width: (right - left) * size.width, height: (bottom - top) * size.height)
    }

    private var pinching: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                let start = pinchStart ?? inspector.zoom
                pinchStart = start
                // A pinch is not the start of a slice line.
                dragStart = nil
                pointer.line = nil
                let factor = Double(value.magnification)
                inspector.zoomPicture(frequency: factor, time: factor, atX: value.startAnchor.x, y: value.startAnchor.y, from: start)
            }
            .onEnded { _ in pinchStart = nil }
    }

    /// A click picks the signal under it and cuts straight through the
    /// point; a drag draws a slice line (Option keeps it flat or upright),
    /// and with Shift held from the start a smaller box to narrow down to.
    private func slicing(size: CGSize, band: ClosedRange<Double>, time: ClosedRange<Double>) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                guard size.width > 0, size.height > 0, pinchStart == nil else { return }
                if dragStart == nil, shiftIsDown() { drawnBox = CGRect(origin: value.startLocation, size: .zero) }
                let start = dragStart ?? value.startLocation
                dragStart = start
                pointer.location = value.location
                if drawnBox != nil {
                    let x = min(max(value.location.x, 0), size.width), y = min(max(value.location.y, 0), size.height)
                    drawnBox = CGRect(x: min(start.x, x), y: min(start.y, y), width: abs(x - start.x), height: abs(y - start.y))
                    return
                }
                let dx = value.location.x - start.x, dy = value.location.y - start.y
                guard dx * dx + dy * dy >= 16 else { return }
                var end = value.location
                if optionIsDown() {
                    if abs(dx) >= abs(dy) { end.y = start.y } else { end.x = start.x }
                }
                let width = inspector.slice.map { $0.isPoint ? 1 : $0.width } ?? 1
                // Ends at the picture's edges, then goes by places in the box.
                let drawn = WaterfallSlice(x0: start.x / size.width, y0: start.y / size.height,
                                           x1: end.x / size.width, y1: end.y / size.height)
                let zoom = inspector.zoom
                var line = WaterfallSlice(x0: zoom.boxX(drawn.x0), y0: zoom.boxY(drawn.y0), x1: zoom.boxX(drawn.x1), y1: zoom.boxY(drawn.y1))
                line.width = width
                inspector.slice = line
                pointer.line = line
            }
            .onEnded { value in
                defer {
                    dragStart = nil
                    drawnBox = nil
                    pointer.line = nil
                }
                guard size.width > 0, size.height > 0 else { return }
                if let box = drawnBox {
                    if let part = BoxPart(x0: box.minX / size.width, y0: box.minY / size.height, x1: box.maxX / size.width, y1: box.maxY / size.height) {
                        inspector.refine(to: inspector.zoom.inBox(part))
                    }
                    return
                }
                let dx = value.location.x - value.startLocation.x, dy = value.location.y - value.startLocation.y
                guard dx * dx + dy * dy < 16, pinchStart == nil else { return }
                let x = value.location.x / size.width, y = value.location.y / size.height
                let span = band.upperBound - band.lowerBound
                inspector.selectSignal(atFrequency: band.lowerBound + Double(x) * span, time: time.upperBound - Double(y) * (time.upperBound - time.lowerBound),
                                       frequencySlack: 3 * span / Double(size.width),
                                       timeSlack: 3 * (time.upperBound - time.lowerBound) / Double(size.height))
                inspector.slice = WaterfallSlice(x: inspector.zoom.boxX(Double(x)), y: inspector.zoom.boxY(Double(y)))
            }
    }
}

/// Keeps the last picture drawn.
@MainActor
private final class PictureCache {
    private var key: (number: Int, scale: DisplayScale, colors: WaterfallColors)?
    private var picture: CGImage?

    func image(number: Int, lines: [[Float]], scale: DisplayScale, colors: WaterfallColors) -> CGImage? {
        guard !lines.isEmpty else { return nil }
        if let key, key.number == number, key.scale == scale, key.colors == colors { return picture }
        key = (number, scale, colors)
        picture = WaterfallImage.make(lines: lines, columns: 2_048, scale: scale, colors: colors)
        return picture
    }
}

/// Builds a colored image of spectrum lines (first line at the top).
enum WaterfallImage {
    static func make(lines: [[Float]], columns: Int, scale: DisplayScale, colors: WaterfallColors) -> CGImage? {
        guard let first = lines.first, !first.isEmpty, columns > 0 else { return nil }
        let table = colors.rgbaTable()
        let last = Float(table.count / 4 - 1)
        let width = min(columns, first.count)
        var pixels = [UInt8](repeating: 0, count: width * lines.count * 4)
        for (row, line) in lines.enumerated() {
            let reduced = line.count == width ? line : WaterfallHistory.decimate(line, binRange: 0 ... Double(line.count), columns: width)
            for column in 0 ..< width {
                let index = Int(scale.level(reduced[column]) * last)
                let target = (row * width + column) * 4
                pixels[target] = table[index * 4]
                pixels[target + 1] = table[index * 4 + 1]
                pixels[target + 2] = table[index * 4 + 2]
                pixels[target + 3] = 255
            }
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: width, height: lines.count, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}

private struct EnvelopePlot: View {
    let values: [Float]
    let interval: Double

    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black))
            let finite = values.filter { $0 > -299 }
            guard values.count > 1, let low = finite.min(), let high = finite.max() else { return }
            let range = max(high - low, 1)
            var path = Path()
            for (i, value) in values.enumerated() {
                let x = CGFloat(i) / CGFloat(values.count - 1) * size.width
                let y = size.height - CGFloat((max(value, low) - low) / range) * (size.height - 12) - 6
                if i == 0 { path.move(to: CGPoint(x: x, y: y)) } else { path.addLine(to: CGPoint(x: x, y: y)) }
            }
            context.stroke(path, with: .color(Color(red: 0.35, green: 0.85, blue: 1)), lineWidth: 1)
            let total = HistoryFormat.seconds(interval * Double(values.count))
            let label = String(format: "%.0f to %.0f dBFS over %@", low, high, total)
            context.draw(Text(label).font(.caption2).foregroundColor(.white.opacity(0.7)), at: CGPoint(x: 4, y: 4), anchor: .topLeading)
        }
    }
}

private struct ModulationPlot: View {
    let spectrum: ModulationSpectrum
    let reference: ModulationReference?

    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black))
            let maxFrequency = min(spectrum.envelopeRate / 2, 500)
            let top = (spectrum.powerDB.max() ?? 0) - spectrum.floorDB + 3
            let bottom: Float = -10
            func point(_ frequency: Double, _ relative: Float) -> CGPoint {
                let x = CGFloat(frequency / maxFrequency) * size.width
                let y = size.height - CGFloat((relative - bottom) / max(top - bottom, 1)) * size.height
                return CGPoint(x: x, y: y)
            }
            // Mains harmonics.
            for base in [60.0, 50.0] {
                var k = 1.0
                while base * k <= maxFrequency {
                    let x = CGFloat(base * k / maxFrequency) * size.width
                    var line = Path()
                    line.move(to: CGPoint(x: x, y: 0))
                    line.addLine(to: CGPoint(x: x, y: size.height))
                    let color = base == 60 ? Color.orange.opacity(0.35) : Color.purple.opacity(0.25)
                    context.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    k += 1
                }
            }
            if let reference {
                context.stroke(trace(reference.powerDB, resolution: reference.resolution, floor: reference.floorDB,
                                     maxFrequency: maxFrequency, point: point),
                               with: .color(Color.gray), lineWidth: 1)
            }
            context.stroke(trace(spectrum.powerDB, resolution: spectrum.resolution, floor: spectrum.floorDB,
                                 maxFrequency: maxFrequency, point: point),
                           with: .color(Color(red: 1, green: 0.8, blue: 0.3)), lineWidth: 1)
            context.draw(Text("0 Hz").font(.caption2).foregroundColor(.white.opacity(0.7)), at: CGPoint(x: 4, y: size.height - 2),
                         anchor: .bottomLeading)
            context.draw(Text(String(format: "%.0f Hz", maxFrequency)).font(.caption2).foregroundColor(.white.opacity(0.7)),
                         at: CGPoint(x: size.width - 4, y: size.height - 2), anchor: .bottomTrailing)
            context.draw(Text("dB above floor; dashed: 60 Hz (orange) and 50 Hz harmonics").font(.caption2)
                            .foregroundColor(.white.opacity(0.7)),
                         at: CGPoint(x: 4, y: 4), anchor: .topLeading)
        }
    }

    private func trace(_ values: [Float], resolution: Double, floor: Float, maxFrequency: Double,
                       point: (Double, Float) -> CGPoint) -> Path {
        var path = Path()
        let last = min(values.count - 1, Int(maxFrequency / max(resolution, 1e-9)))
        guard last > 1 else { return path }
        for k in 1 ... last {
            let p = point(Double(k) * resolution, values[k] - floor)
            if k == 1 { path.move(to: p) } else { path.addLine(to: p) }
        }
        return path
    }
}

/// Play: the box's saved signal through the speakers, or Stop while it plays.
private struct PlaySavedButton: View {
    let inspector: InspectorController

    var body: some View {
        Button(playing ? "Stop" : "Play") { Task { await inspector.play() } }
            .disabled(inspector.isPreparingPlay)
            .help(help)
    }

    private var playing: Bool {
        #if canImport(AVFoundation)
        return inspector.player.isPlaying
        #else
        return false
        #endif
    }

    private var help: String {
        var text = "Play\nPlays the saved I/Q of this box (not the live signal), demodulated with the mode Listen would pick, "
            + "while the receiver keeps running. The privacy rules apply as they do live."
        if let note = inspector.playNote { text += "\n\n" + note }
        return text
    }
}
#endif

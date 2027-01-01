// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(SwiftUI)
import SIGINTCore
import SIGINTFrames
import SIGINTMeasure
import SwiftUI
#if os(macOS)
import AppKit
#endif

// MARK: Traces

/// The Traces tab: amplitude, instantaneous frequency and phase over the
/// region, symbol cursors dragged across them, and a constellation.
struct TracesPanel: View {
    @Bindable var inspector: InspectorController
    @State private var plotWidth: CGFloat = 600
    /// Constellation of the symbol instants only (when the timing loop ran)
    /// rather than every sample.
    @State private var symbolInstantsOnly = true

    var body: some View {
        if let analysis = inspector.frameAnalysis, let extract = inspector.extract {
            content(analysis: analysis, duration: extract.duration)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Text("Traces show the region's amplitude, frequency and phase over time, measured from the raw signal. Nothing is decoded.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                if inspector.isWorking {
                    // A long region can take several seconds; say so instead of a blank pane.
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(inspector.extract == nil ? "Cutting the region out of the raw signal…"
                                                      : "Measuring traces… a long region can take a while.")
                            .font(.callout)
                    }
                } else {
                    Button("Show Traces") { Task { await inspector.analyzeFrames() } }
                }
            }
        }
    }

    @ViewBuilder
    private func content(analysis: FrameAnalysis, duration: Double) -> some View {
        let overviews = inspector.traceOverviews
        Text("Drag across a trace to place the symbol cursors; set the number of cells to the symbols they cover.")
            .font(.caption)
            .foregroundStyle(.secondary)
        if analysis.measurement.search.bursts.isEmpty {
            Text("No bursts found. Traces describe one signal: if the box holds several signals, or a wide band of noise, draw a narrower box around one signal and inspect that.")
                .font(.callout)
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
        let window = inspector.traceWindow ?? 0 ... duration
        HStack(spacing: 8) {
            Text(Self.windowText(window, duration: duration))
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
            Spacer()
            if let cursors = inspector.cursors {
                Button("Zoom to Cursors") { inspector.zoomTraces(to: cursors) }
            }
            Button("Zoom Out") {
                let middle = (window.lowerBound + window.upperBound) / 2
                let half = window.upperBound - window.lowerBound
                let low = max(0, middle - half), high = min(duration, middle + half)
                inspector.traceWindow = high - low >= duration * 0.999 ? nil : low ... high
            }
            .disabled(inspector.traceWindow == nil)
            Button("Show All") { inspector.traceWindow = nil }
                .disabled(inspector.traceWindow == nil)
        }
        .controlSize(.small)
        let traces = analysis.traces
        let lock = inspector.signalLock
        let carrier = inspector.lockOverviews.count == 2 ? lock?.carrier : nil
        let sampleRate = traces.sampleRate
        let strobes: [Double] = Self.strobeTimes(lock?.timing, sampleRate: sampleRate)
        let names = ["Amplitude", "Frequency", carrier == nil ? "Phase" : "Phase after the carrier loop"]
        let raw: [[Float]] = [traces.amplitude, traces.frequency, carrier?.phase ?? traces.phase]
        let shown: [TraceOverview] = Self.shownOverviews(overviews, locked: carrier == nil ? nil : inspector.lockOverviews.first)
        ForEach(0 ..< min(names.count, shown.count), id: \.self) { (index: Int) in
            Text(names[index]).font(.headline)
            TracePlot(overview: shown[index], values: raw[index], weights: index == 2 ? traces.amplitude : nil,
                      duration: duration, window: window, ticks: strobes, cursors: $inspector.cursors, width: $plotWidth)
                .frame(height: 90)
            if index == 2 {
                Text(carrier.map { Self.lockedPhaseCaption($0) } ?? Self.phaseCaption(offsetHz: traces.offsetHz))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        if let carrier {
            Text("Carrier loop frequency").font(.headline)
            TracePlot(overview: inspector.lockOverviews[1], values: carrier.frequency, weights: nil,
                      duration: duration, window: window, ticks: [], cursors: $inspector.cursors, width: $plotWidth)
                .frame(height: 70)
            Text("The loop's frequency estimate, hertz from the box center: it settles as the loop locks, and slopes if the transmitter drifts.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        if !strobes.isEmpty {
            Text("Thin blue lines mark the timing loop's symbol centers; zoom in to see them.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        CursorReadout(inspector: inspector, analysis: analysis,
                      secondsPerPixel: (window.upperBound - window.lowerBound) / Double(max(plotWidth, 1)))
        LockPanel(inspector: inspector, analysis: analysis)
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                let instants = lock?.constellation ?? []
                Text("Constellation").font(.headline)
                ConstellationPlot(points: symbolInstantsOnly && !instants.isEmpty ? instants : inspector.constellation)
                    .frame(width: 220, height: 220)
                Toggle("Symbol instants only", isOn: $symbolInstantsOnly)
                    .controlSize(.small)
                    .disabled(instants.isEmpty)
                    .help("On: one point per symbol, at the timing loop's symbol centers, after the carrier loop. Off: every sample in the bursts, transitions included.")
            }
            EvidenceView(analysis: analysis)
        }
    }
}

extension TracesPanel {
    /// Symbol centers in seconds, sorted, for the tick marks.
    static func strobeTimes(_ timing: SymbolTiming?, sampleRate: Double) -> [Double] {
        guard let timing, sampleRate > 0 else { return [] }
        var times: [Double] = []
        for burst in timing.strobes {
            for strobe in burst { times.append(strobe / sampleRate) }
        }
        return times.sorted()
    }

    /// Amplitude, frequency and phase overviews, the phase replaced by the
    /// carrier loop's when it ran.
    static func shownOverviews(_ overviews: [TraceOverview], locked: TraceOverview?) -> [TraceOverview] {
        guard let locked, overviews.count >= 3 else { return overviews }
        var shown = overviews
        shown[2] = locked
        return shown
    }

    static func phaseCaption(offsetHz: Double) -> String {
        guard offsetHz != 0 else {
            return "Average phase per column. Blank where the phase turns too fast within a column to average (noise, or a carrier off 0 Hz): zoom in to see it turn."
        }
        let offset = FrequencyFormatting.string(hertz: offsetHz)
        return "Average phase per column, with the \(offset) carrier offset taken out. Blank where the phase turns too fast within a column to average: zoom in."
    }

    static func lockedPhaseCaption(_ carrier: CarrierRecovery) -> String {
        let points = carrier.settings.order == .bpsk ? "0 and ±180°" : "±45° and ±135°"
        return "Average phase per column after the \(carrier.settings.order.title): once it locks, the phase sits at \(points) and only steps where a symbol changes."
    }

    static func windowText(_ window: ClosedRange<Double>, duration: Double) -> String {
        let from = RegionMeasurement.format(window.lowerBound, .seconds)
        let to = RegionMeasurement.format(window.upperBound, .seconds)
        let total = RegionMeasurement.format(duration, .seconds)
        return "Showing \(from) to \(to) of \(total)"
    }
}

/// One trace, drawn as a min/max band per pixel, with the cursors on top.
/// Zoomed out it draws from the overview; zoomed in it reduces just the
/// samples in view, so short symbols stay sharp.
private struct TracePlot: View {
    /// Already reduced off the main thread: redrawing never walks every sample.
    let overview: TraceOverview
    /// The whole trace, for drawing a zoomed-in window.
    let values: [Float]
    /// Amplitudes to weight a phase trace's circular mean (nil: not phase).
    let weights: [Float]?
    let duration: Double
    /// Seconds in view.
    let window: ClosedRange<Double>
    /// Times to mark with thin lines (symbol centers), seconds.
    let ticks: [Double]
    @Binding var cursors: SymbolCursors?
    @Binding var width: CGFloat
    @State private var dragFrom: Double?

    var body: some View {
        GeometryReader { geometry in
            Canvas { context, size in
                draw(context, size: size)
            }
            .background(Color.black.opacity(0.85))
            .contentShape(Rectangle())
            .gesture(drag(width: geometry.size.width))
            .onAppear { width = geometry.size.width }
            .onChange(of: geometry.size.width) { _, newWidth in width = newWidth }
        }
    }

    private var span: Double { max(window.upperBound - window.lowerBound, 1e-12) }

    private func time(at x: CGFloat, width: CGFloat) -> Double {
        let fraction = Double(min(max(x / max(width, 1), 0), 1))
        return window.lowerBound + fraction * span
    }

    private func drag(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 3)
            .onChanged { value in
                let start = dragFrom ?? time(at: value.startLocation.x, width: width)
                dragFrom = start
                let cells = cursors?.cells ?? 8
                cursors = SymbolCursors(start: start, end: time(at: value.location.x, width: width), cells: cells)
            }
            .onEnded { _ in dragFrom = nil }
    }

    /// Min/max columns for what is in view.
    private func columns(points: Int) -> (minimum: [Float], maximum: [Float]) {
        let count = values.count
        guard duration > 0, count > 1 else { return overview.reduced(to: points) }
        let first = max(0, min(count - 1, Int(window.lowerBound / duration * Double(count))))
        let last = max(first + 1, min(count, Int((window.upperBound / duration * Double(count)).rounded(.up))))
        // Most of the trace in view: the overview is close enough and cheap.
        if Double(last - first) > 0.3 * Double(count) { return overview.reduced(to: points) }
        if let weights {
            let mean = TraceOverview.phaseColumns(phase: values, amplitude: weights, range: first ..< last, points: points)
            return (mean, mean)
        }
        return SignalTraces.envelope(values, range: first ..< last, points: points)
    }

    private func draw(_ context: GraphicsContext, size: CGSize) {
        let points = max(Int(size.width), 1)
        guard overview.sampleCount > 1 else { return }
        let band = columns(points: points)
        var low: Float = .infinity
        var high: Float = -.infinity
        for v in band.minimum where v.isFinite { low = min(low, v) }
        for v in band.maximum where v.isFinite { high = max(high, v) }
        if weights != nil {
            // Phase always spans -π to π, so a flat phase reads as flat.
            low = -.pi
            high = .pi
        }
        guard low.isFinite, high.isFinite else { return }
        let range = max(high - low, 1e-9)
        var path = Path()
        let count = min(band.minimum.count, band.maximum.count)
        for column in 0 ..< count where band.minimum[column].isFinite && band.maximum[column].isFinite {
            let x = CGFloat(column) * size.width / CGFloat(max(count, 1))
            let y0 = size.height * CGFloat(1 - (band.maximum[column] - low) / range)
            let y1 = size.height * CGFloat(1 - (band.minimum[column] - low) / range)
            if weights != nil {
                path.addRect(CGRect(x: x - 0.75, y: y0 - 0.75, width: 1.5, height: max(y1 - y0, 0) + 1.5))
            } else {
                path.move(to: CGPoint(x: x, y: y0))
                path.addLine(to: CGPoint(x: x, y: max(y1, y0 + 0.5)))
            }
        }
        if weights != nil {
            context.fill(path, with: .color(.green))
        } else {
            context.stroke(path, with: .color(.green), lineWidth: 1)
        }
        drawTicks(context, size: size)
        drawCursors(context, size: size)
    }

    /// Symbol centers, only when zoomed in far enough to tell them apart
    /// (at least four pixels apart).
    private func drawTicks(_ context: GraphicsContext, size: CGSize) {
        guard !ticks.isEmpty else { return }
        let lower = Self.firstIndex(in: ticks) { $0 >= window.lowerBound }
        let upper = Self.firstIndex(in: ticks) { $0 > window.upperBound }
        guard upper > lower, Double(upper - lower) <= Double(size.width) / 4 else { return }
        var lines = Path()
        for t in ticks[lower ..< upper] {
            let x = CGFloat((t - window.lowerBound) / span) * size.width
            lines.move(to: CGPoint(x: x, y: 0))
            lines.addLine(to: CGPoint(x: x, y: size.height))
        }
        context.stroke(lines, with: .color(.cyan.opacity(0.45)), lineWidth: 0.6)
    }

    /// First index of a sorted array where `test` turns true (binary search).
    static func firstIndex(in sorted: [Double], where test: (Double) -> Bool) -> Int {
        var low = 0, high = sorted.count
        while low < high {
            let middle = (low + high) / 2
            if test(sorted[middle]) { high = middle } else { low = middle + 1 }
        }
        return low
    }

    private func drawCursors(_ context: GraphicsContext, size: CGSize) {
        guard let cursors, duration > 0 else { return }
        let edges = cursors.edges
        for (index, edge) in edges.enumerated() where edge >= window.lowerBound && edge <= window.upperBound {
            let x = CGFloat((edge - window.lowerBound) / span) * size.width
            var line = Path()
            line.move(to: CGPoint(x: x, y: 0))
            line.addLine(to: CGPoint(x: x, y: size.height))
            let outer = index == 0 || index == edges.count - 1
            context.stroke(line, with: .color(outer ? .yellow : .yellow.opacity(0.5)), lineWidth: outer ? 1.5 : 0.7)
        }
    }
}

/// The cursors' period and rate with uncertainties, beside the automatic
/// chip rate estimate.
private struct CursorReadout: View {
    @Bindable var inspector: InspectorController
    let analysis: FrameAnalysis
    let secondsPerPixel: Double

    var body: some View {
        let resolution = inspector.cursorResolution(secondsPerPixel: secondsPerPixel)
        HStack(alignment: .top, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Symbol cursors").font(.headline)
                if let cursors = inspector.cursors {
                    Stepper("\(cursors.cells) cells", value: cellsBinding, in: 1 ... 4_096)
                    row("Period", cursors.period(edgeResolution: resolution))
                    row("Rate", cursors.rate(edgeResolution: resolution))
                    if resolution > cursors.span / Double(max(cursors.cells, 1)) {
                        // An edge placed to a pixel wider than a whole cell
                        // says nothing about the period.
                        Text("The cursors span less than a pixel per cell here: zoom in to place them.")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                    Text("Edges placed to " + RegionMeasurement.format(resolution, .seconds))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Drag across a trace to place them.").foregroundStyle(.secondary)
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Automatic estimate").font(.headline)
                row("Chip rate", analysis.measurement.symbolRate)
                if let z = inspector.cursors?.agreement(with: analysis.measurement.symbolRate, edgeResolution: resolution) {
                    Text(String(format: "Difference %.1f σ (%@)", z, abs(z) <= 2 ? "agrees" : "does not agree"))
                        .font(.caption)
                        .foregroundStyle(abs(z) <= 2 ? Color.secondary : Color.orange)
                }
                if let rate = analysis.measurement.symbolRate.value?.value {
                    Button("Set Cursors from Estimate") {
                        let start = inspector.cursors?.start ?? 0
                        let cells = inspector.cursors?.cells ?? 16
                        let placed = SymbolCursors(start: start, rate: rate, cells: cells)
                        inspector.cursors = placed
                        inspector.zoomTraces(to: placed)
                    }
                    .controlSize(.small)
                }
            }
        }
    }

    private var cellsBinding: Binding<Int> {
        let inspector = inspector
        return Binding(
            get: { inspector.cursors?.cells ?? 1 },
            set: { cells in
                guard let old = inspector.cursors else { return }
                inspector.cursors = SymbolCursors(start: old.start, end: old.end, cells: cells)
            }
        )
    }

    private func row(_ name: String, _ parameter: Parameter) -> some View {
        let text = RegionMeasurement.format(parameter)
        let shown: String = text.uncertainty.isEmpty ? text.value : text.value + " ± " + text.uncertainty
        return HStack {
            Text(name).frame(width: 80, alignment: .leading)
            Text(shown).monospacedDigit()
        }
        .font(.callout)
    }
}

/// Carrier and symbol lock: the loop choices, their bandwidths, and what
/// they measured.
private struct LockPanel: View {
    @Bindable var inspector: InspectorController
    let analysis: FrameAnalysis

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Carrier and symbol lock").font(.headline)
            HStack(spacing: 12) {
                Picker("Carrier", selection: $inspector.lockSettings.carrier) {
                    ForEach(CarrierLoopChoice.allCases) { choice in Text(choice.title).tag(choice) }
                }
                .frame(width: 240)
                .help("A Costas loop follows the carrier's phase and frequency so phase-shift keying shows steady symbols. Automatic runs the BPSK loop when the channel measures as PSK.")
                Picker("Symbol timing", selection: $inspector.lockSettings.timing) {
                    ForEach(TimingLoopChoice.allCases) { choice in Text(choice.title).tag(choice) }
                }
                .frame(width: 260)
                .help("A timing loop finds the center of each symbol. Gardner needs two samples per symbol and works before the carrier is locked; Mueller and Muller decides each symbol, so it wants the carrier locked.")
                if inspector.isWorking { ProgressView().controlSize(.small) }
            }
            HStack(spacing: 16) {
                NumberSlider(title: "Carrier loop", value: percent(\.carrierBandwidth), range: 0.2 ... 10, step: 0.1, logarithmic: true,
                             unit: "%", decimals: 1,
                             help: "Loop bandwidth as a percent of the symbol rate. Narrower: steadier phase, but slower to lock and pulls in less offset. Wider: locks fast and follows drift, but jitters more.")
                    .frame(width: 320)
                NumberSlider(title: "Timing loop", value: percent(\.timingBandwidth), range: 0.2 ... 10, step: 0.1, logarithmic: true,
                             unit: "%", decimals: 1,
                             help: "Loop bandwidth as a percent of the symbol rate. Narrower: steadier symbol centers and a more precise rate, but slower to settle on short bursts.")
                    .frame(width: 320)
            }
            if let lock = inspector.signalLock {
                HStack(alignment: .top, spacing: 24) {
                    if let carrier = lock.carrier { carrierReadout(carrier) }
                    if let timing = lock.timing { timingReadout(timing) }
                }
                ForEach(lock.notes, id: \.self) { note in
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .onChange(of: inspector.lockSettings) { Task { await inspector.updateLock() } }
    }

    private func percent(_ key: WritableKeyPath<LockSettings, Double>) -> Binding<Double> {
        let inspector = inspector
        return Binding(
            get: { inspector.lockSettings[keyPath: key] * 100 },
            set: { inspector.lockSettings[keyPath: key] = min(max($0 / 100, LockSettings.bandwidthRange.lowerBound),
                                                              LockSettings.bandwidthRange.upperBound) }
        )
    }

    private func carrierReadout(_ carrier: CarrierRecovery) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(carrier.settings.order.title).font(.subheadline.weight(.semibold))
            Text(lockText(carrier))
            row("Carrier", carrier.carrier, suffix: " from the box center")
            row("Drift", carrier.drift)
            row("Phase jitter", carrier.phaseJitter)
        }
        .font(.callout)
    }

    private func timingReadout(_ timing: SymbolTiming) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(timing.settings.detector.title + " timing loop").font(.subheadline.weight(.semibold))
            Text("\(timing.strobeCount) symbol centers")
            row("Symbol rate", timing.symbolRate)
            row("Edge fit", analysis.measurement.symbolRate)
            if let mine = timing.symbolRate.value, let edges = analysis.measurement.symbolRate.value {
                let u = quadratureSum(mine.standardUncertainty, edges.standardUncertainty)
                if u > 0 {
                    let z = (mine.value - edges.value) / u
                    Text(String(format: "Difference %.1f σ (%@)", z, abs(z) <= 2 ? "agrees" : "does not agree"))
                        .font(.caption)
                        .foregroundStyle(abs(z) <= 2 ? Color.secondary : Color.orange)
                }
            }
            row("Timing jitter", timing.timingJitter, suffix: " of a symbol")
        }
        .font(.callout)
    }

    private func lockText(_ carrier: CarrierRecovery) -> String {
        let locked = carrier.lockedFrom.compactMap { $0 }
        guard !locked.isEmpty else { return "Not locked: try a wider loop, or check the modulation." }
        let first = carrier.lockedFrom.firstIndex { $0 != nil } ?? 0
        let bursts = analysis.measurement.search.bursts
        let start = first < bursts.count ? bursts[first].start : 0
        let time = RegionMeasurement.format(Double((locked.first ?? start) - start) / carrier.sampleRate, .seconds)
        return String(format: "Locked %.0f%% of the burst time; ", 100 * carrier.lockedFraction) + "first lock \(time) into its burst"
    }

    private func row(_ name: String, _ parameter: Parameter, suffix: String = "") -> some View {
        let text = RegionMeasurement.format(parameter)
        let value: String
        if let reason = text.reason, parameter.value == nil {
            value = reason
        } else {
            value = (text.uncertainty.isEmpty ? text.value : text.value + " ± " + text.uncertainty) + suffix
        }
        return HStack {
            Text(name).frame(width: 96, alignment: .leading)
            Text(value).monospacedDigit()
        }
    }
}

/// IQ points scaled to unit RMS.
private struct ConstellationPlot: View {
    let points: [ConstellationPoint]

    var body: some View {
        Canvas { context, size in
            let scale = min(size.width, size.height) / 4.5
            let middle = CGPoint(x: size.width / 2, y: size.height / 2)
            var axes = Path()
            axes.move(to: CGPoint(x: 0, y: middle.y))
            axes.addLine(to: CGPoint(x: size.width, y: middle.y))
            axes.move(to: CGPoint(x: middle.x, y: 0))
            axes.addLine(to: CGPoint(x: middle.x, y: size.height))
            context.stroke(axes, with: .color(.gray.opacity(0.5)), lineWidth: 0.5)
            for point in points {
                let x = middle.x + CGFloat(point.i) * scale
                let y = middle.y - CGFloat(point.q) * scale
                context.fill(Path(CGRect(x: x - 1, y: y - 1, width: 2, height: 2)), with: .color(.green.opacity(0.6)))
            }
        }
        .background(Color.black.opacity(0.85))
    }
}

/// Bursts, modulation and the evidence for it: the measurements the app
/// may always show, decoded or not.
private struct EvidenceView: View {
    let analysis: FrameAnalysis

    var body: some View {
        let m = analysis.measurement
        VStack(alignment: .leading, spacing: 4) {
            Text("Measured").font(.headline)
            Text("\(m.search.bursts.count) burst\(m.search.bursts.count == 1 ? "" : "s")\(m.search.keyed ? ", keyed" : "")")
            Text("Modulation: " + (m.modulation?.rawValue.uppercased() ?? "unknown"))
            if m.tones.count == 2 {
                Text("Tones: " + FrequencyFormatting.string(hertz: m.tones[0]) + ", " + FrequencyFormatting.string(hertz: m.tones[1]))
            } else if m.modulation == .psk, let offset = m.tones.first {
                Text("Carrier offset removed: " + FrequencyFormatting.string(hertz: offset))
            }
            if let evidence = m.evidence {
                Text(Self.describe(evidence))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.callout)
    }

    /// The modulation evidence in words, not as a raw value dump.
    static func describe(_ e: ModulationEvidence) -> String {
        var lines: [String] = []
        lines.append(String(format: "Amplitude inside the bursts varies by %.0f%% of its mean.", 100 * e.amplitudeSpread))
        lines.append(String(format: "It drops back to the noise for %.0f%% of each burst (on/off keying does this; ASK, FSK and PSK do not).",
                            100 * e.offFraction))
        lines.append(String(format: "Frequency: two clusters %.1f spreads apart, the smaller holding %.0f%% of samples (FSK shows two clear tones).",
                            e.toneSeparation, 100 * e.smallerToneShare))
        lines.append(String(format: "Squared-signal line %.2f of 1 (BPSK leaves a strong one).", e.squaredLine))
        return lines.joined(separator: " ")
    }
}

// MARK: Bits

/// The Bits tab: slicer and line code choices, the frames, their structure
/// and any CRC that fits, and export when Save decoded bits is on.
struct BitsPanel: View {
    let station: StationController
    @Bindable var inspector: InspectorController
    @State private var rateText = ""
    @State private var confirmingSave = false
    @State private var exportError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            controls
            if let analysis = inspector.frameAnalysis {
                outcome(analysis)
            } else {
                Text("Bits are decoded only where the privacy blocklist allows, and only when the RF frequency is known. They are shown here and forgotten when the window closes unless saving decoded bits is allowed in Settings > Files.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            saving
        }
        .alert("Save decoded bits?", isPresented: $confirmingSave) {
            Button("Turn On") { station.historySettings.saveDecodedBits = true }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(BitsSaving.warning)
        }
        .alert("Could not export the bits", isPresented: Binding(get: { exportError != nil }, set: { if !$0 { exportError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(exportError ?? "")
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 8) {
            firstRow
            HStack(spacing: 12) {
                Picker("Chip timing", selection: $inspector.bitsSettings.slicer.timingLoop) {
                    Text("Run lengths").tag(TimingDetector?.none)
                    ForEach(TimingDetector.allCases, id: \.self) { d in Text(d.title + " loop").tag(TimingDetector?.some(d)) }
                }
                .frame(width: 280)
                .help("Run lengths: cut each run between threshold crossings into whole chips. A timing loop: read one chip at each symbol center it finds, which copes better with long runs and a slowly changing rate.")
                Toggle("Track carrier (PSK)", isOn: $inspector.bitsSettings.slicer.carrierLoop)
                    .help("PSK only: follow the carrier with a Costas loop instead of taking out one fixed offset, so a drifting transmitter still slices cleanly.")
            }
        }
    }

    private var firstRow: some View {
        HStack(spacing: 12) {
            Picker("Modulation", selection: $inspector.bitsSettings.slicer.modulation) {
                Text("Automatic").tag(FrameModulation?.none)
                ForEach(FrameModulation.allCases, id: \.self) { m in Text(m.rawValue.uppercased()).tag(FrameModulation?.some(m)) }
            }
            .frame(width: 200)
            Picker("Line code", selection: $inspector.lineCode) {
                ForEach(LineCodeChoice.allCases) { code in Text(code.rawValue).tag(code) }
            }
            .frame(width: 240)
            TextField("Chip rate", text: $rateText, prompt: Text("measured"))
                .frame(width: 110)
                .onSubmit { applyRate() }
            Toggle("Invert", isOn: $inspector.bitsSettings.slicer.invert)
            Toggle("LSB first", isOn: $inspector.lsbFirst)
            Button("Decode") {
                applyRate()
                Task { await inspector.analyzeFrames() }
            }
            .buttonStyle(.borderedProminent)
            .disabled(inspector.isWorking)
        }
    }

    private func applyRate() {
        let value = Double(rateText.trimmingCharacters(in: .whitespaces))
        inspector.bitsSettings.slicer.symbolRate = (value ?? 0) > 0 ? value : nil
    }

    @ViewBuilder
    private func outcome(_ analysis: FrameAnalysis) -> some View {
        switch analysis.bits {
        case .blocked(let reasons):
            Label("Not decoded: " + reasons.joined(separator: "; ") + ". The measurements in the Traces tab are still shown.",
                  systemImage: "hand.raised")
                .foregroundStyle(.orange)
        case .failed(let reason):
            Label("Not decoded: " + reason, systemImage: "exclamationmark.triangle")
                .foregroundStyle(.orange)
        case .decoded(let frames):
            FrameList(frames: frames, sampleRate: inspector.extract?.sampleRate ?? 1)
            if let structure = analysis.structure { StructureView(structure: structure) }
            CRCView(matches: analysis.crcMatches)
        }
    }

    private var saving: some View {
        HStack(spacing: 10) {
            #if os(macOS)
            if !station.historySettings.saveDecodedBits {
                Text("Saving decoded bits is off.").foregroundStyle(.secondary)
                OpenSettingsButton(controller: station, title: "Change…", tab: .files)
            }
            #else
            Toggle("Save decoded bits", isOn: Binding(
                get: { station.historySettings.saveDecodedBits },
                set: { on in
                    if on { confirmingSave = true } else { station.historySettings.saveDecodedBits = false }
                }
            ))
            .help("Off by default. Turning it on shows a warning first.")
            #endif
            Spacer()
            Button("Export CSV…") { export(csv: true) }
                .disabled(!canExport)
            Button("Export for Wireshark…") { export(csv: false) }
                .disabled(!canExport)
        }
    }

    private var canExport: Bool {
        station.historySettings.saveDecodedBits && !(inspector.frameAnalysis?.bits.messages.isEmpty ?? true)
    }

    private func export(csv: Bool) {
        #if os(macOS)
        do {
            let data: Data = csv ? Data(try inspector.bitsCSV().utf8) : try inspector.bitsPcap()
            let panel = NSSavePanel()
            panel.title = csv ? "Export Bits as CSV" : "Export Bits for Wireshark"
            panel.nameFieldStringValue = "bits-inspector-\(inspector.id)." + (csv ? "csv" : "pcap")
            guard panel.runModal() == .OK, let url = panel.url else { return }
            try data.write(to: url, options: .atomic)
        } catch FrameExport.ExportError.savingOff {
            exportError = "Save decoded bits is off."
        } catch {
            exportError = error.localizedDescription
        }
        #endif
    }
}

/// One line per frame: start, chips, bits, hex.
private struct FrameList: View {
    let frames: [FrameMessage]
    let sampleRate: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(frames.count) frame\(frames.count == 1 ? "" : "s")").font(.headline)
            ForEach(frames) { frame in
                Text(line(frame))
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
            }
        }
    }

    private func line(_ frame: FrameMessage) -> String {
        let start = String(format: "%8.2f ms", Double(frame.start) / sampleRate * 1_000)
        let errors = frame.codeErrors > 0 ? "  \(frame.codeErrors) code errors" : ""
        return "#\(frame.index)  \(start)  \(frame.chipCount) chips  \(frame.bits.count) bits  \(frame.bits.hexString)\(errors)"
    }
}

private struct StructureView: View {
    let structure: FrameStructure

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Structure").font(.headline)
            Text("Preamble: \(structure.preambleBits) alternating bits")
            if !structure.commonStart.isEmpty {
                Text("Common start: \(structure.commonStart.bitString)").font(.system(.callout, design: .monospaced))
            }
            Text(String(format: "%.1f copies per packet", structure.copiesPerPacket))
            row("Copy gap", structure.copyGap)
            row("Packet interval", structure.packetInterval)
            row("Burst length", structure.burstDuration)
        }
        .font(.callout)
    }

    private func row(_ name: String, _ parameter: Parameter) -> some View {
        let text = RegionMeasurement.format(parameter)
        let shown: String = text.uncertainty.isEmpty ? text.value : text.value + " ± " + text.uncertainty
        return Text(name + ": " + shown)
    }
}

private struct CRCView: View {
    let matches: [CRCMatch]

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("CRC").font(.headline)
            if matches.isEmpty {
                Text("No preset CRC fits every frame.").foregroundStyle(.secondary)
            }
            ForEach(matches) { match in
                Text(describe(match))
            }
        }
        .font(.callout)
    }

    private func describe(_ match: CRCMatch) -> String {
        let luck = String(format: "%.1g", match.chanceOfLuck)
        return "\(match.parameters.name) over bits \(match.dataStart)… fits \(match.messages) frames (\(match.distinctMessages) different); chance by luck \(luck)"
    }
}
#endif

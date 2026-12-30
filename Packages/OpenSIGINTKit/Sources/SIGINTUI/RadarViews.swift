// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(SwiftUI) && canImport(Charts)
import Charts
import SIGINTCore
import SIGINTMeasure
import SIGINTRadar
import SwiftUI

// MARK: Menu

/// The Radar menu's items (the menu itself is in `StationCommands`).
public struct RadarMenuItems: View {
    let controller: StationController
    @Environment(\.openWindow) private var openWindow

    public init(controller: StationController) { self.controller = controller }

    public var body: some View {
        Button("Radar Analysis Window") { openWindow(id: RadarWindow.windowID, value: controller.radar.selectionID ?? 0) }
            .keyboardShortcut("r", modifiers: [.command, .option])
        Divider()
        AnalyzeSelectionAsRadarButton(controller: controller, hasShortcut: false)
        Button("Analyze Recent Signal as Radar") {
            openWindow(id: RadarWindow.windowID, value: 0)
            Task { await controller.analyzeRecentAsRadar() }
        }
        .disabled(!controller.canAnalyzeRecentAsRadar)
        Button("Stop Radar Analysis") { controller.radar.stop() }
            .disabled(!controller.radar.isWorking)
        Divider()
        Button("Save Pulse Table and Reports") { _ = controller.exportRadarAnalysis() }
            .disabled(controller.radar.analysis == nil)
        Divider()
        Button("Start Labeling") {
            openWindow(id: RadarWindow.windowID, value: controller.radar.selectionID ?? 0)
            controller.radar.startLabeling()
        }
        .disabled(controller.radar.analysis == nil)
        Button("Save Labeled Clip") { _ = controller.saveLabeledClip() }
            .disabled(!controller.radar.canSaveClip)
        Button("Score Against Recording Labels") {
            openWindow(id: RadarWindow.windowID, value: controller.radar.selectionID ?? 0)
            _ = controller.scoreAgainstRecordingLabels()
        }
        .disabled(!controller.canScoreAgainstRecordingLabels)
        Button("Clear Radar Results") { controller.radar.clear() }
            .disabled(controller.radar.analysis == nil)
    }
}

/// "Analyze Selection as Radar" for the Analysis and Radar menus. Opens the
/// box's own Radar Analysis window; with several boxes it lists them.
public struct AnalyzeSelectionAsRadarButton: View {
    let controller: StationController
    /// One of the two menus shows the shortcut, so it is not claimed twice.
    var hasShortcut = true
    @Environment(\.openWindow) private var openWindow

    public init(controller: StationController) { self.controller = controller }

    init(controller: StationController, hasShortcut: Bool) {
        self.controller = controller
        self.hasShortcut = hasShortcut
    }

    public var body: some View {
        SelectionCommand(controller: controller, title: "Analyze Selection as Radar",
                         shortcut: hasShortcut ? KeyboardShortcut("a", modifiers: [.command, .option]) : nil) { id in
            openWindow(id: RadarWindow.windowID, value: controller.openRadar(forSelection: id))
            Task { await controller.analyzeSelectionAsRadar(id: id) }
        }
    }
}

// MARK: Window

/// The Radar Analysis window: the radar emitters found in a selection or
/// in the newest signal, their pulses, plots and derived parameters.
struct RadarWindow: View {
    static let windowID = "radar"
    let controller: StationController
    /// The box it shows, by number, or 0 for the newest signal.
    let id: Int
    #if os(macOS)
    @Environment(\.controlActiveState) private var activeState
    #endif

    var body: some View {
        if let workspace = controller.radarWorkspace(id: id) {
            content(workspace)
        } else {
            Text("\(WaterfallSelection.name(id)) has been deleted. Draw a box on the waterfall and analyze it.")
                .foregroundStyle(.secondary)
                .padding()
        }
    }

    private func content(_ workspace: RadarWorkspace) -> some View {
        VStack(spacing: 0) {
            RadarHeader(controller: controller, workspace: workspace)
            Divider()
            if let analysis = workspace.analysis {
                RadarResults(controller: controller, workspace: workspace, analysis: analysis)
            } else {
                RadarEmptyState(workspace: workspace)
            }
        }
        .navigationTitle(workspace.windowTitle)
        .onAppear { workspace.windowOpened() }
        .onDisappear { controller.radarWindowClosed(id: id) }
        #if os(macOS)
        // The Radar menu acts on the window used last.
        .onChange(of: activeState) { _, state in
            if state == .key { controller.currentRadarID = id }
        }
        #endif
    }
}

private struct RadarHeader: View {
    let controller: StationController
    @Bindable var workspace: RadarWorkspace
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        HStack(spacing: 12) {
            if let id = workspace.selectionID { SelectionBadge(controller: controller, id: id) }
            VStack(alignment: .leading, spacing: 2) {
                Text(workspace.title).font(.headline)
                if workspace.analysis != nil {
                    // (Without results, the empty state says it.)
                    if let problem = workspace.problem {
                        Label(problem, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    } else if workspace.isWorking {
                        Text("Now analyzing: " + workspace.requestDescription).font(.caption)
                    }
                }
                if let analysis = workspace.analysis {
                    Text(summary(analysis)).font(.caption).foregroundStyle(.secondary)
                }
                if let analysis = workspace.analysis, analysis.unmeasuredFrequencies > 0 {
                    Text("\(counted(analysis.unmeasuredFrequencies, "weaker signal")) not measured: too many for one analysis. Use a shorter or narrower selection.")
                        .font(.caption).foregroundStyle(.orange)
                }
                // (A few always sit at the edge; the notes count those.)
                if let analysis = workspace.analysis, analysis.outsidePulses > analysis.pulses.count / 20 {
                    Text("\(analysis.outsidePulses) pulses from a signal outside the band were left out. Widen the band to measure it.")
                        .font(.caption).foregroundStyle(.orange)
                }
            }
            Spacer()
            if workspace.isWorking {
                ProgressView().controlSize(.small)
                if let started = workspace.workStarted {
                    Text(started, style: .timer).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                }
                Button("Stop") { workspace.stop() }
                    .keyboardShortcut(.cancelAction)
                    .help("Stop this analysis and free its memory. Earlier results stay.")
            }
            if let id = workspace.selectionID {
                Button("Inspect") {
                    if let window = controller.showInspector(forSelection: id) { openWindow(id: InspectorScene.windowID, value: window) }
                }
                .disabled(!controller.canShowInspector(forSelection: id))
                .help("Shows this window's box in its Inspector.")
                Button("Analyze Again") { Task { await controller.analyzeSelectionAsRadar(id: id) } }
                    .disabled(workspace.isWorking || controller.selection(id: id) == nil)
                    .help("Analyze this window's box again. To analyze another box, choose it in the Radar menu.")
            } else {
                Menu("Analyze Selection") {
                    ForEach(controller.selections) { item in
                        Button(item.summary) {
                            openWindow(id: RadarWindow.windowID, value: controller.openRadar(forSelection: item.id))
                            Task { await controller.analyzeSelectionAsRadar(id: item.id) }
                        }
                    }
                }
                .fixedSize()
                .disabled(controller.selections.isEmpty)
                .help("Choose a box drawn on the waterfall. It is analyzed in a window of its own.")
                NumberSlider(title: "Recent", value: $workspace.recentSeconds, range: 1 ... 60, step: 1, unit: "s",
                             help: "How much of the newest raw signal Analyze Recent takes. Longer catches more scans of a rotating radar (a scan period needs at least three beam hits) but takes longer to analyze.")
                    .frame(width: 220)
                Button("Analyze Recent") { Task { await controller.analyzeRecentAsRadar() } }
                    .disabled(!controller.canAnalyzeRecentAsRadar)
                    .help("Analyze the newest raw signal in the analysis band, or the whole capture when the band is automatic.")
            }
            Button("Save") { _ = controller.exportRadarAnalysis(workspace) }
                .disabled(workspace.analysis == nil)
                .help("Save three files in the recordings folder: the pulse table (.csv), what its columns refer to (.json), and one observation per emitter (.observations.json).")
        }
        .padding(10)
    }

    private func summary(_ analysis: RadarAnalysis) -> String {
        var parts: [String] = []
        if analysis.emitters.isEmpty {
            parts.append("No clear radar")
            parts.append(counted(analysis.pulses.count, "pulse or spike", "pulses or spikes"))
        } else {
            parts.append(counted(analysis.emitters.count, "radar emitter"))
            parts.append("\(analysis.emitterPulseCount) of \(analysis.pulses.count) pulses in emitters")
        }
        parts.append(String(format: "%.1f s", analysis.duration))
        parts.append(FrequencyFormatting.string(hertz: analysis.band.upperBound - analysis.band.lowerBound) + " band")
        if analysis.clippedPulseCount > 0 { parts.append("\(analysis.clippedPulseCount) clipped") }
        if let saved = workspace.lastExport { parts.append("saved " + saved.lastPathComponent) }
        return parts.joined(separator: " · ")
    }
}

private struct RadarEmptyState: View {
    let workspace: RadarWorkspace

    var body: some View {
        VStack(spacing: 8) {
            Spacer()
            if let problem = workspace.problem, !workspace.isWorking {
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 36)).foregroundStyle(.orange)
                Text(problem)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
            } else {
                Image(systemName: "dot.radiowaves.left.and.right").font(.system(size: 36)).foregroundStyle(.secondary)
                Text(workspace.isWorking ? "Analyzing. A crowded band can take a minute or so."
                    : "Draw a box around a radar on the waterfall and choose Analyze Selection, or analyze the most recent signal.")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: 420)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }
}

// MARK: Results

private struct RadarResults: View {
    let controller: StationController
    @Bindable var workspace: RadarWorkspace
    let analysis: RadarAnalysis

    var body: some View {
        #if os(macOS)
        HSplitView {
            RadarEmitterTable(workspace: workspace, analysis: analysis)
                .frame(minWidth: 380, idealWidth: 460)
            detail.frame(minWidth: 460)
        }
        #else
        HStack(spacing: 0) {
            RadarEmitterTable(workspace: workspace, analysis: analysis).frame(width: 400)
            Divider()
            detail
        }
        #endif
    }

    @ViewBuilder private var detail: some View {
        if let emitter = workspace.selectedEmitter {
            TabView {
                RadarSummaryView(emitter: emitter, analysis: analysis)
                    .tabItem { Text("Summary") }
                RadarPlotView(workspace: workspace, emitter: emitter)
                    .tabItem { Text("Plots") }
                RadarPulseTable(emitter: emitter)
                    .tabItem { Text("Pulses") }
                RadarIntrapulseView(workspace: workspace, emitter: emitter)
                    .tabItem { Text("Intrapulse") }
                RadarLabelsView(controller: controller, workspace: workspace, emitter: emitter)
                    .tabItem { Text("Labels") }
            }
            .padding(8)
        } else {
            RadarNotesView(analysis: analysis).padding(8)
        }
    }
}

private struct RadarEmitterRow: Identifiable {
    var id: Int
    var kind: String
    var frequency: String
    var pulseWidth: String
    var pri: String
    var scan: String
    var pulses: String
    var clipped: String
    var modulation: String

    init(_ emitter: RadarEmitter) {
        id = emitter.id
        kind = emitter.kind.name
        frequency = emitter.frequency.map { FrequencyFormatting.string(hertz: $0, decimals: 3) } ?? "?"
        let report = emitter.report
        if let train = report.pulses {
            pulseWidth = RegionMeasurement.format(train.pulseWidth).value
            let mean = RegionMeasurement.format(train.pri.meanPRI).value
            pri = train.pri.pattern.rawValue + ", " + mean
            pulses = String(train.pulseCount)
        } else if let sweep = report.sweep {
            pulseWidth = "—"
            pri = "sweep " + RegionMeasurement.format(sweep.repetitionInterval).value
            pulses = String(sweep.sweeps) + " sweeps"
        } else {
            pulseWidth = "—"
            pri = "—"
            pulses = "—"
        }
        var scanText = "—"
        if let scan = report.scan, scan.type != .unknown {
            scanText = scan.type.rawValue
            if let period = scan.period.value { scanText += String(format: " %.2f s", period.value) }
        }
        scan = scanText
        let count = emitter.clippedPulseCount
        clipped = count > 0 ? String(count) : ""
        modulation = emitter.intrapulse?.verdict.name ?? "—"
    }
}

private struct RadarEmitterTable: View {
    @Bindable var workspace: RadarWorkspace
    let analysis: RadarAnalysis

    var body: some View {
        let rows: [RadarEmitterRow] = analysis.emitters.map { RadarEmitterRow($0) }
        VStack(alignment: .leading, spacing: 4) {
            Table(rows, selection: $workspace.selectedEmitterID) {
                TableColumn("#") { (row: RadarEmitterRow) in Text(String(row.id)) }.width(24)
                TableColumn("Type") { (row: RadarEmitterRow) in Text(row.kind) }.width(88)
                TableColumn("Frequency") { (row: RadarEmitterRow) in Text(row.frequency).monospacedDigit() }
                TableColumn("PW") { (row: RadarEmitterRow) in Text(row.pulseWidth).monospacedDigit() }.width(70)
                TableColumn("PRI") { (row: RadarEmitterRow) in Text(row.pri).monospacedDigit() }
                TableColumn("Scan") { (row: RadarEmitterRow) in Text(row.scan) }
                TableColumn("Intrapulse") { (row: RadarEmitterRow) in Text(row.modulation) }
                TableColumn("Pulses") { (row: RadarEmitterRow) in Text(row.pulses).monospacedDigit() }.width(56)
                TableColumn("Clipped") { (row: RadarEmitterRow) in Text(row.clipped).foregroundStyle(.red) }.width(50)
            }
            if !analysis.otherReports.isEmpty {
                Text("\(counted(analysis.otherReports.count, "other signal")) in the band \(analysis.otherReports.count == 1 ? "is" : "are") not radar-like (carriers, bursts or impulses).")
                    .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 6)
            }
        }
    }
}

// MARK: Summary

private struct RadarSummaryView: View {
    let emitter: RadarEmitter
    let analysis: RadarAnalysis

    var body: some View {
        let measured: [MeasurementRow] = RegionMeasurement.rows(emitter.report, duration: analysis.time.upperBound - analysis.time.lowerBound)
            + extraRows(emitter.report)
        List {
            Section("Measured") {
                ForEach(measured) { row in
                    RadarValueRow(name: row.name, value: row.value, uncertainty: row.uncertainty, note: row.note)
                }
            }
            Section("Derived radar parameters") {
                ForEach(emitter.derived) { item in
                    let text = RegionMeasurement.format(item.value)
                    RadarValueRow(name: item.name, value: text.value, uncertainty: text.uncertainty, note: text.reason ?? item.basis)
                }
            }
            if !emitter.report.notes.isEmpty || !analysis.notes.isEmpty {
                Section("Notes") {
                    ForEach(Array((emitter.report.notes + analysis.notes).enumerated()), id: \.offset) { item in
                        Text(item.element).font(.callout)
                    }
                }
            }
        }
    }

    /// PRI and scan details the inspector's rows leave out.
    private func extraRows(_ report: SignalReport) -> [MeasurementRow] {
        let signal = "Signal \(report.id)"
        var rows: [MeasurementRow] = []
        func add(_ name: String, _ parameter: Parameter, note: String = "") {
            let text = RegionMeasurement.format(parameter)
            rows.append(MeasurementRow(signal: signal, name: name, value: text.value, uncertainty: text.uncertainty,
                                       note: text.reason ?? note))
        }
        if let train = report.pulses {
            rows += RegionMeasurement.staggerRows(train.pri.staggerLevels, signal: signal)
            for (index, dwell) in train.pri.dwells.enumerated() {
                add("Dwell \(index + 1) PRI", .measured(dwell.pri), note: "\(dwell.pulses) pulses from \(String(format: "%.3f s", dwell.start))")
            }
            if train.pri.pattern == .jitter { add("Jitter", train.pri.jitterPercent) }
            if let chirp = train.intrapulseChirpRate.value, abs(chirp.value) < 2 * chirp.standardUncertainty || chirp.value == 0 {
                rows.append(MeasurementRow(signal: signal, name: "Intrapulse chirp", value: "none measured", uncertainty: "",
                                           note: "any chirp is lost in the noise, or the pulses are too short to show one"))
            } else {
                add("Intrapulse chirp", train.intrapulseChirpRate, note: "median over pulses")
            }
            add("Pulse-to-pulse frequency spread", train.pulseToPulseFrequencySpread,
                note: "scatter of the pulses' frequencies; a radar that hops in frequency has a much larger one")
            rows.append(MeasurementRow(signal: signal, name: "PRI pattern", value: train.pri.pattern.rawValue, uncertainty: "",
                                       note: train.pri.explanation))
        }
        if let scan = report.scan {
            add("Scan period", scan.period, note: scan.type.rawValue)
            add("Illumination time (3 dB)", scan.illuminationTime, note: "\(scan.beamHits) beam hits")
            if scan.type == .conical { add("Conical modulation depth", scan.modulationDepth) }
            rows.append(MeasurementRow(signal: signal, name: "Scan", value: scan.type.rawValue, uncertainty: "", note: scan.explanation))
        }
        return rows
    }
}

private struct RadarValueRow: View {
    let name: String
    let value: String
    let uncertainty: String
    let note: String

    var body: some View {
        // The note has its own line: beside the numbers it had no room and
        // pushed the uncertainty off the edge of a narrow window.
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(name).frame(maxWidth: .infinity, alignment: .leading)
                Text(value).monospacedDigit().multilineTextAlignment(.trailing)
                Text(uncertainty.isEmpty ? "" : "± " + uncertainty).monospacedDigit().foregroundStyle(.secondary)
                    .fixedSize()
                    .frame(width: 100, alignment: .leading)
            }
            if !note.isEmpty { Text(note).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
        }
        .help(note)
    }
}

private struct RadarNotesView: View {
    let analysis: RadarAnalysis

    var body: some View {
        List {
            Section("Notes") {
                ForEach(Array(analysis.notes.enumerated()), id: \.offset) { item in Text(item.element) }
            }
        }
    }
}

// MARK: Plots

private struct RadarPlotView: View {
    @Bindable var workspace: RadarWorkspace
    let emitter: RadarEmitter

    /// Most points drawn; longer trains are thinned evenly.
    static let maximumPoints = 5_000

    var body: some View {
        let kind = workspace.plotKind
        VStack(alignment: .leading, spacing: 6) {
            Picker("Plot", selection: $workspace.plotKind) {
                ForEach(RadarPlotKind.allCases) { k in Text(k.rawValue).tag(k) }
            }
            .frame(maxWidth: 320)
            Text(kind.help).font(.caption).foregroundStyle(.secondary)
            if emitter.kind == .swept {
                Text("A sweep has no pulses to plot; its measurements are in the Summary.")
                    .foregroundStyle(.secondary)
                Spacer()
            } else if kind.isHistogram {
                RadarHistogramChart(kind: kind, bins: RadarPlots.histogram(kind, pulses: emitter.pulses))
            } else {
                RadarScatterChart(kind: kind, points: Self.thinned(RadarPlots.points(kind, pulses: emitter.pulses)))
            }
        }
        .padding(6)
    }

    static func thinned(_ points: [RadarPlotPoint]) -> [RadarPlotPoint] {
        guard points.count > maximumPoints else { return points }
        let stride = Double(points.count) / Double(maximumPoints)
        var result: [RadarPlotPoint] = []
        result.reserveCapacity(maximumPoints)
        for i in 0 ..< maximumPoints { result.append(points[Int(Double(i) * stride)]) }
        return result
    }
}

private struct RadarScatterChart: View {
    let kind: RadarPlotKind
    let points: [RadarPlotPoint]

    var body: some View {
        Chart(points) { (point: RadarPlotPoint) in
            PointMark(x: .value(kind.axes.x, point.x), y: .value(kind.axes.y, point.y))
                .symbolSize(10)
                .foregroundStyle(point.clipped ? Color.red : Color.accentColor)
        }
        .chartXAxisLabel(kind.axes.x)
        .chartYAxisLabel(kind.axes.y)
        .chartYScale(domain: .automatic(includesZero: false))
    }
}

private struct RadarHistogramChart: View {
    let kind: RadarPlotKind
    let bins: [RadarHistogramBin]

    var body: some View {
        Chart {
            ForEach(bins) { (bin: RadarHistogramBin) in
                BarMark(x: .value("Interval (µs)", bin.interval * 1e6), y: .value("Count", bin.count), width: .fixed(2))
                    .foregroundStyle(Color.accentColor)
            }
            if kind == .sdif {
                ForEach(bins) { (bin: RadarHistogramBin) in
                    LineMark(x: .value("Interval (µs)", bin.interval * 1e6), y: .value("Threshold", bin.threshold))
                        .foregroundStyle(Color.orange)
                }
            }
        }
        .chartXAxisLabel(kind.axes.x)
        .chartYAxisLabel(kind.axes.y)
    }
}

// MARK: Pulse table

private struct RadarPulseRow: Identifiable {
    var id: Int
    var toa: String
    var width: String
    var frequency: String
    var amplitude: String
    var snr: String
    var chirp: String
    var clipped: Bool

    init(index: Int, pulse: PulseDescriptor) {
        id = index
        toa = String(format: "%.6f", pulse.timeOfArrival)
        width = String(format: "%.2f", pulse.pulseWidth * 1e6)
        frequency = FrequencyFormatting.string(hertz: pulse.frequency, decimals: 4)
        amplitude = String(format: "%.1f", pulse.amplitudeDBFS)
        snr = String(format: "%.1f", pulse.snrDB)
        chirp = pulse.chirpRate == 0 ? "" : String(format: "%.3g", pulse.chirpRate)
        clipped = pulse.clipped == true
    }
}

private struct RadarPulseTable: View {
    let emitter: RadarEmitter

    var body: some View {
        let rows: [RadarPulseRow] = emitter.pulses.enumerated().map { RadarPulseRow(index: $0.offset, pulse: $0.element) }
        Table(rows) {
            TableColumn("TOA (s)") { (row: RadarPulseRow) in Text(row.toa).monospacedDigit() }
            TableColumn("PW (µs)") { (row: RadarPulseRow) in Text(row.width).monospacedDigit() }
            TableColumn("Frequency") { (row: RadarPulseRow) in Text(row.frequency).monospacedDigit() }
            TableColumn("Level (dBFS)") { (row: RadarPulseRow) in
                Text(row.amplitude).monospacedDigit().foregroundStyle(row.clipped ? Color.red : Color.primary)
            }
            TableColumn("SNR (dB)") { (row: RadarPulseRow) in Text(row.snr).monospacedDigit() }
            TableColumn("Chirp (Hz/s)") { (row: RadarPulseRow) in Text(row.chirp).monospacedDigit() }
            TableColumn("Clipped") { (row: RadarPulseRow) in Text(row.clipped ? "yes" : "") }
        }
    }
}
// MARK: Intrapulse

/// What a plot of one pulse's inside shows.
enum IntrapulsePlot: String, CaseIterable, Identifiable {
    case frequency = "Frequency"
    case phase = "Phase"
    case amplitude = "Amplitude"

    var id: String { rawValue }

    var axis: String {
        switch self {
        case .frequency: return "Offset from carrier (kHz)"
        case .phase: return "Phase (degrees)"
        case .amplitude: return "Amplitude (relative)"
        }
    }

    var help: String {
        switch self {
        case .frequency:
            return "Instantaneous frequency through the pulse. A chirp is a slanted line, Costas hopping a staircase in a scrambled order; phase codes show spikes at the chip boundaries. Orange: the model that won."
        case .phase:
            return "Phase through the pulse after removing the carrier. Phase codes show flat chips at different phases; orange is the code that won, lined up with the measured phase."
        case .amplitude:
            return "Envelope through the pulse, relative to its mean. Dips at chip boundaries come from the receiver's limited bandwidth."
        }
    }
}

/// One point of an intrapulse plot (a measured or a model trace).
struct IntrapulsePoint: Identifiable {
    var id: Int
    var time: Double
    var value: Double
    var series: String
}

private struct RadarIntrapulseView: View {
    @Bindable var workspace: RadarWorkspace
    let emitter: RadarEmitter
    @State private var plot: IntrapulsePlot = .phase

    var body: some View {
        if let report = emitter.intrapulse {
            content(report)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Text("No intrapulse analysis for this emitter.").font(.headline)
                Text("It needs pulses of at least 8 samples at 6 dB or more over the noise, cut neither by the start nor the end of the signal. Raise the sample rate or the gain, or analyze a longer stretch.")
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(8)
        }
    }

    @ViewBuilder private func content(_ report: IntrapulseReport) -> some View {
        let picked: PulseIntrapulse = report.pulses.first { $0.pulseIndex == workspace.intrapulsePulse } ?? report.pulses[0]
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                verdictHeader(report)
                HStack {
                    Picker("Pulse", selection: pulseBinding(report)) {
                        ForEach(report.pulses) { (p: PulseIntrapulse) in
                            Text(String(format: "#%d at %.6f s, %.0f dB: %@", p.pulseIndex, p.timeOfArrival, p.snrDB, p.verdict.name))
                                .tag(p.pulseIndex)
                        }
                    }
                    .frame(maxWidth: 420)
                    Picker("Plot", selection: $plot) {
                        ForEach(IntrapulsePlot.allCases) { (k: IntrapulsePlot) in Text(k.rawValue).tag(k) }
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 280)
                }
                Text(plot.help).font(.caption).foregroundStyle(.secondary)
                IntrapulseChart(plot: plot, traces: picked.traces)
                    .frame(minHeight: 180)
            }
            .padding(6)
            .frame(minHeight: 300)
            List {
                Section("Models tested on this pulse (fit: share of the signal explained, 100% = as good as the noise allows)") {
                    ForEach(picked.hypotheses) { (h: IntrapulseHypothesis) in
                        HStack {
                            Text(h.name).frame(width: 200, alignment: .leading)
                            ProgressView(value: max(0, min(h.fit, 1))).frame(width: 160)
                            Text(String(format: "%.1f%%", h.fit * 100)).monospacedDigit()
                        }
                    }
                }
                Section("This pulse") {
                    Text(picked.verdict.explanation).font(.callout)
                }
            }
            .frame(minHeight: 120)
        }
    }

    private func pulseBinding(_ report: IntrapulseReport) -> Binding<Int> {
        Binding<Int>(
            get: { workspace.intrapulsePulse ?? report.pulses[0].pulseIndex },
            set: { workspace.intrapulsePulse = $0 }
        )
    }

    @ViewBuilder private func verdictHeader(_ report: IntrapulseReport) -> some View {
        let v = report.verdict
        let width: Double = emitter.report.pulses?.pulseWidth.value?.value ?? 0
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline) {
                Text(v.name).font(.title3.bold())
                Text(String(format: "fit %.0f%%, %d of %d pulses agree", v.fit * 100, report.agreeing, report.pulses.count))
                    .foregroundStyle(.secondary)
            }
            Text(details(v, width: width)).font(.callout).monospacedDigit()
            ForEach(Array(report.notes.enumerated()), id: \.offset) { item in
                Text(item.element).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func details(_ v: IntrapulseVerdict, width: Double) -> String {
        var parts: [String] = []
        if let chips = v.chips, let chip = v.chipWidth {
            parts.append(String(format: "%d %@ of %.3g µs", chips, v.kind == .frequencyHopping ? "hops" : "chips", chip * 1e6))
        }
        if let rate = v.chirpRate {
            parts.append(String(format: "chirp %.3g MHz/µs, %.0f kHz across the pulse", rate / 1e12, abs(rate) * width / 1e3))
        }
        if let order = v.hopSequence {
            parts.append("hop order " + order.map(String.init).joined(separator: " ") + (v.isCostas == true ? " (a Costas array)" : ""))
        }
        if let ratio = v.compressionRatio(pulseWidth: width), v.kind != .unmodulated, v.kind != .unknown {
            parts.append(String(format: "compression ratio %.0f", ratio))
        }
        if !v.alternatives.isEmpty { parts.append("close: " + v.alternatives.joined(separator: ", ")) }
        return parts.isEmpty ? v.explanation : parts.joined(separator: " · ")
    }
}

private struct IntrapulseChart: View {
    let plot: IntrapulsePlot
    let traces: IntrapulseTraces

    var body: some View {
        let points: [IntrapulsePoint] = Self.points(plot, traces)
        Chart(points) { (p: IntrapulsePoint) in
            LineMark(x: .value("Time (µs)", p.time), y: .value(plot.axis, p.value), series: .value("Series", p.series))
                .foregroundStyle(by: .value("Series", p.series))
                .lineStyle(Self.stroke(p.series))
        }
        .chartForegroundStyleScale(["Measured": Color.accentColor, "Model": Color.orange])
        .chartXAxisLabel("Time from the leading edge (µs)")
        .chartYAxisLabel(plot.axis)
    }

    static func stroke(_ series: String) -> StrokeStyle {
        let dash: [CGFloat] = series == "Measured" ? [] : [4, 3]
        return StrokeStyle(lineWidth: 1.5, dash: dash)
    }

    static func points(_ plot: IntrapulsePlot, _ t: IntrapulseTraces) -> [IntrapulsePoint] {
        var result: [IntrapulsePoint] = []
        let measured: [Double]
        var model: [Double]?
        switch plot {
        case .frequency:
            measured = t.frequency.map { $0 / 1e3 }
            model = t.modelFrequency.map { $0.map { $0 / 1e3 } }
        case .phase:
            measured = t.phase.map { $0 * 180 / Double.pi }
            model = t.modelPhase.map { $0.map { $0 * 180 / Double.pi } }
        case .amplitude:
            measured = t.amplitude
        }
        for (i, value) in measured.enumerated() where i < t.time.count {
            result.append(IntrapulsePoint(id: i, time: t.time[i] * 1e6, value: value, series: "Measured"))
        }
        if let model {
            for (i, value) in model.enumerated() where i < t.time.count {
                result.append(IntrapulsePoint(id: measured.count + i, time: t.time[i] * 1e6, value: value, series: "Model"))
            }
        }
        return result
    }
}

// MARK: Labels

private struct RadarLabelRow: Identifiable {
    var id: Int
    var state: String
    var toa: String
    var width: String
    var frequency: String
    var level: String
    var rejected: Bool

    init(_ p: RadarPulseLabel) {
        id = p.id
        state = p.state.rawValue
        toa = String(format: "%.6f", p.timeOfArrival)
        width = String(format: "%.2f", p.pulseWidth * 1e6)
        frequency = FrequencyFormatting.string(hertz: p.frequency, decimals: 4)
        level = p.amplitudeDBFS.map { String(format: "%.1f", $0) } ?? ""
        rejected = p.state == .rejected
    }
}

/// The Labels tab: check the selected emitter's pulses by hand, name the
/// emitter, and save everything as a labeled SigMF clip.
private struct RadarLabelsView: View {
    let controller: StationController
    @Bindable var workspace: RadarWorkspace
    let emitter: RadarEmitter
    @State private var newTOA: Double = 0
    @State private var newWidth: Double = 0

    var body: some View {
        if workspace.labels != nil {
            editor
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Text("Label this analysis by hand").font(.headline)
                Text("Labeling starts from what the analysis found: every pulse of every radar emitter, marked as detected. Name each emitter, reject pulses that are not its own, add pulses it missed, then save the signal and the labels together as a SigMF recording. Opening that recording later and analyzing it again scores the analysis against your labels, as synthetic scenes are scored against their ground truth.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Start Labeling") { workspace.startLabeling() }
                Spacer()
            }
            .padding(8)
        }
    }

    private var emitterID: Int { emitter.id }

    private func nameBinding() -> Binding<String> {
        Binding<String>(
            get: { workspace.labels?.emitter(id: emitterID)?.name ?? "" },
            set: { value in
                if let i = workspace.labels?.emitters.firstIndex(where: { $0.id == emitterID }) { workspace.labels?.emitters[i].name = value }
            }
        )
    }

    private func notesBinding() -> Binding<String> {
        Binding<String>(
            get: { workspace.labels?.emitter(id: emitterID)?.notes ?? "" },
            set: { value in
                if let i = workspace.labels?.emitters.firstIndex(where: { $0.id == emitterID }) { workspace.labels?.emitters[i].notes = value }
            }
        )
    }

    private func intrapulseBinding() -> Binding<String> {
        Binding<String>(
            get: { workspace.labels?.emitter(id: emitterID)?.intrapulse ?? "" },
            set: { value in
                if let i = workspace.labels?.emitters.firstIndex(where: { $0.id == emitterID }) { workspace.labels?.emitters[i].intrapulse = value }
            }
        )
    }

    private func confirmedBinding() -> Binding<Bool> {
        Binding<Bool>(
            get: { workspace.labels?.emitter(id: emitterID)?.confirmed ?? false },
            set: { value in
                if let i = workspace.labels?.emitters.firstIndex(where: { $0.id == emitterID }) { workspace.labels?.emitters[i].confirmed = value }
            }
        )
    }

    private var editor: some View {
        let labels: RadarLabelSet = workspace.labels ?? RadarLabelSet(sampleRate: 1)
        let rows: [RadarLabelRow] = labels.pulses(of: emitterID).map { RadarLabelRow($0) }
        let counts = labels.counts(emitter: emitterID)
        let others: [RadarEmitterLabel] = labels.emitters.filter { $0.id != emitterID }
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Name").frame(width: 70, alignment: .trailing)
                TextField("Name", text: nameBinding(), prompt: Text("What the radar is, e.g. airport surveillance radar"))
            }
            HStack {
                Text("Notes").frame(width: 70, alignment: .trailing)
                TextField("Notes", text: notesBinding(), prompt: Text("Where, when, how sure"))
            }
            HStack {
                Text("Intrapulse").frame(width: 70, alignment: .trailing)
                TextField("Intrapulse", text: intrapulseBinding(), prompt: Text("e.g. Barker-13, LFM, unmodulated"))
                if let verdict = emitter.intrapulse?.verdict.name {
                    Button("Use \(verdict)") { intrapulseBinding().wrappedValue = verdict }
                        .help("Take the intrapulse analysis's verdict as the label.")
                }
                Toggle("Checked by hand", isOn: confirmedBinding())
                    .help("Mark the emitter as checked. Confirm All also does this.")
            }
            Text(String(format: "%d detected, %d confirmed, %d rejected, %d added", counts[.detected] ?? 0, counts[.confirmed] ?? 0,
                        counts[.rejected] ?? 0, counts[.added] ?? 0))
                .font(.caption).foregroundStyle(.secondary)
            Table(rows, selection: $workspace.selectedLabelPulses) {
                TableColumn("State") { (row: RadarLabelRow) in Text(row.state).foregroundStyle(row.rejected ? Color.red : Color.primary) }
                    .width(80)
                TableColumn("TOA (s)") { (row: RadarLabelRow) in Text(row.toa).monospacedDigit() }
                TableColumn("PW (µs)") { (row: RadarLabelRow) in Text(row.width).monospacedDigit() }
                TableColumn("Frequency") { (row: RadarLabelRow) in Text(row.frequency).monospacedDigit() }
                TableColumn("Level (dBFS)") { (row: RadarLabelRow) in Text(row.level).monospacedDigit() }
            }
            HStack {
                Button("Confirm All") { workspace.labels?.confirmAll(emitter: emitterID) }
                    .help("Mark every detected pulse of this emitter as checked.")
                Button("Confirm") { workspace.labels?.setState(.confirmed, pulses: workspace.selectedLabelPulses) }
                    .disabled(workspace.selectedLabelPulses.isEmpty)
                Button("Reject") { workspace.labels?.setState(.rejected, pulses: workspace.selectedLabelPulses) }
                    .disabled(workspace.selectedLabelPulses.isEmpty)
                    .help("Not a pulse of this emitter: noise, a neighbor or an image. Rejected pulses are kept in the file, so a later analysis that finds them again counts them as false pulses.")
                Button("Restore") { workspace.labels?.setState(.detected, pulses: workspace.selectedLabelPulses) }
                    .disabled(workspace.selectedLabelPulses.isEmpty)
                Menu("Move To") {
                    ForEach(others) { (other: RadarEmitterLabel) in
                        Button(other.name) { move(to: other.id) }
                    }
                    Divider()
                    Button("New Emitter") { move(to: labels.nextEmitterID) }
                }
                .disabled(workspace.selectedLabelPulses.isEmpty)
                .help("Move the selected pulses to another emitter, to split an emitter the analysis merged or join one it split.")
                .fixedSize()
            }
            HStack {
                Text("Add a missed pulse:")
                TextField("TOA (s)", value: $newTOA, format: .number.precision(.fractionLength(6)))
                    .frame(width: 110)
                TextField("PW (µs)", value: $newWidth, format: .number.precision(.fractionLength(2)))
                    .frame(width: 80)
                Button("Add") {
                    workspace.labels?.addPulse(emitter: emitterID, timeOfArrival: newTOA, pulseWidth: newWidth * 1e-6,
                                               frequency: emitter.frequency ?? 0)
                }
                .disabled(newWidth <= 0)
                .help("TOA in seconds from the start of the analyzed signal (as in the table), pulse width in microseconds, at this emitter's carrier.")
            }
            Divider()
            HStack {
                Button("Save Labeled Clip") { _ = controller.saveLabeledClip(workspace) }
                    .disabled(!workspace.canSaveClip)
                    .help(workspace.clipProblem ?? "Save the analyzed signal and every emitter's labels as a SigMF recording in the recordings folder.")
                Button("Score Against Recording Labels") { _ = controller.scoreAgainstRecordingLabels(workspace) }
                    .disabled(!controller.canScore(workspace))
                    .help("Compare this analysis with the labels saved in the open recording.")
                if let clip = workspace.lastClip {
                    Text("Saved " + clip.lastPathComponent).font(.caption).foregroundStyle(.secondary)
                }
            }
            if let score = workspace.score {
                ForEach(Array(score.summary().enumerated()), id: \.offset) { item in
                    Text(item.element).font(.callout)
                }
            }
        }
        .padding(6)
    }

    private func move(to target: Int) {
        let picked = workspace.selectedLabelPulses
        workspace.labels?.move(pulses: picked, to: target)
        workspace.labels?.removeEmptyEmitters()
        workspace.selectedLabelPulses = []
    }
}
#endif

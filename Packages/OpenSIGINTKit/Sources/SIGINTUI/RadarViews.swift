// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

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
        Button("Radar Analysis Window") { openWindow(id: RadarWindow.windowID) }
            .keyboardShortcut("r", modifiers: [.command, .option])
        Divider()
        Button("Analyze Selection as Radar") { analyzeSelection() }
            .disabled(!controller.canAnalyzeSelectionAsRadar)
        Button("Analyze Recent Signal as Radar") {
            openWindow(id: RadarWindow.windowID)
            Task { await controller.analyzeRecentAsRadar() }
        }
        .disabled(!controller.canAnalyzeRecentAsRadar)
        Divider()
        Button("Save Pulse Table and Reports") { _ = controller.exportRadarAnalysis() }
            .disabled(controller.radar.analysis == nil)
        Button("Clear Radar Results") { controller.radar.clear() }
            .disabled(controller.radar.analysis == nil)
    }

    private func analyzeSelection() {
        openWindow(id: RadarWindow.windowID)
        Task { await controller.analyzeSelectionAsRadar() }
    }
}

/// "Analyze Selection as Radar" for the Analysis menu.
public struct AnalyzeSelectionAsRadarButton: View {
    let controller: StationController
    @Environment(\.openWindow) private var openWindow

    public init(controller: StationController) { self.controller = controller }

    public var body: some View {
        Button("Analyze Selection as Radar") {
            openWindow(id: RadarWindow.windowID)
            Task { await controller.analyzeSelectionAsRadar() }
        }
        .keyboardShortcut("a", modifiers: [.command, .option])
        .disabled(!controller.canAnalyzeSelectionAsRadar)
    }
}

// MARK: Window

/// The Radar Analysis window: the radar emitters found in a selection or
/// in the newest signal, their pulses, plots and derived parameters.
struct RadarWindow: View {
    static let windowID = "radar"
    let controller: StationController

    var body: some View {
        let workspace = controller.radar
        VStack(spacing: 0) {
            RadarHeader(controller: controller, workspace: workspace)
            Divider()
            if let analysis = workspace.analysis {
                RadarResults(workspace: workspace, analysis: analysis)
            } else {
                RadarEmptyState(workspace: workspace)
            }
        }
    }
}

private struct RadarHeader: View {
    let controller: StationController
    @Bindable var workspace: RadarWorkspace

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(workspace.sourceDescription.isEmpty ? "No radar analysis yet" : workspace.sourceDescription)
                    .font(.headline)
                if let problem = workspace.problem {
                    Text(problem).font(.caption).foregroundStyle(.red)
                } else if let analysis = workspace.analysis {
                    Text(summary(analysis)).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if workspace.isWorking { ProgressView().controlSize(.small) }
            Button("Analyze Selection") { Task { await controller.analyzeSelectionAsRadar() } }
                .disabled(!controller.canAnalyzeSelectionAsRadar)
                .help("Analyze the box drawn on the waterfall: its band and its time, from the raw signal buffer.")
            NumberSlider(title: "Recent", value: $workspace.recentSeconds, range: 1 ... 60, step: 1, unit: "s",
                         help: "How much of the newest raw signal Analyze Recent takes. Longer catches more scans of a rotating radar (a scan period needs at least three beam hits) but takes longer to analyze.")
                .frame(width: 220)
            Button("Analyze Recent") { Task { await controller.analyzeRecentAsRadar() } }
                .disabled(!controller.canAnalyzeRecentAsRadar)
                .help("Analyze the newest raw signal in the analysis band, or the whole capture when the band is automatic.")
            Button("Save") { _ = controller.exportRadarAnalysis() }
                .disabled(workspace.analysis == nil)
                .help("Save the pulse table (CSV) and the emitter reports (JSON) in the recordings folder.")
        }
        .padding(10)
    }

    private func summary(_ analysis: RadarAnalysis) -> String {
        var parts: [String] = []
        parts.append("\(analysis.emitters.count) radar emitter(s)")
        parts.append("\(analysis.pulses.count) pulses")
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
            Image(systemName: "dot.radiowaves.left.and.right").font(.system(size: 36)).foregroundStyle(.secondary)
            Text("Draw a box around a radar on the waterfall and choose Analyze Selection, or analyze the most recent signal.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 420)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }
}

// MARK: Results

private struct RadarResults: View {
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

    init(_ emitter: RadarEmitter) {
        id = emitter.id
        kind = emitter.kind.rawValue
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
                TableColumn("Type") { (row: RadarEmitterRow) in Text(row.kind) }.width(52)
                TableColumn("Frequency") { (row: RadarEmitterRow) in Text(row.frequency).monospacedDigit() }
                TableColumn("PW") { (row: RadarEmitterRow) in Text(row.pulseWidth).monospacedDigit() }.width(70)
                TableColumn("PRI") { (row: RadarEmitterRow) in Text(row.pri).monospacedDigit() }
                TableColumn("Scan") { (row: RadarEmitterRow) in Text(row.scan) }
                TableColumn("Pulses") { (row: RadarEmitterRow) in Text(row.pulses).monospacedDigit() }.width(56)
                TableColumn("Clipped") { (row: RadarEmitterRow) in Text(row.clipped).foregroundStyle(.red) }.width(50)
            }
            if !analysis.otherReports.isEmpty {
                Text("\(analysis.otherReports.count) other signal(s) in the band are not radar-like (carriers, bursts or impulses).")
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
        let measured: [MeasurementRow] = RegionMeasurement.rows(emitter.report) + extraRows(emitter.report)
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
            for (index, level) in train.pri.staggerLevels.enumerated() {
                add("Stagger position \(index + 1)", .measured(level))
            }
            for (index, dwell) in train.pri.dwells.enumerated() {
                add("Dwell \(index + 1) PRI", .measured(dwell.pri), note: "\(dwell.pulses) pulses from \(String(format: "%.3f s", dwell.start))")
            }
            if train.pri.pattern == .jitter { add("Jitter", train.pri.jitterPercent) }
            add("Intrapulse chirp", train.intrapulseChirpRate, note: "median over pulses")
            add("Pulse-to-pulse frequency spread", train.pulseToPulseFrequencySpread, note: "large for a frequency-agile radar")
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
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(name).frame(width: 200, alignment: .leading)
            Text(value).monospacedDigit().frame(width: 130, alignment: .trailing)
            Text(uncertainty.isEmpty ? "" : "± " + uncertainty).monospacedDigit().foregroundStyle(.secondary)
                .frame(width: 110, alignment: .leading)
            Text(note).font(.caption).foregroundStyle(.secondary).lineLimit(2)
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
#endif

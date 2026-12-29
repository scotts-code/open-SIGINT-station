// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(MetalKit) && canImport(SwiftUI)
import SIGINTIonosphere
import SIGINTPropagation
import SwiftUI
import UniformTypeIdentifiers

// MARK: Menu

#if os(macOS)
/// The Ionosphere & GPS menu.
public struct IonosphereCommands: Commands {
    let controller: StationController

    public init(controller: StationController) { self.controller = controller }

    public var body: some Commands {
        CommandMenu("Ionosphere & GPS") {
            IonosphereMenuItems(ionosphere: controller.ionosphere)
        }
    }
}

private struct IonosphereMenuItems: View {
    let ionosphere: IonosphereController
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Open GNSS Observations…") {
            let urls = IonospherePanel.open()
            guard !urls.isEmpty else { return }
            openWindow(id: IonosphereWindow.windowID)
            Task { await ionosphere.open(urls) }
        }
        Divider()
        Button("Ionosphere & GPS Window…") { openWindow(id: IonosphereWindow.windowID) }
    }
}

@MainActor
private enum IonospherePanel {
    /// Any file can be picked: observation files end in anything from
    /// .24o to .crx.gz, and the reader looks at what is inside.
    static func open() -> [URL] {
        let panel = NSOpenPanel()
        panel.title = "Open GNSS observation files"
        panel.message = "RINEX observation files, plain or compressed (.o, .d, .rnx, .crx, .gz)"
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        return panel.runModal() == .OK ? panel.urls : []
    }
}
#endif

/// The Ionosphere window as a scene, for the app to add.
public struct IonosphereScene: Scene {
    let controller: StationController

    public init(controller: StationController) { self.controller = controller }

    public var body: some Scene {
        #if os(macOS)
        Window("Ionosphere & GPS", id: IonosphereWindow.windowID) {
            IonosphereWindow(ionosphere: controller.ionosphere, propagation: controller.propagation)
                .secondaryWindow()
                .frame(minWidth: 760, minHeight: 480)
        }
        .defaultSize(width: 1_060, height: 660)
        #else
        WindowGroup("Ionosphere & GPS", id: IonosphereWindow.windowID) {
            IonosphereWindow(ionosphere: controller.ionosphere, propagation: controller.propagation)
        }
        #endif
    }
}

// MARK: Window

/// Ionosphere and GPS tools. Electron content from observation files is the
/// first; later ones become pages beside it.
struct IonosphereWindow: View {
    static let windowID = "ionosphere"
    let ionosphere: IonosphereController
    let propagation: PropagationController
    @State private var showingImporter = false

    var body: some View {
        VStack(spacing: 0) {
            if let problem = ionosphere.problem {
                HStack(alignment: .top) {
                    Text(problem).font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button { ionosphere.problem = nil } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.borderless)
                        .help("Dismiss")
                }
                .padding(8)
                .background(.quaternary)
            }
            HStack(spacing: 0) {
                IonosphereSidebar(ionosphere: ionosphere, open: open).frame(width: 230)
                Divider()
                if let file = ionosphere.selectedFile {
                    IonosphereFileView(ionosphere: ionosphere, file: file, archive: propagation.archive)
                } else {
                    IonosphereEmptyView(isReading: ionosphere.reading > 0, open: open)
                }
            }
        }
        .navigationTitle("Ionosphere & GPS")
        .dropDestination(for: URL.self) { urls, _ in
            Task { await ionosphere.open(urls) }
            return !urls.isEmpty
        }
        .fileImporter(isPresented: $showingImporter, allowedContentTypes: [.data], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { Task { await ionosphere.open(urls) } }
        }
    }

    private func open() {
        #if os(macOS)
        let urls = IonospherePanel.open()
        if !urls.isEmpty { Task { await ionosphere.open(urls) } }
        #else
        showingImporter = true
        #endif
    }
}

private struct IonosphereEmptyView: View {
    let isReading: Bool
    let open: () -> Void

    var body: some View {
        if isReading {
            ProgressView("Reading observations…").frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ContentUnavailableView {
                Label("No observations open", systemImage: "globe.americas")
            } description: {
                Text("Open a day of GPS observations to see how the electron content of the ionosphere changed. No receiver is "
                    + "needed: NOAA gives away daily files from about 2,000 stations.")
            } actions: {
                Button("Open GNSS Observations…", action: open)
                if let url = URL(string: "https://geodesy.noaa.gov/UFCORS") {
                    Link("Get files from NOAA", destination: url)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

// MARK: Sidebar

private struct IonosphereSidebar: View {
    let ionosphere: IonosphereController
    let open: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Files").font(.headline)
                if ionosphere.reading > 0 { ProgressView().controlSize(.small) }
                Spacer()
                Button(action: open) { Image(systemName: "plus") }
                    .buttonStyle(.borderless)
                    .help("Open GNSS observation files")
            }
            .padding(10)
            ForEach(ionosphere.files) { file in row(file) }
            if let file = ionosphere.selectedFile {
                Divider().padding(.top, 8)
                HStack(alignment: .firstTextBaseline) {
                    Text("Satellites").font(.headline)
                    Spacer()
                    Text("Highest ROTI").font(.caption).foregroundStyle(.secondary)
                }
                .padding(10)
                satellites(file)
            } else {
                Spacer()
            }
        }
    }

    private func row(_ file: IonosphereFile) -> some View {
        let isSelected = file.id == ionosphere.selectedFileID
        return HStack(spacing: 4) {
            Button { ionosphere.selectedFileID = file.id } label: {
                VStack(alignment: .leading, spacing: 1) {
                    Text(file.name).lineLimit(1).truncationMode(.middle)
                    Text(file.result.timeRange.map { IonosphereTime.day($0.lowerBound) } ?? "").font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button { ionosphere.close(file.id) } label: { Image(systemName: "xmark") }
                .buttonStyle(.borderless)
                .help("Close this file")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(isSelected ? Color.accentColor.opacity(0.2) : Color.clear)
    }

    private func satellites(_ file: IonosphereFile) -> some View {
        @Bindable var ionosphere = ionosphere
        return ScrollViewReader { proxy in
            List(file.result.satellites, selection: $ionosphere.selectedSatellite) { satellite in
                HStack(spacing: 6) {
                    Circle().fill(IonosphereStyle.color(satellite.satellite.system)).frame(width: 8, height: 8)
                    Text(satellite.id).monospacedDigit()
                    Text(satellite.pair.name).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Text(satellite.highestROTI.map { String(format: "%.2f", $0.value) } ?? "")
                        .font(.caption).monospacedDigit()
                        .foregroundStyle((satellite.highestROTI?.value ?? 0) >= TECAnalyzer.disturbedROTI ? Color.orange : Color.secondary)
                }
                .help(help(satellite))
            }
            .listStyle(.plain)
            // A satellite picked in the plot may be out of view here. With
            // no anchor the list moves only as far as it needs to.
            .onChange(of: ionosphere.selectedSatellite) { _, picked in
                if let picked { proxy.scrollTo(picked) }
            }
        }
    }

    private func help(_ s: SatelliteTEC) -> String {
        var text = GNSSSatellite.systemName(s.satellite.system) + " satellite \(s.satellite.number). Its highest ROTI is at the right."
        text += " The receiver lost count of the carrier \(s.breaks) \(s.breaks == 1 ? "time" : "times")."
        if let noise = s.noise { text += String(format: " Scatter from one value to the next: ±%.3f TECU (k = 1).", noise) }
        return text
    }
}

enum IonosphereStyle {
    static func color(_ system: Character) -> Color {
        switch system {
        case "G": return Color.blue
        case "E": return Color.orange
        case "R": return Color.green
        case "C": return Color.purple
        case "J": return Color.pink
        default: return Color.gray
        }
    }
}

// MARK: One file

private struct IonosphereFileView: View {
    let ionosphere: IonosphereController
    let file: IonosphereFile
    let archive: PropagationArchive

    var body: some View {
        @Bindable var ionosphere = ionosphere
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Picker("Plot", selection: $ionosphere.plot) {
                    ForEach(IonospherePlotKind.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 320)
                Spacer()
                if ionosphere.selectedSatellite != nil {
                    Button("Show All Satellites") { ionosphere.selectedSatellite = nil }
                }
                #if os(macOS)
                Button("Export CSV…") {
                    if let text = ionosphere.csv() { DecoderPanels.save(text: text, name: ionosphere.csvName) }
                }
                .help("Saves TEC change, waves and ROTI for every satellite. The station's position is not in it.")
                #endif
            }
            if let summary = file.result.summary { IonosphereSummaryView(summary: summary) }
            if let plot = IonospherePlot(file.result, kind: ionosphere.plot, fullScale: ionosphere.fullScales[ionosphere.plot]), !plot.lines.isEmpty {
                IonospherePlotView(plot: plot, timeSystem: file.observations.timeSystem, selected: ionosphere.selectedSatellite) {
                    ionosphere.selectedSatellite = $0
                }
                IonosphereKpStrip(plot: plot, archive: archive)
                IonosphereLegend(systems: Set(plot.lines.map(\.satellite.system)), isROTI: plot.kind == .roti)
            } else {
                ContentUnavailableView("Nothing to plot", systemImage: "chart.xyaxis.line",
                                       description: Text(empty)).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Text(ionosphere.plot.explanation).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !ionosphere.plot.fullScales.isEmpty { IonosphereRangePicker(ionosphere: ionosphere, result: file.result) }
            if ionosphere.plot == .roti {
                HStack {
                    Text("Leave out signals below")
                    Slider(value: $ionosphere.minimumSignal, in: 20 ... 50, step: 1).frame(maxWidth: 220)
                    Text("\(Int(ionosphere.minimumSignal)) dB-Hz").monospacedDigit()
                }
                .help("Low satellites are weak, and reflections near the antenna disturb them. Raise this if quiet days look disturbed.")
            }
            ForEach(file.result.notes, id: \.self) { note in
                Label(note, systemImage: "info.circle").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(12)
    }

    private var empty: String {
        switch ionosphere.plot {
        case .tec: return "No satellite was tracked for five minutes without a break."
        case .waves: return "Waves need at least half an hour without a break."
        case .roti: return "No signal was strong enough, or the file has fewer than one value every 30 seconds."
        }
    }
}

/// The vertical axis: fitted to the data, or a range set by hand.
private struct IonosphereRangePicker: View {
    let ionosphere: IonosphereController
    let result: TECResult

    var body: some View {
        let kind = ionosphere.plot
        HStack(spacing: 10) {
            Picker("Vertical axis", selection: Binding(get: { ionosphere.fullScales[kind] }, set: { ionosphere.fullScales[kind] = $0 })) {
                Text("Fit to Data").tag(Double?.none)
                Divider()
                ForEach(kind.fullScales, id: \.self) { top in
                    Text((kind == .waves ? "±" : "0 to ") + IonospherePlot.text(value: top) + " " + kind.unit).tag(Double?.some(top))
                }
            }
            .fixedSize()
            .help("Pick a fixed range to compare files on the same scale, or to look closely at small changes.")
            if let top = ionosphere.fullScales[kind], IonospherePlot(result, kind: kind, fullScale: top)?.isCut == true {
                Text("Some values are beyond this range.").font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}

private struct IonosphereSummaryView: View {
    let summary: TECResult.Summary

    var body: some View {
        HStack(spacing: 18) {
            item("ROTI median", String(format: "%.3f", summary.median))
            item("95% are below", String(format: "%.2f", summary.upper))
            item("Highest", String(format: "%.1f", summary.highest) + " (\(summary.highestSatellite), \(IonosphereTime.clock(summary.highestTime)))")
        }
        .help("Rate of TEC index over the whole file, in TECU per minute.")
    }

    private func item(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).monospacedDigit()
        }
    }
}

private struct IonosphereLegend: View {
    let systems: Set<Character>
    let isROTI: Bool

    var body: some View {
        HStack(spacing: 14) {
            ForEach(Array(systems).sorted(), id: \.self) { system in
                HStack(spacing: 4) {
                    Circle().fill(IonosphereStyle.color(system)).frame(width: 8, height: 8)
                    Text(GNSSSatellite.systemName(system))
                }
            }
            if isROTI {
                HStack(spacing: 4) {
                    Rectangle().fill(Color.primary).frame(width: 16, height: 2)
                    Text("Median of all satellites")
                }
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }
}

// MARK: Plot

private enum IonosphereLayout {
    static let left: CGFloat = 52
    static let bottom: CGFloat = 20
    static let top: CGFloat = 8
    static let right: CGFloat = 10

    static func area(_ size: CGSize) -> CGRect {
        CGRect(x: left, y: top, width: max(size.width - left - right, 1), height: max(size.height - top - bottom, 1))
    }
}

private struct IonospherePlotView: View {
    let plot: IonospherePlot
    let timeSystem: String
    let selected: String?
    let select: (String?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(plot.kind.unit).font(.caption).foregroundStyle(.secondary)
                Spacer()
                if let line = plot.lines.first(where: { $0.id == selected }) {
                    Circle().fill(IonosphereStyle.color(line.satellite.system)).frame(width: 8, height: 8)
                    Text(line.id + ", " + GNSSSatellite.systemName(line.satellite.system) + " satellite \(line.satellite.number)")
                        .font(.callout).bold()
                } else if let selected {
                    Text(selected + " has nothing in this plot").font(.callout).foregroundStyle(.secondary)
                }
            }
            // The same height with and without a name, so the plot stays put.
            .frame(height: 18)
            Canvas { context, size in draw(context, IonosphereLayout.area(size)) }
                // The readout redraws with the pointer; the lines don't.
                .overlay { IonosphereReadout(plot: plot, selected: selected, select: select) }
                .accessibilityLabel(plot.kind.title + " over time for each satellite")
            Text(IonosphereTime.name(timeSystem)).font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .help(IonosphereTime.help(timeSystem))
        }
        .frame(minHeight: 200)
    }

    private func place(_ point: IonospherePlot.Point, _ area: CGRect) -> CGPoint {
        CGPoint(x: area.minX + CGFloat(plot.x(point.time)) * area.width, y: area.maxY - CGFloat(plot.y(point.value)) * area.height)
    }

    private func draw(_ context: GraphicsContext, _ area: CGRect) {
        let grid = Color.gray.opacity(0.25)
        for tick in plot.valueTicks {
            let y = area.maxY - CGFloat(plot.y(tick)) * area.height
            var line = Path()
            line.move(to: CGPoint(x: area.minX, y: y))
            line.addLine(to: CGPoint(x: area.maxX, y: y))
            context.stroke(line, with: .color(grid), lineWidth: 1)
            context.draw(Text(IonospherePlot.text(value: tick)).font(.caption2).foregroundStyle(Color.secondary),
                         at: CGPoint(x: area.minX - 6, y: y), anchor: .trailing)
        }
        for tick in plot.timeTicks {
            let x = area.minX + CGFloat(plot.x(tick)) * area.width
            var line = Path()
            line.move(to: CGPoint(x: x, y: area.minY))
            line.addLine(to: CGPoint(x: x, y: area.maxY))
            context.stroke(line, with: .color(grid), lineWidth: 1)
            context.draw(Text(IonosphereTime.clock(tick)).font(.caption2).foregroundStyle(Color.secondary),
                         at: CGPoint(x: x, y: area.maxY + 10))
        }
        if plot.kind == .roti {
            let y = area.maxY - CGFloat(plot.y(TECAnalyzer.disturbedROTI)) * area.height
            context.draw(Text("0.5").font(.caption2).foregroundStyle(Color.orange), at: CGPoint(x: area.minX - 6, y: y), anchor: .trailing)
        }
        // Keeps values beyond a range set by hand off the labels.
        var context = context
        context.clip(to: Path(area.insetBy(dx: -3, dy: -3)))
        for line in plot.lines where line.id != selected {
            let color = IonosphereStyle.color(line.satellite.system).opacity(selected == nil ? 0.6 : 0.12)
            draw(line, context, area, color: color, width: 1)
        }
        if plot.kind == .roti {
            let y = area.maxY - CGFloat(plot.y(TECAnalyzer.disturbedROTI)) * area.height
            var limit = Path()
            limit.move(to: CGPoint(x: area.minX, y: y))
            limit.addLine(to: CGPoint(x: area.maxX, y: y))
            context.stroke(limit, with: .color(Color.orange), style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
            var median = Path()
            var last: Double?
            for point in plot.median {
                if let last, point.time - last < 601 { median.addLine(to: place(point, area)) } else { median.move(to: place(point, area)) }
                last = point.time
            }
            context.stroke(median, with: .color(Color.primary), lineWidth: 2)
        }
        if let line = plot.lines.first(where: { $0.id == selected }) {
            draw(line, context, area, color: IonosphereStyle.color(line.satellite.system), width: 2)
        }
    }

    private func draw(_ line: IonospherePlot.Line, _ context: GraphicsContext, _ area: CGRect, color: Color, width: CGFloat) {
        var path = Path()
        for run in line.runs {
            if plot.kind == .roti {
                for point in run {
                    let p = place(point, area)
                    path.addEllipse(in: CGRect(x: p.x - 1 - width / 2, y: p.y - 1 - width / 2, width: 2 + width, height: 2 + width))
                }
            } else {
                path.addLines(run.map { place($0, area) })
            }
        }
        if plot.kind == .roti {
            context.fill(path, with: .color(color))
        } else {
            context.stroke(path, with: .color(color), lineWidth: width)
        }
    }
}

/// Names the point under the pointer; a click puts its satellite in front.
private struct IonosphereReadout: View {
    let plot: IonospherePlot
    let selected: String?
    let select: (String?) -> Void
    @State private var pointer: CGPoint?

    var body: some View {
        GeometryReader { geometry in
            let area = IonosphereLayout.area(geometry.size)
            ZStack(alignment: .topLeading) {
                Color.clear
                if let pointer, let found = nearest(pointer, area, only: selected) {
                    let x = area.minX + CGFloat(plot.x(found.point.time)) * area.width
                    let y = area.maxY - CGFloat(plot.y(found.point.value)) * area.height
                    Circle().stroke(Color.primary, lineWidth: 1.5).frame(width: 9, height: 9).position(x: x, y: y)
                    Text(text(found)).font(.caption).monospacedDigit()
                        .padding(.horizontal, 6).padding(.vertical, 3)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 5))
                        .fixedSize()
                        .position(x: min(max(x, area.minX + 80), max(area.maxX - 80, area.minX + 80)), y: y > area.minY + 34 ? y - 20 : y + 20)
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                if case .active(let location) = phase { pointer = location } else { pointer = nil }
            }
            .onTapGesture { location in select(nearest(location, area, only: nil)?.satellite) }
        }
    }

    private func nearest(_ p: CGPoint, _ area: CGRect, only: String?) -> IonospherePlot.Nearest? {
        plot.nearest(x: Double(p.x - area.minX), y: Double(p.y - area.minY), width: Double(area.width), height: Double(area.height), only: only)
    }

    private func text(_ found: IonospherePlot.Nearest) -> String {
        let value = String(format: plot.kind == .waves ? "%+.2f " : "%.2f ", found.point.value) + plot.kind.unit
        return found.satellite + "  " + IonosphereTime.clock(found.point.time, seconds: true) + "  " + value
    }
}

/// Kp under the plot, when the propagation archive covers the file's day.
private struct IonosphereKpStrip: View {
    let plot: IonospherePlot
    let archive: PropagationArchive

    var body: some View {
        let blocks = makeBlocks()
        if !blocks.isEmpty {
            Canvas { context, size in
                let area = IonosphereLayout.area(size)
                for block in blocks {
                    let from = area.minX + CGFloat(plot.x(block.start)) * area.width, to = area.minX + CGFloat(plot.x(block.end)) * area.width
                    let rect = CGRect(x: from, y: 0, width: max(to - from - 1, 1), height: size.height)
                    context.fill(Path(rect), with: .color(PropagationStyle.color(kp: block.kp).opacity(0.7)))
                    context.draw(Text(String(format: "%.0f", block.kp)).font(.caption2), at: CGPoint(x: rect.midX, y: rect.midY))
                }
                context.draw(Text("Kp").font(.caption2).foregroundStyle(Color.secondary),
                             at: CGPoint(x: area.minX - 6, y: size.height / 2), anchor: .trailing)
            }
            .frame(height: 16)
            .help("Planetary K index for each three hours, from the propagation archive. 5 and up is a geomagnetic storm.")
        }
    }

    private func makeBlocks() -> [(start: Double, end: Double, kp: Double)] {
        let length = 10_800.0
        var start = (plot.time.lowerBound / length).rounded(.down) * length
        var blocks: [(start: Double, end: Double, kp: Double)] = []
        while start < plot.time.upperBound {
            if let reading = archive.kp(at: Date(timeIntervalSince1970: start + 60)) {
                blocks.append((max(start, plot.time.lowerBound), min(start + length, plot.time.upperBound), reading.kp))
            }
            start += length
        }
        return blocks
    }
}
#endif

// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(MetalKit) && canImport(SwiftUI) && canImport(Charts)
import Charts
import SIGINTCore
import SIGINTDisplay
import SIGINTMeasure
import SwiftUI

// MARK: Menu

/// The Interference submenu of the Analysis menu.
public struct InterferenceMenuItems: View {
    let controller: StationController
    @Environment(\.openWindow) private var openWindow

    public init(controller: StationController) { self.controller = controller }

    public var body: some View {
        Toggle("Find Combs", isOn: binding(\.findCombs))
            .help("Looks for evenly spaced lines, the mark of switching supplies and digital equipment, while a source runs.")
        Toggle("Mark Combs on Spectrum", isOn: binding(\.showMarks))
            .disabled(!controller.interference.settings.findCombs)
        Toggle("List Each Comb as One Item", isOn: binding(\.groupCarriers))
            .disabled(!controller.interference.settings.findCombs)
        Divider()
        Button("Site Noise Survey…") { open(.survey) }
        Button("Interference Window…") { open(.combs) }
    }

    private func open(_ tab: InterferenceTab) {
        UserDefaults.standard.set(tab.rawValue, forKey: InterferenceTab.key)
        openWindow(id: InterferenceWindow.windowID)
    }

    private func binding(_ path: WritableKeyPath<InterferenceSettings, Bool>) -> Binding<Bool> {
        let interference = controller.interference
        return Binding(get: { interference.settings[keyPath: path] }, set: { interference.settings[keyPath: path] = $0 })
    }
}

enum InterferenceTab: String {
    case combs, survey
    static let key = "interferenceTab"
}

/// The Interference window as a scene, for the app to add.
public struct InterferenceScene: Scene {
    let controller: StationController

    public init(controller: StationController) { self.controller = controller }

    public var body: some Scene {
        WindowGroup("Interference", id: InterferenceWindow.windowID) {
            InterferenceWindow(controller: controller)
                #if os(macOS)
                .frame(minWidth: 640, minHeight: 460)
                #endif
        }
        #if os(macOS)
        .defaultSize(width: 780, height: 620)
        #endif
    }
}

// MARK: Window

struct InterferenceWindow: View {
    static let windowID = "interference"
    let controller: StationController
    @AppStorage(InterferenceTab.key) private var tab = InterferenceTab.combs.rawValue

    var body: some View {
        TabView(selection: $tab) {
            CombList(controller: controller).tabItem { Text("Combs") }.tag(InterferenceTab.combs.rawValue)
            SiteNoiseSurveyView(controller: controller).tabItem { Text("Site Noise Survey") }.tag(InterferenceTab.survey.rawValue)
        }
        .padding(10)
        .navigationTitle("Interference")
    }
}

/// Every comb in the capture, with its likely cause and level over time.
private struct CombList: View {
    let controller: StationController

    var body: some View {
        let interference = controller.interference
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Toggle("Find combs", isOn: Binding(get: { interference.settings.findCombs }, set: { interference.settings.findCombs = $0 }))
                Text(status).font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Set Reference") { interference.setReference() }
                    .help("Remembers how strong each comb is now. Then switch things off one at a time and watch the change.")
                Button("Clear Reference") { interference.clearReference() }
                    .disabled(!interference.combs.contains { $0.referenceDB != nil })
            }
            Text("A comb is a set of evenly spaced lines from one source. To find it, press Set Reference, then switch off or unplug one thing at a time. Allow about 10 seconds for each.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if interference.combs.isEmpty {
                ContentUnavailableView("No Combs", systemImage: "waveform.path.ecg", description: Text(emptyText))
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(interference.combs) { item in CombCard(controller: controller, item: item) }
                    }
                }
            }
        }
        .padding(8)
    }

    private var status: String {
        let interference = controller.interference
        guard interference.settings.findCombs else { return "Off" }
        guard controller.sourceName != nil else { return "Start a receiver or open a recording" }
        guard let band = interference.band else { return "Averaging…" }
        return String(format: "Searching %.3f to %.3f MHz", band.lowerBound / 1e6, band.upperBound / 1e6)
    }

    private var emptyText: String {
        controller.interference.settings.findCombs ? "No evenly spaced lines in this capture." : "Turn on Find combs to look for evenly spaced lines."
    }
}

private struct CombCard: View {
    let controller: StationController
    let item: TrackedComb

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Circle().fill(CombStyle.color(item)).frame(width: 9, height: 9)
                Text(InterferenceFormat.title(item.comb)).font(.headline)
                Text("\(item.comb.lines.count) of \(item.comb.expectedLines) lines, \(InterferenceFormat.range(item.comb))")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                Text(item.isPresent ? String(format: "%.1f dB above the floor", item.heightDB) : "Gone").monospacedDigit()
                if let change = item.changeDB {
                    Text(InterferenceFormat.change(change))
                        .monospacedDigit()
                        .bold()
                        .foregroundStyle(change <= -3 ? Color.green : (change >= 3 ? Color.orange : Color.secondary))
                        .help("Change since Set Reference")
                }
            }
            ForEach(item.causes) { cause in
                VStack(alignment: .leading, spacing: 1) {
                    Text("\(cause.confidence.name): \(cause.name)").font(.callout)
                    Text("\(cause.reason) To check: \(cause.test)").font(.caption).foregroundStyle(.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            Text(InterferenceFormat.alignment(item.comb)).font(.caption).foregroundStyle(.secondary)
            if item.heights.count > 1 { CombHeightChart(item: item).frame(height: 70) }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.08)))
    }
}

/// How strong a comb was over the last ten minutes.
private struct CombHeightChart: View {
    let item: TrackedComb

    var body: some View {
        Chart {
            ForEach(item.heights, id: \.time) { height in
                LineMark(x: .value("Time", Date(timeIntervalSinceReferenceDate: height.time)), y: .value("Above floor", height.dB))
            }
            if let reference = item.referenceDB {
                RuleMark(y: .value("Reference", reference))
                    .foregroundStyle(Color.secondary)
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
            }
        }
        .chartYScale(domain: .automatic(includesZero: true))
        .chartYAxisLabel("dB above floor")
        .accessibilityLabel("Level of the comb over time")
    }
}

enum CombStyle {
    static let color = Color.pink
    static func color(_ item: TrackedComb) -> Color { item.isPresent ? color : .gray }
}

// MARK: Carrier lists

/// A comb in the carrier lists: one row in place of a carrier per line.
struct CombRow: View {
    let controller: StationController
    let item: TrackedComb
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let count = controller.interference.carrierCount(of: item)
        HStack(alignment: .top, spacing: 6) {
            Circle().fill(CombStyle.color(item)).frame(width: 8, height: 8).padding(.top, 4)
            VStack(alignment: .leading, spacing: 1) {
                Text("\(InterferenceFormat.title(item.comb)) (\(count) carrier\(count == 1 ? "" : "s"))").font(.caption)
                if let cause = item.causes.first {
                    Text("\(cause.confidence.name): \(cause.name)").font(.caption2).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 4)
            Button {
                UserDefaults.standard.set(InterferenceTab.combs.rawValue, forKey: InterferenceTab.key)
                openWindow(id: InterferenceWindow.windowID)
            } label: { Image(systemName: "info.circle") }
                .buttonStyle(.borderless)
                .help("Open the Interference window")
                .accessibilityLabel("Open the Interference window")
        }
        .padding(4)
        .help("Evenly spaced lines from one source, listed as one item. Analysis > Interference has the switch.")
    }
}

// MARK: Marks on the spectrum

/// Ticks along the foot of the spectrum at every line of each comb, with
/// the comb's name.
struct CombMarks: View {
    let controller: StationController

    var body: some View {
        let interference = controller.interference
        if interference.settings.findCombs, interference.settings.showMarks {
            let combs = interference.combs.filter(\.isPresent)
            let viewport = controller.viewport
            let fraction = controller.spectrumFraction
            Canvas { context, size in
                let split = size.height * CGFloat(fraction)
                guard split > 60 else { return }
                for (row, item) in combs.enumerated() {
                    // Above the frequency labels, a row for each comb.
                    draw(item, row: row, context, width: size.width, y: split - 20 - CGFloat(row) * 14, viewport: viewport)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private func draw(_ item: TrackedComb, row: Int, _ context: GraphicsContext, width: CGFloat, y: CGFloat, viewport: FrequencyViewport) {
        let visible = viewport.visible
        let low = max(item.comb.range.lowerBound, visible.lowerBound)
        let high = min(item.comb.range.upperBound, visible.upperBound)
        guard low < high else { return }
        let x0 = CGFloat(viewport.fraction(of: low)) * width
        let x1 = CGFloat(viewport.fraction(of: high)) * width
        let color = CombStyle.color.opacity(0.85)
        var path = Path()
        path.move(to: CGPoint(x: x0, y: y))
        path.addLine(to: CGPoint(x: x1, y: y))
        let gap = CGFloat(item.comb.spacing.value / max(viewport.visibleWidth, 1)) * width
        // Closer than 4 points the ticks would run together: only the bar.
        if gap >= 4 {
            for f in item.comb.predictedLines(in: low ... high) {
                let x = CGFloat(viewport.fraction(of: f)) * width
                path.move(to: CGPoint(x: x, y: y - 5))
                path.addLine(to: CGPoint(x: x, y: y))
            }
        }
        context.stroke(path, with: .color(color), lineWidth: 1)
        let label = context.resolve(Text(InterferenceFormat.title(item.comb)).font(.caption2).foregroundColor(.white))
        let size = label.measure(in: CGSize(width: 200, height: 20))
        let origin = CGPoint(x: max(x0, 0) + 40, y: y - 6 - size.height / 2)
        guard x1 - x0 > size.width + 48 else { return }
        let box = CGRect(x: origin.x - 3, y: origin.y - size.height / 2, width: size.width + 6, height: size.height)
        context.fill(Path(roundedRect: box, cornerRadius: 3), with: .color(Color.black.opacity(0.7)))
        context.draw(label, at: origin, anchor: .leading)
    }
}
#endif

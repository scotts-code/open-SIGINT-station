// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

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
        Button("Birdie Hunt…") { open(.birdies) }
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
    case combs, survey, birdies
    static let key = "interferenceTab"
}

/// The Interference window as a scene, for the app to add.
public struct InterferenceScene: Scene {
    let controller: StationController

    public init(controller: StationController) { self.controller = controller }

    public var body: some Scene {
        WindowGroup("Interference", id: InterferenceWindow.windowID) {
            InterferenceWindow(controller: controller)
                .secondaryWindow()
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
    // Kept here, so that they survive a change of view.
    @State private var expanded: Set<TrackedComb.ID> = []
    @State private var huntLow = 0.0
    @State private var huntHigh = 0.0

    var body: some View {
        // Not a TabView: at the top of a window macOS moves its tabs into the
        // title bar, where they take the title's place.
        VStack(spacing: 10) {
            Picker("View", selection: $tab) {
                Text("Noise Sources").tag(InterferenceTab.combs.rawValue)
                Text("Site Noise Survey").tag(InterferenceTab.survey.rawValue)
                Text("Birdie Hunt").tag(InterferenceTab.birdies.rawValue)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            Group {
                switch InterferenceTab(rawValue: tab) ?? .combs {
                case .combs: NoiseSourceList(controller: controller, expanded: $expanded)
                case .survey: SiteNoiseSurveyView(controller: controller)
                case .birdies: BirdieHuntView(controller: controller, low: $huntLow, high: $huntHigh)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .padding(10)
        .navigationTitle("Interference")
    }
}

/// Every noise source known here, one card each: the combs in the capture,
/// those named before, and what the receiver makes itself.
private struct NoiseSourceList: View {
    let controller: StationController
    @Binding var expanded: Set<TrackedComb.ID>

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
            OverloadNote(controller: controller)
            if interference.combs.isEmpty, interference.patterns.isEmpty, interference.ownLineCount == 0,
               interference.namedSources.isEmpty {
                ContentUnavailableView("No Noise Sources", systemImage: "waveform.path.ecg", description: Text(emptyText))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack {
                    Button("Expand All") { expanded = Set(interference.combs.map(\.id)) }.disabled(interference.combs.isEmpty)
                    Button("Collapse All") { expanded = [] }.disabled(expanded.isEmpty)
                }
                .controlSize(.small)
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        if interference.combs.isEmpty {
                            Text(emptyText).font(.callout).foregroundStyle(.secondary)
                        }
                        ForEach(interference.combs) { item in
                            CombCard(controller: controller, item: item, isExpanded: Binding(
                                get: { expanded.contains(item.id) },
                                set: { if $0 { expanded.insert(item.id) } else { expanded.remove(item.id) } }
                            ))
                        }
                        NamedSourceCards(controller: controller)
                        ReceiverSourceCards(controller: controller)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var status: String {
        let interference = controller.interference
        guard interference.settings.findCombs else { return "Off" }
        guard controller.sourceName != nil else { return "Start a receiver or open a recording" }
        guard let band = interference.band else { return "Averaging…" }
        return String(format: "Searching %.3f to %.3f MHz", band.lowerBound / 1e6, band.upperBound / 1e6)
    }

    private var emptyText: String {
        controller.interference.settings.findCombs ? "No combs in this capture." : "Turn on Find combs to look for them."
    }
}

/// Lines found while the receiver is overloaded may be its own products.
struct OverloadNote: View {
    let controller: StationController

    var body: some View {
        if controller.overloaded {
            Label("The receiver is overloaded, which can create lines that aren't on the air. Lower the gain (on an SDRplay, a higher LNA state or more gain reduction) until Overload goes away.",
                  systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// One comb: a line when collapsed, its causes and level chart when expanded.
private struct CombCard: View {
    let controller: StationController
    let item: TrackedComb
    @Binding var isExpanded: Bool

    var body: some View {
        let known = InterferenceFormat.looksLike(controller.interference.sources(like: item.comb))
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Button { isExpanded.toggle() } label: {
                    HStack(alignment: .firstTextBaseline) {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right").font(.caption).frame(width: 12)
                        Circle().fill(CombStyle.color(item)).frame(width: 9, height: 9)
                        Text(InterferenceFormat.title(item.comb)).font(.headline)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(InterferenceFormat.title(item.comb)), \(isExpanded ? "expanded" : "collapsed")")
                Text("\(InterferenceFormat.count(item.comb)), \(InterferenceFormat.range(item.comb))")
                    .font(.callout).foregroundStyle(.secondary)
                Button("Zoom to Comb") { controller.zoom(to: item.comb.fullRange) }.controlSize(.small)
                Spacer()
                Text(item.isPresent ? String(format: "%.1f dB above the floor", item.heightDB) : "Gone").monospacedDigit()
                if let change = item.changeDB {
                    Text(InterferenceFormat.change(change))
                        .monospacedDigit()
                        .bold()
                        .foregroundStyle(changeColor(change))
                        .help("Change since Set Reference")
                }
            }
            if let known {
                Text(known).font(.callout).bold().padding(.leading, 20)
            }
            if isExpanded {
                expandedDetail
            } else if known == nil, let cause = item.causes.first {
                Text("\(cause.confidence.name): \(cause.name)").font(.callout).foregroundStyle(.secondary).padding(.leading, 20)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.08)))
    }

    @ViewBuilder private var expandedDetail: some View {
        CombNameField(controller: controller, item: item)
        CombCheck(controller: controller, item: item)
        ForEach(item.causes) { cause in
            VStack(alignment: .leading, spacing: 1) {
                Text("\(cause.confidence.name): \(cause.name)").font(.callout)
                Text("\(cause.reason) To check: \(cause.test)").font(.caption).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        if let sets = InterferenceFormat.sets(item.comb) {
            Text(sets).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        Text(InterferenceFormat.alignment(item.comb)).font(.caption).foregroundStyle(.secondary)
        if item.heights.count > 1 { CombHeightChart(item: item).frame(height: 70) }
    }

    private func changeColor(_ change: Double) -> Color {
        if change <= -3 { return .green }
        return change >= 3 ? .orange : .secondary
    }
}

/// Names what makes a comb, once it has been found.
private struct CombNameField: View {
    let controller: StationController
    let item: TrackedComb
    @State private var text = ""

    var body: some View {
        HStack {
            TextField("Name, such as LED light", text: $text)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 200)
                .onSubmit(save)
            Button("Name Source", action: save)
                .controlSize(.small)
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .help("Once you know what makes this comb, name it. The app then says so when the same spacing comes back.")
    }

    private func save() {
        controller.interference.name(item.id, text)
        text = ""
    }
}

/// Tells by a small move of the receiver whether a comb is on the air at
/// these frequencies, or a false copy.
private struct CombCheck: View {
    let controller: StationController
    let item: TrackedComb

    var body: some View {
        let check = controller.signalCheck
        let isMine = check.combID == item.id
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                if isMine, check.isRunning {
                    Button("Stop") { check.cancel() }
                    ProgressView(value: check.progress).frame(width: 120)
                } else {
                    Button("Check Signal") { check.check(comb: item.id) }
                        .disabled(controller.receiver == nil || check.isRunning)
                        .help(SignalCheckSummary.help)
                }
            }
            .controlSize(.small)
            if let problem {
                Text("Can't tell. \(problem)").font(.caption).foregroundStyle(.secondary)
            } else if let origin = item.origin {
                Text(origin.title).font(.callout).bold()
                Text(origin.explanation).font(.caption)
                if let advice = origin.advice { Text(advice).font(.caption).foregroundStyle(.secondary) }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var problem: String? {
        guard controller.signalCheck.combID == item.id, let outcome = controller.signalCheck.outcome else { return nil }
        switch outcome {
        case .found: return nil
        case .unsure(let text), .stopped(let text): return text
        }
    }
}

/// The noise sources named before, whether or not they are heard now.
private struct NamedSourceCards: View {
    let controller: StationController

    var body: some View {
        ForEach(controller.interference.namedSources) { source in
            NamedSourceCard(controller: controller, source: source)
        }
    }
}

private struct NamedSourceCard: View {
    let controller: StationController
    let source: NamedNoiseSource
    @State private var isRenaming = false
    @State private var text = ""

    var body: some View {
        let interference = controller.interference
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 4) {
                if isRenaming {
                    TextField("Name", text: $text).textFieldStyle(.roundedBorder).frame(maxWidth: 200).onSubmit(finish)
                } else {
                    Text(source.name).font(.headline)
                }
                Text(detail(isHeard: interference.isHeard(source))).font(.callout).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button(isRenaming ? "Done" : "Rename") {
                if isRenaming {
                    finish()
                } else {
                    text = source.name
                    isRenaming = true
                }
            }
            .controlSize(.small)
            Button("Remove") { interference.removeSource(source.id) }
                .controlSize(.small)
                .help("Forgets this name. The comb is still listed when it is found.")
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.08)))
    }

    private func detail(isHeard: Bool) -> String {
        "Named by you, lines \(InterferenceFormat.spacing(source)) apart. " + (isHeard ? "A comb like it is here now." : "Not found here now.")
    }

    private func finish() {
        controller.interference.rename(source.id, text)
        isRenaming = false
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
    private static let palette: [Color] = [.pink, .orange, .mint, .purple, .yellow]
    /// Each comb keeps its color on the spectrum and in every list.
    static func color(_ item: TrackedComb) -> Color { item.isPresent ? palette[item.id % palette.count] : .gray }
}

/// What a click on a comb shows: what it is, and what can be done with it.
struct CombDetail: View {
    let controller: StationController
    let id: TrackedComb.ID
    let close: () -> Void
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let interference = controller.interference
        VStack(alignment: .leading, spacing: 8) {
            let item = interference.combs.first { $0.id == id }
            HStack(alignment: .firstTextBaseline) {
                Text(item.map { InterferenceFormat.title($0.comb) } ?? "Comb").font(.headline)
                Spacer()
                Button(action: close) { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.cancelAction)
                    .help("Close")
                    .accessibilityLabel("Close")
            }
            if let item {
                Text("\(InterferenceFormat.count(item.comb)) seen, \(InterferenceFormat.range(item.comb))")
                    .font(.callout).foregroundStyle(.secondary)
                if let sets = InterferenceFormat.sets(item.comb) { Text(sets).font(.caption).foregroundStyle(.secondary) }
                if let known = InterferenceFormat.looksLike(interference.sources(like: item.comb)) {
                    Text(known).font(.callout).bold()
                }
                if let cause = item.causes.first {
                    Text("\(cause.confidence.name): \(cause.name)").font(.callout)
                    Text("To check: \(cause.test)").font(.caption).foregroundStyle(.secondary)
                }
                Text(item.isPresent ? String(format: "%.1f dB above the floor", item.heightDB) : "Gone").font(.callout).monospacedDigit()
                if let change = item.changeDB {
                    Text("\(InterferenceFormat.change(change)) since Set Reference").font(.callout).monospacedDigit()
                }
                CombNameField(controller: controller, item: item)
                CombCheck(controller: controller, item: item)
                Divider()
                HStack {
                    Button("Zoom to Comb") {
                        controller.zoom(to: item.comb.fullRange)
                        close()
                    }
                    Button("Set Reference") { interference.setReference() }
                        .help("Remembers how strong each comb is now, to show what switching things off changes.")
                }
                HStack {
                    Button("Interference Window…") {
                        UserDefaults.standard.set(InterferenceTab.combs.rawValue, forKey: InterferenceTab.key)
                        openWindow(id: InterferenceWindow.windowID)
                        close()
                    }
                    Button("Hide Marks") {
                        interference.settings.showMarks = false
                        close()
                    }
                    .help("Analysis > Interference > Mark Combs on Spectrum brings them back.")
                }
            } else {
                Text("This comb is no longer found.").foregroundStyle(.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(12)
        .frame(width: 320, alignment: .leading)
        .onAppear { controller.interference.hold(id) }
        .onDisappear { controller.interference.release(id) }
    }
}

// MARK: Carrier lists

/// A comb in the carrier lists: one row in place of a carrier per line.
struct CombRow: View {
    let controller: StationController
    let item: TrackedComb
    @State private var showsDetail = false

    private var detail: String {
        if let known = InterferenceFormat.looksLike(controller.interference.sources(like: item.comb)) { return known }
        guard let cause = item.causes.first else { return " " }
        return "\(cause.confidence.name): \(cause.name)"
    }

    var body: some View {
        Button { showsDetail = true } label: {
            HStack(alignment: .top, spacing: 6) {
                Circle().fill(CombStyle.color(item)).frame(width: 8, height: 8).padding(.top, 4)
                VStack(alignment: .leading, spacing: 1) {
                    Text("\(InterferenceFormat.title(item.comb)) (\(item.comb.allLines.count) lines)").font(.caption)
                    // Always two lines, the height of a carrier row, so the
                    // sidebar list keeps its height.
                    Text(detail)
                        .font(.caption2).foregroundStyle(.secondary)
                        .lineLimit(2, reservesSpace: true)
                }
                Spacer(minLength: 4)
                Image(systemName: "info.circle").foregroundStyle(.secondary)
            }
            .padding(4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .popover(isPresented: $showsDetail) { CombDetail(controller: controller, id: item.id) { showsDetail = false } }
        .help("Evenly spaced lines from one source, listed as one item. Click for its likely cause and what to do about it.")
    }
}

// MARK: Marks on the spectrum

/// Ticks along the foot of the spectrum at every line of each comb, and the
/// comb's name to click. Each comb keeps its row and color; combs that don't
/// fit are counted, not drawn over the trace.
struct CombMarks: View {
    let controller: StationController
    @State private var selected: TrackedComb.ID?
    @Environment(\.openWindow) private var openWindow

    private static let rowHeight: CGFloat = 20
    private static let maximumRows = 4

    var body: some View {
        let interference = controller.interference
        if interference.settings.findCombs, interference.settings.showMarks {
            // One whose details are open keeps its mark, or its popover would go.
            let combs = interference.combs.filter { $0.id == selected || ($0.isPresent && isVisible($0)) }
            GeometryReader { geometry in
                let split = geometry.size.height * CGFloat(controller.spectrumFraction)
                // At most the lower half of the spectrum, above its labels.
                let room = Int((split / 2 - 20 - controller.spectrumFootHeight) / Self.rowHeight)
                let shown = rows(combs, most: max(min(room, Self.maximumRows), 0))
                ZStack(alignment: .topLeading) {
                    Canvas { context, size in
                        for (row, item) in shown.enumerated() { draw(item, context, width: size.width, y: baseline(row, split)) }
                    }
                    .allowsHitTesting(false)
                    ForEach(Array(shown.enumerated()), id: \.element.id) { row, item in
                        chip(chipText(item), color: CombStyle.color(item)) { selected = item.id }
                            .popover(isPresented: Binding(get: { selected == item.id }, set: { if !$0, selected == item.id { selected = nil } })) {
                                CombDetail(controller: controller, id: item.id) { selected = nil }
                            }
                            .help("Click for the comb's likely cause, to zoom to it or to track it down.")
                            .offset(x: chipX(item, width: geometry.size.width), y: baseline(row, split) - 17)
                    }
                    if combs.count > shown.count, !shown.isEmpty {
                        chip("\(combs.count - shown.count) more…", color: .gray) {
                            UserDefaults.standard.set(InterferenceTab.combs.rawValue, forKey: InterferenceTab.key)
                            openWindow(id: InterferenceWindow.windowID)
                        }
                        .help("Lists every comb in the Interference window.")
                        .offset(x: 44, y: baseline(shown.count, split) - 17)
                    }
                }
            }
        }
    }

    /// "16.000 kHz comb: LED light?"
    private func chipText(_ item: TrackedComb) -> String {
        let title = InterferenceFormat.title(item.comb)
        guard let name = controller.interference.sources(like: item.comb).first?.name else { return title }
        let short: String = name.count > 24 ? String(name.prefix(23)) + "…" : name
        return "\(title): \(short)?"
    }

    private func rows(_ combs: [TrackedComb], most: Int) -> [TrackedComb] {
        var shown = Array(combs.prefix(most))
        if let open = combs.first(where: { $0.id == selected }), !shown.contains(where: { $0.id == selected }) {
            if !shown.isEmpty { shown.removeLast() }
            shown.append(open)
        }
        return shown
    }

    /// Above the frequency labels, the marker chip and the receiver center caption.
    private func baseline(_ row: Int, _ split: CGFloat) -> CGFloat {
        split - 20 - controller.spectrumFootHeight - CGFloat(row) * Self.rowHeight
    }

    private func isVisible(_ item: TrackedComb) -> Bool { item.comb.fullRange.overlaps(controller.viewport.visible) }

    /// At the left end of the comb's bar, clear of the level labels and the
    /// right edge.
    private func chipX(_ item: TrackedComb, width: CGFloat) -> CGFloat {
        let start = CGFloat(controller.viewport.fraction(of: item.comb.fullRange.lowerBound)) * width
        return min(max(start + 4, 44), max(width - 120, 44))
    }

    private func chip(_ title: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.white)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(RoundedRectangle(cornerRadius: 3).fill(Color.black.opacity(0.75)))
                .overlay(RoundedRectangle(cornerRadius: 3).stroke(color.opacity(0.8), lineWidth: 1))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
    }

    private func draw(_ item: TrackedComb, _ context: GraphicsContext, width: CGFloat, y: CGFloat) {
        let viewport = controller.viewport
        let visible = viewport.visible
        let low = max(item.comb.fullRange.lowerBound, visible.lowerBound)
        let high = min(item.comb.fullRange.upperBound, visible.upperBound)
        guard low < high else { return }
        let x0 = CGFloat(viewport.fraction(of: low)) * width
        let x1 = CGFloat(viewport.fraction(of: high)) * width
        var path = Path()
        path.move(to: CGPoint(x: x0, y: y))
        path.addLine(to: CGPoint(x: x1, y: y))
        let color = CombStyle.color(item)
        context.stroke(path, with: .color(color.opacity(0.85)), lineWidth: 1)
        // A tick at every line, thinner when they are close. Further sets of
        // lines get shorter ticks, once there is room to tell them apart.
        let sets = item.comb.sets
        for (index, set) in sets.enumerated() {
            let gap = CGFloat(set.spacing.value / max(viewport.visibleWidth, 1)) * width
            guard gap >= (index == 0 ? 2 : 2.5 * CGFloat(sets.count)) else { continue }
            var ticks = Path()
            for f in set.predictedLines(in: low ... high) {
                let x = CGFloat(viewport.fraction(of: f)) * width
                ticks.move(to: CGPoint(x: x, y: y - (index == 0 ? 6 : 3)))
                ticks.addLine(to: CGPoint(x: x, y: y))
            }
            context.stroke(ticks, with: .color(color.opacity(0.85)), lineWidth: gap >= 4 ? 1 : 0.5)
        }
    }
}
#endif

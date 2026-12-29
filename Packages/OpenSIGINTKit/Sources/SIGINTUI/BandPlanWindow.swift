// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(MetalKit) && canImport(SwiftUI)
import SIGINTAudio
import SIGINTIdentify
import SwiftUI
import UniformTypeIdentifiers

/// The View menu's Band Plan item.
struct BandPlanMenuItem: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Band Plan…") { openWindow(id: BandPlanWindow.windowID) }
            .keyboardShortcut("b", modifiers: [.command, .shift])
    }
}

/// The Band Plan window as a scene, for the app to add.
public struct BandPlanScene: Scene {
    let controller: StationController

    public init(controller: StationController) { self.controller = controller }

    public var body: some Scene {
        WindowGroup("Band Plan", id: BandPlanWindow.windowID) {
            BandPlanWindow(controller: controller)
                .secondaryWindow()
                #if os(macOS)
                .frame(minWidth: 820, minHeight: 600)
                #endif
        }
        #if os(macOS)
        .defaultSize(width: 1_200, height: 780)
        #endif
    }
}

/// The whole band plan to browse, search and edit, and to tune from.
struct BandPlanWindow: View {
    static let windowID = "band-plan"
    @State private var model: BandPlanWindowModel
    @State private var incoming: BandPlanEdits?
    @State private var fileProblem: String?

    init(controller: StationController) { _model = State(initialValue: BandPlanWindowModel(controller: controller)) }

    var body: some View {
        let result = model.result
        HStack(spacing: 0) {
            sidebar(result).frame(width: 270)
            Divider()
            VStack(spacing: 0) {
                BandPlanOverview(model: model, lit: result.lit, found: result.found).frame(height: overviewHeight)
                toolbar
                BandPlanDetail(model: model, lit: result.lit).frame(height: BandPlanDetail.height(receivers: model.receivers.count, hasMine: !model.plan.mine.isEmpty))
                Divider()
                ScrollView {
                    Group {
                        if model.draft != nil {
                            BandPlanForm(model: model)
                        } else if let entry = model.selected {
                            BandPlanEntryDetails(model: model, entry: entry)
                        } else {
                            Text("Click a band, a use or a channel for its details. Scroll to zoom, drag to move, and double-click to zoom to an entry.")
                        }
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                Divider()
                Text(model.hover ?? model.status)
                    .lineLimit(1)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 7)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .environment(\.colorScheme, .dark)
        .background(Color(red: 0.11, green: 0.114, blue: 0.125))
        .navigationTitle("Band Plan")
        .toolbar {
            Menu {
                BandPlanColorsPicker(title: "Colors", controller: model.controller)
                    .pickerStyle(.inline)
                    .labelsHidden()
            } label: {
                Label("Colors", systemImage: "paintpalette").labelStyle(.titleAndIcon)
            }
            .help("Colors\nPicks the color scheme here and on the bars above the waterfall.")
        }
        .onAppear {
            model.refreshReceivers()
            if let problem = model.store.problem { model.status = problem }
        }
        .onChange(of: model.controller.catalog.flatMap(\.devices)) { model.refreshReceivers() }
        .onChange(of: model.controller.receiver == nil) { model.refreshReceivers() }
        .alert("Add these band plan entries?", isPresented: Binding(get: { incoming != nil }, set: { if !$0 { incoming = nil } }),
               presenting: incoming) { edits in
            Button("Add") {
                model.store.merge(edits)
                model.status = model.store.problem ?? "Added. The bars above the waterfall show them too."
            }
            Button("Cancel", role: .cancel) {}
        } message: { edits in
            let effect = model.store.effect(of: edits)
            Text("\(effect.new) new, and \(effect.replaced) that replace changes of yours. The built-in plan stays as it is.")
        }
        .alert(model.toRemove.map(BandPlanWindowModel.removeQuestion) ?? "",
               isPresented: Binding(get: { model.toRemove != nil }, set: { if !$0 { model.toRemove = nil } }),
               presenting: model.toRemove) { entry in
            Button(BandPlanWindowModel.removeTitle(entry), role: .destructive) { model.revert(entry) }
            Button("Cancel", role: .cancel) {}
        } message: { Text(BandPlanWindowModel.removeWarning($0)) }
        .alert("The file could not be used", isPresented: Binding(get: { fileProblem != nil }, set: { if !$0 { fileProblem = nil } }),
               presenting: fileProblem) { _ in
            Button("OK") {}
        } message: { Text($0) }
    }

    private var overviewHeight: CGFloat { 72 + CGFloat(max(model.receivers.count, 1)) * 11 }

    // MARK: List

    private func sidebar(_ result: BandPlanSearch.Result) -> some View {
        @Bindable var model = model
        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                BandPlanSearchField(model: model)
                    // The recent searches open over what is below.
                    .zIndex(1)
                Picker("Tag", selection: $model.search.tag) {
                    Text("All tags").tag(BandPlanSearch.TagChoice.all)
                    Text("My changes").tag(BandPlanSearch.TagChoice.own)
                    Divider()
                    ForEach(model.store.tagNames, id: \.self) { Text($0).tag(BandPlanSearch.TagChoice.tag($0)) }
                }
                .help("Tag\nLists everything with this tag and grays out the rest.")
                Picker("Sort", selection: $model.search.sort) {
                    ForEach(BandPlanSearch.Sort.allCases) { Text($0.rawValue).tag($0) }
                }
                Toggle("Only in range", isOn: $model.onlyInRange)
                    .disabled(model.receivers.isEmpty)
                    .help(model.receivers.isEmpty ? "Only in Range\nNo receiver is attached." : "Only in Range\nLeaves out what your receiver can't tune.")
                Toggle("Only in view", isOn: $model.onlyInView)
                    .help("Only in View\nLists only results in the stretch shown at the right. Clicking one selects it without zooming; double-click it in the picture to zoom.")
                Text(result.title).foregroundStyle(.secondary)
            }
            .padding(12)
            .zIndex(1)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(result.entries, id: \.id) { row($0) }
                }
            }
            Divider()
            footer
        }
    }

    /// Adding and files, kept small below the list.
    private var footer: some View {
        let count = model.store.edits.count
        let listed = model.store.edits(in: model.result.entries)
        return HStack(spacing: 6) {
            Menu {
                Section("My Entries") {
                    Button("Add Band") { model.startAdding(.band) }
                    Button("Add Expected Use") { model.startAdding(.use) }
                    Button("Add Channel") { model.startAdding(.channel) }
                }
            } label: {
                Image(systemName: "plus")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            // An open form is saved or canceled first.
            .disabled(model.draft != nil)
            .help("Add\nAdds a band, an expected use or a channel of your own.")
            .accessibilityLabel("Add")
            #if os(macOS)
            Menu {
                Section("My Entries") {
                    Button("Import…") { importFile() }
                    Button("Export Listed Entries (\(listed.count))…") { export(listed, name: "band-plan-listed.json") }
                        .disabled(listed.isEmpty)
                    Button("Export All My Entries (\(count))…") { export(model.store.edits, name: "band-plan-changes.json") }
                        .disabled(count == 0)
                }
            } label: {
                Image(systemName: "ellipsis")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Import and Export\nImport adds entries from a file, after showing how many. Export saves entries you added or changed: those in the list now, or all.")
            .accessibilityLabel("Import and export")
            #endif
            Spacer(minLength: 4)
            if count > 0 {
                Button(count == 1 ? "1 change of yours" : "\(count) changes of yours") {
                    model.search.text = ""
                    model.search.tag = .own
                }
                .buttonStyle(.plain)
                .font(.caption)
                .foregroundStyle(.secondary)
                .help("Your Changes\nLists what you added or changed. It is kept in a separate file.")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
    }

    private func row(_ entry: BandBarEntry) -> some View {
        Button { model.open(entry) } label: {
            HStack(spacing: 9) {
                Rectangle().fill(model.colors.swatch(of: entry).color).frame(width: 9)
                VStack(alignment: .leading, spacing: 1) {
                    Text(BandPlanSearch.title(of: entry)).lineLimit(2)
                    Text(BandPlanWindowModel.rangeText(entry)).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(entry.id == model.selected?.id ? Color.accentColor.opacity(0.45) : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu { BandPlanEntryMenu(model: model, entry: entry) }
    }

    // MARK: View buttons

    private var toolbar: some View {
        HStack(spacing: 6) {
            Button("Whole Range") { model.view.show(BandPlanView.limits) }
            Button("HF") { model.view.show(3e6 ... 30e6) }.help("HF\nShows 3 to 30 MHz.")
            Button("VHF") { model.view.show(30e6 ... 300e6) }.help("VHF\nShows 30 to 300 MHz.")
            Button("UHF") { model.view.show(300e6 ... 3e9) }.help("UHF\nShows 300 to 3000 MHz.")
            Button("Show Receiver") { model.showReceiver() }
                .disabled(model.controller.receiver == nil)
                .help("Show Receiver\nShows what the open receiver receives now.")
            Spacer(minLength: 8)
            Text(BandPlanView.label(model.view.low.rounded(toStep: model.view)) + " to " + BandPlanView.label(model.view.high.rounded(toStep: model.view)))
                .monospacedDigit()
                .lineLimit(1)
            Spacer(minLength: 8)
            Button("Zoom Out") { model.view.zoom(by: 0.5) }
            Button("Zoom In") { model.view.zoom(by: 2) }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    // MARK: Files

    #if os(macOS)
    private func export(_ entries: [BandPlanEdit], name: String) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try BandPlanEdits(entries: entries).data().write(to: url, options: .atomic)
            model.status = "Saved \(entries.count) \(entries.count == 1 ? "entry" : "entries") to \(url.lastPathComponent)."
        } catch {
            fileProblem = error.localizedDescription
        }
    }

    private func importFile() {
        guard let url = DecoderPanels.open(types: [.json], title: "Add entries from a band plan file") else { return }
        do {
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size < 5_000_000 else {
                fileProblem = "It is too large to be a band plan file."
                return
            }
            incoming = try BandPlanEdits.load(from: Data(contentsOf: url))
        } catch let error as SignatureLibrary.LoadError {
            switch error {
            case .unsupportedVersion: fileProblem = "It was made by a newer version of this app."
            case .invalid(let problems): fileProblem = problems.prefix(3).joined(separator: "\n")
            default: fileProblem = "It is not a band plan file made with Export."
            }
        } catch {
            fileProblem = "It is not a band plan file made with Export."
        }
    }
    #endif
}

/// Looks like the search field of a browser or the Finder: a magnifying glass
/// at the left and a button that clears the text. Clicking the empty field
/// lists recent searches; the magnifying glass has them at any time.
private struct BandPlanSearchField: View {
    @Bindable var model: BandPlanWindowModel
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 5) {
            Menu {
                if model.recentSearches.isEmpty {
                    Text("No Recent Searches")
                } else {
                    Section("Recent Searches") {
                        ForEach(model.recentSearches, id: \.self) { text in
                            Button(text) { model.searchAgain(text) }
                        }
                    }
                    Divider()
                    Button("Clear Recent Searches") { model.clearRecentSearches() }
                }
            } label: {
                Image(systemName: "magnifyingglass")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Recent Searches")
            .accessibilityLabel("Recent searches")
            TextField("Search the band plan", text: $model.search.text)
                .textFieldStyle(.plain)
                .focused($isFocused)
                .onSubmit { model.rememberSearch() }
                .accessibilityLabel("Search the band plan")
                .help("Search\nFinds a name, a tag, a channel such as marine 16, or a frequency such as 146.52.")
            if !model.search.text.isEmpty {
                Button { model.search.text = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("Clear Search")
                    .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 5)
        .background(Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(isFocused ? Color.accentColor : Color.white.opacity(0.25), lineWidth: isFocused ? 2 : 1))
        .overlay(alignment: .topLeading) {
            if isFocused, model.search.text.isEmpty, !model.recentSearches.isEmpty {
                recents.offset(y: 32)
            }
        }
        // A new window gives its first text field the keyboard, which would
        // open the list unasked.
        .onAppear { DispatchQueue.main.async { isFocused = false } }
    }

    private var recents: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(model.recentSearches, id: \.self) { text in
                row(text, systemImage: "clock.arrow.circlepath") { model.searchAgain(text) }
            }
            Divider().padding(.vertical, 4)
            row("Clear Recent Searches", systemImage: "trash") { model.clearRecentSearches() }
        }
        .padding(.vertical, 5)
        .frame(width: 246, alignment: .leading)
        .background(Color(red: 0.204, green: 0.212, blue: 0.235), in: RoundedRectangle(cornerRadius: 6))
        .shadow(color: .black.opacity(0.6), radius: 10, y: 5)
    }

    private func row(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button {
            action()
            isFocused = false
        } label: {
            HStack(spacing: 7) {
                Image(systemName: systemImage).foregroundStyle(.secondary).frame(width: 16)
                Text(title).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

extension Double {
    /// Rounded to about a thousandth of what the view shows.
    fileprivate func rounded(toStep view: BandPlanView) -> Double {
        let step = pow(10, log10(max(view.high - view.low, 1) / 1_000).rounded(.down))
        let fine = min(step, pow(10, log10(self).rounded(.down) - 2))
        return (self / fine).rounded() * fine
    }
}

// MARK: - Pictures

/// The tags at the left take the same room in both pictures.
private struct BandPlanScale {
    var view: BandPlanView
    var width: CGFloat

    static let tag = CGFloat(BandBarLayout.tagWidth)

    func x(_ hertz: Double) -> Double { Double(Self.tag) + view.fraction(of: hertz) * Double(max(width - Self.tag, 1)) }
    func fraction(atX x: CGFloat) -> Double { Double((x - Self.tag) / max(width - Self.tag, 1)) }
    func hertz(atX x: CGFloat) -> Double { view.frequency(atFraction: fraction(atX: x)) }
}

private func label(_ text: String, _ color: Color = Color(white: 0.9)) -> Text {
    Text(text).font(.system(size: 11)).foregroundColor(color)
}

/// What a receiver can tune (gray) and receives now (light blue).
private func drawLane(_ context: GraphicsContext, _ receiver: BandPlanReceiver, scale: BandPlanScale, y: CGFloat, height: CGFloat) {
    for range in receiver.ranges {
        let low = max(scale.x(range.lowerBound), Double(BandPlanScale.tag)), high = min(scale.x(range.upperBound), Double(scale.width))
        guard high > low else { continue }
        context.fill(Path(CGRect(x: low, y: Double(y), width: high - low, height: Double(height))), with: .color(Color(red: 0.3, green: 0.33, blue: 0.39)))
    }
    for span in receiver.receiving {
        let low = scale.x(span.lowerBound), high = max(scale.x(span.upperBound), low + 3)
        let left = max(low, Double(BandPlanScale.tag)), right = min(high, Double(scale.width))
        guard right > left else { continue }
        context.fill(Path(CGRect(x: left, y: Double(y), width: right - left, height: Double(height))), with: .color(Color(red: 0.22, green: 0.82, blue: 1)))
    }
}

/// Says where `receiver` can't tune, in the empty parts of its row.
private func drawOutOfRange(_ context: GraphicsContext, _ receiver: BandPlanReceiver, scale: BandPlanScale, y: CGFloat, height: CGFloat) {
    for gap in receiver.gaps {
        let low = max(scale.x(gap.lowerBound), Double(BandPlanScale.tag)), high = min(scale.x(gap.upperBound), Double(scale.width))
        guard high > low else { continue }
        for words in ["Out of range for " + receiver.name, "Out of range"] {
            let text = label(words, Color(white: 0.76))
            let size = context.resolve(text).measure(in: CGSize(width: 1_000, height: 40))
            guard Double(size.width) + 16 <= high - low else { continue }
            context.draw(text, at: CGPoint(x: (low + high) / 2, y: Double(y + height / 2)))
            break
        }
    }
}

/// The whole range, with a box around the part shown below. Click or drag to
/// move the box.
private struct BandPlanOverview: View {
    let model: BandPlanWindowModel
    let lit: Set<String>?
    /// What a search or tag found.
    let found: Set<String>?

    private static let ranges: [(String, Double, Double)] = [
        ("VLF", 0.01, 0.03), ("LF", 0.03, 0.3), ("MF", 0.3, 3), ("HF", 3, 30), ("VHF", 30, 300), ("UHF", 300, 3_000),
    ]

    var body: some View {
        let receivers = model.receivers, view = model.view, plan = model.plan, colors = model.colors
        GeometryReader { geometry in
            let scale = BandPlanScale(view: BandPlanView(BandPlanView.limits), width: geometry.size.width)
            Canvas { context, size in
                let painter = BandBarPainter(context: context, colors: colors, lit: lit)
                var end = Double(BandPlanScale.tag)
                for (name, low, high) in Self.ranges {
                    context.draw(label(name, Color(white: 0.76)), at: CGPoint(x: (scale.x(low * 1e6) + scale.x(high * 1e6)) / 2, y: 10))
                }
                for hertz in [1e5, 1e6, 1e7, 1e8, 1e9] {
                    let text = BandPlanView.label(hertz), x = scale.x(hertz), half = painter.measure(text) / 2
                    guard x - half > end + 6, x + half < Double(size.width) else { continue }
                    end = x + half
                    context.draw(label(text), at: CGPoint(x: x, y: 25))
                }
                let bands = BandBarLayout(plan: plan, width: Double(size.width), x: scale.x, names: { _ in false }, measure: { _ in .infinity })
                for band in bands.bands where band.upper > Double(BandPlanScale.tag) {
                    let low = max(band.lower, Double(BandPlanScale.tag))
                    context.fill(Path(CGRect(x: low, y: 36, width: max(band.upper - low, 1), height: 24)), with: .color(painter.fill(band.entry)))
                }
                if let found {
                    for entry in plan.modes + plan.channels + plan.mine where found.contains(entry.id) {
                        let low = scale.x(entry.lowerHz), width = max(scale.x(entry.upperHz) - low, 2)
                        context.fill(Path(CGRect(x: low, y: 40, width: width, height: 16)), with: .color(colors.swatch(of: entry).color))
                    }
                }
                context.draw(label("Bands", Color(white: 0.82)), at: CGPoint(x: 8, y: 48), anchor: .leading)
                for (index, receiver) in receivers.enumerated() {
                    drawLane(context, receiver, scale: scale, y: 67 + CGFloat(index) * 11, height: 6)
                }
                let low = scale.x(view.low), high = scale.x(view.high), middle = (low + high) / 2, width = max(high - low, 8)
                context.stroke(Path(CGRect(x: middle - width / 2, y: 33, width: width, height: 30)), with: .color(.white), lineWidth: 2)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { model.view.center(on: scale.hertz(atX: $0.location.x)) })
        }
        .background(Color(white: 0.06))
        .accessibilityLabel("The whole band plan from 10 kHz to 6000 MHz")
    }
}

/// The part in view: frequencies, bands, expected uses, channels, the user's
/// own entries if there are any, then a row per receiver.
private struct BandPlanDetail: View {
    let model: BandPlanWindowModel
    let lit: Set<String>?
    @State private var dragStart: BandPlanView?

    private static let allRows: [(bar: BandBarGeometry.Bar, y: CGFloat, height: CGFloat)] = [
        (.bands, 26, 32), (.modes, 60, 26), (.channels, 88, 26), (.mine, 116, 26),
    ]
    private var rows: ArraySlice<(bar: BandBarGeometry.Bar, y: CGFloat, height: CGFloat)> {
        Self.allRows.prefix(model.plan.mine.isEmpty ? 3 : 4)
    }
    private static func lanes(hasMine: Bool) -> CGFloat { hasMine ? 154 : 126 }

    static func height(receivers: Int, hasMine: Bool) -> CGFloat { lanes(hasMine: hasMine) + CGFloat(max(receivers, 1)) * 34 }

    var body: some View {
        let receivers = model.receivers, plan = model.plan, colors = model.colors
        GeometryReader { geometry in
            let scale = BandPlanScale(view: model.view, width: geometry.size.width)
            Canvas { context, size in
                drawTicks(context, scale: scale, size: size)
                var painter = BandBarPainter(context: context, colors: colors, picked: model.selected?.id, lit: lit)
                let layout = BandBarLayout(plan: plan, width: Double(size.width), x: scale.x, names: painter.isLit, measure: painter.measure)
                for row in rows {
                    painter.height = row.height
                    switch row.bar {
                    case .bands: painter.drawBands(layout, y: row.y, width: size.width)
                    case .modes: painter.drawModes(layout, y: row.y, width: size.width)
                    case .channels: painter.drawChannels(layout, y: row.y, width: size.width)
                    case .mine: painter.drawMine(layout, y: row.y, width: size.width)
                    }
                }
                drawReceivers(context, receivers, scale: scale)
                if model.controller.audio.enabled {
                    let x = scale.x(model.controller.audio.demod.vfoFrequency)
                    if x > Double(BandPlanScale.tag), x < Double(size.width) {
                        context.fill(Path(CGRect(x: x - 1, y: 22, width: 2, height: Double(size.height) - 22)), with: .color(.orange))
                    }
                }
            }
            .contentShape(Rectangle())
            .gesture(drag(scale))
            .simultaneousGesture(SpatialTapGesture(count: 2).onEnded { tap in
                if model.draft == nil, let hit = entry(at: tap.location, scale: scale) { model.show(hit) }
            })
            .onContinuousHover { phase in
                switch phase {
                case .active(let point):
                    let hit = entry(at: point, scale: scale)
                    model.hover = hit.map(hoverText)
                    if model.pointed != hit { model.pointed = hit }
                // The pointer leaves for the context menu, which still needs
                // the entry.
                case .ended: model.hover = nil
                }
            }
            .contextMenu { BandPlanPictureMenu(model: model) }
            #if os(macOS)
            .background(BandPlanScrollCatcher { amount, isSideways, x in
                if isSideways {
                    model.view.pan(by: -amount / Double(max(scale.width - BandPlanScale.tag, 1)))
                } else {
                    model.view.zoom(by: exp(max(-60, min(60, amount)) / 120), at: max(0, min(1, scale.fraction(atX: x))))
                }
            })
            #endif
        }
        .background(Color(white: 0.045))
        .accessibilityLabel("The band plan in detail, with the range of each receiver")
    }

    private func hoverText(_ entry: BandBarEntry) -> String {
        let text = BandPlanSearch.title(of: entry) + ", " + BandPlanWindowModel.rangeText(entry)
        guard let outOfRange = model.outOfRangeText(entry) else { return text }
        return text + ". " + outOfRange
    }

    private func drawTicks(_ context: GraphicsContext, scale: BandPlanScale, size: CGSize) {
        context.draw(label("MHz", Color(white: 0.82)), at: CGPoint(x: 8, y: 13), anchor: .leading)
        var taken: [ClosedRange<Double>] = []
        for hertz in scale.view.ticks {
            let x = scale.x(hertz), text = label(BandBarDetails.megahertz(hertz))
            let half = Double(context.resolve(text).measure(in: CGSize(width: 400, height: 40)).width) / 2 + 5
            guard x - half > Double(BandPlanScale.tag), x + half < Double(size.width) else { continue }
            context.fill(Path(CGRect(x: x, y: 22, width: 1, height: Double(size.height) - 22)), with: .color(Color(white: 0.18)))
            let room = x - half ... x + half
            guard !taken.contains(where: { $0.overlaps(room) }) else { continue }
            taken.append(room)
            context.draw(text, at: CGPoint(x: x, y: 13))
        }
    }

    private func drawReceivers(_ context: GraphicsContext, _ receivers: [BandPlanReceiver], scale: BandPlanScale) {
        let left = BandPlanScale.tag, lanes = Self.lanes(hasMine: !model.plan.mine.isEmpty)
        if receivers.isEmpty {
            context.draw(label("No receiver is attached.", Color(white: 0.76)), at: CGPoint(x: left, y: lanes + 12), anchor: .leading)
        }
        for (index, receiver) in receivers.enumerated() {
            let y = lanes + CGFloat(index) * 34
            drawOutOfRange(context, receiver, scale: scale, y: y, height: 10)
            drawLane(context, receiver, scale: scale, y: y, height: 10)
            var text = receiver.name
            if receiver.receiving.isEmpty {
                text += receiver.ranges.isEmpty ? ", range not known" : ", tunes " + receiver.rangeText
            } else {
                text += ", receiving " + receiver.receiving.map { BandPlanView.label($0.lowerBound) + " to " + BandPlanView.label($0.upperBound) }
                    .joined(separator: " and ")
            }
            context.draw(label(text, receiver.receiving.isEmpty ? Color(white: 0.76) : Color(red: 0.62, green: 0.9, blue: 1)),
                         at: CGPoint(x: left, y: y + 22), anchor: .leading)
        }
    }

    /// A drag moves the view, a click without moving selects.
    private func drag(_ scale: BandPlanScale) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { drag in
                if dragStart == nil, abs(drag.translation.width) < 4 { return }
                let start = dragStart ?? model.view
                dragStart = start
                var view = start
                view.pan(by: -Double(drag.translation.width / max(scale.width - BandPlanScale.tag, 1)))
                model.view = view
            }
            .onEnded { drag in
                if dragStart == nil {
                    if let hit = entry(at: drag.location, scale: scale) {
                        model.select(hit, at: scale.hertz(atX: drag.location.x))
                    } else {
                        model.deselect()
                    }
                }
                dragStart = nil
            }
    }

    private func entry(at point: CGPoint, scale: BandPlanScale) -> BandBarEntry? {
        guard point.x > BandPlanScale.tag, let row = rows.first(where: { point.y >= $0.y && point.y < $0.y + $0.height }) else { return nil }
        let layout = BandBarLayout(plan: model.plan, width: Double(scale.width), x: scale.x, names: { _ in false }, measure: { _ in .infinity })
        return layout.entry(at: Double(point.x), in: row.bar)
    }
}

#if os(macOS)
/// Scrolling over the detail view: up and down zooms, sideways moves. Takes
/// no clicks.
private struct BandPlanScrollCatcher: NSViewRepresentable {
    /// Points, whether sideways, and where the pointer is.
    let onScroll: @MainActor (Double, Bool, CGFloat) -> Void

    func makeNSView(context: Context) -> CatcherView {
        let view = CatcherView()
        view.onScroll = onScroll
        return view
    }

    func updateNSView(_ view: CatcherView, context: Context) { view.onScroll = onScroll }

    final class CatcherView: NSView {
        var onScroll: (@MainActor (Double, Bool, CGFloat) -> Void)?
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                // Local monitors run on the main thread.
                let consumed = MainActor.assumeIsolated { () -> Bool in
                    guard let self, event.window === self.window else { return false }
                    let point = self.convert(event.locationInWindow, from: nil)
                    guard self.bounds.contains(point) else { return false }
                    let sideways = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
                    let amount = sideways ? event.scrollingDeltaX : event.scrollingDeltaY
                    // A mouse wheel counts lines, a trackpad points.
                    let points = Double(amount) * (event.hasPreciseScrollingDeltas ? 1 : 12)
                    if points != 0 { self.onScroll?(points, sideways, point.x) }
                    return true
                }
                return consumed ? nil : event
            }
        }

        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }
    }
}
#endif

// MARK: - Details

/// What an entry says, its buttons, and going there.
private struct BandPlanEntryDetails: View {
    let model: BandPlanWindowModel
    let entry: BandBarEntry

    var body: some View {
        HStack(alignment: .top, spacing: 28) {
            about.frame(maxWidth: .infinity, alignment: .leading)
            go.frame(width: 300, alignment: .leading)
        }
    }

    private var about: some View {
        let details = BandBarDetails(entry, plan: model.plan)
        return VStack(alignment: .leading, spacing: 5) {
            Text(BandPlanSearch.title(of: entry)).font(.headline)
            Text(details.range).monospacedDigit()
            if let outOfRange = model.outOfRangeText(entry) { Label(outOfRange, systemImage: "antenna.radiowaves.left.and.right.slash") }
            Text(details.basis)
            if let rule = details.rule { Text(rule) }
            if let note = details.note { Text(note) }
            if let letters = details.letterBand { Text(letters) }
            if !entry.tags.isEmpty {
                HStack(spacing: 6) {
                    ForEach(entry.tags, id: \.self) { tag in
                        Button(tag) { model.pick(tag: tag) }
                            .controlSize(.small)
                            .help("\(tag)\nLists everything with this tag.")
                    }
                }
            }
            if let builtIn = model.builtInText(for: entry) {
                Text(builtIn).foregroundStyle(Color(red: 1, green: 0.83, blue: 0.47))
            } else if !BandPlanWindowModel.isAdded(entry) {
                Text("Source: " + details.source).font(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                Button("Zoom to This") { model.show(entry) }
                if model.canEdit(entry) { Button("Edit…") { model.startEditing(entry) } }
                if entry.isOwn {
                    Button(BandPlanWindowModel.removeTitle(entry) + "…") { model.askToRemove(entry) }
                }
            }
            .padding(.top, 6)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var go: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Go to \(BandPlanView.label(model.hertz))").font(.headline).monospacedDigit()
            HStack(spacing: 8) {
                Button("Tune Here") { model.tuneHere() }
                    .disabled(model.tuneRefusal != nil)
                    .help("Tune Here\nMoves the open receiver so that it receives this frequency.")
                Button("Listen Here") { model.listenHere() }
                    .disabled(model.listenRefusal != nil)
                    .help("Listen Here\nListens here with the mode and filter usual for it. Moves the receiver only if it can't hear this now.")
            }
            .buttonStyle(.borderedProminent)
            Text(model.goText).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The context menu of an entry, in the list and in the picture.
private struct BandPlanEntryMenu: View {
    let model: BandPlanWindowModel
    let entry: BandBarEntry

    var body: some View {
        let hertz = BandPlanWindowModel.hertz(for: entry)
        Group {
            Section(BandPlanSearch.title(of: entry)) {
                Button("Zoom to This") {
                    model.select(entry)
                    model.show(entry)
                }
                Button("Tune Here") { model.tune(to: entry) }
                    .disabled(model.tuneRefusal(at: hertz) != nil)
                Button("Listen Here") { model.listen(to: entry) }
                    .disabled(model.controller.listenRefusal(at: hertz) != nil)
            }
            if model.canEdit(entry) {
                Divider()
                Button("Edit…") {
                    model.select(entry)
                    model.startEditing(entry)
                }
            }
            if entry.isOwn {
                Button(BandPlanWindowModel.removeTitle(entry) + "…", role: .destructive) { model.askToRemove(entry) }
            }
        }
        // An open form is saved or canceled first.
        .disabled(model.draft != nil)
    }
}

/// The picture's context menu, for the entry the pointer was on.
private struct BandPlanPictureMenu: View {
    let model: BandPlanWindowModel

    var body: some View {
        if let entry = model.pointed {
            BandPlanEntryMenu(model: model, entry: entry)
        } else {
            Text("Nothing here")
        }
    }
}

/// Adding or changing an entry.
private struct BandPlanForm: View {
    @Bindable var model: BandPlanWindowModel

    var body: some View {
        if let draft = model.draft {
            let isChannel = draft.kind == .channel
            VStack(alignment: .leading, spacing: 10) {
                Text(title(draft)).font(.headline)
                HStack(alignment: .top, spacing: 10) {
                    field("Name", \.name)
                    field("Short name", \.short).frame(width: 130)
                    field(isChannel ? "Frequency (MHz)" : "From (MHz)", \.lower).frame(width: 130)
                    field(isChannel ? "Width (kHz)" : "To (MHz)", \.upper).frame(width: 130)
                }
                HStack(alignment: .top, spacing: 10) {
                    if draft.kind == .band {
                        picker("Kind", \.use) {
                            ForEach(BandPlanColors.kinds.filter { $0.kind != "private" }, id: \.kind) { Text($0.name).tag($0.kind) }
                        }
                    } else {
                        picker("Kind of signal", \.family) {
                            ForEach(BandPlanTable.Family.allCases, id: \.self) { Text(BandPlanColors.name($0)).tag($0) }
                        }
                    }
                    picker("Listen mode", \.mode) {
                        Text("Not set").tag("")
                        ForEach(DemodMode.allCases, id: \.rawValue) { Text($0.name).tag($0.rawValue) }
                    }
                    field("Tags, with commas", \.tags)
                    field("Note", \.note)
                }
                HStack(spacing: 8) {
                    Button("Save") { model.saveDraft() }.keyboardShortcut(.defaultAction)
                    Button("Cancel") { model.cancelDraft() }.keyboardShortcut(.cancelAction)
                    if let problem = model.draftProblem {
                        Text(problem).foregroundStyle(Color(red: 1, green: 0.7, blue: 0.66))
                    } else {
                        Text(hint(draft)).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func title(_ draft: BandPlanDraft) -> String {
        let what: String
        switch draft.kind {
        case .band: what = "Band"
        case .use: what = "Expected Use"
        case .channel: what = "Channel"
        }
        return (draft.id == nil ? "Add " : "Edit ") + what
    }

    private func hint(_ draft: BandPlanDraft) -> String {
        guard let id = draft.id, !id.hasPrefix(BandPlanEdit.addedPrefix) else { return "Saved with your own entries, apart from the built-in plan." }
        return "The built-in entry is kept, so you can go back to it."
    }

    private func binding<Value>(_ key: WritableKeyPath<BandPlanDraft, Value>, _ fallback: Value) -> Binding<Value> {
        Binding(get: { model.draft?[keyPath: key] ?? fallback }, set: { model.draft?[keyPath: key] = $0 })
    }

    private func field(_ name: String, _ key: WritableKeyPath<BandPlanDraft, String>) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(name)
            TextField(name, text: binding(key, "")).textFieldStyle(.roundedBorder).labelsHidden()
        }
    }

    private func picker<Value: Hashable, Choices: View>(_ name: String, _ key: WritableKeyPath<BandPlanDraft, Value>,
                                         @ViewBuilder choices: () -> Choices) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(name)
            if let value = model.draft?[keyPath: key] {
                Picker(name, selection: binding(key, value), content: choices).labelsHidden()
            }
        }
        .frame(width: 170, alignment: .leading)
    }
}
#endif

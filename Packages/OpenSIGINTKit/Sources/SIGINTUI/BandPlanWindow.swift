// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(MetalKit) && canImport(SwiftUI)
import SIGINTAudio
import SIGINTIdentify
import SIGINTSources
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

    // Xcode checks each property or function by itself, and gives up on one
    // that is too large. So the window is built from small pieces.
    var body: some View {
        content
            .environment(\.colorScheme, .dark)
            .background(Color(red: 0.11, green: 0.114, blue: 0.125))
            .navigationTitle("Band Plan")
            .toolbar { colorsMenu }
            .modifier(BandPlanReceiverUpdates(model: model))
            .modifier(BandPlanAddAlert(model: model, incoming: $incoming))
            .modifier(BandPlanRemoveAlert(model: model))
            .modifier(BandPlanFileAlert(problem: $fileProblem))
    }

    private var content: some View {
        let result: BandPlanSearch.Result = model.result
        return HStack(spacing: 0) {
            sidebar(result).frame(width: 270)
            Divider()
            main(result)
        }
    }

    private func main(_ result: BandPlanSearch.Result) -> some View {
        let overviewHeight: CGFloat = BandPlanOverview.height(receivers: model.receivers.count)
        let detailHeight: CGFloat = BandPlanDetail.height(receivers: model.receivers.count, hasMine: !model.plan.mine.isEmpty)
        return VStack(spacing: 0) {
            BandPlanOverview(model: model, lit: result.lit, found: result.found).frame(height: overviewHeight)
            BandPlanViewButtons(model: model)
            BandPlanDetail(model: model, lit: result.lit).frame(height: detailHeight)
            Divider()
            ScrollView { lower }
            Divider()
            statusLine
        }
    }

    /// The form or the details of the selected entry.
    private var lower: some View {
        lowerContent
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var lowerContent: some View {
        if model.draft != nil {
            BandPlanForm(model: model)
        } else if let entry = model.selected {
            BandPlanEntryDetails(model: model, entry: entry)
        } else {
            Text("Click a band, a use or a channel for its details. Scroll to zoom, drag to move, and double-click to zoom to an entry.")
        }
    }

    private var statusLine: some View {
        let text: String = model.hover ?? model.status
        return Text(text)
            .lineLimit(1)
            .padding(.horizontal, 16)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var colorsMenu: some View {
        Menu {
            BandPlanColorsPicker(title: "Colors", controller: model.controller)
                .pickerStyle(.inline)
                .labelsHidden()
        } label: {
            Label("Colors", systemImage: "paintpalette").labelStyle(.titleAndIcon)
        }
        .help("Colors\nPicks the color scheme here and on the bars above the waterfall.")
    }

    // MARK: List

    private func sidebar(_ result: BandPlanSearch.Result) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            BandPlanFilters(model: model, title: result.title)
                // The recent searches open over the list.
                .zIndex(1)
            list(result.entries)
            Divider()
            footer
        }
    }

    private func list(_ entries: [BandBarEntry]) -> some View {
        let selectedID: String? = model.selected?.id
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(entries, id: \.id) { entry in
                    BandPlanRow(model: model, entry: entry, isSelected: entry.id == selectedID)
                }
            }
        }
    }

    /// Adding and files, kept small below the list.
    private var footer: some View {
        HStack(spacing: 6) {
            addMenu
            #if os(macOS)
            fileMenu
            #endif
            Spacer(minLength: 4)
            changesButton
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
    }

    private var addMenu: some View {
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
    }

    #if os(macOS)
    private var fileMenu: some View {
        Menu {
            fileMenuItems
        } label: {
            Image(systemName: "ellipsis")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Import and Export\nImport adds entries from a file, after showing how many. Export saves entries you added or changed: those in the list now, or all.")
        .accessibilityLabel("Import and export")
    }

    private var fileMenuItems: some View {
        let all: [BandPlanEdit] = model.store.edits
        let listed: [BandPlanEdit] = model.store.edits(in: model.result.entries)
        let listedTitle: String = "Export Listed Entries (\(listed.count))…"
        let allTitle: String = "Export All My Entries (\(all.count))…"
        return Section("My Entries") {
            Button("Import…") { importFile() }
            Button(listedTitle) { export(listed, name: "band-plan-listed.json") }
                .disabled(listed.isEmpty)
            Button(allTitle) { export(all, name: "band-plan-changes.json") }
                .disabled(all.isEmpty)
        }
    }
    #endif

    @ViewBuilder private var changesButton: some View {
        let count: Int = model.store.edits.count
        let title: String = count == 1 ? "1 change of yours" : "\(count) changes of yours"
        if count > 0 {
            Button(title) { listChanges() }
                .buttonStyle(.plain)
                .font(.caption)
                .foregroundStyle(.secondary)
                .help("Your Changes\nLists what you added or changed. It is kept in a separate file.")
        }
    }

    private func listChanges() {
        model.search.text = ""
        model.search.tag = .own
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

// MARK: - Pieces of the window

/// Keeps the list of receivers current.
private struct BandPlanReceiverUpdates: ViewModifier {
    let model: BandPlanWindowModel

    func body(content: Content) -> some View {
        let devices: [ReceiverDeviceInfo] = model.controller.catalog.flatMap { $0.devices }
        let isClosed: Bool = model.controller.receiver == nil
        return content
            .onAppear {
                model.refreshReceivers()
                if let problem = model.store.problem { model.status = problem }
            }
            .onChange(of: devices) { model.refreshReceivers() }
            .onChange(of: isClosed) { model.refreshReceivers() }
    }
}

/// Asks before the entries of a file are added.
private struct BandPlanAddAlert: ViewModifier {
    let model: BandPlanWindowModel
    @Binding var incoming: BandPlanEdits?

    private var isShown: Binding<Bool> {
        Binding<Bool>(get: { incoming != nil }, set: { shown in if !shown { incoming = nil } })
    }

    func body(content: Content) -> some View {
        content.alert("Add these band plan entries?", isPresented: isShown, presenting: incoming) { (edits: BandPlanEdits) in
            Button("Add") { add(edits) }
            Button("Cancel", role: .cancel) {}
        } message: { (edits: BandPlanEdits) in
            Text(message(edits))
        }
    }

    private func add(_ edits: BandPlanEdits) {
        model.store.merge(edits)
        model.status = model.store.problem ?? "Added. The bars above the waterfall show them too."
    }

    private func message(_ edits: BandPlanEdits) -> String {
        let effect = model.store.effect(of: edits)
        return "\(effect.new) new, and \(effect.replaced) that replace changes of yours. The built-in plan stays as it is."
    }
}

/// Asks before an entry of the user's is deleted or goes back to built-in.
private struct BandPlanRemoveAlert: ViewModifier {
    let model: BandPlanWindowModel

    private var isShown: Binding<Bool> {
        Binding<Bool>(get: { model.toRemove != nil }, set: { shown in if !shown { model.toRemove = nil } })
    }

    private var question: String {
        guard let entry = model.toRemove else { return "" }
        return BandPlanWindowModel.removeQuestion(entry)
    }

    func body(content: Content) -> some View {
        content.alert(question, isPresented: isShown, presenting: model.toRemove) { (entry: BandBarEntry) in
            Button(BandPlanWindowModel.removeTitle(entry), role: .destructive) { model.revert(entry) }
            Button("Cancel", role: .cancel) {}
        } message: { (entry: BandBarEntry) in
            Text(BandPlanWindowModel.removeWarning(entry))
        }
    }
}

/// Says why a file could not be used.
private struct BandPlanFileAlert: ViewModifier {
    @Binding var problem: String?

    private var isShown: Binding<Bool> {
        Binding<Bool>(get: { problem != nil }, set: { shown in if !shown { problem = nil } })
    }

    func body(content: Content) -> some View {
        content.alert("The file could not be used", isPresented: isShown, presenting: problem) { (_: String) in
            Button("OK") {}
        } message: { (text: String) in
            Text(text)
        }
    }
}

/// What the list shows: search, tag, order and the two limits.
private struct BandPlanFilters: View {
    @Bindable var model: BandPlanWindowModel
    let title: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            BandPlanSearchField(model: model)
                // The recent searches open over what is below.
                .zIndex(1)
            tagPicker
            sortPicker
            rangeToggle
            viewToggle
            Text(title).foregroundStyle(.secondary)
        }
        .padding(12)
    }

    private var tagPicker: some View {
        let names: [String] = model.store.tagNames
        return Picker("Tag", selection: $model.search.tag) {
            Text("All tags").tag(BandPlanSearch.TagChoice.all)
            Text("My changes").tag(BandPlanSearch.TagChoice.own)
            Divider()
            ForEach(names, id: \.self) { name in
                Text(name).tag(BandPlanSearch.TagChoice.tag(name))
            }
        }
        .help("Tag\nLists everything with this tag and grays out the rest.")
    }

    private var sortPicker: some View {
        Picker("Sort", selection: $model.search.sort) {
            ForEach(BandPlanSearch.Sort.allCases) { sort in
                Text(sort.rawValue).tag(sort)
            }
        }
    }

    private var rangeToggle: some View {
        let hasNone: Bool = model.receivers.isEmpty
        let help: String = hasNone ? "Only in Range\nNo receiver is attached." : "Only in Range\nLeaves out what your receiver can't tune."
        return Toggle("Only in range", isOn: $model.onlyInRange)
            .disabled(hasNone)
            .help(help)
    }

    private var viewToggle: some View {
        Toggle("Only in view", isOn: $model.onlyInView)
            .help("Only in View\nLists only results in the stretch shown at the right. Clicking one selects it without zooming; double-click it in the picture to zoom.")
    }
}

/// One entry in the list.
private struct BandPlanRow: View {
    let model: BandPlanWindowModel
    let entry: BandBarEntry
    let isSelected: Bool

    var body: some View {
        Button { model.open(entry) } label: { face }
            .buttonStyle(.plain)
            .contextMenu { BandPlanEntryMenu(model: model, entry: entry) }
    }

    private var face: some View {
        let swatch: Color = model.colors.swatch(of: entry).color
        let background: Color = isSelected ? Color.accentColor.opacity(0.45) : Color.clear
        return HStack(spacing: 9) {
            Rectangle().fill(swatch).frame(width: 9)
            words
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(background)
        .contentShape(Rectangle())
    }

    private var words: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(BandPlanSearch.title(of: entry)).lineLimit(2)
            Text(BandPlanWindowModel.rangeText(entry)).font(.caption).monospacedDigit().foregroundStyle(.secondary)
        }
    }
}

/// The buttons between the two pictures, and what the lower one shows.
private struct BandPlanViewButtons: View {
    let model: BandPlanWindowModel

    var body: some View {
        HStack(spacing: 6) {
            places
            Spacer(minLength: 8)
            Text(rangeText).monospacedDigit().lineLimit(1)
            Spacer(minLength: 8)
            Button("Zoom Out") { model.view.zoom(by: 0.5) }
            Button("Zoom In") { model.view.zoom(by: 2) }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    @ViewBuilder private var places: some View {
        Button("Whole Range") { model.view.show(BandPlanView.limits) }
        Button("HF") { show(3e6, 30e6) }.help("HF\nShows 3 to 30 MHz.")
        Button("VHF") { show(30e6, 300e6) }.help("VHF\nShows 30 to 300 MHz.")
        Button("UHF") { show(300e6, 3e9) }.help("UHF\nShows 300 to 3000 MHz.")
        Button("Show Receiver") { model.showReceiver() }
            .disabled(model.controller.receiver == nil)
            .help("Show Receiver\nShows what the open receiver receives now.")
    }

    private var rangeText: String {
        let view: BandPlanView = model.view
        let low: String = BandPlanView.label(view.low.rounded(toStep: view))
        let high: String = BandPlanView.label(view.high.rounded(toStep: view))
        return "\(low) to \(high)"
    }

    private func show(_ low: Double, _ high: Double) { model.view.show(low ... high) }
}

/// Looks like the search field of a browser or the Finder: a magnifying glass
/// at the left and a button that clears the text. Clicking the empty field
/// lists recent searches; the magnifying glass has them at any time.
private struct BandPlanSearchField: View {
    @Bindable var model: BandPlanWindowModel
    @FocusState private var isFocused: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6)
        let edge: Color = isFocused ? Color.accentColor : Color.white.opacity(0.25)
        let edgeWidth: CGFloat = isFocused ? 2 : 1
        return line
            .padding(.horizontal, 7)
            .padding(.vertical, 5)
            .background(Color.white.opacity(0.1), in: shape)
            .overlay(shape.stroke(edge, lineWidth: edgeWidth))
            .overlay(alignment: .topLeading) {
                if showsRecents { recents.offset(y: 32) }
            }
            // A new window gives its first text field the keyboard, which would
            // open the list unasked.
            .onAppear { DispatchQueue.main.async { isFocused = false } }
    }

    private var showsRecents: Bool { isFocused && model.search.text.isEmpty && !model.recentSearches.isEmpty }

    private var line: some View {
        HStack(spacing: 5) {
            recentsMenu
            textField
            if !model.search.text.isEmpty { clearButton }
        }
    }

    private var recentsMenu: some View {
        Menu {
            recentsMenuItems
        } label: {
            Image(systemName: "magnifyingglass")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Recent Searches")
        .accessibilityLabel("Recent searches")
    }

    @ViewBuilder private var recentsMenuItems: some View {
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
    }

    private var textField: some View {
        TextField("Search the band plan", text: $model.search.text)
            .textFieldStyle(.plain)
            .focused($isFocused)
            .onSubmit { model.rememberSearch() }
            .accessibilityLabel("Search the band plan")
            .help("Search\nFinds a name, a tag, a channel such as marine 16, or a frequency such as 146.52.")
    }

    private var clearButton: some View {
        Button { model.search.text = "" } label: { Image(systemName: "xmark.circle.fill") }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Clear Search")
            .accessibilityLabel("Clear search")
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

private func point(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x, y: y) }

/// Fills from `left` to `right`, or nothing when that is empty.
private func fillBlock(_ context: GraphicsContext, from left: Double, to right: Double, y: Double, height: Double, _ color: Color) {
    guard right > left else { return }
    let rect = CGRect(x: left, y: y, width: right - left, height: height)
    context.fill(Path(rect), with: .color(color))
}

/// What a receiver can tune (gray) and receives now (light blue).
private func drawLane(_ context: GraphicsContext, _ receiver: BandPlanReceiver, scale: BandPlanScale, y: Double, height: Double) {
    let start = Double(BandPlanScale.tag), end = Double(scale.width)
    let gray = Color(red: 0.3, green: 0.33, blue: 0.39), blue = Color(red: 0.22, green: 0.82, blue: 1)
    for range in receiver.ranges {
        let low: Double = scale.x(range.lowerBound), high: Double = scale.x(range.upperBound)
        fillBlock(context, from: max(low, start), to: min(high, end), y: y, height: height, gray)
    }
    for span in receiver.receiving {
        let low: Double = scale.x(span.lowerBound)
        let high: Double = max(scale.x(span.upperBound), low + 3)
        fillBlock(context, from: max(low, start), to: min(high, end), y: y, height: height, blue)
    }
}

/// Says where `receiver` can't tune, in the empty parts of its row.
private func drawOutOfRange(_ context: GraphicsContext, _ receiver: BandPlanReceiver, scale: BandPlanScale, y: Double, height: Double) {
    let start = Double(BandPlanScale.tag), end = Double(scale.width)
    let choices: [String] = ["Out of range for \(receiver.name)", "Out of range"]
    for gap in receiver.gaps {
        let low: Double = max(scale.x(gap.lowerBound), start)
        let high: Double = min(scale.x(gap.upperBound), end)
        guard high > low else { continue }
        for words in choices {
            let text: Text = label(words, Color(white: 0.76))
            let size: CGSize = context.resolve(text).measure(in: CGSize(width: 1_000, height: 40))
            let room: Double = high - low - 16
            guard Double(size.width) <= room else { continue }
            let middle: Double = (low + high) / 2
            context.draw(text, at: point(middle, y + height / 2))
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

    private static let marks: [Double] = [1e5, 1e6, 1e7, 1e8, 1e9]

    static func height(receivers: Int) -> CGFloat { 72 + CGFloat(max(receivers, 1)) * 11 }

    var body: some View {
        GeometryReader { geometry in
            picture(BandPlanScale(view: BandPlanView(BandPlanView.limits), width: geometry.size.width))
        }
        .background(Color(white: 0.06))
        .accessibilityLabel("The whole band plan from 10 kHz to 6000 MHz")
    }

    private func picture(_ scale: BandPlanScale) -> some View {
        // Read here, so that a change draws the picture again.
        let receivers: [BandPlanReceiver] = model.receivers
        let view: BandPlanView = model.view
        let plan: BandBarPlan = model.plan
        let colors: BandPlanColors = model.colors
        return Canvas { context, _ in
            let painter = BandBarPainter(context: context, colors: colors, lit: lit)
            drawScale(painter, scale: scale)
            drawEntries(painter, plan: plan, scale: scale)
            for (index, receiver) in receivers.enumerated() {
                drawLane(context, receiver, scale: scale, y: 67 + Double(index) * 11, height: 6)
            }
            drawBox(context, view: view, scale: scale)
        }
        .contentShape(Rectangle())
        .gesture(drag(scale))
    }

    private func drag(_ scale: BandPlanScale) -> some Gesture {
        DragGesture(minimumDistance: 0).onChanged { (drag: DragGesture.Value) in
            model.view.center(on: scale.hertz(atX: drag.location.x))
        }
    }

    private func drawScale(_ painter: BandBarPainter, scale: BandPlanScale) {
        let context: GraphicsContext = painter.context
        for (name, low, high) in Self.ranges {
            let left: Double = scale.x(low * 1e6), right: Double = scale.x(high * 1e6)
            context.draw(label(name, Color(white: 0.76)), at: point((left + right) / 2, 10))
        }
        var end = Double(BandPlanScale.tag)
        for hertz in Self.marks {
            let text: String = BandPlanView.label(hertz)
            let x: Double = scale.x(hertz), half: Double = painter.measure(text) / 2
            guard x - half > end + 6, x + half < Double(scale.width) else { continue }
            end = x + half
            context.draw(label(text), at: point(x, 25))
        }
    }

    private func drawEntries(_ painter: BandBarPainter, plan: BandBarPlan, scale: BandPlanScale) {
        let context: GraphicsContext = painter.context
        let start = Double(BandPlanScale.tag)
        let layout = BandBarLayout(plan: plan, width: Double(scale.width), x: scale.x, names: { _ in false }, measure: { _ in .infinity })
        for band in layout.bands where band.upper > start {
            let low: Double = max(band.lower, start)
            let high: Double = max(band.upper, low + 1)
            fillBlock(context, from: low, to: high, y: 36, height: 24, painter.fill(band.entry))
        }
        if let found {
            for entries in [plan.modes, plan.channels, plan.mine] {
                for entry in entries where found.contains(entry.id) {
                    let low: Double = scale.x(entry.lowerHz)
                    let high: Double = max(scale.x(entry.upperHz), low + 2)
                    fillBlock(context, from: low, to: high, y: 40, height: 16, painter.colors.swatch(of: entry).color)
                }
            }
        }
        context.draw(label("Bands", Color(white: 0.82)), at: point(8, 48), anchor: .leading)
    }

    /// The part shown below.
    private func drawBox(_ context: GraphicsContext, view: BandPlanView, scale: BandPlanScale) {
        let low: Double = scale.x(view.low), high: Double = scale.x(view.high)
        let middle: Double = (low + high) / 2, width: Double = max(high - low, 8)
        let rect = CGRect(x: middle - width / 2, y: 33, width: width, height: 30)
        context.stroke(Path(rect), with: .color(.white), lineWidth: 2)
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
        GeometryReader { geometry in
            interactive(BandPlanScale(view: model.view, width: geometry.size.width))
        }
        .background(Color(white: 0.045))
        .accessibilityLabel("The band plan in detail, with the range of each receiver")
    }

    private func interactive(_ scale: BandPlanScale) -> some View {
        picture(scale)
            .contentShape(Rectangle())
            .gesture(drag(scale))
            .simultaneousGesture(doubleClick(scale))
            .onContinuousHover { phase in hover(phase, scale: scale) }
            .contextMenu { BandPlanPictureMenu(model: model) }
            #if os(macOS)
            .background(BandPlanScrollCatcher { amount, isSideways, x in
                scroll(amount, isSideways: isSideways, x: x, scale: scale)
            })
            #endif
    }

    private func picture(_ scale: BandPlanScale) -> some View {
        // Read here, so that a change draws the picture again.
        let receivers: [BandPlanReceiver] = model.receivers
        let plan: BandBarPlan = model.plan
        let colors: BandPlanColors = model.colors
        let picked: String? = model.selected?.id
        let listening: Double? = model.controller.audio.enabled ? model.controller.audio.demod.vfoFrequency : nil
        return Canvas { context, size in
            drawTicks(context, scale: scale, size: size)
            drawRows(BandBarPainter(context: context, colors: colors, picked: picked, lit: lit), plan: plan, scale: scale)
            drawReceivers(context, receivers, scale: scale)
            if let listening { drawListening(context, at: scale.x(listening), size: size) }
        }
    }

    private func drawRows(_ start: BandBarPainter, plan: BandBarPlan, scale: BandPlanScale) {
        var painter: BandBarPainter = start
        let width: CGFloat = scale.width
        let layout = BandBarLayout(plan: plan, width: Double(width), x: scale.x, names: start.isLit, measure: start.measure)
        for row in rows {
            painter.height = row.height
            switch row.bar {
            case .bands: painter.drawBands(layout, y: row.y, width: width)
            case .modes: painter.drawModes(layout, y: row.y, width: width)
            case .channels: painter.drawChannels(layout, y: row.y, width: width)
            case .mine: painter.drawMine(layout, y: row.y, width: width)
            case .memories, .decoders: break
            }
        }
    }

    private func drawListening(_ context: GraphicsContext, at x: Double, size: CGSize) {
        guard x > Double(BandPlanScale.tag), x < Double(size.width) else { return }
        fillBlock(context, from: x - 1, to: x + 1, y: 22, height: Double(size.height) - 22, .orange)
    }

    private func doubleClick(_ scale: BandPlanScale) -> some Gesture {
        SpatialTapGesture(count: 2).onEnded { (tap: SpatialTapGesture.Value) in
            guard model.draft == nil, let hit = entry(at: tap.location, scale: scale) else { return }
            model.show(hit)
        }
    }

    private func hover(_ phase: HoverPhase, scale: BandPlanScale) {
        switch phase {
        case .active(let point):
            let hit: BandBarEntry? = entry(at: point, scale: scale)
            model.hover = hit.map { hoverText($0) }
            if model.pointed != hit { model.pointed = hit }
        // The pointer leaves for the context menu, which still needs the
        // entry.
        case .ended: model.hover = nil
        }
    }

    /// Up and down zooms where the pointer is, sideways moves.
    private func scroll(_ amount: Double, isSideways: Bool, x: CGFloat, scale: BandPlanScale) {
        if isSideways {
            let width = Double(max(scale.width - BandPlanScale.tag, 1))
            model.view.pan(by: -amount / width)
        } else {
            let limited: Double = max(-60, min(60, amount))
            let place: Double = max(0, min(1, scale.fraction(atX: x)))
            model.view.zoom(by: exp(limited / 120), at: place)
        }
    }

    private func hoverText(_ entry: BandBarEntry) -> String {
        let text = "\(BandPlanSearch.title(of: entry)), \(BandPlanWindowModel.rangeText(entry))"
        guard let outOfRange = model.outOfRangeText(entry) else { return text }
        return "\(text). \(outOfRange)"
    }

    private func drawTicks(_ context: GraphicsContext, scale: BandPlanScale, size: CGSize) {
        let start = Double(BandPlanScale.tag), end = Double(size.width), bottom = Double(size.height)
        context.draw(label("MHz", Color(white: 0.82)), at: point(8, 13), anchor: .leading)
        var taken: [ClosedRange<Double>] = []
        for hertz in scale.view.ticks {
            let x: Double = scale.x(hertz)
            let text: Text = label(BandBarDetails.megahertz(hertz))
            let textSize: CGSize = context.resolve(text).measure(in: CGSize(width: 400, height: 40))
            let half: Double = Double(textSize.width) / 2 + 5
            guard x - half > start, x + half < end else { continue }
            fillBlock(context, from: x, to: x + 1, y: 22, height: bottom - 22, Color(white: 0.18))
            let room: ClosedRange<Double> = (x - half) ... (x + half)
            guard !taken.contains(where: { $0.overlaps(room) }) else { continue }
            taken.append(room)
            context.draw(text, at: point(x, 13))
        }
    }

    private func drawReceivers(_ context: GraphicsContext, _ receivers: [BandPlanReceiver], scale: BandPlanScale) {
        let left = Double(BandPlanScale.tag)
        let lanes = Double(Self.lanes(hasMine: !model.plan.mine.isEmpty))
        let gray = Color(white: 0.76), blue = Color(red: 0.62, green: 0.9, blue: 1)
        if receivers.isEmpty {
            context.draw(label("No receiver is attached.", gray), at: point(left, lanes + 12), anchor: .leading)
        }
        for (index, receiver) in receivers.enumerated() {
            let y: Double = lanes + Double(index) * 34
            drawOutOfRange(context, receiver, scale: scale, y: y, height: 10)
            drawLane(context, receiver, scale: scale, y: y, height: 10)
            let color: Color = receiver.receiving.isEmpty ? gray : blue
            context.draw(label(Self.text(receiver), color), at: point(left, y + 22), anchor: .leading)
        }
    }

    private static func text(_ receiver: BandPlanReceiver) -> String {
        guard receiver.receiving.isEmpty else {
            let spans: [String] = receiver.receiving.map { (span: ClosedRange<Double>) -> String in
                "\(BandPlanView.label(span.lowerBound)) to \(BandPlanView.label(span.upperBound))"
            }
            return "\(receiver.name), receiving \(spans.joined(separator: " and "))"
        }
        if receiver.ranges.isEmpty { return "\(receiver.name), range not known" }
        return "\(receiver.name), tunes \(receiver.rangeText)"
    }

    /// A drag moves the view, a click without moving selects.
    private func drag(_ scale: BandPlanScale) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { drag in
                if dragStart == nil, abs(drag.translation.width) < 4 { return }
                let start = dragStart ?? model.view
                dragStart = start
                var view = start
                let width: CGFloat = max(scale.width - BandPlanScale.tag, 1)
                view.pan(by: -Double(drag.translation.width / width))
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
        VStack(alignment: .leading, spacing: 5) {
            facts
            if !entry.tags.isEmpty { tags }
            origin
            buttons.padding(.top, 6)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var facts: some View {
        let details = BandBarDetails(entry, plan: model.plan)
        Text(BandPlanSearch.title(of: entry)).font(.headline)
        Text(details.range).monospacedDigit()
        if let outOfRange = model.outOfRangeText(entry) { Label(outOfRange, systemImage: "antenna.radiowaves.left.and.right.slash") }
        Text(details.basis)
        if let rule = details.rule { Text(rule) }
        if let note = details.note { Text(note) }
        if let letters = details.letterBand { Text(letters) }
    }

    private var tags: some View {
        HStack(spacing: 6) {
            ForEach(entry.tags, id: \.self) { tag in
                Button(tag) { model.pick(tag: tag) }
                    .controlSize(.small)
                    .help("\(tag)\nLists everything with this tag.")
            }
        }
    }

    @ViewBuilder private var origin: some View {
        if let builtIn = model.builtInText(for: entry) {
            Text(builtIn).foregroundStyle(Color(red: 1, green: 0.83, blue: 0.47))
        } else if !BandPlanWindowModel.isAdded(entry) {
            Text("Source: \(BandBarDetails(entry, plan: model.plan).source)").font(.caption).foregroundStyle(.secondary)
        }
    }

    private var buttons: some View {
        let removeTitle: String = "\(BandPlanWindowModel.removeTitle(entry))…"
        return HStack(spacing: 8) {
            Button("Zoom to This") { model.show(entry) }
            if model.canEdit(entry) { Button("Edit…") { model.startEditing(entry) } }
            if entry.isOwn { Button(removeTitle) { model.askToRemove(entry) } }
        }
    }

    private var go: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Go to \(BandPlanView.label(model.hertz))").font(.headline).monospacedDigit()
            goButtons
            Text(model.goText).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var goButtons: some View {
        HStack(spacing: 8) {
            Button("Tune Here") { model.tuneHere() }
                .disabled(model.tuneRefusal != nil)
                .help("Tune Here\nMoves the open receiver so that it receives this frequency.")
            Button("Listen Here") { model.listenHere() }
                .disabled(model.listenRefusal != nil)
                .help("Listen Here\nListens here with the mode and filter usual for it. Moves the receiver only if it can't hear this now.")
        }
        .buttonStyle(.borderedProminent)
    }
}

/// The context menu of an entry, in the list and in the picture.
private struct BandPlanEntryMenu: View {
    let model: BandPlanWindowModel
    let entry: BandBarEntry

    var body: some View {
        Group {
            Section(BandPlanSearch.title(of: entry)) { goItems }
            changeItems
        }
        // An open form is saved or canceled first.
        .disabled(model.draft != nil)
    }

    @ViewBuilder private var goItems: some View {
        let hertz: Double = BandPlanWindowModel.hertz(for: entry)
        Button("Zoom to This") {
            model.select(entry)
            model.show(entry)
        }
        Button("Tune Here") { model.tune(to: entry) }
            .disabled(model.tuneRefusal(at: hertz) != nil)
        Button("Listen Here") { model.listen(to: entry) }
            .disabled(model.controller.listenRefusal(at: hertz) != nil)
    }

    @ViewBuilder private var changeItems: some View {
        let removeTitle: String = "\(BandPlanWindowModel.removeTitle(entry))…"
        if model.canEdit(entry) {
            Divider()
            Button("Edit…") {
                model.select(entry)
                model.startEditing(entry)
            }
        }
        if entry.isOwn {
            Button(removeTitle, role: .destructive) { model.askToRemove(entry) }
        }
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
            VStack(alignment: .leading, spacing: 10) {
                Text(title(draft)).font(.headline)
                names(isChannel: draft.kind == .channel)
                choices(draft.kind)
                buttons(draft)
            }
        }
    }

    private func names(isChannel: Bool) -> some View {
        let lower: String = isChannel ? "Frequency (MHz)" : "From (MHz)"
        let upper: String = isChannel ? "Width (kHz)" : "To (MHz)"
        return HStack(alignment: .top, spacing: 10) {
            field("Name", \.name)
            field("Short name", \.short).frame(width: 130)
            field(lower, \.lower).frame(width: 130)
            field(upper, \.upper).frame(width: 130)
        }
    }

    private func choices(_ kind: BandPlanEdit.Kind) -> some View {
        HStack(alignment: .top, spacing: 10) {
            if kind == .band { bandKind } else { signalKind }
            listenMode
            field("Tags, with commas", \.tags)
            field("Note", \.note)
        }
    }

    private var bandKind: some View {
        let kinds = BandPlanColors.kinds.filter { $0.kind != "private" }
        return picker("Kind", \.use) {
            ForEach(kinds, id: \.kind) { kind in Text(kind.name).tag(kind.kind) }
        }
    }

    private var signalKind: some View {
        picker("Kind of signal", \.family) {
            ForEach(BandPlanTable.Family.allCases, id: \.self) { family in
                Text(BandPlanColors.name(family)).tag(family)
            }
        }
    }

    private var listenMode: some View {
        picker("Listen mode", \.mode) {
            Text("Not set").tag("")
            ForEach(DemodMode.allCases, id: \.rawValue) { mode in Text(mode.name).tag(mode.rawValue) }
        }
    }

    private func buttons(_ draft: BandPlanDraft) -> some View {
        let isProblem: Bool = model.draftProblem != nil
        let text: String = model.draftProblem ?? hint(draft)
        let color: Color = isProblem ? Color(red: 1, green: 0.7, blue: 0.66) : Color.secondary
        return HStack(spacing: 8) {
            Button("Save") { model.saveDraft() }.keyboardShortcut(.defaultAction)
            Button("Cancel") { model.cancelDraft() }.keyboardShortcut(.cancelAction)
            Text(text).foregroundStyle(color)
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

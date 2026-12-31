// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(SwiftUI)
import SwiftUI

// MARK: Tiles

/// A square that switches one analysis element on or off.
struct AnalysisElementTile: View {
    let element: AnalysisElement
    let detail: String
    let enabled: Bool
    @Binding var isOn: Bool

    var body: some View {
        Button {
            isOn.toggle()
        } label: {
            VStack(spacing: 4) {
                Image(systemName: element.symbol)
                    .font(.title3)
                Text(element.name)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                Text(detail)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
            }
            .frame(width: 104, height: 84)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(isOn && enabled ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.06))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(isOn && enabled ? Color.accentColor : Color.secondary.opacity(0.3), lineWidth: isOn && enabled ? 2 : 1)
            )
            .overlay(alignment: .topTrailing) {
                if isOn && enabled {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Color.accentColor)
                        .padding(4)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.45)
        .help(enabled ? (isOn ? "Kept. Click to leave it out." : "Left out. Click to keep it.") : "Nothing to keep.")
    }
}

/// The grid of element tiles.
struct AnalysisElementGrid: View {
    let elements: [AnalysisElement]
    let available: Set<AnalysisElement>
    let detail: @MainActor (AnalysisElement) -> String
    @Binding var selected: Set<AnalysisElement>

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(104), spacing: 8), count: 4), spacing: 8) {
            ForEach(elements) { element in
                AnalysisElementTile(element: element, detail: detail(element), enabled: available.contains(element),
                                    isOn: Binding(get: { selected.contains(element) },
                                                  set: { on in
                                                      if on { selected.insert(element) } else { selected.remove(element) }
                                                  }))
            }
        }
    }
}

// MARK: Save

/// File > Save Analysis…, and the panel shown when quitting.
public struct SaveAnalysisPanel: View {
    public enum Mode { case menu, quit }
    public enum Outcome { case saved, discarded, cancelled }

    @Bindable var controller: StationController
    let mode: Mode
    let onDone: @MainActor (Outcome) -> Void

    @State private var name: String
    @State private var notes: String
    @State private var selected: Set<AnalysisElement>
    @State private var problem: String?
    /// The boxes to save when quitting. None to begin with: Return deletes them.
    @State private var savedSelections: Set<Int> = []
    @State private var isSaving = false
    /// Off when only the boxes are left to ask about.
    private let asksAboutAnalysis: Bool

    private static let tileElements = AnalysisElement.allCases.filter { $0 != .notes }

    public init(controller: StationController, mode: Mode, onDone: @escaping @MainActor (Outcome) -> Void) {
        self.controller = controller
        self.mode = mode
        self.onDone = onDone
        asksAboutAnalysis = mode == .menu || (controller.askToSaveAnalysisOnQuit && controller.hasAnalysisWorthSaving)
        _name = State(initialValue: controller.currentAnalysisName ?? Self.defaultName())
        _notes = State(initialValue: controller.currentAnalysisNotes ?? "")
        _selected = State(initialValue: controller.availableAnalysisElements)
    }

    static func defaultName(now: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HHmm"
        return "Analysis " + formatter.string(from: now)
    }

    private var replacing: Bool {
        controller.analyses.contains { !$0.automatic && $0.name == name.trimmingCharacters(in: .whitespaces) }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if asksAboutAnalysis { analysisRows }
            if mode == .quit, !controller.selections.isEmpty { selectionRows }
            if let problem {
                Text(problem).font(.caption).foregroundStyle(.red)
            }
            buttons
        }
        .padding(16)
        .frame(width: 480)
    }

    @ViewBuilder private var analysisRows: some View {
        Text(mode == .quit ? "Save this analysis before quitting?" : "Save Analysis")
            .font(.headline)
        Text("Pick what to keep. Display, receiver and sidebar settings are kept anyway and come back at every launch.")
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        HStack {
            Text("Name")
            TextField("Name", text: $name)
                .textFieldStyle(.roundedBorder)
        }
        if replacing {
            Text("Replaces the saved analysis with this name.")
                .font(.caption)
                .foregroundStyle(.orange)
        }
        AnalysisElementGrid(elements: Self.tileElements, available: controller.availableAnalysisElements,
                            detail: { controller.analysisElementSummary($0) }, selected: $selected)
        Text("Notes").font(.caption.weight(.semibold))
        TextEditor(text: $notes)
            .font(.callout)
            .frame(height: 56)
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.secondary.opacity(0.3)))
        if mode == .quit {
            Toggle("Ask to save the analysis when quitting", isOn: $controller.askToSaveAnalysisOnQuit)
                .font(.caption)
                .help("Off: quit without asking. What was open is still kept as \(AnalysisLibrary.automaticName), for File > Restore Last Analysis.")
        }
    }

    /// The session's boxes, to save as recordings.
    private var selectionRows: some View {
        let items = controller.selections
        return VStack(alignment: .leading, spacing: 6) {
            Text("Save selections as recordings?").font(.headline)
            Text("Selections you don't tick are discarded when the app quits. Files already saved stay.")
                .font(.caption)
                .foregroundStyle(.orange)
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(items) { item in selectionRow(item) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: min(CGFloat(items.count) * 24, 144))
        }
    }

    @ViewBuilder
    private func selectionRow(_ item: WaterfallSelection) -> some View {
        if let file = controller.savedFile(of: item.region) {
            Label(item.summary + ", saved", systemImage: "checkmark").font(.callout).lineLimit(1)
                .foregroundStyle(.secondary)
                .help("Its I/Q is in \(file.lastPathComponent).")
        } else {
            selectionToggle(item)
        }
    }

    private func selectionToggle(_ item: WaterfallSelection) -> some View {
        Toggle(isOn: Binding(get: { savedSelections.contains(item.id) },
                                    set: { on in
                                        if on { savedSelections.insert(item.id) } else { savedSelections.remove(item.id) }
                                    })) {
            Text(item.summary + ", " + controller.savingDetail(item)).font(.callout).lineLimit(1)
        }
        .disabled(isSaving || controller.savingBlocked(item) != nil)
    }

    private var buttons: some View {
        HStack {
            if mode == .quit, asksAboutAnalysis {
                // With boxes ticked, this leaves out the analysis only.
                Button(savedSelections.isEmpty ? "Don't Save" : "Save Selections Only") { finish(withAnalysis: false) }
                    .help("Quit. What was open is kept as \(AnalysisLibrary.automaticName) until the next quit.")
            }
            Spacer()
            if isSaving { ProgressView().controlSize(.small) }
            Button("Cancel", role: .cancel) { onDone(.cancelled) }
                .keyboardShortcut(.cancelAction)
            Button(defaultTitle) { finish(withAnalysis: asksAboutAnalysis) }
                .keyboardShortcut(.defaultAction)
                .disabled(asksAboutAnalysis && name.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .disabled(isSaving)
    }

    private var defaultTitle: String {
        if mode == .menu { return "Save" }
        return asksAboutAnalysis || !savedSelections.isEmpty ? "Save and Quit" : "Quit"
    }

    /// Saves the ticked boxes, then the analysis if wanted. A box that can't
    /// be saved stops the quit, so nothing is lost unseen.
    private func finish(withAnalysis: Bool) {
        let boxes = controller.selectionsWorthSaving.filter { savedSelections.contains($0.id) }
        guard !boxes.isEmpty else { return withAnalysis ? save() : onDone(.discarded) }
        isSaving = true
        problem = nil
        Task {
            for box in boxes {
                if let failure = await controller.saveForQuit(box) {
                    problem = failure
                    isSaving = false
                    return
                }
                savedSelections.remove(box.id)
            }
            isSaving = false
            if withAnalysis { save() } else { onDone(.discarded) }
        }
    }

    private func save() {
        var elements = selected.intersection(controller.availableAnalysisElements)
        if !notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { elements.insert(.notes) }
        do {
            try controller.saveAnalysis(name: name, elements: elements, notes: notes)
            onDone(.saved)
        } catch {
            problem = "Could not save: \(error.localizedDescription)"
        }
    }
}

// MARK: Open

/// File > Open Analysis…: the saved analyses, newest first, with tiles to
/// pick which parts to restore.
public struct OpenAnalysisPanel: View {
    @Bindable var controller: StationController
    let onDone: @MainActor () -> Void
    @Environment(\.openWindow) private var openWindow

    @State private var selectedURL: URL?
    @State private var restore: Set<AnalysisElement> = []
    @State private var problem: String?
    @State private var notes: String?

    public init(controller: StationController, onDone: @escaping @MainActor () -> Void) {
        self.controller = controller
        self.onDone = onDone
    }

    private var selectedSummary: AnalysisSummary? {
        controller.analyses.first { $0.url == selectedURL }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Open Analysis").font(.headline)
            if controller.analyses.isEmpty {
                Text("No saved analyses yet. Use File > Save Analysis… to keep markers, bands, zoom and the rest under a name.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 120)
            } else {
                List(selection: $selectedURL) {
                    ForEach(controller.analyses) { summary in
                        HStack {
                            Image(systemName: summary.automatic ? "clock.arrow.circlepath" : "doc.text")
                                .foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(summary.name)
                                Text(summary.modified.formatted(date: .abbreviated, time: .shortened))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button {
                                controller.deleteAnalysis(summary)
                                if selectedURL == summary.url { selectedURL = nil }
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                            .help("Delete this analysis")
                        }
                        .tag(summary.url)
                    }
                }
                .frame(height: 170)
                if let summary = selectedSummary {
                    Text("Restore").font(.caption.weight(.semibold))
                    AnalysisElementGrid(elements: AnalysisElement.allCases.filter { $0 != .notes },
                                        available: summary.elements, detail: { summary.elements.contains($0) ? "Saved" : "Not saved" },
                                        selected: $restore)
                    if let notes, !notes.isEmpty {
                        Text(notes)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(4)
                    }
                }
            }
            if let problem {
                Text(problem).font(.caption).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { onDone() }
                    .keyboardShortcut(.cancelAction)
                Button("Open") { open() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(selectedSummary == nil)
            }
        }
        .padding(16)
        .frame(width: 480)
        .onAppear {
            controller.refreshAnalyses()
            selectedURL = controller.analyses.first?.url
        }
        .onChange(of: selectedURL) { _, _ in
            restore = selectedSummary?.elements ?? []
            notes = selectedURL.flatMap { try? controller.analysisLibrary?.load($0).notes }
        }
    }

    private func open() {
        guard let summary = selectedSummary else { return }
        do {
            let opened = try controller.openAnalysis(url: summary.url, elements: restore)
            for id in opened { openWindow(id: InspectorScene.windowID, value: id) }
            onDone()
        } catch {
            problem = "Could not open: \(error.localizedDescription)"
        }
    }
}

// MARK: Continue

/// The bar at launch offering the last analysis.
struct ContinueAnalysisBar: View {
    @Bindable var controller: StationController
    let offer: AnalysisSummary
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "clock.arrow.circlepath")
            Text(offer.automatic ? "Continue where you left off?" : "Continue prior analysis “\(offer.name)”?")
                .lineLimit(1)
            Text(offer.modified.formatted(date: .abbreviated, time: .shortened))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 0)
            // The buttons keep their full width; in a narrow window the text
            // is cut short instead.
            Button("Continue") {
                do {
                    let opened = try controller.openAnalysis(url: offer.url)
                    for id in opened { openWindow(id: InspectorScene.windowID, value: id) }
                } catch {
                    controller.continueAnalysisOffer = nil
                }
            }
            .fixedSize()
            Button("Choose…") {
                controller.continueAnalysisOffer = nil
                controller.showingOpenAnalysis = true
            }
            .fixedSize()
            Button("No Thanks") { controller.declineContinueAnalysis() }
                .fixedSize()
                .help("Start fresh, and don't offer this one again. It is not deleted: File > Restore Last Analysis still opens it.")
        }
        .font(.callout)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.accentColor.opacity(0.12))
    }
}
#endif

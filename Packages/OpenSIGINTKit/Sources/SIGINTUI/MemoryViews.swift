// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(MetalKit) && canImport(SwiftUI)
import SIGINTAudio
import SIGINTCore
import SIGINTDetect
import SIGINTMemories
import SwiftUI
import UniformTypeIdentifiers

/// The color of the memory in use, in the list, on the buttons and the bar.
private let memoryOrange = Color(red: 1, green: 0.604, blue: 0.271)
private let onMemoryOrange = Color(red: 0.09, green: 0.094, blue: 0.106)

extension View {
    /// iPadOS has neither.
    @ViewBuilder
    fileprivate func asCheckbox() -> some View {
        #if os(macOS)
        toggleStyle(.checkbox)
        #else
        self
        #endif
    }

    @ViewBuilder
    fileprivate func asRadioButtons() -> some View {
        #if os(macOS)
        pickerStyle(.radioGroup)
        #else
        pickerStyle(.inline)
        #endif
    }
}

// MARK: Sidebar

/// Previous and Next memory, and the one in use. Above the sidebar's tabs, so
/// it is there whichever tab is open.
struct MemoryStepRow: View {
    let controller: StationController

    var body: some View {
        HStack(spacing: 6) {
            Text("Memory")
            Button { controller.stepMemory(-1) } label: { Image(systemName: "chevron.up") }
                .accessibilityLabel("Previous memory")
                .help("Previous memory in this bank (⌃⌘↑). Skips those this receiver can't hear.")
            Button { controller.stepMemory(1) } label: { Image(systemName: "chevron.down") }
                .accessibilityLabel("Next memory")
                .help("Next memory in this bank (⌃⌘↓). Skips those this receiver can't hear.")
            if let current = controller.memories.current {
                Text((current.number > 0 ? current.label + " " : "") + current.station.name)
                    .lineLimit(1)
                    .truncationMode(.tail)
            } else {
                Text("No memory in use").foregroundStyle(.secondary)
            }
        }
    }
}

/// The sidebar's Memories section: pick a bank, press a quick button
/// or click a memory to jump to it.
struct MemoriesSection: View {
    let controller: StationController
    /// The bank being renamed; nil for a new one.
    @State private var renamed: MemoryBank?
    @State private var isNaming = false
    @State private var bankName = ""
    @State private var removedBank: MemoryBank?
    @State private var isRemovingBank = false
    @State private var removedMemory: Memory?
    @State private var isRemovingMemory = false

    private var desk: MemoryDesk { controller.memories }
    private var book: MemoryBook { desk.book }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Memories").font(.headline)
                Spacer()
                bankPicker
            }
            quickButtons
            if let moved = controller.movedFromMemory { movedRow(moved) }
            list
            if !book.memories.isEmpty { barSwitches }
            HStack {
                Button("Save Memory…") { controller.newMemory() }
                    .buttonStyle(.borderedProminent)
                    .disabled(controller.saveMemoryRefusal != nil)
                    .help(controller.saveMemoryRefusal ?? "Keeps the listening frequency with its mode, filter, squelch and AGC, and what else you tick (⌘D).")
                Spacer()
                moreMenu
            }
        }
        .controlSize(.small)
        .alert(renamed == nil ? "New Bank" : "Rename Bank", isPresented: $isNaming) {
            TextField("Name", text: $bankName)
            Button("Cancel", role: .cancel) {}
            Button("OK") { finishNaming() }
        } message: {
            Text("A bank is a group of memories, such as Ham or Travel.")
        }
        .confirmationDialog("Delete the bank “\(removedBank?.name ?? "")”?", isPresented: $isRemovingBank) {
            Button("Delete Bank", role: .destructive) {
                if let id = removedBank?.id { desk.change("Delete Bank") { $0.removeBank(id) } }
            }
        } message: {
            Text("Its memories stay, in their other banks or in none.")
        }
        .confirmationDialog("Delete \(removedMemory?.label ?? "") \(removedMemory?.station.name ?? "")?", isPresented: $isRemovingMemory) {
            Button("Delete Memory", role: .destructive) {
                if let id = removedMemory?.id { desk.change("Delete Memory") { $0.removeMemory(id) } }
            }
        } message: {
            Text("Edit > Undo (⌘Z) brings it back until you quit the app.")
        }
    }

    private func finishNaming() {
        let name = bankName
        if let id = renamed?.id {
            desk.change("Rename Bank") { $0.renameBank(id, to: name) }
        } else {
            desk.change("New Bank") { (book: inout MemoryBook) -> Void in
                let bank = book.addBank(named: name)
                book.choose(.bank(bank.id))
            }
        }
    }

    private var bankPicker: some View {
        Picker("Bank", selection: Binding(get: { book.choice }, set: { new in desk.change { $0.choose(new) } })) {
            Text("All Banks").tag(BankChoice.all)
            ForEach(book.banks) { Text($0.name).tag(BankChoice.bank($0.id)) }
            if !book.banks.isEmpty { Text("In No Bank").tag(BankChoice.none) }
        }
        .fixedSize()
        .frame(maxWidth: 170, alignment: .trailing)
        .help("The memories listed below. Previous and Next go through these only.")
    }

    private var quickButtons: some View {
        HStack(spacing: 4) {
            ForEach(1 ... MemoryBook.quickButtons, id: \.self) { number in
                QuickButton(controller: controller, number: number)
            }
        }
    }

    private func movedRow(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Button("Return") { controller.returnToMemory() }
                .help("Back to the memory as it is saved."
                    + (desk.currentIsFromList ? "" : " To change the memory instead, right-click it and choose Edit."))
        }
    }

    @ViewBuilder
    private var list: some View {
        let shown = book.memories(in: book.choice)
        if shown.isEmpty {
            Text(book.memories.isEmpty ? "Listen to something, then save it here. You can also import a CHIRP or RT Systems file."
                : "No memories in this bank.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            ScrollView {
                LazyVStack(spacing: 1) {
                    ForEach(shown) { memory in
                        MemoryRow(controller: controller, memory: memory) {
                            removedMemory = memory
                            isRemovingMemory = true
                        }
                    }
                }
            }
            // Short lists take only the room they need.
            .frame(height: min(CGFloat(shown.count) * MemoryRow.height, 7 * MemoryRow.height))
        }
    }

    /// Which banks the Memory bar shows.
    private var barSwitches: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("On the Memory bar").font(.caption).foregroundStyle(.secondary)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), alignment: .leading)], alignment: .leading, spacing: 3) {
                ForEach(book.banks) { bank in
                    Toggle(bank.name, isOn: Binding(get: { bank.isOnBar }, set: { on in desk.change("Memory Bar") { $0.setBank(bank.id, onBar: on) } }))
                        .lineLimit(1)
                }
                Toggle(book.banks.isEmpty ? "Memories" : "In no bank", isOn: Binding(
                    get: { book.showsUnbankedOnBar }, set: { on in desk.change("Memory Bar") { $0.showsUnbankedOnBar = on } }))
            }
            .asCheckbox()
        }
        .help("The Memory bar lies between the spectrum and the waterfall, and shows when the receiver's span has a memory. View > Memories turns it off.")
    }

    private var moreMenu: some View {
        Menu("More") {
            if let id = editableID { Button("Edit \(book[id]?.label ?? "Memory")…") { controller.editMemory(id) } }
            Button("Import…") { desk.showingImporter = true }
            ExportMemoriesButton(controller: controller)
            Divider()
            Button("New Bank…") {
                bankName = ""
                renamed = nil
                isNaming = true
            }
            if case .bank(let id) = book.choice, let bank = book.bank(id) {
                Button("Rename “\(bank.name)”…") {
                    bankName = bank.name
                    renamed = bank
                    isNaming = true
                }
                Button("Delete “\(bank.name)”…") {
                    removedBank = bank
                    isRemovingBank = true
                }
            }
        }
        .fixedSize()
    }

    private var editableID: UUID? {
        if case .memory(let id) = desk.place, book[id] != nil { return id }
        return nil
    }
}

/// One of the six numbered buttons.
private struct QuickButton: View {
    let controller: StationController
    let number: Int

    var body: some View {
        let desk = controller.memories
        let memory = desk.book[desk.book.quick[number - 1]]
        let refusal = memory.flatMap { controller.memoryRefusal($0.station) }
        let isCurrent = memory != nil && memory?.id == desk.current?.id
        var help = "Empty. Choose Quick button \(number) when you save or edit a memory."
        var label = "Quick button \(number), empty"
        if let memory {
            help = "\(memory.label) \(memory.station.name), " + (refusal ?? StationController.describe(memory.station)) + " (⌃⌘\(number))"
            label = "Quick button \(number): \(memory.station.name)"
        }
        return button(isCurrent: isCurrent, isOff: memory == nil || refusal != nil).help(help).accessibilityLabel(label)
    }

    private func button(isCurrent: Bool, isOff: Bool) -> some View {
        Button { controller.jumpToQuick(number) } label: {
            Text(String(number))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 3)
                .background(isCurrent ? memoryOrange : Color.secondary.opacity(0.22), in: RoundedRectangle(cornerRadius: 5))
                .foregroundStyle(isCurrent ? onMemoryOrange : Color.primary)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isOff)
        .opacity(isOff ? 0.45 : 1)
    }
}

private struct MemoryRow: View {
    static let height: CGFloat = 36
    let controller: StationController
    let memory: Memory
    let remove: () -> Void

    var body: some View {
        let isCurrent = controller.memories.place == .memory(memory.id)
        let refusal = controller.memoryRefusal(memory.station)
        Button { controller.jump(toMemory: memory.id) } label: {
            HStack(spacing: 8) {
                Text(memory.label).font(.caption.monospacedDigit().bold()).frame(width: 34, alignment: .leading)
                VStack(alignment: .leading, spacing: 1) {
                    Text(memory.station.name).lineLimit(1)
                    Text(detail(refusal)).font(.caption.monospacedDigit()).opacity(0.8).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6)
            .frame(height: Self.height - 1)
            .background(isCurrent ? memoryOrange : Color.clear, in: RoundedRectangle(cornerRadius: 5))
            .foregroundStyle(isCurrent ? onMemoryOrange : refusal == nil ? Color.primary : Color.secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(refusal != nil)
        .help(StationController.details(of: memory))
        .contextMenu {
            Button("Edit…") { controller.editMemory(memory.id) }
            Menu("Quick Button") {
                ForEach(1 ... MemoryBook.quickButtons, id: \.self) { number in
                    Toggle(String(number), isOn: Binding(
                        get: { controller.memories.book.quickNumber(of: memory.id) == number },
                        set: { on in controller.memories.change("Quick Button") { $0.setQuick(on ? number : nil, for: memory.id) } }))
                }
            }
            Menu("Banks") {
                ForEach(controller.memories.book.banks) { bank in
                    Toggle(bank.name, isOn: Binding(get: { memory.banks.contains(bank.id) }, set: { on in
                        var changed = memory
                        changed.banks.removeAll { $0 == bank.id }
                        if on { changed.banks.append(bank.id) }
                        let result = changed
                        controller.memories.change("Change Banks") { $0.save(result) }
                    }))
                }
            }
            .disabled(controller.memories.book.banks.isEmpty)
            Divider()
            Button("Delete \(memory.label)…", role: .destructive, action: remove)
        }
    }

    private func detail(_ refusal: String?) -> String {
        let text = String(format: "%.4f ", memory.station.frequencyHz / 1e6) + (ListenMode(id: memory.station.mode)?.name ?? memory.station.mode)
        // With no receiver every row would say so; the gray is enough.
        if let refusal, controller.sourceName != nil { return text + " · " + refusal }
        if let decoder = memory.decoder.flatMap(MemoryDecoder.init(rawValue:)) { return text + " · decodes " + decoder.name }
        return text
    }
}

/// The sidebar's Lists section: stations others publish, apart from the
/// memories.
struct ListsSection: View {
    let controller: StationController

    var body: some View {
        let desk = controller.memories
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Lists").font(.headline)
                Spacer()
                Button("Import…") { desk.showingImporter = true }
                    .help("Reads a CHIRP file (.csv) or an RT Systems radio file, as a list or into your memories.")
            }
            ForEach(desk.book.lists) { list in
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(list.name).lineLimit(2)
                        Text(list.stations.count == 1 ? "1 station" : "\(list.stations.count) stations").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Toggle("On bar", isOn: Binding(get: { list.isOnBar }, set: { on in desk.change("Memory Bar") { $0.setList(list.id, onBar: on) } }))
                        .asCheckbox()
                        .help("Shows these stations on the Memory bar, in green.")
                    Button("Open…") { desk.openList = .init(id: list.id) }
                }
            }
            Text(desk.book.lists.isEmpty ? "Repeater lists and the files a club gives its members go here, apart from your own memories."
                : "Lists are read-only. Previous, Next and the quick buttons skip them.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .controlSize(.small)
    }
}

/// Writes the chosen bank as a CHIRP file.
struct ExportMemoriesButton: View {
    let controller: StationController

    var body: some View {
        #if os(macOS)
        Button("Export “\(controller.memoryChoiceName)” as a CHIRP File…") {
            let panel = NSSavePanel()
            panel.nameFieldStringValue = controller.memoryChoiceName.replacingOccurrences(of: "/", with: "-") + ".csv"
            panel.allowedContentTypes = [.commaSeparatedText]
            guard panel.runModal() == .OK, let url = panel.url else { return }
            do {
                try controller.exportedMemories().write(to: url, options: .atomic)
            } catch {
                controller.errorMessage = "Could not export the memories: \(error.localizedDescription)"
            }
        }
        .disabled(controller.memories.book.memories(in: controller.memories.book.choice).isEmpty)
        #endif
    }
}

// MARK: What a jump changed

/// Above the spectrum after a jump: what changed, with Go Back.
struct MemoryNoticeBar: View {
    let controller: StationController
    let notice: MemoryDesk.Notice

    var body: some View {
        HStack(spacing: 10) {
            (Text(notice.title).bold() + Text("  " + notice.text))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if controller.memories.canGoBack {
                Button("Go Back") { controller.goBackFromMemory() }
                    .help("Puts back everything the jump changed: tuning, antenna input, gain, mode, filter, squelch, decoder and zoom.")
            }
            Button { controller.memories.notice = nil } label: { Image(systemName: "xmark.circle.fill") }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .accessibilityLabel("Dismiss")
                .help("Dismiss")
        }
        .font(.callout)
        .controlSize(.small)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Color.accentColor.opacity(0.16))
    }
}

// MARK: Save and edit

/// In a detected signal's menu.
struct SaveSignalAsMemoryButton: View {
    let controller: StationController
    let signal: ClosedRange<Double>
    var estimate: ModulationEstimate?

    var body: some View {
        let refusal = controller.saveMemoryRefusal(for: signal)
        Button("Save as Memory…") { controller.newMemory(of: signal, estimate: estimate) }
            .disabled(refusal != nil)
            .help(refusal ?? "Keeps its frequency, with the mode and filter Listen would use for it. Listen stays where it is.")
    }
}

struct MemorySheet: View {
    let controller: StationController
    @State var draft: MemoryDraft

    private var book: MemoryBook { controller.memories.book }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(draft.isEdit ? "Edit \(draft.memory.label)" : "Save Memory \(Memory.label(book.nextNumber))").font(.title3.bold())
            Form {
                TextField("Name", text: $draft.name, prompt: Text(StationController.usualName(draft.memory.station)))
                TextField("Notes", text: $draft.comment)
                Picker("Quick button", selection: $draft.quick) {
                    Text("None").tag(Int?.none)
                    ForEach(1 ... MemoryBook.quickButtons, id: \.self) { Text(quickTitle($0)).tag(Int?.some($0)) }
                }
            }
            if let source = draft.memory.source { Text("From “\(source)”").foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
            banks
            VStack(alignment: .leading, spacing: 3) {
                Text("Always saved").bold()
                Text(always).fixedSize(horizontal: false, vertical: true)
                if draft.isEdit { currentSettings }
            }
            options
            Text("Anything not ticked stays as it is when you jump. Volume, mute and antenna power are never saved."
                + (draft.isEdit ? " To change the frequency or mode, tune first, then open this again and press Use Current Settings." : ""))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let problem = controller.memories.problem { Text(problem).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { controller.memories.draft = nil }.keyboardShortcut(.cancelAction)
                Button("Save") { controller.save(draft) }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 460)
    }

    private func quickTitle(_ number: Int) -> String {
        guard let taken = book[book.quick[number - 1]], taken.id != draft.memory.id else { return String(number) }
        return "\(number) (now \(taken.station.name))"
    }

    private var banks: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Banks").bold()
            if !book.banks.isEmpty {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), alignment: .leading)], alignment: .leading, spacing: 4) {
                        ForEach(book.banks) { bank in
                            Toggle(bank.name, isOn: Binding(get: { draft.banks.contains(bank.id) }, set: { on in
                                if on { draft.banks.insert(bank.id) } else { draft.banks.remove(bank.id) }
                            }))
                            .lineLimit(1)
                        }
                    }
                }
                .frame(height: min(CGFloat((book.banks.count + 2) / 3) * 24, 96))
            }
            TextField("New bank", text: $draft.newBank, prompt: Text("New bank, if you want one"))
                .labelsHidden()
        }
    }

    private var always: String {
        var text = StationController.describe(draft.memory.station)
        if let sound = draft.memory.sound { text += ", " + StationController.describe(sound) }
        return text
    }

    /// The only way to change a saved frequency: on purpose, and not before
    /// Save.
    @ViewBuilder
    private var currentSettings: some View {
        let refusal = controller.saveMemoryRefusal
        let saved = book[draft.memory.id]?.station
        Button("Use Current Settings") { controller.useCurrentSettings(in: &draft) }
            .disabled(refusal != nil)
            .help(refusal ?? "Takes the frequency, mode, filter, squelch and AGC Listen has now. Nothing is saved until you press Save.")
        if let saved, saved.frequencyHz != draft.memory.station.frequencyHz || saved.mode != draft.memory.station.mode {
            Text("Saved now: \(StationController.describe(saved)). Save replaces it.")
                .font(.caption)
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        } else if refusal == nil {
            Text("Listen is at \(StationController.describe(controller.memoryOfNow().station)).").font(.caption).foregroundStyle(.secondary)
        }
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Also save for this memory").bold()
            option("Antenna input", draft.memory.inputName, $draft.keepsInput)
            option("Sample rate", draft.memory.sampleRate.map(FrequencyFormatting.sampleRate), $draft.keepsRate)
            option("Gain", draft.memory.gain.map(StationController.describe), $draft.keepsGain)
            option("Zoom", draft.memory.visibleWidthHz.map { FrequencyFormatting.compact(hertz: $0, digits: 3) + " on screen" }, $draft.keepsZoom)
            if draft.memory.station.mode == ListenMode.analog(.nfm).id {
                ToneSquelchPicker(title: "Tone squelch", tone: $draft.memory.toneSquelchHz)
            }
            Picker("Decoder to start", selection: $draft.decoder) {
                Text("None").tag(MemoryDecoder?.none)
                ForEach(MemoryDecoder.allCases) { Text($0.name).tag(MemoryDecoder?.some($0)) }
            }
            .fixedSize()
        }
    }

    @ViewBuilder
    private func option(_ name: String, _ value: String?, _ isOn: Binding<Bool>) -> some View {
        if let value {
            Toggle(isOn: isOn) {
                HStack {
                    Text(name).frame(width: 110, alignment: .leading)
                    Text(value).foregroundStyle(.secondary)
                }
            }
        }
    }
}

// MARK: Lists

/// The stations of one list: search, jump, copy.
struct StationListSheet: View {
    let controller: StationController
    let listID: UUID
    @State private var search = ""
    @State private var name = ""
    @State private var isRenaming = false
    @State private var isRemoving = false

    private struct Row: Identifiable {
        let id: Int
        let station: Station
    }

    var body: some View {
        let desk = controller.memories
        if let list = desk.book.list(listID) {
            VStack(alignment: .leading, spacing: 10) {
                Text(list.name).font(.title3.bold())
                Text("\(list.stations.count) stations · from \(list.source), imported \(list.imported.formatted(date: .abbreviated, time: .omitted)) · read-only")
                    .foregroundStyle(.secondary)
                TextField("Search", text: $search, prompt: Text("Name, frequency, mode or comment")).textFieldStyle(.roundedBorder)
                List(rows(list)) { row in
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(row.station.name.isEmpty ? "No name" : row.station.name).bold()
                            Text(StationController.describe(row.station)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            if !row.station.comment.isEmpty { Text(row.station.comment).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
                        }
                        Spacer()
                        Button("Copy to Memories…") { controller.copyToMemories(row.station, from: listID) }
                        let refusal: String? = controller.memoryRefusal(row.station)
                        Button("Jump") { controller.jump(to: row.station, onList: listID) }
                            .disabled(refusal != nil)
                            .help(refusal == nil ? "Listen there. This window closes." : "Not now: " + (refusal ?? "") + ".")
                    }
                }
                .frame(minHeight: 320)
                HStack {
                    Button("Rename…") {
                        name = list.name
                        isRenaming = true
                    }
                    Button("Delete List…") { isRemoving = true }
                    Spacer()
                    Button("Close") { desk.openList = nil }.keyboardShortcut(.cancelAction)
                }
            }
            .padding(20)
            .frame(width: 620)
            .alert("Rename List", isPresented: $isRenaming) {
                TextField("Name", text: $name)
                Button("Cancel", role: .cancel) {}
                Button("OK") { desk.change("Rename List") { $0.renameList(listID, to: name) } }
            }
            .confirmationDialog("Delete the list “\(list.name)”?", isPresented: $isRemoving) {
                Button("Delete List", role: .destructive) {
                    desk.openList = nil
                    desk.change("Delete List") { $0.removeList(listID) }
                }
            } message: {
                Text("Memories you copied from it stay.")
            }
        }
    }

    private func rows(_ list: StationList) -> [Row] {
        let wanted = search.trimmingCharacters(in: .whitespaces)
        return list.stations.enumerated().compactMap { index, station in
            guard wanted.isEmpty || (station.name + " " + StationController.describe(station) + " " + station.comment)
                .localizedCaseInsensitiveContains(wanted) else { return nil }
            return Row(id: index, station: station)
        }
    }
}

// MARK: Import

/// A file's stations before they go in: where to, and which.
struct StationImportSheet: View {
    let controller: StationController
    @State var work: StationImport

    private var desk: MemoryDesk { controller.memories }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Import “\(work.fileName)”").font(.title3.bold())
                Text("\(work.file.kind), \(work.file.stations.count) stations").foregroundStyle(.secondary)
            }
            ForEach(work.file.notes, id: \.self) { note in
                Label(note, systemImage: "info.circle").font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            destination
            List(work.file.stations) { item in row(item) }
                .frame(minHeight: 300)
            Text("CHIRP's FM is NFM in this app. Tones, offset, power and call signs are kept for export. Tone squelch is off until you choose it for a memory. The file has no antenna input or gain, so those stay as they are when you jump, unless the frequency needs another input.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let problem = desk.problem { Text(problem).foregroundStyle(.red) }
            HStack {
                Button("Tick All") { work.chosen = Set(work.file.stations.map(\.id)) }
                Button("Untick All") { work.chosen = [] }
                Spacer()
                Text("\(work.chosen.count) of \(work.file.stations.count) will be imported").foregroundStyle(.secondary)
                Button("Cancel", role: .cancel) { desk.importing = nil }.keyboardShortcut(.cancelAction)
                Button("Import") {
                    desk.finish(work)
                    if desk.problem == nil { desk.importing = nil }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(work.chosen.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 640)
    }

    private var destination: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Add these stations to", selection: $work.target) {
                Text("A list, read-only and apart from my memories").tag(StationImport.Target.list)
                Text("My memories, in one bank").tag(StationImport.Target.memories)
                if !work.file.banks.isEmpty {
                    Text("My memories, in the file's \(work.file.banks.count == 1 ? "bank" : "\(work.file.banks.count) banks")").tag(StationImport.Target.fileBanks)
                }
            }
            .asRadioButtons()
            switch work.target {
            case .list:
                HStack {
                    TextField("List name", text: $work.listName)
                    if !desk.book.lists.isEmpty {
                        Picker("Replaces", selection: $work.replacing) {
                            Text("No list").tag(UUID?.none)
                            ForEach(desk.book.lists) { Text($0.name).tag(UUID?.some($0.id)) }
                        }
                        .fixedSize()
                    }
                }
            case .memories:
                TextField("Bank", text: $work.bankName, prompt: Text("No bank"))
                    .help("An existing bank's name adds to that bank; a new name makes one.")
            case .fileBanks:
                Text(work.file.banks.joined(separator: ", ")).foregroundStyle(.secondary).lineLimit(2)
            }
        }
    }

    private func row(_ item: ImportedStation) -> some View {
        let isChosen = work.chosen.contains(item.id)
        let other = work.questions[item.id]?.other
        var station = item.station
        if let other, work.changedModes.contains(item.id) { station.mode = other }
        return HStack(spacing: 8) {
            Toggle(isOn: Binding(get: { isChosen }, set: { on in
                if on { work.chosen.insert(item.id) } else { work.chosen.remove(item.id) }
            })) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(station.name.isEmpty ? "No name" : station.name).bold()
                    Text(StationController.describe(station)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            .asCheckbox()
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 2) {
                if work.target != .list, let have = work.owned[item.id] {
                    Text("You have this as \(have.label) \(have.station.name). " + (isChosen ? "Both will be kept." : "Tick to keep both."))
                }
                if let question = work.questions[item.id] { Text(question.text) }
            }
            .font(.caption)
            .foregroundStyle(.orange)
            .multilineTextAlignment(.trailing)
            if let other {
                Picker("Mode", selection: Binding(get: { work.changedModes.contains(item.id) }, set: { change in
                    if change { work.changedModes.insert(item.id) } else { work.changedModes.remove(item.id) }
                })) {
                    Text("Keep \(ListenMode(id: item.station.mode)?.name ?? item.station.mode)").tag(false)
                    Text("Use \(ListenMode(id: other)?.name ?? other)").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
        }
    }
}

// MARK: Sheets

extension View {
    /// Everything the memories open over the main window.
    func memorySheets(_ controller: StationController) -> some View { modifier(MemorySheets(controller: controller, desk: controller.memories)) }
}

private struct MemorySheets: ViewModifier {
    let controller: StationController
    @Bindable var desk: MemoryDesk

    func body(content: Content) -> some View {
        content
            .modifier(MemoryUndoRegistration(desk: desk))
            // Backgrounds of their own: one view takes only one file panel,
            // and the main window has Open Recording's.
            .background {
                Color.clear
                    .fileImporter(isPresented: $desk.showingImporter, allowedContentTypes: [.data]) { result in
                        if case .success(let url) = result { desk.openFile(url) }
                    }
            }
            .sheet(item: $desk.draft) { MemorySheet(controller: controller, draft: $0) }
            .sheet(item: $desk.importing) { StationImportSheet(controller: controller, work: $0) }
            .sheet(item: $desk.openList, onDismiss: { desk.listClosed() }) { StationListSheet(controller: controller, listID: $0.id) }
            .alert("This file can't be imported", isPresented: Binding(get: { desk.importProblem != nil }, set: { if !$0 { desk.importProblem = nil } })) {
                Button("OK") {}
            } message: {
                Text(desk.importProblem ?? "")
            }
    }
}

// MARK: Menu

#if os(macOS)
/// The Memories menu.
struct MemoryCommands: Commands {
    let controller: StationController

    var body: some Commands {
        CommandMenu("Memories") {
            let desk = controller.memories
            let hasMemories = !desk.book.memories.isEmpty && controller.sourceName != nil
            Button("Save Memory…") { controller.newMemory() }
                .keyboardShortcut("d", modifiers: .command)
                .disabled(controller.saveMemoryRefusal != nil)
            Divider()
            Button("Previous Memory") { controller.stepMemory(-1) }
                .keyboardShortcut(.upArrow, modifiers: [.command, .control])
                .disabled(!hasMemories)
            Button("Next Memory") { controller.stepMemory(1) }
                .keyboardShortcut(.downArrow, modifiers: [.command, .control])
                .disabled(!hasMemories)
            Button("Go Back to Before the Jump") { controller.goBackFromMemory() }
                .disabled(!desk.canGoBack)
            Divider()
            ForEach(1 ... MemoryBook.quickButtons, id: \.self) { number in
                let memory = desk.book[desk.book.quick[number - 1]]
                let title: String = "\(number): " + (memory?.station.name ?? "Empty")
                Button(title) { controller.jumpToQuick(number) }
                    .keyboardShortcut(KeyEquivalent(Character(String(number))), modifiers: [.command, .control])
                    .disabled(!controller.canJumpToQuick(number))
            }
            Divider()
            Picker("Bank", selection: Binding(get: { desk.book.choice }, set: { new in desk.change { $0.choose(new) } })) {
                Text("All Banks").tag(BankChoice.all)
                ForEach(desk.book.banks) { Text($0.name).tag(BankChoice.bank($0.id)) }
                Text("In No Bank").tag(BankChoice.none)
            }
            Divider()
            Button("Import Stations…") { desk.showingImporter = true }
            ExportMemoriesButton(controller: controller)
        }
    }
}
#endif

// MARK: Memory bar

extension BandBarPainter {
    /// Memories gray, list stations green with a dashed edge, the one in
    /// use orange.
    func drawMemories(_ layout: MemoryBarLayout, y: CGFloat, width: CGFloat, current: MemoryDesk.Place?, picked: MemoryPick?) {
        context.fill(Path(CGRect(x: 0, y: y, width: width, height: height)), with: .color(Color(white: 0.05)))
        for flag in layout.flags {
            let isCurrent = flag.stations.contains { $0.isAt(current) }
            let fill: Color = isCurrent ? memoryOrange
                : flag.isFromLists ? Color(red: 0.184, green: 0.29, blue: 0.271) : Color(red: 0.353, green: 0.365, blue: 0.392)
            let rect = CGRect(x: CGFloat(flag.lower), y: y + 1, width: CGFloat(flag.upper - flag.lower), height: height - 3)
            context.fill(Path(rect), with: .color(fill))
            if flag.isFromLists {
                context.stroke(Path(rect.insetBy(dx: 0.5, dy: 0.5)), with: .color(Color(red: 0.55, green: 0.8, blue: 0.72)), style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
            }
            // Where the frequency is.
            context.fill(Path(CGRect(x: CGFloat(flag.x) - 1, y: y, width: 2, height: height)), with: .color(isCurrent ? .white : memoryOrange))
            if picked?.stations == flag.stations { context.stroke(Path(rect), with: .color(.white), lineWidth: 2) }
            context.draw(Text(flag.label).font(.system(size: 11)).foregroundColor(isCurrent ? onMemoryOrange : .white),
                         at: CGPoint(x: rect.midX + 1, y: y + height / 2 - 0.5), anchor: .center)
        }
        drawTag("Memory", y: y)
    }
}

extension BarStation {
    /// Whether it is the one jumped to.
    func isAt(_ place: MemoryDesk.Place?) -> Bool {
        switch place {
        case .memory(let id): return listID == nil && memory.id == id
        case .list(let id, let current): return listID == id && memory.station == current.station
        case nil: return false
        }
    }
}

extension StationController {
    /// The Memory bar for the present view, drawn and clicked the same.
    func memoryBarLayout(width: CGFloat) -> MemoryBarLayout {
        let visible = viewport.visible
        return MemoryBarLayout(memories.onBar(in: visible), lowHz: visible.lowerBound, highHz: visible.upperBound, width: Double(width)) { text in
            #if os(macOS)
            Double((text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 11)]).width)
            #else
            Double(text.count) * 6.5
            #endif
        }
    }
}

/// The details of what is pointed at on the Memory bar.
struct MemoryBarCard: View {
    let controller: StationController
    private static let width: CGFloat = 330
    /// More than this many scroll.
    private static let fitting = 5

    var body: some View {
        GeometryReader { geometry in
            let bars = controller.barGeometry(height: Double(geometry.size.height))
            if let pick = controller.memories.pick, let first = pick.stations.first, bars.top(of: .memories) != nil,
               controller.viewport.visible.contains(first.hertz) {
                let x = CGFloat(controller.viewport.fraction(of: first.hertz)) * geometry.size.width
                card(pick)
                    .offset(x: max(min(x, geometry.size.width - Self.width - 8), 8), y: CGFloat(bars.waterfallTop) + 8)
                    .allowsHitTesting(pick.isPinned)
            }
        }
    }

    private func card(_ pick: MemoryPick) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if pick.stations.count > Self.fitting {
                ScrollView { rows(pick) }.frame(height: 230)
            } else {
                rows(pick)
            }
            if pick.isPinned { Button("Close") { controller.memories.pick = nil } }
        }
        .font(.callout)
        .frame(width: Self.width - 26, alignment: .leading)
        .bandCard()
    }

    private func rows(_ pick: MemoryPick) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(pick.stations) { station in
                let refusal = controller.memoryRefusal(station.memory.station)
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(station.title).bold()
                        Text(StationController.describe(station.memory.station)).monospacedDigit()
                        Text(place(station)).font(.caption).foregroundStyle(Color(white: 0.77))
                        if let source = station.memory.source { Text("From “\(source)”").font(.caption).lineLimit(1).truncationMode(.middle) }
                        if !station.memory.station.comment.isEmpty { Text(station.memory.station.comment).font(.caption).lineLimit(3) }
                        if let refusal { Text("Not now: \(refusal).").font(.caption) }
                    }
                    Spacer(minLength: 4)
                    if pick.isPinned {
                        Button("Recall") { controller.jump(to: station) }
                            .disabled(refusal != nil)
                            .help("Jump to it, as a double-click on its flag does.")
                    }
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func place(_ station: BarStation) -> String {
        let book = controller.memories.book
        if let listID = station.listID { return "On the list “\(book.list(listID)?.name ?? "")”" }
        let names = station.memory.banks.compactMap { book.bank($0)?.name }
        return names.isEmpty ? "In no bank" : (names.count == 1 ? "Bank: " : "Banks: ") + names.joined(separator: ", ")
    }
}
#endif

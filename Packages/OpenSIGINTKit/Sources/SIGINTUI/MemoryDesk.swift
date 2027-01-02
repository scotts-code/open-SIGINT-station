// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import Observation
import SIGINTMemories

/// The saved memories as the window works with them: which one was jumped
/// to, what the jump changed, and the open sheets. Kept in memories.json
/// next to the session file, never in the repository.
@MainActor
@Observable
final class MemoryDesk {
    private(set) var book = MemoryBook() { didSet { placeOnBar() } }
    /// Why memories could not be read or saved.
    private(set) var problem: String?
    /// Nil only in tests and previews without a session file.
    @ObservationIgnored private var store: MemoryStore?

    /// What was jumped to last.
    enum Place: Equatable {
        case memory(UUID)
        case list(UUID, Memory)
    }
    var place: Place?
    /// The memory last jumped to: ▲ and ▼ go on from here.
    private(set) var lastMemoryID: UUID?

    /// What the last jump did, above the spectrum.
    struct Notice: Equatable {
        var title: String
        var text: String
    }
    var notice: Notice?
    /// How things were before the last jump, for Go Back.
    @ObservationIgnored var before: BeforeJump? { didSet { canGoBack = before != nil } }
    private(set) var canGoBack = false
    /// The live decoder a memory started; it stops with the next jump.
    @ObservationIgnored var startedDecoder: MemoryDecoder?

    /// The open sheets.
    var draft: MemoryDraft?
    var importing: StationImport?
    var openList: OpenList?
    var importProblem: String?
    /// A copy waiting for the list's sheet to close: a window shows one
    /// sheet at a time.
    @ObservationIgnored var draftAfterList: MemoryDraft?
    var showingImporter = false
    /// The details open on the Memory bar.
    var pick: MemoryPick?

    /// For `sheet(item:)`.
    struct OpenList: Identifiable, Equatable { let id: UUID }

    init(directory: URL?) {
        guard let directory else { return }
        let store = MemoryStore(directory: directory)
        self.store = store
        problem = store.problem
        book = store.book
        placeOnBar()
    }

    /// The steps Edit > Undo and Redo can still take, oldest first.
    @ObservationIgnored private var edits: [MemoryEdit] = []
    /// The window's undo manager.
    @ObservationIgnored var undoHooks: MemoryUndoHooks?

    /// Changes the memories and saves them, as one step of Edit > Undo.
    /// When saving fails nothing changes, and `problem` says why.
    /// - Parameter name: as in the Edit menu, "Undo Delete Memory".
    @discardableResult
    func change<Result>(_ name: String = "Change Memories", _ body: (inout MemoryBook) -> Result) -> Result? {
        let old = book
        guard let result = store(body) else { return nil }
        // Which bank is listed is no step.
        if !old.isSame(as: book) {
            let edit = MemoryEdit(name: name, before: old, after: book)
            edits.append(edit)
            if edits.count > MemoryEdit.limit { undoHooks?.forget(edits.removeFirst()) }
            undoHooks?.register(edit, true)
        }
        return result
    }

    /// Takes a step back, or makes it again. False when it can't be done.
    @discardableResult
    func apply(_ edit: MemoryEdit, undo: Bool) -> Bool {
        let (from, to) = undo ? (edit.after, edit.before) : (edit.before, edit.after)
        // Never over something changed since.
        guard book.isSame(as: from), store({ (book: inout MemoryBook) -> Void in
            let choice = book.choice
            book = to
            book.choose(choice)
        }) != nil else { return false }
        before = nil
        notice = Notice(title: undo ? "Undo" : "Redo", text: (undo ? "Taken back: " : "Made again: ") + edit.name + ".")
        return true
    }

    private func store<Result>(_ body: (inout MemoryBook) -> Result) -> Result? {
        var new = book
        let result = body(&new)
        do {
            try store?.save(new)
            problem = nil
        } catch {
            problem = "The change to your memories could not be saved: \(error.localizedDescription)"
            return nil
        }
        if new != book { book = new }
        return result
    }

    func listClosed() {
        guard let waiting = draftAfterList else { return }
        draftAfterList = nil
        draft = waiting
    }

    func dismissProblem() { problem = nil }

    /// What was jumped to last, as it is saved now; nil once it is deleted.
    var current: Memory? {
        switch place {
        case .memory(let id): return book[id]
        case .list(_, let memory): return memory
        case nil: return nil
        }
    }

    /// Whether the last jump went to a station on a list.
    var currentIsFromList: Bool { if case .list = place { true } else { false } }

    func arrive(_ place: Place) {
        self.place = place
        if case .memory(let id) = place { lastMemoryID = id }
    }

    // MARK: Memory bar

    /// What the bar can show, by frequency.
    private(set) var onBar: [BarStation] = []

    private func placeOnBar() {
        let shown = Set(book.banks.filter(\.isOnBar).map(\.id))
        var stations = book.memories.filter { memory in
            memory.banks.isEmpty ? book.showsUnbankedOnBar : memory.banks.contains(where: shown.contains)
        }.map { BarStation(id: $0.id.uuidString, memory: $0, listID: nil) }
        for list in book.lists where list.isOnBar {
            for (index, station) in list.stations.enumerated() {
                stations.append(BarStation(id: "\(list.id.uuidString)-\(index)", memory: Memory(station: station), listID: list.id))
            }
        }
        onBar = stations.sorted { $0.hertz < $1.hertz }
        pick = nil
    }

    /// Those between two frequencies. Asked for with every picture, and a
    /// list can hold thousands, so it searches by halves.
    func onBar(in range: ClosedRange<Double>) -> ArraySlice<BarStation> {
        func first(where isPast: (Double) -> Bool) -> Int {
            var low = 0, high = onBar.count
            while low < high {
                let middle = (low + high) / 2
                if isPast(onBar[middle].hertz) { high = middle } else { low = middle + 1 }
            }
            return low
        }
        let start = first { $0 >= range.lowerBound }
        return onBar[start ..< max(start, first { $0 > range.upperBound })]
    }

    // MARK: Import

    /// More than any radio's file; a wrong pick, such as a recording, must
    /// not fill the memory.
    static let largestFile = 32 << 20

    /// Reads a file and opens the import sheet, or says what is wrong.
    func openFile(_ url: URL) {
        let scoped = Self.startAccess(url)
        defer { if scoped { Self.stopAccess(url) } }
        do {
            let size = try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int ?? 0
            guard size <= Self.largestFile else { throw StationFile.Problem.unknownKind }
            importing = StationImport(file: try StationFile.read(Data(contentsOf: url)), fileName: url.lastPathComponent, book: book)
        } catch {
            importProblem = error.localizedDescription
        }
    }

    private static func startAccess(_ url: URL) -> Bool {
        #if canImport(Darwin)
        url.startAccessingSecurityScopedResource()
        #else
        false
        #endif
    }

    private static func stopAccess(_ url: URL) {
        #if canImport(Darwin)
        url.stopAccessingSecurityScopedResource()
        #endif
    }

    func finish(_ work: StationImport, now: Date = Date()) {
        let stations = work.result
        guard !stations.isEmpty, change("Import Stations", { $0.add(stations, from: work.fileName, to: work.destination, now: now) }) != nil else { return }
        let count = stations.count == 1 ? "1 station" : "\(stations.count) stations"
        var text: String
        switch work.target {
        case .list:
            text = "The list holds \(count). Your memories didn't change."
        case .memories:
            let name = work.bankName.trimmingCharacters(in: .whitespacesAndNewlines)
            text = "\(count) added to your memories" + (name.isEmpty ? "." : ", in the bank “\(name)”.")
            if let bank = book.banks.first(where: { $0.name.lowercased() == name.lowercased() }) { change { $0.choose(.bank(bank.id)) } }
        case .fileBanks:
            text = "\(count) added to your memories, in the file's banks."
            change { $0.choose(.all) }
        }
        before = nil
        notice = Notice(title: "Imported", text: text)
    }
}

/// A file being imported: what is ticked and where it goes.
struct StationImport: Identifiable, Equatable {
    enum Target: Hashable { case list, memories, fileBanks }

    let id = UUID()
    let file: StationFile
    let fileName: String
    /// The memory the user already has for a station, by row.
    let owned: [Int: Memory]
    /// Modes the user is asked about, by row.
    let questions: [Int: ModeQuestion]

    /// Picking the other kind ticks the rows afresh: a list gets all, the
    /// memories only what isn't there yet.
    var target = Target.list { didSet { if (target == .list) != (oldValue == .list) { tickUsual() } } }
    var listName: String
    /// The list this one takes the place of.
    var replacing: UUID?
    var bankName: String
    var chosen: Set<Int> = []
    /// Rows that get the suggested mode in place of the file's.
    var changedModes: Set<Int> = []

    init(file: StationFile, fileName: String, book: MemoryBook) {
        self.file = file
        self.fileName = fileName
        let name = (fileName as NSString).deletingPathExtension.replacingOccurrences(of: "_", with: " ")
        listName = name
        bankName = name
        // Last year's file of the same name, whatever year or number it has.
        func stem(_ text: String) -> String { text.lowercased().filter(\.isLetter) }
        replacing = stem(name).isEmpty ? nil : book.lists.first { stem($0.name) == stem(name) }?.id

        let known = Dictionary(grouping: book.memories) { Int(($0.station.frequencyHz / 1_000).rounded()) }
        var owned: [Int: Memory] = [:], questions: [Int: ModeQuestion] = [:]
        for item in file.stations {
            let place = Int((item.station.frequencyHz / 1_000).rounded())
            let have = (place - 1 ... place + 1).lazy.compactMap { known[$0]?.first { $0.station.isSamePlace(as: item.station) } }.first
            owned[item.id] = have
            // A mode kept once isn't asked about again.
            if have?.station.keepsMode != true { questions[item.id] = item.question }
        }
        self.owned = owned
        self.questions = questions
        tickUsual()
    }

    private mutating func tickUsual() {
        chosen = Set(file.stations.map(\.id).filter { target == .list || owned[$0] == nil })
    }

    var destination: MemoryBook.Destination {
        switch target {
        case .list: return .list(name: listName, replacing: replacing)
        case .memories: return .memories(bank: bankName)
        case .fileBanks: return .memoriesInFileBanks
        }
    }

    /// The ticked stations, with the user's answers.
    var result: [ImportedStation] {
        file.stations.filter { chosen.contains($0.id) }.map { item in
            guard let other = questions[item.id]?.other else { return item }
            var item = item
            if changedModes.contains(item.id) { item.station.mode = other } else { item.station.keepsMode = true }
            return item
        }
    }
}

/// A memory being saved or edited: every setting it could hold, and which
/// of them it will.
struct MemoryDraft: Identifiable, Equatable {
    let id = UUID()
    /// With all settings filled in, as now or as saved.
    var memory: Memory
    /// It is in the book already.
    var isEdit: Bool
    /// It came from a list, so it says nothing about the receiver.
    var origin = Origin.listen
    var name: String
    var comment: String
    var banks: Set<UUID>
    /// Typed in the sheet: a bank to make.
    var newBank = ""
    var quick: Int?
    var keepsInput: Bool
    var keepsRate: Bool
    var keepsGain: Bool
    var keepsZoom: Bool
    var decoder: MemoryDecoder?

    /// What a new memory is made from.
    enum Origin { case listen, list, detection }

    /// The memory with only what was ticked.
    var result: Memory {
        var result = memory
        result.station.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        result.station.comment = comment.trimmingCharacters(in: .whitespacesAndNewlines)
        result.banks = memory.banks.filter(banks.contains) + banks.subtracting(memory.banks).sorted { $0.uuidString < $1.uuidString }
        if !keepsInput { result.inputName = nil }
        if !keepsRate { result.sampleRate = nil }
        if !keepsGain { result.gain = nil }
        if !keepsZoom { result.visibleWidthHz = nil }
        result.decoder = decoder?.rawValue
        return result
    }
}
#endif

// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// Everything the user saved: memories by number, their banks, the quick
/// buttons and the station lists.
public struct MemoryBook: Codable, Equatable, Sendable {
    public static let quickButtons = 6

    /// In number order.
    public private(set) var memories: [Memory] = []
    public private(set) var banks: [MemoryBank] = []
    public private(set) var lists: [StationList] = []
    /// The memory on each quick button; nil is free.
    public private(set) var quick: [UUID?] = Array(repeating: nil, count: quickButtons)
    /// Whether memories in no bank show on the Memory bar.
    public var showsUnbankedOnBar = true
    /// The bank the user is working in: what is listed and stepped through.
    public private(set) var choice = BankChoice.all

    public init() {}

    private enum CodingKeys: String, CodingKey { case memories, banks, lists, quick, showsUnbankedOnBar, choice }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        memories = try c.decodeIfPresent([Memory].self, forKey: .memories) ?? []
        banks = try c.decodeIfPresent([MemoryBank].self, forKey: .banks) ?? []
        lists = try c.decodeIfPresent([StationList].self, forKey: .lists) ?? []
        showsUnbankedOnBar = try c.decodeIfPresent(Bool.self, forKey: .showsUnbankedOnBar) ?? true
        choose((try? c.decodeIfPresent(BankChoice.self, forKey: .choice)) ?? .all)
        let saved = try c.decodeIfPresent([UUID?].self, forKey: .quick) ?? []
        for (index, id) in saved.prefix(Self.quickButtons).enumerated() where self[id] != nil { quick[index] = id }
    }

    /// Works in `new`; in all memories if that bank is gone.
    public mutating func choose(_ new: BankChoice) {
        if case .bank(let id) = new, bank(id) == nil { choice = .all } else { choice = new }
    }

    public var isEmpty: Bool { memories.isEmpty && banks.isEmpty && lists.isEmpty }

    public subscript(id: UUID?) -> Memory? { id.flatMap { id in memories.first { $0.id == id } } }
    public func bank(_ id: UUID?) -> MemoryBank? { id.flatMap { id in banks.first { $0.id == id } } }
    public func list(_ id: UUID?) -> StationList? { id.flatMap { id in lists.first { $0.id == id } } }

    /// The lowest number that is free.
    public var nextNumber: Int {
        var number = 1
        for memory in memories {
            if memory.number > number { break }
            number = memory.number + 1
        }
        return number
    }

    // MARK: Memories

    /// Adds a memory at the next free number, or replaces the one with its id.
    @discardableResult
    public mutating func save(_ memory: Memory) -> Memory {
        var memory = memory
        memory.banks = memory.banks.filter { bank($0) != nil }
        if let index = memories.firstIndex(where: { $0.id == memory.id }) {
            memory.number = memories[index].number
            memories[index] = memory
        } else {
            memory.number = nextNumber
            memories.append(memory)
            memories.sort { $0.number < $1.number }
        }
        return memory
    }

    public mutating func removeMemory(_ id: UUID) {
        memories.removeAll { $0.id == id }
        for index in quick.indices where quick[index] == id { quick[index] = nil }
    }

    /// Gives `id` quick button `number` (from 1), or takes its button away
    /// with nil. Whatever was on that button loses it.
    public mutating func setQuick(_ number: Int?, for id: UUID) {
        for index in quick.indices where quick[index] == id { quick[index] = nil }
        if let number, quick.indices.contains(number - 1), self[id] != nil { quick[number - 1] = id }
    }

    /// The quick button of a memory, from 1.
    public func quickNumber(of id: UUID) -> Int? { quick.firstIndex(of: id).map { $0 + 1 } }

    public func memories(in choice: BankChoice) -> [Memory] {
        switch choice {
        case .all: return memories
        case .none: return memories.filter(\.banks.isEmpty)
        case .bank(let id): return memories.filter { $0.banks.contains(id) }
        }
    }

    /// The next (+1) or previous (-1) memory in `choice` after `current`,
    /// going round, skipping those `canHear` refuses. Starts at the first
    /// (or last) when `current` is not in there.
    public func step(_ direction: Int, from current: UUID?, in choice: BankChoice, where canHear: (Memory) -> Bool) -> Memory? {
        let all = memories(in: choice)
        guard !all.isEmpty else { return nil }
        let start = all.firstIndex { $0.id == current } ?? (direction > 0 ? -1 : all.count)
        for offset in 1 ... all.count {
            let index = ((start + direction * offset) % all.count + all.count) % all.count
            if canHear(all[index]) { return all[index] }
        }
        return nil
    }

    // MARK: Banks

    @discardableResult
    public mutating func addBank(named name: String) -> MemoryBank {
        let bank = MemoryBank(name: Self.freeName(name, base: "Bank", taken: banks.map(\.name)))
        banks.append(bank)
        return bank
    }

    public mutating func renameBank(_ id: UUID, to name: String) {
        guard let index = banks.firstIndex(where: { $0.id == id }) else { return }
        banks[index].name = Self.freeName(name, base: "Bank", taken: banks.filter { $0.id != id }.map(\.name))
    }

    /// Deletes a bank. Its memories stay.
    public mutating func removeBank(_ id: UUID) {
        banks.removeAll { $0.id == id }
        for index in memories.indices { memories[index].banks.removeAll { $0 == id } }
        choose(choice)
    }

    public mutating func setBank(_ id: UUID, onBar: Bool) {
        if let index = banks.firstIndex(where: { $0.id == id }) { banks[index].isOnBar = onBar }
    }

    /// The bank called `name`, made if there is none.
    private mutating func bankID(named name: String) -> UUID {
        let wanted = Self.trimmed(name)
        return banks.first { $0.name.lowercased() == wanted.lowercased() }?.id ?? addBank(named: wanted).id
    }

    // MARK: Lists

    public mutating func renameList(_ id: UUID, to name: String) {
        guard let index = lists.firstIndex(where: { $0.id == id }) else { return }
        lists[index].name = Self.freeName(name, base: "List", taken: lists.filter { $0.id != id }.map(\.name))
    }

    public mutating func removeList(_ id: UUID) { lists.removeAll { $0.id == id } }

    public mutating func setList(_ id: UUID, onBar: Bool) {
        if let index = lists.firstIndex(where: { $0.id == id }) { lists[index].isOnBar = onBar }
    }

    // MARK: Import

    /// Where the stations of a file go.
    public enum Destination: Equatable, Sendable {
        /// A list, in place of an older one or beside it.
        case list(name: String, replacing: UUID?)
        /// The user's memories, in the bank of this name; empty for none.
        case memories(bank: String)
        /// The user's memories, in banks named as in the file.
        case memoriesInFileBanks
    }

    /// Adds the stations of a file. Memories and banks already there never
    /// change. Returns the ids of the new memories.
    @discardableResult
    public mutating func add(_ stations: [ImportedStation], from source: String, to destination: Destination, now: Date = Date()) -> [UUID] {
        if case .list(let name, let replacing) = destination {
            let others = lists.filter { $0.id != replacing }.map(\.name)
            let free = Self.freeName(name, base: "List", taken: others)
            if let index = lists.firstIndex(where: { $0.id == replacing }) {
                lists[index].name = free
                lists[index].stations = stations.map(\.station)
                lists[index].source = source
                lists[index].imported = now
            } else {
                lists.append(StationList(name: free, stations: stations.map(\.station), source: source, imported: now))
            }
            return []
        }
        guard !stations.isEmpty else { return [] }
        var added: [UUID] = []
        var single: [UUID] = []
        if case .memories(let bank) = destination, !Self.trimmed(bank).isEmpty { single = [bankID(named: bank)] }
        for item in stations {
            var inBanks = single
            if destination == .memoriesInFileBanks {
                for name in item.banks where !Self.trimmed(name).isEmpty {
                    let id = bankID(named: name)
                    if !inBanks.contains(id) { inBanks.append(id) }
                }
            }
            added.append(save(Memory(station: item.station, banks: inBanks, source: source)).id)
        }
        return added
    }

    // MARK: Names

    private static func trimmed(_ name: String) -> String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// "Ham", then "Ham 2" when that is taken.
    private static func freeName(_ wanted: String, base: String, taken: [String]) -> String {
        let trimmed = trimmed(wanted)
        let name = trimmed.isEmpty ? base : trimmed
        let taken = Set(taken.map { $0.lowercased() })
        guard taken.contains(name.lowercased()) else { return name }
        var number = 2
        while taken.contains("\(name) \(number)".lowercased()) { number += 1 }
        return "\(name) \(number)"
    }
}

/// Which memories are listed, and stepped through.
public enum BankChoice: Hashable, Codable, Sendable {
    case all
    /// Those in no bank.
    case none
    case bank(UUID)
}

/// The saved memories, in memories.json in the app's own folder
/// (Application Support), readable by this user only. Never in the
/// repository.
public struct MemoryStore: Sendable {
    public static let fileName = "memories.json"
    static let version = 1

    private struct File: Codable {
        var version: Int
        var book: MemoryBook
    }

    public let url: URL
    public private(set) var book = MemoryBook()
    /// What went wrong while loading, for the user; nil when all is well.
    public private(set) var problem: String?
    private var isLocked = false

    /// Loads the memories in `directory`. A file that can't be read is
    /// renamed, never overwritten; if even that fails, nothing is saved.
    public init(directory: URL) {
        url = directory.appendingPathComponent(Self.fileName)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            let file = try JSONDecoder().decode(File.self, from: Data(contentsOf: url))
            guard file.version <= Self.version else { throw CocoaError(.fileReadUnknown) }
            book = file.book
        } catch {
            var aside = directory.appendingPathComponent("memories-unreadable.json"), number = 1
            while FileManager.default.fileExists(atPath: aside.path) {
                number += 1
                aside = directory.appendingPathComponent("memories-unreadable-\(number).json")
            }
            do {
                try FileManager.default.moveItem(at: url, to: aside)
                problem = "Your memories could not be read. The file was kept as \(aside.lastPathComponent)."
            } catch {
                isLocked = true
                problem = "Your memories could not be read, so new ones are not saved."
            }
        }
    }

    /// Writes first and keeps the change only when that worked, so what is
    /// shown and the file never differ.
    public mutating func save(_ new: MemoryBook) throws {
        guard !isLocked else { throw CocoaError(.fileWriteNoPermission) }
        guard new != book else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(File(version: Self.version, book: new))
        let files = FileManager.default
        try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        try? files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        book = new
    }
}

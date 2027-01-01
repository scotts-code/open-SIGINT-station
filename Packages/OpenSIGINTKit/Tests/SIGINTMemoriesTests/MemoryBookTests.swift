// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
@testable import SIGINTMemories
import XCTest

final class MemoryBookTests: XCTestCase {
    private func station(_ name: String, _ mhz: Double = 146.52, _ mode: String = "nfm") -> Station {
        Station(name: name, frequencyHz: mhz * 1e6, mode: mode)
    }

    private func imported(_ names: String..., banks: [String] = []) -> [ImportedStation] {
        names.enumerated().map { ImportedStation(id: $0, station: station($1, 146 + Double($0) / 10), banks: banks) }
    }

    func testNumbersFillGapsAndStay() {
        var book = MemoryBook()
        let first = book.save(Memory(station: station("A")))
        let second = book.save(Memory(station: station("B")))
        book.save(Memory(station: station("C")))
        XCTAssertEqual(book.memories.map(\.label), ["M01", "M02", "M03"])
        book.removeMemory(second.id)
        XCTAssertEqual(book.nextNumber, 2)
        book.save(Memory(station: station("D")))
        XCTAssertEqual(book.memories.map(\.station.name), ["A", "D", "C"])
        var changed = first
        changed.station.name = "A again"
        changed.number = 40
        book.save(changed)
        XCTAssertEqual(book.memories.map(\.number), [1, 2, 3])
        XCTAssertEqual(book[first.id]?.station.name, "A again")
    }

    func testAMemoryInSeveralBanksAndInNone() {
        var book = MemoryBook()
        let ham = book.addBank(named: "Ham"), travel = book.addBank(named: " ham ")
        XCTAssertEqual(book.banks.map(\.name), ["Ham", "ham 2"])
        let both = book.save(Memory(station: station("Both"), banks: [ham.id, travel.id]))
        let none = book.save(Memory(station: station("None"), banks: [UUID()]))
        XCTAssertEqual(none.banks, [])
        XCTAssertEqual(book.memories(in: .bank(ham.id)).map(\.id), [both.id])
        XCTAssertEqual(book.memories(in: .bank(travel.id)).map(\.id), [both.id])
        XCTAssertEqual(book.memories(in: .none).map(\.id), [none.id])
        book.choose(.bank(ham.id))
        XCTAssertEqual(book.choice, .bank(ham.id))
        book.removeBank(ham.id)
        XCTAssertEqual(book.choice, .all)
        book.choose(.bank(ham.id))
        XCTAssertEqual(book.choice, .all)
        XCTAssertEqual(book[both.id]?.banks, [travel.id])
        book.renameBank(travel.id, to: "Travel")
        XCTAssertEqual(book.bank(travel.id)?.name, "Travel")
    }

    func testStepsGoRoundABankAndSkipWhatCannotBeHeard() {
        var book = MemoryBook()
        let bank = book.addBank(named: "Ham")
        let saved = [146.0, 5_760, 147, 148].map { book.save(Memory(station: station("\($0)", $0), banks: [bank.id])) }
        book.save(Memory(station: station("Elsewhere", 7)))
        let canHear: (Memory) -> Bool = { $0.station.frequencyHz < 2e9 }
        XCTAssertEqual(book.step(1, from: saved[0].id, in: .bank(bank.id), where: canHear)?.id, saved[2].id)
        XCTAssertEqual(book.step(1, from: saved[3].id, in: .bank(bank.id), where: canHear)?.id, saved[0].id)
        XCTAssertEqual(book.step(-1, from: saved[0].id, in: .bank(bank.id), where: canHear)?.id, saved[3].id)
        XCTAssertEqual(book.step(1, from: nil, in: .bank(bank.id), where: canHear)?.id, saved[0].id)
        XCTAssertEqual(book.step(-1, from: nil, in: .bank(bank.id), where: canHear)?.id, saved[3].id)
        XCTAssertNil(book.step(1, from: nil, in: .bank(bank.id)) { _ in false })
        XCTAssertNil(MemoryBook().step(1, from: nil, in: .all, where: canHear))
    }

    func testAQuickButtonHoldsOneMemory() {
        var book = MemoryBook()
        let a = book.save(Memory(station: station("A"))), b = book.save(Memory(station: station("B")))
        book.setQuick(1, for: a.id)
        book.setQuick(1, for: b.id)
        XCTAssertNil(book.quickNumber(of: a.id))
        book.setQuick(6, for: b.id)
        XCTAssertEqual(book.quick, [nil, nil, nil, nil, nil, b.id])
        book.setQuick(7, for: a.id)
        XCTAssertNil(book.quickNumber(of: a.id))
        book.removeMemory(b.id)
        XCTAssertEqual(book.quick.compactMap { $0 }, [])
    }

    func testImportIntoBanks() {
        var book = MemoryBook()
        let ham = book.addBank(named: "Ham")
        book.save(Memory(station: station("Mine"), banks: [ham.id]))
        XCTAssertEqual(book.add(imported("A", "B"), from: "a.csv", to: .memories(bank: "ham")).count, 2)
        XCTAssertEqual(book.banks.count, 1)
        XCTAssertEqual(book.memories(in: .bank(ham.id)).map(\.station.name), ["Mine", "A", "B"])
        XCTAssertEqual(book.memories.last?.source, "a.csv")
        book.add(imported("C", banks: ["Club", "Ham"]), from: "b.VX8", to: .memoriesInFileBanks)
        XCTAssertEqual(book.banks.map(\.name), ["Ham", "Club"])
        XCTAssertEqual(book.memories.last?.banks.count, 2)
        book.add(imported("D"), from: "c.csv", to: .memories(bank: " "))
        XCTAssertEqual(book.memories(in: .none).map(\.station.name), ["D"])
        // Nothing chosen: no empty bank is left behind.
        book.add([], from: "d.csv", to: .memories(bank: "Empty"))
        XCTAssertEqual(book.banks.count, 2)
    }

    func testANewerListReplacesTheOldOneAndLeavesMemoriesAlone() {
        var book = MemoryBook()
        book.save(Memory(station: station("Mine")))
        book.add(imported("Old"), from: "2025.csv", to: .list(name: "Club 2025", replacing: nil))
        let old = book.lists[0]
        book.setList(old.id, onBar: true)
        book.add(imported("New", "Newer"), from: "2026.csv", to: .list(name: "Club 2026", replacing: old.id), now: Date(timeIntervalSince1970: 5))
        XCTAssertEqual(book.lists.count, 1)
        XCTAssertEqual(book.lists[0].name, "Club 2026")
        XCTAssertEqual(book.lists[0].stations.map(\.name), ["New", "Newer"])
        XCTAssertEqual(book.lists[0].imported, Date(timeIntervalSince1970: 5))
        XCTAssertTrue(book.lists[0].isOnBar)
        book.add(imported("Other"), from: "x.csv", to: .list(name: "Club 2026", replacing: nil))
        XCTAssertEqual(book.lists.map(\.name), ["Club 2026", "Club 2026 2"])
        XCTAssertFalse(book.lists[1].isOnBar)
        XCTAssertEqual(book.memories.map(\.station.name), ["Mine"])
    }

    // MARK: The file

    private func withDirectory(_ body: (URL) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try body(directory)
    }

    func testComesBackFromTheFile() throws {
        try withDirectory { directory in
            var store = MemoryStore(directory: directory)
            var book = store.book
            let bank = book.addBank(named: "Ham")
            let saved = book.save(Memory(station: station("A"), banks: [bank.id], sound: .init(filterHz: 12_500, squelchDB: -90, agc: "slow"),
                                         inputName: "Tuner 1", sampleRate: 2e6, gain: .init(receiverModel: "X", fixedDB: 30, options: ["lna": 2]),
                                         decoder: "ft8", visibleWidthHz: 1e5))
            book.setQuick(3, for: saved.id)
            book.add(imported("B"), from: "b.csv", to: .list(name: "Club", replacing: nil), now: Date(timeIntervalSince1970: 1_000))
            book.showsUnbankedOnBar = false
            book.choose(.bank(bank.id))
            try store.save(book)
            let again = MemoryStore(directory: directory)
            XCTAssertNil(again.problem)
            XCTAssertEqual(again.book, book)
            let mode = try FileManager.default.attributesOfItem(atPath: store.url.path)[.posixPermissions] as? Int
            XCTAssertEqual(mode, 0o600)
        }
    }

    func testAFileThatCannotBeReadIsKept() throws {
        try withDirectory { directory in
            let url = directory.appendingPathComponent(MemoryStore.fileName)
            try Data("not json".utf8).write(to: url)
            var store = MemoryStore(directory: directory)
            XCTAssertNotNil(store.problem)
            XCTAssertTrue(store.book.isEmpty)
            XCTAssertEqual(try String(contentsOf: directory.appendingPathComponent("memories-unreadable.json"), encoding: .utf8), "not json")
            var book = store.book
            book.addBank(named: "New")
            try store.save(book)
            XCTAssertEqual(MemoryStore(directory: directory).book, book)
        }
    }
}

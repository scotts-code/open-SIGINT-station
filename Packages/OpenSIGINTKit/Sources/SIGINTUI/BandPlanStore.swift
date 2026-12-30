// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import Observation
import SIGINTIdentify

/// The band plan in use: the built-in one with the user's edits. The bars,
/// Listen Here and the Band Plan window all read it. The edits are kept next
/// to the session file (Application Support, never the repository).
@MainActor
@Observable
public final class BandPlanStore {
    public private(set) var edits: [BandPlanEdit] = []
    public private(set) var table: BandPlanTable
    public private(set) var bars: BandBarPlan
    /// Why the saved edits could not be read or written, for the window.
    public private(set) var problem: String?
    @ObservationIgnored let url: URL?

    public init(url: URL?) {
        self.url = url
        table = BandPlan.table
        bars = .us
        guard let url, let data = try? Data(contentsOf: url) else { return }
        do {
            edits = try BandPlanEdits.load(from: data).entries
            rebuild()
        } catch {
            // Kept, so nothing the user wrote is lost when the next edit is saved.
            let aside = url.deletingPathExtension().appendingPathExtension("unreadable-\(EventLog.fileStamp(Date())).json")
            try? FileManager.default.moveItem(at: url, to: aside)
            problem = "Your band plan changes could not be read. The file was kept as \(aside.lastPathComponent)."
        }
    }

    public func edit(withID id: String) -> BandPlanEdit? { edits.first { $0.id == id } }

    /// Adds an entry or replaces the one with its id.
    public func save(_ edit: BandPlanEdit) {
        guard edit.problem == nil else { return }
        if let old = edits.firstIndex(where: { $0.id == edit.id }) { edits[old] = edit } else { edits.append(edit) }
        changed()
    }

    /// Deletes an added entry, or brings the built-in one back.
    public func remove(id: String) {
        edits.removeAll { $0.id == id }
        changed()
    }

    public func exported() throws -> Data { try BandPlanEdits(entries: edits).data() }

    /// The user's own entries among `entries`. Built-in ones are left out, so
    /// they don't come back as changes when the file is imported.
    func edits(in entries: [BandBarEntry]) -> [BandPlanEdit] {
        let ids = Set(entries.map(\.id))
        return edits.filter { ids.contains($0.id) }
    }

    /// How many of `incoming` are new and how many replace an edit here.
    public func effect(of incoming: BandPlanEdits) -> (new: Int, replaced: Int) {
        let known = Dictionary(uniqueKeysWithValues: edits.map { ($0.id, $0) })
        let replaced = incoming.entries.filter { entry in known[entry.id].map { $0 != entry } ?? false }.count
        return (incoming.entries.filter { known[$0.id] == nil }.count, replaced)
    }

    public func merge(_ incoming: BandPlanEdits) {
        for entry in incoming.entries where entry.problem == nil {
            if let old = edits.firstIndex(where: { $0.id == entry.id }) { edits[old] = entry } else { edits.append(entry) }
        }
        changed()
    }

    /// Every tag in use: the plan's, then the user's own.
    public var tagNames: [String] {
        let known = Set((table.tags ?? [:]).keys)
        return known.sorted() + Set(edits.flatMap(\.tags)).subtracting(known).sorted()
    }

    private func changed() {
        rebuild()
        guard let url else { return }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try exported().write(to: url, options: .atomic)
            problem = nil
        } catch {
            problem = "Your band plan changes could not be saved: \(error.localizedDescription)"
        }
    }

    private func rebuild() {
        table = BandPlan.table.applying(edits)
        bars = edits.isEmpty ? .us : BandBarPlan(table: table, allocations: BandBarPlan.allocations, policy: .usDefault)
    }
}
#endif

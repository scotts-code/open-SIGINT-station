// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTDetect
import SIGINTDisplay

/// What the inventory remembers between runs for one receiver: its slots
/// (where carriers have been, with their start times) and the users seen in
/// each slot, with the names the user gave them. Frequencies are absolute,
/// so retuning keeps them; nothing here is a serial number or a location.
public struct CarrierMemory: Codable, Sendable, Equatable {
    /// The users of one slot.
    public struct SlotUsers: Codable, Sendable, Equatable {
        public var slot: Int
        public var users: [CarrierUser]

        public init(slot: Int, users: [CarrierUser]) {
            self.slot = slot
            self.users = users
        }
    }

    public static let currentVersion = 1
    /// Most slots kept (when "forget after" is Never); the least recently
    /// seen go first.
    public static let slotLimit = 10_000

    public var version = Self.currentVersion
    /// When it was written, seconds since the reference date.
    public var savedAt: Double
    public var nextSlotID: Int
    public var slots: [CarrierSlot]
    public var users: [SlotUsers]

    public init(savedAt: Double, nextSlotID: Int, slots: [CarrierSlot], users: [Int: [CarrierUser]]) {
        self.savedAt = savedAt
        self.nextSlotID = nextSlotID
        var kept = slots
        if kept.count > Self.slotLimit {
            kept = Array(kept.sorted { $0.lastSeen > $1.lastSeen }.prefix(Self.slotLimit))
        }
        self.slots = kept.sorted { $0.id < $1.id }
        let ids = Set(self.slots.map(\.id))
        self.users = users.keys.sorted().compactMap { slot -> SlotUsers? in
            guard ids.contains(slot), let list = users[slot], !list.isEmpty else { return nil }
            return SlotUsers(slot: slot, users: list)
        }
    }

    /// The users by slot, for slots that are still remembered.
    public func usersBySlot(keeping slotIDs: Set<Int>) -> [Int: [CarrierUser]] {
        var out: [Int: [CarrierUser]] = [:]
        for entry in users where slotIDs.contains(entry.slot) { out[entry.slot] = entry.users }
        return out
    }
}

/// The remembered slots and users on disk: one JSON file per receiver
/// profile, in Application Support (never in the repository).
public struct CarrierMemoryStore: Sendable {
    public let directory: URL?

    public init(directory: URL?) {
        self.directory = directory
    }

    /// A file-safe name for a receiver profile id.
    static func fileName(for key: String) -> String {
        let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        let cleaned = String(key.map { allowed.contains($0) ? $0 : "_" }.prefix(80))
        return (cleaned.isEmpty ? "receiver" : cleaned) + ".json"
    }

    public func url(for key: String) -> URL? {
        directory?.appendingPathComponent(Self.fileName(for: key))
    }

    public func load(key: String) -> CarrierMemory? {
        guard let url = url(for: key), let data = try? Data(contentsOf: url),
              let memory = try? JSONDecoder().decode(CarrierMemory.self, from: data),
              memory.version <= CarrierMemory.currentVersion else { return nil }
        return memory
    }

    public func save(_ memory: CarrierMemory, key: String) throws {
        guard let directory, let url = url(for: key) else { return }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(memory).write(to: url, options: .atomic)
    }

    public func remove(key: String) {
        guard let url = url(for: key) else { return }
        try? FileManager.default.removeItem(at: url)
    }
}

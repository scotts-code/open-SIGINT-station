// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// One entry the user added to the band plan, or changed in it. Kept in a
/// file of its own, so an update of the built-in plan never overwrites it and
/// the built-in entry can come back.
public struct BandPlanEdit: Sendable, Codable, Equatable, Identifiable {
    public enum Kind: String, Sendable, Codable, Equatable, CaseIterable {
        case band, use, channel
    }

    /// The `key` of the built-in entry it stands in for, or "mine/" and a
    /// unique name for an added one.
    public var id: String
    public var kind: Kind
    public var name: String
    public var short: String
    /// A band's or use's limits.
    public var lowerMHz: Double?
    public var upperMHz: Double?
    /// A channel's frequency and width.
    public var megahertz: Double?
    public var widthkHz: Double?
    /// A band's kind of use: "amateur".
    public var use: String?
    /// The kind of signal of a use or a channel.
    public var family: BandPlanTable.Family?
    public var mode: String?
    public var note: String?
    public var tags: [String]

    public static let addedPrefix = "mine/"

    public init(id: String = Self.addedPrefix + UUID().uuidString, kind: Kind, name: String, short: String = "", lowerMHz: Double? = nil,
                upperMHz: Double? = nil, megahertz: Double? = nil, widthkHz: Double? = nil, use: String? = nil,
                family: BandPlanTable.Family? = nil, mode: String? = nil, note: String? = nil, tags: [String] = []) {
        self.id = id
        self.kind = kind
        self.name = name
        self.short = short
        self.lowerMHz = lowerMHz
        self.upperMHz = upperMHz
        self.megahertz = megahertz
        self.widthkHz = widthkHz
        self.use = use
        self.family = family
        self.mode = mode
        self.note = note
        self.tags = tags
    }

    public var isAdded: Bool { id.hasPrefix(Self.addedPrefix) }

    /// The frequencies an entry can have, MHz.
    public static let limits = 0.01 ... 6_000.0

    /// What is wrong with it, in words for the user, or nil.
    public var problem: String? {
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Give it a name." }
        if name.count > 200 || short.count > 200 || (note ?? "").count > 2_000 || tags.count > 50 || tags.contains(where: { $0.count > 100 }) {
            return "The text is too long."
        }
        let range = "Use a frequency from 0.01 to 6000 MHz."
        if kind == .channel {
            guard let megahertz, Self.limits.contains(megahertz) else { return range }
            guard let widthkHz else { return nil }
            return widthkHz >= 0 && widthkHz <= 1e6 ? nil : "The width must be a number in kHz, 0 or more."
        }
        guard let lowerMHz, let upperMHz, Self.limits.contains(lowerMHz), Self.limits.contains(upperMHz) else { return range }
        return lowerMHz < upperMHz ? nil : "The upper limit must be above the lower one."
    }
}

/// The user's band plan file: `{"format": "oss-band-plan-edits", "version": 1}`.
/// Also what Export writes and Import reads.
public struct BandPlanEdits: Sendable, Codable, Equatable {
    public static let formatName = "oss-band-plan-edits"
    public static let currentVersion = 1

    public var format = formatName
    public var version = currentVersion
    public var entries: [BandPlanEdit]

    public init(entries: [BandPlanEdit] = []) { self.entries = entries }

    /// Refuses another format, a newer version and entries that make no
    /// sense, so a bad file never reaches the plan.
    public static func load(from data: Data) throws -> BandPlanEdits {
        let edits = try JSONDecoder().decode(BandPlanEdits.self, from: data)
        guard edits.format == formatName else { throw SignatureLibrary.LoadError.wrongFormat(edits.format) }
        guard edits.version <= currentVersion else { throw SignatureLibrary.LoadError.unsupportedVersion(edits.version) }
        var problems = edits.entries.compactMap { entry in entry.problem.map { "\(entry.name): \($0)" } }
        if Set(edits.entries.map(\.id)).count != edits.entries.count { problems.append("Two entries have the same id.") }
        guard problems.isEmpty else { throw SignatureLibrary.LoadError.invalid(problems) }
        return edits
    }

    public func data() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }
}

extension BandPlanTable.Band {
    /// Names a built-in entry in the user's edits.
    public var key: String { editID ?? "band/\(privateBand ?? "\(lowerMHz ?? 0)-\(upperMHz ?? 0)")/\(name)" }
}

extension BandPlanTable.Segment {
    public var key: String { editID ?? "use/\(lowerMHz)-\(upperMHz)/\(label)" }
}

extension BandPlanTable.Channel {
    public var key: String { editID ?? "channel/\(megahertz)/\(label)" }
}

extension BandPlanTable {
    /// The `source` of the user's own entries.
    public static let ownSource = "mine"

    /// The plan with the user's edits in place. An edit whose built-in entry
    /// is gone stays, as an entry of its own. Private bands take no edits.
    public func applying(_ edits: [BandPlanEdit]) -> BandPlanTable {
        guard !edits.isEmpty else { return self }
        var plan = self
        plan.sources[Self.ownSource] = Source(title: "Added by you", url: "")
        for edit in edits where edit.problem == nil {
            let short = edit.short.isEmpty ? edit.name : edit.short
            switch edit.kind {
            case .band:
                let old = plan.bands.firstIndex { $0.key == edit.id }
                if let old, plan.bands[old].privateBand != nil { continue }
                var band = old.map { plan.bands[$0] }
                    ?? Band(name: edit.name, short: short, kind: edit.use ?? "personal", source: Self.ownSource)
                band.lowerMHz = edit.lowerMHz
                band.upperMHz = edit.upperMHz
                band.name = edit.name
                band.short = short
                band.kind = edit.use ?? band.kind
                band.mode = edit.mode
                band.note = edit.note
                band.tags = edit.tags
                band.editID = edit.id
                if let old { plan.bands[old] = band } else { plan.bands.append(band) }
            case .use:
                guard let lower = edit.lowerMHz, let upper = edit.upperMHz else { continue }
                let old = plan.segments.firstIndex { $0.key == edit.id }
                var segment = old.map { plan.segments[$0] }
                    ?? Segment(lowerMHz: lower, upperMHz: upper, label: edit.name, short: short, basis: .plan, source: Self.ownSource, family: .other)
                segment.lowerMHz = lower
                segment.upperMHz = upper
                segment.label = edit.name
                segment.short = short
                segment.family = edit.family ?? segment.family
                segment.mode = edit.mode
                segment.note = edit.note
                segment.tags = edit.tags
                segment.editID = edit.id
                if let old { plan.segments[old] = segment } else { plan.segments.append(segment) }
            case .channel:
                guard let megahertz = edit.megahertz else { continue }
                let old = plan.channels.firstIndex { $0.key == edit.id }
                var channel = old.map { plan.channels[$0] }
                    ?? Channel(megahertz: megahertz, label: edit.name, short: short, basis: .plan, source: Self.ownSource, family: .other)
                // A name the user gave is worth showing.
                if channel.label != edit.name { channel.minor = nil }
                channel.megahertz = megahertz
                channel.label = edit.name
                channel.short = short
                channel.family = edit.family ?? channel.family
                channel.mode = edit.mode
                channel.note = edit.note
                channel.tags = edit.tags
                // Without a width, a data mode keeps where its signals sit
                // above the dial frequency.
                channel.widthkHz = edit.widthkHz
                if (edit.widthkHz ?? 0) > 0 { channel.signalkHz = nil }
                channel.editID = edit.id
                if let old { plan.channels[old] = channel } else { plan.channels.append(channel) }
            }
        }
        plan.channels.sort { $0.megahertz < $1.megahertz }
        return plan
    }
}

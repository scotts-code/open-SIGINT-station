// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore
import SIGINTIdentify

/// One thing a band plan bar can show: a band, a stretch of modes, or a
/// channel. It says what to expect there, not what was received.
public struct BandBarEntry: Equatable, Sendable {
    public enum Role: Equatable, Sendable {
        /// On the band names bar. The kind of use picks its color.
        case band(kind: String)
        /// On the expected modes bar.
        case modes
        /// On the channels bar.
        case channel(hertz: Double)
    }

    /// The entry's key in the band plan, the same before and after an edit.
    public var id = ""
    public var role: Role
    public var lowerHz: Double
    public var upperHz: Double
    public var name: String
    /// For when `name` does not fit.
    public var short: String
    public var basis: BandPlanTable.Basis
    public var note: String?
    public var source: String
    /// The kind of signal, which picks the color of modes and channels.
    public var family = BandPlanTable.Family.other
    /// A numbered channel: "CB channel" and "19".
    public var service: String?
    public var number: String?
    /// Never named on the bar, only marked and numbered.
    public var isMinor = false
    /// Its number gets a box: a GMRS channel FRS does not share.
    public var isBoxed = false
    /// Only fills what the band plan leaves empty.
    public var isFiller = false
    public var tags: [String] = []
    /// The mode usually listened to, by `DemodMode` name.
    public var mode: String?
    /// A channel's width, where the plan gives one.
    public var widthkHz: Double?
    /// Added or changed by the user: underlined.
    public var isOwn = false

    /// The user's own, not in the built-in plan.
    public var isAdded: Bool { id.hasPrefix(BandPlanEdit.addedPrefix) }

    /// The frequency a click on it means, where it has one.
    public var channelHertz: Double? {
        if case .channel(let hertz) = role { return hertz }
        return nil
    }

    /// "marine", for a band.
    public var bandKind: String? {
        if case .band(let kind) = role { return kind }
        return nil
    }

    public var widthHz: Double { upperHz - lowerHz }
}

/// The band plan arranged for the bars, with the limits of private
/// bands taken from the privacy policy and gaps filled from the allocation
/// table.
public struct BandBarPlan: Sendable {
    public private(set) var bands: [BandBarEntry] = []
    public private(set) var modes: [BandBarEntry] = []
    public private(set) var channels: [BandBarEntry] = []
    /// What the user added or imported, of every kind, on a bar of its own so
    /// it never hides the built-in plan. A changed built-in entry stays with
    /// the others.
    public private(set) var mine: [BandBarEntry] = []
    /// Every entry on any bar.
    public var all: [BandBarEntry] { bands + modes + channels + mine }
    /// Where the amateur rules change what may be sent.
    public private(set) var rules: [BandPlanTable.Rule] = []

    static let allocations = try? AllocationTable.bundledUS()
    /// The built-in plan, without the user's edits.
    public static let us = BandBarPlan(table: BandPlan.table, allocations: allocations, policy: .usDefault)

    public init(table: BandPlanTable, allocations: AllocationTable? = nil, policy: PrivacyPolicy) {
        func title(_ source: String) -> String { table.sources[source]?.title ?? source }
        for band in table.bands where band.isOnBar {
            let limits: (Double, Double)
            if let name = band.privateBand {
                guard let blocked = policy.blockedBands.first(where: { $0.name == name }) else { continue }
                limits = (blocked.lowerHz, blocked.upperHz)
            } else {
                guard let lower = band.lowerHz, let upper = band.upperHz else { continue }
                limits = (lower, upper)
            }
            var entry = BandBarEntry(id: band.key, role: .band(kind: band.kind), lowerHz: limits.0, upperHz: limits.1, name: band.name,
                                     short: band.short, basis: .rule, note: band.note, source: title(band.source))
            entry.tags = band.tags ?? []
            entry.mode = band.mode
            entry.isOwn = band.editID != nil
            bands.append(entry)
            if let text = band.modes {
                entry.id += "/modes"
                entry.role = .modes
                entry.name = text
                entry.short = text
                entry.family = .data
                modes.append(entry)
            }
        }
        let listed = bands
        for allocation in allocations?.entries ?? [] {
            guard let uses = allocation.uses, let first = uses.first,
                  !listed.contains(where: { !$0.isOwn && $0.lowerHz <= allocation.lowerHz && allocation.upperHz <= $0.upperHz }) else { continue }
            let services = allocation.services.map { $0.name.lowercased() }
            let kind = Self.kind(ofServices: services)
            let id = "band/\(allocation.lowerHz / 1e6)-\(allocation.upperHz / 1e6)/\(uses)"
            // Changed by the user: that entry is in the table already.
            guard !listed.contains(where: { $0.id == id }) else { continue }
            var tags = Self.tags[kind].map { [$0] } ?? []
            if uses.contains("ilitary") { tags.append("Military") }
            bands.append(BandBarEntry(id: id, role: .band(kind: kind), lowerHz: allocation.lowerHz,
                                      upperHz: allocation.upperHz, name: first.uppercased() + uses.dropFirst(),
                                      short: kind == "land" ? "" : kind.capitalized, basis: .rule, note: nil,
                                      source: allocations?.authority ?? "", isFiller: true, tags: tags))
        }
        modes += table.segments.map {
            BandBarEntry(id: $0.key, role: .modes, lowerHz: $0.lowerMHz * 1e6, upperHz: $0.upperMHz * 1e6, name: $0.label, short: $0.short,
                         basis: $0.basis, note: $0.note, source: title($0.source), family: $0.family,
                         tags: $0.tags ?? [], mode: $0.mode, isOwn: $0.editID != nil)
        }
        channels = table.channels.map {
            BandBarEntry(id: $0.key, role: .channel(hertz: $0.hertz), lowerHz: $0.spanHz.lowerBound, upperHz: $0.spanHz.upperBound,
                         name: $0.label, short: $0.short, basis: $0.basis, note: $0.note, source: title($0.source),
                         family: $0.family, service: $0.service, number: $0.number, isMinor: $0.minor ?? false,
                         isBoxed: $0.boxed ?? false, tags: $0.tags ?? [], mode: $0.mode, widthkHz: $0.widthkHz,
                         isOwn: $0.editID != nil)
        }
        rules = table.rules
        mine = all.filter(\.isAdded)
        bands.removeAll(where: \.isAdded)
        modes.removeAll(where: \.isAdded)
        channels.removeAll(where: \.isAdded)
    }

    /// Whether any entry of the user's own lies in `range`.
    public func hasMine(in range: ClosedRange<Double>) -> Bool {
        mine.contains { $0.upperHz >= range.lowerBound && $0.lowerHz <= range.upperBound }
    }

    /// Whether any channel lies in `range`, so the channels bar has something
    /// to show.
    public func hasChannels(in range: ClosedRange<Double>) -> Bool {
        channels.contains { $0.upperHz >= range.lowerBound && $0.lowerHz <= range.upperBound }
    }

    /// Tags for bands that only the allocation table knows.
    private static let tags = ["aviation": "Aircraft", "marine": "Ships", "amateur": "Amateur", "broadcast": "Broadcast",
                               "satellite": "Satellite", "time": "Time signal", "land": "Land mobile"]

    static func kind(ofServices services: [String]) -> String {
        for (word, kind) in [("aero", "aviation"), ("maritime", "marine"), ("amateur", "amateur"), ("broadcast", "broadcast"),
                             ("satellite", "satellite"), ("time", "time"), ("astronomy", "science")]
        where services.contains(where: { $0.contains(word) }) { return kind }
        return "land"
    }
}

/// What the popover says about an entry.
public struct BandBarDetails: Equatable, Sendable {
    public var title: String
    public var range: String
    public var basis: String
    public var rule: String?
    public var note: String?
    /// The radar letter band, "L band (1 to 2 GHz)", where there is one.
    public var letterBand: String?
    public var source: String

    public static let disclaimer = "Expected here, not detected."

    public init(_ entry: BandBarEntry, plan: BandBarPlan) {
        title = entry.number.flatMap { number in entry.service.map { "\($0) \(number)" } } ?? entry.name
        note = entry.note
        source = entry.source
        var isBand = false
        switch entry.role {
        case .channel(let hertz):
            let width = entry.number == nil ? "" : String(format: ", %g kHz wide", entry.widthHz / 1e3)
            range = entry.number != nil && entry.widthHz >= 1e6
                // A TV channel is known by its edges.
                ? Self.megahertz(entry.lowerHz) + " to " + Self.megahertz(entry.upperHz) + " MHz"
                : Self.megahertz(hertz) + " MHz" + width
        case .band: isBand = true; fallthrough
        case .modes: range = Self.megahertz(entry.lowerHz) + " to " + Self.megahertz(entry.upperHz) + " MHz"
        }
        if entry.isAdded {
            basis = "Your own entry"
        } else if entry.role == .band(kind: "private") {
            basis = "Private band: no recording or listening"
        } else if isBand {
            basis = "Main use in the US"
        } else {
            switch entry.basis {
            case .rule: basis = "Set by rule or by the service"
            case .plan: basis = "Custom or voluntary plan, not a rule"
            case .log: basis = "From listeners' logs, not an official list"
            }
        }
        if !isBand {
            rule = plan.rules.first { $0.lowerMHz * 1e6 <= entry.lowerHz + 0.5 && entry.upperHz - 0.5 <= $0.upperMHz * 1e6 }
                .map { "Rules allow amateurs: " + $0.allows }
        }
        letterBand = Self.letterBand(at: (entry.lowerHz + entry.upperHz) / 2)
    }

    static func megahertz(_ hertz: Double) -> String {
        var text = String(format: "%.6f", hertz / 1e6)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text
    }

    /// IEEE 521 letter bands from 1 GHz.
    static func letterBand(at hertz: Double) -> String? {
        let bands: [(String, Double, Double)] = [("L", 1, 2), ("S", 2, 4), ("C", 4, 8), ("X", 8, 12), ("Ku", 12, 18), ("K", 18, 27), ("Ka", 27, 40)]
        return bands.first { $0.1 * 1e9 <= hertz && hertz < $0.2 * 1e9 }.map { String(format: "%@ band (%g to %g GHz)", $0.0 as NSString, $0.1, $0.2) }
    }
}

extension BandBarEntry {
    /// The view "Zoom to This" asks for: a little wider than the entry, or
    /// 40 kHz around a channel. The caller limits it to what it can show.
    public var zoomRange: ClosedRange<Double> {
        if case .channel(let hertz) = role {
            let half = max(20e3, widthHz)
            return hertz - half ... hertz + half
        }
        return lowerHz - widthHz * 0.08 ... upperHz + widthHz * 0.08
    }
}

// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// A country's band plan file: `{"format": "oss-band-plan", "version": 1}`.
/// It says what to expect on a frequency: the band's name, what the amateur
/// rules allow, how a band is divided, and single channels. It says nothing
/// about what was received.
///
/// Facts kept elsewhere are not repeated in the file: private bands name an
/// entry of the privacy policy and take its limits, FT8 and WSPR come from
/// the decoders' frequency lists, and `AllocationTable` fills the gaps.
/// Another country's plan is another file. See `Docs/band-plan.md`.
public struct BandPlanTable: Sendable, Codable, Equatable {
    public static let formatName = "oss-band-plan"
    public static let currentVersion = 1

    /// Where entries come from, for the user to check.
    public struct Source: Sendable, Codable, Equatable {
        public var title: String
        public var url: String
    }

    /// How binding an entry is.
    public enum Basis: String, Sendable, Codable, Equatable {
        /// Set by rule, or by how the service works.
        case rule
        /// A voluntary band plan or common practice.
        case plan
        /// From listeners' logs, with no official source.
        case log
    }

    /// The kind of signal, which picks the color on the band plan bars.
    public enum Family: String, Sendable, Codable, Equatable, CaseIterable {
        case cw, data, voice, fm, mixed, other
    }

    /// A band and its main use.
    public struct Band: Sendable, Codable, Equatable {
        /// Absent when `privateBand` gives the limits.
        public var lowerMHz: Double?
        public var upperMHz: Double?
        public var name: String
        /// For when `name` does not fit.
        public var short: String
        /// The kind of use, which picks the color: "amateur", "aviation".
        public var kind: String
        public var source: String
        /// The Band menu submenu that lists it; absent for bands that are
        /// not in the menu.
        public var menu: String?
        /// The menu's name for it, where that differs from `name`.
        public var menuName: String?
        /// The mode usually listened to, by `DemodMode` name.
        public var mode: String?
        /// False for menu entries that only span scattered channels (MURS)
        /// or repeat another band.
        public var bar: Bool?
        /// The privacy policy's band whose limits this entry takes.
        public var privateBand: String?
        /// What runs there, where no segment says it.
        public var modes: String?
        public var note: String?
        /// What it is about, for searching: names from the plan's `tags`.
        public var tags: [String]?
        /// Set by the user's edits, never in the file: which edit made it.
        public var editID: String?

        public var lowerHz: Double? { lowerMHz.map { $0 * 1e6 } }
        public var upperHz: Double? { upperMHz.map { $0 * 1e6 } }
        public var isOnBar: Bool { bar ?? true }
    }

    /// What the rules allow amateurs to send in part of a band. Kept apart
    /// from the segments, which are mostly voluntary.
    public struct Rule: Sendable, Codable, Equatable {
        public var lowerMHz: Double
        public var upperMHz: Double
        public var allows: String
        public var source: String

        public var allowsPhone: Bool { allows.contains("phone") }
    }

    /// Part of a band and the modes to expect there.
    public struct Segment: Sendable, Codable, Equatable {
        public var lowerMHz: Double
        public var upperMHz: Double
        public var label: String
        public var short: String
        public var basis: Basis
        public var source: String
        public var family: Family
        public var mode: String?
        public var note: String?
        public var tags: [String]?
        /// Set by the user's edits, never in the file: which edit made it.
        public var editID: String?
    }

    /// A single frequency with a known use: a calling frequency, or one
    /// channel of a channelized service.
    public struct Channel: Sendable, Codable, Equatable {
        /// The frequency people quote: the channel's center, or the dial
        /// frequency for data modes sent through an SSB radio.
        public var megahertz: Double
        public var label: String
        public var short: String
        public var basis: Basis
        public var source: String
        public var mode: String?
        /// The channel's width around `megahertz`.
        public var widthkHz: Double?
        /// Where the signals sit relative to a dial frequency, lower then
        /// upper.
        public var signalkHz: [Double]?
        public var note: String?
        public var family: Family
        /// The channel's number as its users say it: "19", "22A", "WX2".
        public var number: String?
        /// What the number counts: "CB channel".
        public var service: String?
        /// True for a channel nobody singles out: it is marked and numbered,
        /// never named.
        public var minor: Bool?
        /// Its number is drawn in a box: a GMRS channel FRS does not share.
        public var boxed: Bool?
        public var tags: [String]?
        /// Set by the user's edits, never in the file: which edit made it.
        public var editID: String?

        private enum CodingKeys: String, CodingKey {
            case megahertz = "MHz"
            case label, short, basis, source, mode, widthkHz, signalkHz, note, family, number, service, minor, boxed, tags, editID
        }

        public init(megahertz: Double, label: String, short: String, basis: Basis, source: String, family: Family, mode: String? = nil,
                    signalkHz: [Double]? = nil, tags: [String]? = nil) {
            self.megahertz = megahertz
            self.label = label
            self.short = short
            self.basis = basis
            self.source = source
            self.family = family
            self.mode = mode
            self.signalkHz = signalkHz
            self.tags = tags
        }

        /// The name with its number: "Highway calling, ch. 19".
        public var fullLabel: String {
            guard let number, minor != true else { return label }
            return "\(label), ch. \(number)"
        }

        public var hertz: Double { megahertz * 1e6 }

        /// The spectrum the channel's signals take, Hz.
        public var spanHz: ClosedRange<Double> {
            if let signal = signalkHz, signal.count == 2, signal[0] <= signal[1] {
                return hertz + signal[0] * 1e3 ... hertz + signal[1] * 1e3
            }
            let half = (widthkHz ?? 0) * 500
            return hertz - half ... hertz + half
        }
    }

    public var format: String
    public var version: Int
    public var name: String
    /// ISO country code, "US".
    public var region: String
    /// The date the entries were last checked against their sources.
    public var checked: String
    public var summary: String
    public var sources: [String: Source]
    /// Every tag an entry may carry, with other words that should find it:
    /// "Trains" is also "railroad railway rail".
    public var tags: [String: String]?
    public var bands: [Band]
    public var rules: [Rule]
    public var segments: [Segment]
    public var channels: [Channel]

    /// A plan that says nothing, for when the file cannot be read.
    public static let empty = BandPlanTable(format: formatName, version: currentVersion, name: "", region: "", checked: "", summary: "",
                                            sources: [:], bands: [], rules: [], segments: [], channels: [])

    public static func load(from data: Data) throws -> BandPlanTable {
        let table = try JSONDecoder().decode(BandPlanTable.self, from: data)
        guard table.format == formatName else { throw SignatureLibrary.LoadError.wrongFormat(table.format) }
        guard table.version <= currentVersion else { throw SignatureLibrary.LoadError.unsupportedVersion(table.version) }
        let problems = table.validate()
        guard problems.isEmpty else { throw SignatureLibrary.LoadError.invalid(problems) }
        return table
    }

    /// The bundled US plan.
    public static func bundledUS() throws -> BandPlanTable {
        guard let url = Bundle.module.url(forResource: "band-plan-us", withExtension: "json") else {
            throw SignatureLibrary.LoadError.missingResource("band-plan-us.json")
        }
        return try load(from: Data(contentsOf: url))
    }

    public func validate() -> [String] {
        var problems: [String] = []
        func check(_ what: String, _ lower: Double, _ upper: Double, _ source: String) {
            if !(lower < upper) { problems.append("\(what) \(lower)-\(upper) MHz is empty") }
            if sources[source] == nil { problems.append("\(what) \(lower)-\(upper) MHz has an unknown source: \(source)") }
        }
        for band in bands {
            if let lower = band.lowerMHz, let upper = band.upperMHz {
                check(band.name, lower, upper, band.source)
                if band.privateBand != nil { problems.append("\(band.name) has limits and a private band") }
            } else if band.privateBand == nil {
                problems.append("\(band.name) has no limits")
            } else if sources[band.source] == nil {
                problems.append("\(band.name) has an unknown source: \(band.source)")
            }
        }
        for rule in rules { check("rule", rule.lowerMHz, rule.upperMHz, rule.source) }
        for segment in segments { check(segment.label, segment.lowerMHz, segment.upperMHz, segment.source) }
        for channel in channels {
            if !(channel.megahertz > 0) { problems.append("\(channel.label) has no frequency") }
            if channel.number != nil && channel.service == nil { problems.append("\(channel.label) has a number but no service") }
            if sources[channel.source] == nil { problems.append("\(channel.label) has an unknown source: \(channel.source)") }
        }
        for (name, used) in bands.map({ ($0.name, $0.tags) }) + segments.map({ ($0.label, $0.tags) }) + channels.map({ ($0.label, $0.tags) }) {
            for tag in used ?? [] where tags?[tag] == nil { problems.append("\(name) has an unknown tag: \(tag)") }
        }
        return problems
    }

    /// What people usually listen to on a frequency.
    public struct UsualMode: Sendable, Equatable {
        /// A `DemodMode` name: "am", "usb", "lsb", "cw", "nfm" or "wfm".
        public var mode: String
        /// A filter width, Hz, where the mode's own default does not fit.
        public var filterWidthHz: Double?
        /// The entry it came from: "FT8", "CW", "2 meter amateur".
        public var entry: String
    }

    /// The usual mode at `hertz`: a channel's if one is there, then the
    /// narrowest segment's, then the band's. Nil where the plan has nothing,
    /// where the segment is not voice or CW (amateur TV), and between
    /// segments where the rules allow no phone, since the band's mode is a
    /// voice mode.
    public func usualMode(at hertz: Double) -> UsualMode? {
        let megahertz = hertz / 1e6
        var nearest: (channel: Channel, distance: Double)?
        for channel in channels {
            guard let mode = channel.mode else { continue }
            let distance = abs(channel.hertz - hertz)
            guard distance <= Self.tolerance(forMode: mode) || channel.spanHz.contains(hertz) else { continue }
            if let best = nearest, best.distance <= distance { continue }
            nearest = (channel, distance)
        }
        if let channel = nearest?.channel, let mode = channel.mode {
            // Data through an SSB radio needs the whole signal range.
            let filter = channel.signalkHz.flatMap { $0.count == 2 && $0[1] > 2.7 ? $0[1] * 1e3 : nil }
            return UsualMode(mode: mode, filterWidthHz: filter, entry: channel.fullLabel)
        }
        let segment = segments.filter { $0.lowerMHz <= megahertz && megahertz < $0.upperMHz }
            .min { $0.upperMHz - $0.lowerMHz < $1.upperMHz - $1.lowerMHz }
        if let segment {
            return segment.mode.map { UsualMode(mode: $0, filterWidthHz: nil, entry: segment.label) }
        }
        if rules.contains(where: { $0.lowerMHz <= megahertz && megahertz < $0.upperMHz && !$0.allowsPhone }) { return nil }
        var narrowest: (band: Band, width: Double)?
        for band in bands where band.isOnBar {
            guard let lower = band.lowerMHz, let upper = band.upperMHz, lower <= megahertz, megahertz <= upper else { continue }
            if let best = narrowest, best.width <= upper - lower { continue }
            narrowest = (band, upper - lower)
        }
        return narrowest?.band.mode.map { UsualMode(mode: $0, filterWidthHz: nil, entry: narrowest?.band.name ?? "") }
    }

    /// How far from a channel's frequency still means that channel, Hz.
    static func tolerance(forMode mode: String) -> Double {
        switch mode {
        case "wfm": return 50_000
        case "nfm": return 5_000
        case "am": return 1_000
        default: return 300
        }
    }
}

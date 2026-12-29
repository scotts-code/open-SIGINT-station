// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTIdentify
import SIGINTProfiles

/// What the Band Plan window's list shows, and what it lights up.
struct BandPlanSearch: Equatable {
    enum Sort: String, CaseIterable, Identifiable {
        case frequency = "By frequency", name = "By name", tag = "By first tag"
        var id: String { rawValue }
    }

    /// The tag pop-up's choice.
    enum TagChoice: Hashable {
        case all, own, tag(String)
    }

    struct Result: Equatable {
        var title: String
        var entries: [BandBarEntry]
        /// The ids to light up, or nil when nothing was asked for.
        var lit: Set<String>?
        /// The ids that a search or tag found, without those only lit for
        /// being in range.
        var found: Set<String>?
        /// The frequency searched for.
        var hertz: Double?
    }

    var text = ""
    var tag = TagChoice.all
    var sort = Sort.frequency

    /// - Parameters:
    ///   - words: other words that find a tag, by tag.
    ///   - view: the stretch shown, listed when nothing is searched for.
    ///   - receivers: leaves out what none of these can tune; nil keeps all.
    ///   - onlyInView: lists only what lies in `view`, at least in part. The
    ///     rest of what was found stays lit, to see where it is.
    func result(in plan: BandBarPlan, words: [String: String], view: ClosedRange<Double>, inRangeOf receivers: [BandPlanReceiver]? = nil,
                onlyInView: Bool = false) -> Result {
        func inRange(_ entries: [BandBarEntry]) -> [BandBarEntry] {
            guard let receivers else { return entries }
            let gaps = BandPlanReceiver.unreachable(by: receivers)
            // One that is partly in range counts as in range.
            return entries.filter { entry in !gaps.contains { $0.lowerBound <= entry.lowerHz && $0.upperBound >= entry.upperHz } }
        }
        let all = inRange(plan.all)
        let bands = all.filter { $0.bandKind != nil }
        var result = found(in: all, bands: bands, words: words, view: view)
        result.found = result.lit
        if receivers != nil, result.lit == nil { result.lit = Set(all.map(\.id)) }
        if onlyInView, !result.entries.isEmpty, result.found != nil || result.hertz != nil {
            result.entries.removeAll { $0.upperHz < view.lowerBound || $0.lowerHz > view.upperBound }
            if result.hertz == nil {
                result.title += ", \(result.entries.count) in view"
            } else if result.entries.isEmpty {
                result.title += ", not in view"
            }
        }
        return result
    }

    private func found(in all: [BandBarEntry], bands: [BandBarEntry], words: [String: String], view: ClosedRange<Double>) -> Result {
        var query = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        // "20m" is how people write the 20 meter band.
        if query.last == "m", query.dropLast().allSatisfy({ ("0" ... "9").contains($0) }), query.count > 1 {
            query.insert(" ", at: query.index(before: query.endIndex))
        }
        func matchesTag(_ entry: BandBarEntry) -> Bool {
            switch tag {
            case .all: return true
            case .own: return entry.isOwn
            case .tag(let name): return entry.tags.contains(name)
            }
        }
        if query.isEmpty {
            guard tag != .all else {
                let shown = bands.filter { $0.upperHz > view.lowerBound && $0.lowerHz < view.upperBound }
                return Result(title: "Bands in view", entries: sorted(shown))
            }
            let found = all.filter(matchesTag)
            // Channels nobody singles out light up but would swamp the list.
            let listed = found.filter { !$0.isMinor || tag == .own }
            return Result(title: Self.count(listed.count, "entry", "entries"), entries: sorted(listed), lit: Set(found.map(\.id)))
        }
        if let hertz = Self.frequency(in: query) {
            let found = all.filter { entry in
                guard matchesTag(entry) else { return false }
                guard let channel = entry.channelHertz else { return entry.lowerHz <= hertz && hertz <= entry.upperHz }
                return abs(channel - hertz) <= max(3e3, (entry.widthkHz ?? 0) * 500)
            }
            // The narrowest first, so a channel comes before its band.
            let order = found.sorted { ($0.channelHertz == nil ? $0.widthHz : 0) < ($1.channelHertz == nil ? $1.widthHz : 0) }
            return Result(title: "At " + BandBarDetails.megahertz(hertz) + " MHz", entries: order, hertz: hertz)
        }
        let terms = query.split(separator: " ").map(String.init)
        let ranked: [(rank: Int, entry: BandBarEntry)] = all.compactMap { entry in
            guard matchesTag(entry) else { return nil }
            let title = (Self.title(of: entry) + " " + entry.short).lowercased()
            let tagWords = entry.tags.map { $0 + " " + (words[$0] ?? "") }.joined(separator: " ")
            let rest = [title, tagWords, entry.note ?? "", entry.bandKind ?? ""].joined(separator: " ").lowercased()
            guard terms.allSatisfy({ Self.has($0, in: rest) }) else { return nil }
            if entry.name.lowercased() == query { return (-1, entry) }
            if title.hasPrefix(query) { return (0, entry) }
            return (terms.allSatisfy { Self.has($0, in: title) } ? 1 : 2, entry)
        }
        guard !ranked.isEmpty else { return Result(title: "No matches", entries: []) }
        let entries = ranked.sorted { $0.rank == $1.rank ? $0.entry.lowerHz < $1.entry.lowerHz : $0.rank < $1.rank }.map(\.entry)
        return Result(title: Self.count(entries.count, "match", "matches"), entries: sort == .frequency ? entries : sorted(entries),
                      lit: Set(entries.map(\.id)))
    }

    /// "Marine channel 16: Distress and calling".
    static func title(of entry: BandBarEntry) -> String {
        guard let number = entry.number, let service = entry.service else { return entry.name }
        return entry.isMinor ? entry.name : "\(service) \(number): \(entry.name)"
    }

    /// "146.52", "7 MHz", "518 kHz" or "1.575 GHz" as hertz. A small bare
    /// number is more likely a channel: "marine 16", "9".
    static func frequency(in query: String) -> Double? {
        let units: [(String, Double)] = [("khz", 1e3), ("mhz", 1e6), ("ghz", 1e9), ("k", 1e3), ("m", 1e6), ("g", 1e9)]
        for (unit, scale) in units where query.hasSuffix(unit) {
            let number = query.dropLast(unit.count).trimmingCharacters(in: .whitespaces)
            // "40 m" is the amateur band, not 40 MHz.
            if unit == "m" { return nil }
            return plainNumber(number).map { $0 * scale }
        }
        guard let value = plainNumber(query), query.contains(".") || value > 99 else { return nil }
        return value * 1e6
    }

    private static func plainNumber(_ text: String) -> Double? {
        guard !text.isEmpty, text.allSatisfy({ ("0" ... "9").contains($0) || $0 == "." }) else { return nil }
        return Double(text)
    }

    /// Whether `term` is in `text`. A number must stand alone, so "16" does
    /// not find 162.
    private static func has(_ term: String, in text: String) -> Bool {
        guard let first = term.first, ("0" ... "9").contains(first) else { return text.contains(term) }
        return text.split(whereSeparator: { !($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") }).contains { $0 == term }
    }

    private static func count(_ count: Int, _ one: String, _ many: String) -> String {
        "\(count) \(count == 1 ? one : many), highlighted"
    }

    private func sorted(_ entries: [BandBarEntry]) -> [BandBarEntry] {
        entries.sorted { a, b in
            switch sort {
            case .frequency: break
            case .name:
                let order = a.name.compare(b.name, options: [.caseInsensitive, .numeric])
                if order != .orderedSame { return order == .orderedAscending }
            case .tag:
                // Entries without tags last.
                let first = a.tags.first ?? "\u{10FFFF}", second = b.tags.first ?? "\u{10FFFF}"
                if first != second { return first < second }
            }
            return a.lowerHz == b.lowerHz ? a.upperHz < b.upperHz : a.lowerHz < b.lowerHz
        }
    }
}

/// The stretch the Band Plan window shows, on a logarithmic scale, so that
/// 10 kHz to 6 GHz fits and each band still has room.
struct BandPlanView: Equatable {
    static let limits = BandPlanEdit.limits.lowerBound * 1e6 ... BandPlanEdit.limits.upperBound * 1e6
    /// About 700 Hz at 14 MHz.
    static let narrowest = 2e-5

    private(set) var low: Double
    private(set) var high: Double

    init(_ range: ClosedRange<Double> = 3e6 ... 30e6) {
        low = range.lowerBound
        high = range.upperBound
        show(range)
    }

    var range: ClosedRange<Double> { low ... high }
    private var logLow: Double { log10(low) }
    private var logWidth: Double { log10(high / low) }

    /// 0 at the left edge, 1 at the right one.
    func fraction(of hertz: Double) -> Double { (log10(max(hertz, 1)) - logLow) / logWidth }
    func frequency(atFraction fraction: Double) -> Double { pow(10, logLow + fraction * logWidth) }

    private mutating func set(logLow: Double, width: Double) {
        let bottom = log10(Self.limits.lowerBound), top = log10(Self.limits.upperBound)
        let width = min(max(width, Self.narrowest), top - bottom)
        let start = min(max(logLow, bottom), top - width)
        low = pow(10, start)
        high = pow(10, start + width)
    }

    mutating func show(_ range: ClosedRange<Double>) {
        let lower = max(range.lowerBound, Self.limits.lowerBound), upper = min(range.upperBound, Self.limits.upperBound)
        guard lower < upper else { return }
        let width = log10(upper / lower)
        // Too narrow a wish is widened around its middle.
        set(logLow: log10(lower) - max(0, Self.narrowest - width) / 2, width: width)
    }

    /// Zooms by `factor` (above 1 zooms in), keeping what is at `fraction`.
    mutating func zoom(by factor: Double, at fraction: Double = 0.5) {
        guard factor > 0 else { return }
        let bottom = log10(Self.limits.lowerBound), top = log10(Self.limits.upperBound)
        let width = min(max(logWidth / factor, Self.narrowest), top - bottom)
        set(logLow: logLow + fraction * (logWidth - width), width: width)
    }

    /// Moves by a share of the width; positive shows higher frequencies.
    mutating func pan(by fraction: Double) { set(logLow: logLow + fraction * logWidth, width: logWidth) }

    /// Centers the view on `hertz` without zooming.
    mutating func center(on hertz: Double) { set(logLow: log10(max(hertz, 1)) - logWidth / 2, width: logWidth) }

    /// An entry with some room around it.
    static func range(around entry: BandBarEntry) -> ClosedRange<Double> {
        let middle = (entry.lowerHz + entry.upperHz) / 2
        let width: Double
        if entry.channelHertz != nil {
            width = max(entry.widthHz * 12, entry.number != nil ? 250e3 : 60e3)
        } else {
            width = entry.widthHz * 1.3
        }
        return max(middle - width / 2, limits.lowerBound) ... max(middle + width / 2, limits.lowerBound * 2)
    }

    /// Frequencies to mark, the most useful first: where labels collide, the
    /// later one gives way.
    var ticks: [Double] {
        if high / low > 4 {
            let steps: [Double] = high / low > 60 ? [1, 5, 2] : [1, 5, 2, 3, 7, 4, 6, 8, 1.5, 2.5, 9]
            let decades = Int(log10(low).rounded(.down)) ... Int(log10(high).rounded(.up))
            return steps.flatMap { step in decades.map { step * pow(10, Double($0)) } }.filter(range.contains)
        }
        let raw = (high - low) / 8, power = pow(10, log10(raw).rounded(.down))
        let step = [1, 2, 2.5, 5, 10].map { $0 * power }.first { $0 >= raw } ?? raw
        return (Int((low / step).rounded(.up)) ... max(Int((high / step).rounded(.down)), Int((low / step).rounded(.up))))
            .map { Double($0) * step }.filter(range.contains)
    }

    /// "10 kHz", "14.2 MHz" without needless zeros; MHz from 1 MHz up.
    static func label(_ hertz: Double) -> String {
        hertz < 1e6 ? BandBarDetails.megahertz(hertz * 1e3) + " kHz" : BandBarDetails.megahertz(hertz) + " MHz"
    }
}

/// A receiver's row in the window: what it can tune, and what it receives.
struct BandPlanReceiver: Equatable, Identifiable {
    var id: String
    var name: String
    /// Empty when its profile gives no limits.
    var ranges: [ClosedRange<Double>]
    /// The spans received now, one per tuner; empty when it is not open.
    var receiving: [ClosedRange<Double>] = []

    /// Where none of `receivers` can tune. Nothing, when there are none or
    /// one has no known limits.
    static func unreachable(by receivers: [BandPlanReceiver]) -> [ClosedRange<Double>] {
        guard !receivers.isEmpty, !receivers.contains(where: { $0.ranges.isEmpty }) else { return [] }
        var gaps: [ClosedRange<Double>] = []
        var edge = 0.0
        for range in receivers.flatMap(\.ranges).sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if range.lowerBound > edge { gaps.append(edge ... range.lowerBound) }
            edge = max(edge, range.upperBound)
        }
        if edge < BandPlanView.limits.upperBound { gaps.append(edge ... BandPlanView.limits.upperBound * 10) }
        return gaps
    }

    /// Where this one can't tune; nothing when its limits are not known.
    var gaps: [ClosedRange<Double>] { Self.unreachable(by: [self]) }

    /// Which receivers can't tune a stretch: "Out of range for SDRplay
    /// RSPduo.", "Partly out of range for ...", or nil when all of them can.
    static func outOfRangeText(_ stretch: ClosedRange<Double>, _ receivers: [BandPlanReceiver]) -> String? {
        var none: [String] = [], part: [String] = []
        for receiver in receivers {
            // A shared edge is not an overlap.
            let out = receiver.gaps.filter { $0.lowerBound < stretch.upperBound && $0.upperBound > stretch.lowerBound }
            guard !out.isEmpty else { continue }
            if out.contains(where: { $0.lowerBound <= stretch.lowerBound && $0.upperBound >= stretch.upperBound }) {
                none.append(receiver.name)
            } else {
                part.append(receiver.name)
            }
        }
        var texts: [String] = []
        if !none.isEmpty { texts.append("Out of range for \(none.joined(separator: " and ")).") }
        if !part.isEmpty { texts.append("Partly out of range for \(part.joined(separator: " and ")).") }
        return texts.isEmpty ? nil : texts.joined(separator: " ")
    }

    /// "1 kHz to 2000 MHz", "150 kHz to 240 MHz and 420 to 1900 MHz".
    var rangeText: String {
        ranges.map { BandPlanView.label($0.lowerBound) + " to " + BandPlanView.label($0.upperBound) }.joined(separator: " and ")
    }
}

/// The Add and Edit form's fields, as typed.
struct BandPlanDraft: Equatable {
    var kind: BandPlanEdit.Kind
    /// The entry being changed, or nil for a new one.
    var id: String?
    var name = ""
    var short = ""
    /// The lower limit, or a channel's frequency, MHz.
    var lower = ""
    /// The upper limit, MHz, or a channel's width, kHz.
    var upper = ""
    var use = "personal"
    var family = BandPlanTable.Family.fm
    var mode = ""
    var tags = ""
    var note = ""

    /// A new entry in the middle of the view.
    init(new kind: BandPlanEdit.Kind, view: BandPlanView) {
        self.kind = kind
        let middle = view.frequency(atFraction: 0.5)
        if kind == .channel {
            lower = Self.text(Self.rounded(middle) / 1e6)
            upper = "12.5"
        } else {
            let half = min((view.high - view.low) / 12, 2.5e6)
            lower = Self.text(Self.rounded(max(middle - half, BandPlanView.limits.lowerBound)) / 1e6)
            upper = Self.text(Self.rounded(middle + half) / 1e6)
        }
    }

    init(editing entry: BandBarEntry) {
        id = entry.id
        name = entry.name
        short = entry.short
        family = entry.family
        mode = entry.mode ?? ""
        tags = entry.tags.joined(separator: ", ")
        note = entry.note ?? ""
        if let hertz = entry.channelHertz {
            kind = .channel
            lower = Self.text(hertz / 1e6)
            upper = Self.text(entry.widthkHz ?? 0)
        } else {
            kind = entry.bandKind == nil ? .use : .band
            use = entry.bandKind ?? use
            lower = Self.text(entry.lowerHz / 1e6)
            upper = Self.text(entry.upperHz / 1e6)
        }
    }

    /// The entry to save. `knownTags` fixes the capitals of tags in use.
    func edit(knownTags: [String]) -> BandPlanEdit {
        func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
        func number(_ text: String) -> Double? { Double(trimmed(text).replacingOccurrences(of: ",", with: ".")) }
        var names: [String] = []
        for typed in tags.split(separator: ",").map({ trimmed(String($0)) }) where !typed.isEmpty {
            let name = knownTags.first { $0.caseInsensitiveCompare(typed) == .orderedSame } ?? typed
            if !names.contains(name) { names.append(name) }
        }
        var edit = BandPlanEdit(kind: kind, name: trimmed(name), short: trimmed(short), mode: mode.isEmpty ? nil : mode,
                                note: trimmed(note).isEmpty ? nil : trimmed(note), tags: names)
        if let id { edit.id = id }
        if kind == .channel {
            edit.megahertz = number(lower)
            // Unreadable is refused; 0 or empty means no width.
            edit.widthkHz = trimmed(upper).isEmpty ? 0 : number(upper) ?? -1
        } else {
            edit.lowerMHz = number(lower)
            edit.upperMHz = number(upper)
        }
        if kind == .band { edit.use = use } else { edit.family = family }
        return edit
    }

    static func text(_ value: Double) -> String {
        var text = String(format: "%.6f", value)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text
    }

    /// To 1 kHz below 30 MHz and 5 kHz above, as people quote frequencies.
    static func rounded(_ hertz: Double) -> Double {
        let step = hertz < 30e6 ? 1e3 : 5e3
        return (hertz / step).rounded() * step
    }
}

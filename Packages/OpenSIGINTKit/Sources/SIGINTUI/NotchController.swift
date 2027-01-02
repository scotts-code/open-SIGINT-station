// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import Observation
import SIGINTAudio
import SIGINTDisplay
import SIGINTMeasure
import SIGINTStation

/// How the notches the user placed are used. Kept with the Listen settings.
public struct PlacedNotchUse: Equatable, Codable, Sendable {
    public var isOn = true
    /// Also takes out the lines saved as made by the receiver itself.
    public var receiverLines = false
    /// Live decoders get the signal without the notched parts too.
    public var decoders = true
    /// Covers the notched parts on the spectrum and waterfall.
    public var hidden = false

    public init() {}
}

/// The notches the user placed, kept in each receiver's file: fixed radio
/// frequencies, wherever the receiver is tuned. For a recording they are
/// those of its receiver model, or of `notches.json` when the user has no
/// such receiver.
@MainActor
@Observable
public final class NotchController {
    /// What a right-click on a display is aimed at.
    enum Target: Equatable {
        case existing(PlacedNotch)
        /// A spike without a notch, Hz.
        case spike(Double)
        /// Nothing stands out: the frequency itself.
        case place(Double)
    }

    /// More would make the list unreadable.
    public static let mostNotches = 50
    /// The receiver's own lines are stored to about 100 Hz.
    static let receiverLineWidth = 200.0
    static let recordingKey = "recording"

    private(set) var byReceiver: [String: [PlacedNotch]]
    /// The one marked in the list and labeled on the displays.
    public var selected: PlacedNotch.ID?

    @ObservationIgnored weak var station: StationController?
    @ObservationIgnored private let url: URL?
    /// Where the receiver's own lines were last worked out, and the answer.
    @ObservationIgnored private var ownLines: (lines: ReceiverOwnLines, receiver: String, center: Double, rate: Double, bands: [NotchBand])?

    /// - Parameter directory: nil keeps everything in memory (tests).
    public init(directory: URL?) {
        url = directory?.appendingPathComponent("notches.json")
        byReceiver = url.map(Self.read) ?? [:]
    }

    private nonisolated static func read(_ url: URL) -> [String: [PlacedNotch]] {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([String: [PlacedNotch]].self, from: $0) } ?? [:]
    }

    func attach(_ station: StationController) {
        self.station = station
        // For playing back a recording before a receiver is opened.
        for model in Set(station.receivers.files.map(\.profileID)) { load(station.receivers.file(model: model)) }
    }

    private var key: String { station?.activeProfile?.id ?? Self.recordingKey }

    /// This receiver's, lowest frequency first.
    public var notches: [PlacedNotch] { byReceiver[key] ?? [] }

    private var use: PlacedNotchUse { station?.audio.placedNotches ?? PlacedNotchUse() }

    // MARK: Changes

    /// - Returns: the new notch, or the one already there; nil when the list is full.
    @discardableResult
    public func add(at frequency: Double, width: Double = PlacedNotch.defaultWidth) -> PlacedNotch? {
        if let old = notches.first(where: { $0.band.range.contains(frequency) }) {
            selected = old.id
            if !old.isOn { setOn(old.id, true) }
            switchOn()
            return old
        }
        guard frequency.isFinite, notches.count < Self.mostNotches else { return nil }
        let new = PlacedNotch(id: (notches.map(\.id).max() ?? 0) + 1, frequency: frequency, width: width)
        change { $0.append(new) }
        selected = new.id
        switchOn()
        station?.log(String(format: "Notch added at %.6f MHz, %.0f Hz wide", new.frequency / 1e6, new.width))
        return new
    }

    public func remove(_ id: PlacedNotch.ID) {
        guard let old = notches.first(where: { $0.id == id }) else { return }
        change { $0.removeAll { $0.id == id } }
        if selected == id { selected = nil }
        station?.log(String(format: "Notch at %.6f MHz removed", old.frequency / 1e6))
    }

    public func setOn(_ id: PlacedNotch.ID, _ on: Bool) { edit(id) { $0.isOn = on } }
    public func setWidth(_ id: PlacedNotch.ID, _ width: Double) { edit(id) { $0.width = width } }

    /// While an edge or the notch itself is dragged: kept on disk at the end.
    func drag(_ id: PlacedNotch.ID, frequency: Double? = nil, width: Double? = nil) {
        edit(id, save: false) {
            if let frequency { $0.frequency = frequency }
            if let width { $0.width = width }
        }
    }

    func dragEnded() { save() }

    private func switchOn() {
        if station?.audio.placedNotches.isOn == false { station?.audio.placedNotches.isOn = true }
    }

    private func edit(_ id: PlacedNotch.ID, save: Bool = true, _ body: (inout PlacedNotch) -> Void) {
        change(save: save) { (list: inout [PlacedNotch]) in
            guard let i = list.firstIndex(where: { $0.id == id }) else { return }
            body(&list[i])
        }
    }

    private func change(save: Bool = true, _ body: (inout [PlacedNotch]) -> Void) {
        var list = notches
        body(&list)
        list.sort { $0.frequency < $1.frequency }
        guard list != notches else { return }
        byReceiver[key] = list.isEmpty ? nil : list
        if save { self.save() }
        station?.updateSound()
    }

    /// Takes over what a receiver's file holds.
    func load(_ file: ReceiverFile?) {
        guard let file else { return }
        byReceiver[file.profileID] = file.notches.isEmpty ? nil : file.notches
        selected = nil
    }

    private func save() {
        let key = key
        if let file = station?.receivers.file(model: key) {
            station?.receivers.update(file.id) { $0.notches = byReceiver[key] ?? [] }
            return
        }
        // Only the changed entry: what older versions saved for the user's
        // receivers stays there as a backup.
        guard let url else { return }
        var kept = Self.read(url)
        kept[key] = byReceiver[key]
        guard let data = try? JSONEncoder().encode(kept) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    // MARK: In use

    /// What is taken out of the sound now: the notches that are on, and the
    /// receiver's own lines if wanted.
    public var bands: [NotchBand] {
        let use = use
        guard use.isOn else { return [] }
        let placed = notches.filter(\.isOn).map(\.band)
        guard use.receiverLines else { return placed }
        return placed + receiverBands.filter { (line: NotchBand) -> Bool in !placed.contains { $0.range.contains(line.frequency) } }
    }

    /// What live decoders leave out.
    public var decoderBands: [NotchBand] { use.decoders ? bands : [] }

    /// What the displays cover.
    public var hiddenBands: [NotchBand] { use.hidden ? bands : [] }

    /// The lines saved as made by this receiver that fall inside the capture
    /// as it is tuned now. A recording has none: they were saved for a
    /// receiver's own tuning.
    public var receiverBands: [NotchBand] {
        guard let station, station.receiver != nil, let receiver = station.activeProfile?.id,
              let center = station.captureCenter, station.captureRate > 0 else { return [] }
        let lines = station.interference.ownLines, rate = station.captureRate
        if let ownLines, ownLines.receiver == receiver, ownLines.center == center, ownLines.rate == rate, ownLines.lines == lines {
            return ownLines.bands
        }
        var found = lines.expected(receiver: receiver, tunedTo: center, sampleRate: rate)
        for pattern in lines.patterns[receiver] ?? [] {
            for line in pattern.lines(center: center, halfWidth: rate / 2) where !found.contains(where: { abs($0 - line.frequency) < 100 }) {
                found.append(line.frequency)
            }
        }
        let bands = found.sorted().map { (f: Double) -> NotchBand in NotchBand(frequency: f, width: Self.receiverLineWidth) }
        ownLines = (lines, receiver, center, rate, bands)
        return bands
    }

    /// Whether a notch touches what the Listen filter lets through.
    public func isHeard(_ notch: PlacedNotch) -> Bool {
        guard let demod = station?.audio.demod else { return false }
        let pass = demod.mode.passband(bandwidth: demod.bandwidth)
        return notch.band.range.overlaps((demod.vfoFrequency + pass.low) ... (demod.vfoFrequency + pass.high))
    }

    // MARK: Pointing

    /// What is at `frequency`, within `reach` Hz: the notch it is inside of,
    /// else the strongest spike without one, else a notch close by.
    func target(at frequency: Double, reach: Double, fromZoom: Bool) -> Target {
        if let inside = notches.first(where: { $0.band.range.contains(frequency) }) { return .existing(inside) }
        if let peak = peak(near: frequency, reach: reach, fromZoom: fromZoom), !notches.contains(where: { $0.band.range.contains(peak) }) {
            return .spike(peak)
        }
        let near = notches.min { abs($0.frequency - frequency) < abs($1.frequency - frequency) }
        if let near, abs(near.frequency - frequency) <= reach { return .existing(near) }
        return .place(frequency)
    }

    /// The width to start with: two bins where the display is coarse, so
    /// that the spike is inside it.
    func startingWidth(fromZoom: Bool) -> Double {
        guard let station, !fromZoom || station.listenZoom.feed.latest == nil else { return PlacedNotch.defaultWidth }
        return max(PlacedNotch.defaultWidth, (2 * station.shownBinWidth).rounded())
    }

    /// Notches the strongest spike in the Listen filter that has none yet.
    /// Returns false when nothing stands out there.
    @discardableResult
    public func addStrongestInFilter() -> Bool {
        guard let station else { return false }
        let demod = station.audio.demod
        let pass = demod.mode.passband(bandwidth: demod.bandwidth)
        let middle = demod.vfoFrequency + (pass.low + pass.high) / 2
        guard let peak = peak(near: middle, reach: (pass.high - pass.low) / 2, fromZoom: true) else { return false }
        return add(at: peak, width: startingWidth(fromZoom: true)) != nil
    }

    /// The strongest spike near a frequency, outside the notches in place.
    private func peak(near frequency: Double, reach: Double, fromZoom: Bool) -> Double? {
        guard let station else { return nil }
        var levels: [Float], span: ClosedRange<Double>
        if fromZoom, let row = station.listenZoom.feed.latest {
            levels = row.powerDB
            span = (row.centerFrequency - row.span / 2) ... (row.centerFrequency + row.span / 2)
        } else {
            (levels, span) = station.finestSpectrum(covering: (frequency - reach) ... (frequency + reach))
        }
        return Self.strongestFree(in: levels, span: span, near: frequency, reach: reach, taken: notches.map(\.band))
    }

    nonisolated static func strongestFree(in spectrum: [Float], span: ClosedRange<Double>, near frequency: Double, reach: Double,
                                          taken: [NotchBand]) -> Double? {
        guard spectrum.count > 2, span.upperBound > span.lowerBound else { return nil }
        let bin = (span.upperBound - span.lowerBound) / Double(spectrum.count)
        let finite = spectrum.filter(\.isFinite).sorted()
        guard !finite.isEmpty else { return nil }
        let noise = finite[finite.count / 2]
        var levels = spectrum
        for band in taken {
            // The spike's skirts reach a few bins past a narrow notch.
            let low = ((band.range.lowerBound - span.lowerBound) / bin).rounded(.down) - 2
            let high = ((band.range.upperBound - span.lowerBound) / bin).rounded(.up) + 2
            guard high >= 0, low < Double(levels.count) else { continue }
            for i in Int(max(low, 0)) ... Int(min(high, Double(levels.count - 1))) { levels[i] = noise }
        }
        return PeakSnap.nearest(in: levels, span: span, near: frequency, tolerance: reach)
    }
}
#endif

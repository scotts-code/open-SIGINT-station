// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore
import SIGINTDisplay

/// Modifier keys that change what the pointer does on the display.
/// Control is left alone: on a Mac, Control-click is a right-click.
public struct PointerModifiers: OptionSet, Sendable, Hashable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let shift = PointerModifiers(rawValue: 1)
    public static let option = PointerModifiers(rawValue: 2)
    public static let command = PointerModifiers(rawValue: 4)
}

/// A marker line under the pointer.
public enum MarkerGrab: Equatable, Sendable {
    case marker(UUID)
    case locked(UUID)
}

/// The sets of pointer commands. Each modifier selects one set, so commands
/// of one kind stay together:
/// - plain: navigate and listen
/// - ⇧ Shift: analysis
/// - ⌥ Option: measurement
/// - ⌘ Command: the view
/// Right-click (or Control-click) opens the context menu in every set.
public enum PointerSet: String, CaseIterable, Sendable {
    case navigate, analyze, measure, view

    /// ⌘ wins over ⌥, which wins over ⇧, when several are held.
    public init(_ modifiers: PointerModifiers) {
        if modifiers.contains(.command) {
            self = .view
        } else if modifiers.contains(.option) {
            self = .measure
        } else if modifiers.contains(.shift) {
            self = .analyze
        } else {
            self = .navigate
        }
    }

    public var name: String {
        switch self {
        case .navigate: return "Navigate"
        case .analyze: return "⇧ Analyze"
        case .measure: return "⌥ Measure"
        case .view: return "⌘ View"
        }
    }

    /// Short words for the badge shown on the display while the set's key
    /// is held, or nil for the plain set.
    public var badge: (title: String, hint: String)? {
        switch self {
        case .navigate: return nil
        case .analyze: return ("⇧ ANALYZE", "drag on the waterfall for a time × frequency box, on the spectrum for a band")
        case .measure: return ("⌥ MEASURE", "click to add a marker, drag a marker line to move it")
        case .view: return ("⌘ VIEW", "scroll or pinch to zoom, drag to pan")
        }
    }

    /// One line for the status bar while the set is active.
    public var legend: String {
        switch self {
        case .navigate:
            return "Click: listen · Drag or scroll sideways: move the zoomed view, slide the tuner past its edge · Double-click spectrum: tune · Right-click: menu"
        case .analyze:
            return "⇧ Drag on waterfall: time × frequency box (sets the band) · on spectrum: band only · at a band edge: move it"
        case .measure:
            return "⌥ Click: add a marker (A, B, C…) on a nearby peak · drag a marker line to move it · readout compares the last two"
        case .view:
            return "⌘ Scroll or pinch: zoom at pointer · ⌘ Drag: pan · ⌘[ back · ⌘0 full span"
        }
    }
}

/// The receiver's tuning when a marker was placed.
public struct MarkerTuning: Equatable, Codable, Sendable {
    /// The receiver's center frequency, hertz.
    public var centerHz: Double
    public var sampleRateHz: Double
    /// How far off the marker may be from the line it is on, hertz.
    public var resolutionHz: Double

    public init(centerHz: Double, sampleRateHz: Double, resolutionHz: Double) {
        self.centerHz = centerHz
        self.sampleRateHz = sampleRateHz
        self.resolutionHz = resolutionHz
    }
}

/// A measurement marker: a vertical line at a frequency, with a name ("A",
/// "B", or one the user gives it). When placed on the waterfall it also
/// carries the time of that line; on the spectrum, the level there.
/// A locked marker can't be moved, changed or cleared. Any marker can be
/// used in a frequency field in the app.
public struct MeasureMarker: Identifiable, Equatable, Codable, Sendable {
    public var id: UUID
    public var name: String
    public var frequency: Double
    /// Seconds from the start of the stream, for markers on the waterfall.
    public var time: Double?
    /// Spectrum level in dBFS, for markers on the spectrum.
    public var levelDB: Float?
    /// Kept when the markers are cleared.
    public var locked: Bool
    /// Where the receiver was tuned for what the marker is on. Two marks of
    /// one line from different tunings tell where it is made (SignalCheck).
    public var tuning: MarkerTuning?

    public init(id: UUID = UUID(), name: String = "", frequency: Double, time: Double? = nil,
                levelDB: Float? = nil, locked: Bool = false, tuning: MarkerTuning? = nil) {
        self.id = id
        self.name = name
        self.frequency = frequency
        self.time = time
        self.levelDB = levelDB
        self.locked = locked
        self.tuning = tuning
    }

    /// "A 7.074 000 MHz", for menus.
    public var title: String {
        name + "  " + FrequencyFormatting.string(hertz: frequency, decimals: 3)
    }
}

extension StationController {
    public var pointerSet: PointerSet { PointerSet(heldModifiers) }

    // MARK: Markers

    /// Places a new marker, named with the next free letter. Markers are
    /// kept until cleared; the readout compares the newest with the one
    /// before it (or with the reference marker, when one is chosen).
    @discardableResult
    public func placeMarker(_ marker: MeasureMarker) -> MeasureMarker {
        undoable("Add Marker") {
            var marker = marker
            if marker.name.trimmingCharacters(in: .whitespaces).isEmpty { marker.name = nextMarkerName() }
            markers.append(marker)
            activeMarkerID = marker.id
            if markers.count >= 2, let readout = markerReadout {
                log("Markers: " + readout)
            }
            return marker
        }
    }

    /// A marker on the waterfall at `frequency`, `fraction` of the way down
    /// from the newest line.
    @discardableResult
    public func placeWaterfallMarker(frequency: Double, fraction: Double) -> MeasureMarker {
        placeMarker(MeasureMarker(frequency: frequency, time: lineTime(atFraction: fraction), tuning: markerTuning(atFraction: fraction)))
    }

    /// A marker on the spectrum at `frequency`, with the level there.
    @discardableResult
    public func placeSpectrumMarker(frequency: Double) -> MeasureMarker {
        placeMarker(MeasureMarker(frequency: frequency, levelDB: spectrumLevel(at: frequency), tuning: markerTuning()))
    }

    /// The first letter A to Z no marker uses, then M27, M28 and so on.
    func nextMarkerName() -> String {
        let used = Set(markers.map(\.name))
        for scalar in UnicodeScalar("A").value ... UnicodeScalar("Z").value {
            let name = String(Character(UnicodeScalar(scalar)!))
            if !used.contains(name) { return name }
        }
        var number = 27
        while used.contains("M\(number)") { number += 1 }
        return "M\(number)"
    }

    public func marker(id: UUID) -> MeasureMarker? { markers.first { $0.id == id } }

    /// What a drag on the display at `x`, of `width` points, takes hold of:
    /// the nearest marker line within 6 points that can move, or else a
    /// locked one.
    public func markerGrab(atX x: Double, width: Double) -> MarkerGrab? {
        guard width > 0 else { return nil }
        let near = markers
            .map { (marker: $0, distance: abs(viewport.fraction(of: $0.frequency) * width - x)) }
            .filter { $0.distance < 6 }
            .sorted { $0.distance < $1.distance }
        if let free = near.first(where: { !$0.marker.locked }) { return .marker(free.marker.id) }
        return near.first.map { .locked($0.marker.id) }
    }

    /// Moves a marker (dragging its line). On the waterfall the time
    /// follows the pointer's line; on the spectrum the level does. A locked
    /// marker stays.
    public func moveMarker(id: UUID, to frequency: Double, waterfallFraction: Double? = nil) {
        undoable("Move Marker", key: "move \(id)") {
            guard let index = markers.firstIndex(where: { $0.id == id }), !markers[index].locked else { return }
            var marker = markers[index]
            marker.frequency = frequency
            if let fraction = waterfallFraction {
                marker.time = lineTime(atFraction: fraction)
                marker.tuning = markerTuning(atFraction: fraction)
                marker.levelDB = nil
            } else if marker.levelDB != nil || marker.time == nil {
                marker.levelDB = spectrumLevel(at: frequency)
                marker.tuning = markerTuning()
            }
            markers[index] = marker
            activeMarkerID = id
        }
    }

    /// Gives a marker a new name; an empty name is ignored.
    public func renameMarker(id: UUID, to name: String) {
        undoable("Rename Marker") {
            let trimmed = name.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, let index = markers.firstIndex(where: { $0.id == id }), !markers[index].locked else { return }
            markers[index].name = trimmed
        }
    }

    /// Sets a marker's frequency exactly (typed in the marker list).
    public func setMarkerFrequency(id: UUID, to frequency: Double) {
        undoable("Change Marker Frequency") {
            guard let index = markers.firstIndex(where: { $0.id == id }), !markers[index].locked else { return }
            markers[index].frequency = frequency
            markers[index].levelDB = nil
            markers[index].time = nil
            markers[index].tuning = nil
        }
    }

    /// Locks a marker, so it can't be moved, changed or cleared, or unlocks it.
    public func setMarkerLocked(id: UUID, _ locked: Bool) {
        undoable(locked ? "Lock Marker" : "Unlock Marker") {
            guard let index = markers.firstIndex(where: { $0.id == id }) else { return }
            markers[index].locked = locked
        }
    }

    public func removeMarker(id: UUID) {
        undoable("Delete Marker") {
            guard marker(id: id)?.locked != true else { return }
            markers.removeAll { $0.id == id }
            if referenceMarkerID == id { referenceMarkerID = nil }
            if activeMarkerID == id { activeMarkerID = nil }
            pruneMeasurementBars()
        }
    }

    /// Clears every marker that is not locked, those being measured too.
    /// Locked markers stay until unlocked.
    public func clearMarkers() {
        clearMarkers(keeping: Set(markers.filter(\.locked).map(\.id)))
    }

    /// Clears the markers that are not being used: the readout's two, those
    /// with a kept measurement bar, and locked ones stay.
    public func clearOtherMarkers() {
        clearMarkers(keeping: Set(markers.map(\.id)).subtracting(otherMarkerIDs))
    }

    /// Whether `clearOtherMarkers` has anything to clear.
    public var hasOtherMarkers: Bool { !otherMarkerIDs.isEmpty }

    private var otherMarkerIDs: Set<UUID> {
        var used = Set(markers.filter(\.locked).map(\.id))
        if let pair = markerPair { used.formUnion([pair.reference.id, pair.other.id]) }
        for bar in measurementBars { used.formUnion([bar.fromID, bar.toID]) }
        return Set(markers.map(\.id)).subtracting(used)
    }

    private func clearMarkers(keeping kept: Set<UUID>) {
        undoable("Clear Markers", isMarkerClear: true) {
            guard markers.contains(where: { !kept.contains($0.id) }) else { return }
            markers.removeAll { !kept.contains($0.id) }
            if let id = referenceMarkerID, marker(id: id) == nil { referenceMarkerID = nil }
            if let id = activeMarkerID, marker(id: id) == nil { activeMarkerID = nil }
            pruneMeasurementBars()
        }
    }

    public var canRestoreMarkers: Bool { displayUndo.done.contains(where: \.isMarkerClear) }

    /// Brings back what the last clear took away, also when other things
    /// were changed since. Markers still there, and ones added since, stay
    /// as they are now.
    public func restoreClearedMarkers() {
        guard let clear = displayUndo.done.last(where: \.isMarkerClear) else { return }
        undoDisplayEdit(clear)
        // Not from the Edit menu, so that must not offer it again.
        displayUndo.undone.removeAll { $0 === clear }
        displayUndoHooks?.forget(clear)
    }

    /// Measures the readout from this marker (nil: the one placed before
    /// the newest).
    public func setReferenceMarker(_ id: UUID?) {
        referenceMarkerID = id
    }

    /// Makes a marker the one the readout measures to.
    public func selectMarker(_ id: UUID) {
        guard marker(id: id) != nil else { return }
        activeMarkerID = id
    }

    /// The two markers the readout compares: the reference (chosen, or the
    /// one before the newest) and the newest or last moved.
    public var markerPair: (reference: MeasureMarker, other: MeasureMarker)? {
        guard markers.count >= 2 else { return nil }
        let active = activeMarkerID.flatMap(marker(id:)) ?? markers[markers.count - 1]
        if let chosen = referenceMarkerID.flatMap(marker(id:)), chosen.id != active.id {
            return (chosen, active)
        }
        // The marker placed just before the active one, or after it when it
        // is the first.
        guard let index = markers.firstIndex(where: { $0.id == active.id }) else { return nil }
        let reference = index > 0 ? markers[index - 1] : markers[index + 1]
        return (reference, active)
    }

    /// The band between the readout's two markers, lower edge first.
    public var markerRange: ClosedRange<Double>? {
        guard let pair = markerPair else { return nil }
        let low = min(pair.reference.frequency, pair.other.frequency)
        let high = max(pair.reference.frequency, pair.other.frequency)
        return high > low ? low ... high : nil
    }

    /// From the lowest marker to the highest.
    public var markerSpan: ClosedRange<Double>? {
        guard let low = markers.map(\.frequency).min(), let high = markers.map(\.frequency).max(), high > low
        else { return nil }
        return low ... high
    }

    /// "B−A Δf +1.600 kHz · Δt 0.832 s", or for two spectrum markers
    /// "B−A Δf +1.600 kHz · Δpk +12.3 dB" (or "· B: no signal"), for the
    /// readout's two markers.
    public var markerReadout: String? {
        guard let (a, b) = markerPair else { return nil }
        guard a.time == nil, b.time == nil, let measurement = measurement(from: a.id, to: b.id) else { return readout(a, b, level: nil) }
        // The same reading as the measurement bar and the marker list.
        let level: String
        let missing = measurement.notReceived
        if let only = missing.first {
            return readout(a, b, level: (missing.count == 1 ? only.name + ": " : "") + "not received")
        }
        switch (measurement.fromSignal, measurement.toSignal) {
        case (nil, nil): level = "no signal"
        case (nil, _): level = a.name + ": no signal"
        case (_, nil): level = b.name + ": no signal"
        default: level = Self.peakDifference(measurement.deltaPeakDB ?? 0)
        }
        return readout(a, b, level: level)
    }

    /// Each form `markerReadout` can take for these two markers, to leave
    /// room for the widest, so the chip keeps its size as signals come and go.
    public var markerReadoutForms: [String] {
        guard let (a, b) = markerPair else { return [] }
        guard a.time == nil, b.time == nil else { return [readout(a, b, level: nil)] }
        let levels = [Self.peakDifference(0)] + [a, b].flatMap { [$0.name + ": no signal", $0.name + ": not received"] }
        return levels.map { readout(a, b, level: $0) }
    }

    private static func peakDifference(_ decibels: Double) -> String {
        "Δpk " + MarkerMeasurement.steady(decibels, signed: true) + " dB"
    }

    private func readout(_ a: MeasureMarker, _ b: MeasureMarker, level: String?) -> String {
        // Signed, as on the measurement bar and in the list.
        let delta = b.frequency - a.frequency
        var parts = ["Δf " + (delta < 0 ? "−" : "+") + FrequencyFormatting.string(hertz: abs(delta), decimals: 3)]
        if let t0 = a.time, let t1 = b.time {
            let dt = abs(t1 - t0)
            parts.append(dt < 1 ? String(format: "Δt %.1f ms", dt * 1_000) : String(format: "Δt %.3f s", dt))
        }
        if let level { parts.append(level) }
        return b.name + "−" + a.name + " " + parts.joined(separator: " · ")
    }

    // MARK: Using markers elsewhere

    /// Sets the analysis band to the readout's two markers.
    public func setAnalysisBandFromMarkers() {
        guard let range = markerRange else { return }
        undoable("Analysis Band") { analysisBand.mode = .manual(lower: range.lowerBound, upper: range.upperBound) }
    }

    /// Adds the band between the readout's two markers as a background zone.
    public func addMarkersAsBackgroundZone() {
        guard let range = markerRange else { return }
        addBackgroundZone(range)
    }

    /// Zooms the display to the band between the readout's two markers,
    /// with a little margin.
    public func zoomToMarkers() {
        guard let range = markerRange else { return }
        let margin = (range.upperBound - range.lowerBound) * 0.1
        zoom(to: (range.lowerBound - margin) ... (range.upperBound + margin))
    }

    /// Selects the lines on screen between the readout's two markers, as if
    /// ⇧-dragged, ready to save, inspect or decode. Keeps the time span of
    /// a selection already made.
    public func selectBetweenMarkers() {
        guard let range = markerRange else { return }
        if let current = selection {
            selectRegion(fromLine: current.lines.lowerBound, toLine: current.lines.upperBound,
                         frequencies: range.lowerBound, range.upperBound)
        } else if let newest = lineNumber(atFraction: 0), let oldest = lineNumber(atFraction: 1) {
            selectRegion(fromLine: oldest, toLine: newest, frequencies: range.lowerBound, range.upperBound)
        }
    }

    /// Time of the waterfall line `fraction` of the way down (0 is the
    /// newest line at the top), in seconds from the start of the stream.
    public func lineTime(atFraction fraction: Double) -> Double? {
        guard let row = waterfallLine(atFraction: fraction) else { return nil }
        return Double(row.sampleIndex) / row.sampleRate
    }

    /// The line drawn there, also with a longer time on screen or while the
    /// view is held back.
    private func waterfallLine(atFraction fraction: Double) -> HistoryLine? {
        guard let number = lineNumber(atFraction: fraction), let row = displayHistory.line(number: number),
              row.sampleRate > 0 else { return nil }
        return row
    }

    /// The receiver's tuning for a marker placed now: that of the waterfall
    /// line `fraction` of the way down, which may be from before a retune,
    /// or of the spectrum.
    func markerTuning(atFraction fraction: Double? = nil) -> MarkerTuning? {
        let row = fraction.map { waterfallLine(atFraction: $0) } ?? nil
        guard let center = fraction == nil ? captureCenter : row?.centerFrequency else { return nil }
        let rate = row?.sampleRate ?? captureRate
        let bins = row?.levels.count ?? spectrum.count
        guard rate > 0, bins > 0 else { return nil }
        return MarkerTuning(centerHz: center, sampleRateHz: rate, resolutionHz: rate / Double(bins))
    }

    /// The averaged spectrum's level at `frequency`, if it is on screen.
    public func spectrumLevel(at frequency: Double) -> Float? {
        guard !self.spectrum.isEmpty else { return nil }
        let (spectrum, span) = finestSpectrum(covering: frequency ... frequency)
        let fraction = (frequency - span.lowerBound) / (span.upperBound - span.lowerBound)
        guard fraction >= 0, fraction <= 1 else { return nil }
        let index = min(Int(fraction * Double(spectrum.count)), spectrum.count - 1)
        return spectrum[index]
    }

    // MARK: Context menu actions

    /// Starts listening at `frequency` (turning audio on if needed).
    public func listen(at frequency: Double) {
        if !audio.enabled { setAudioEnabled(true) }
        setVFO(frequency)
    }

    /// Zooms in four times, centered on `frequency`.
    public func zoomIn(at frequency: Double) {
        let width = viewport.visibleWidth / 4
        zoom(to: (frequency - width / 2) ... (frequency + width / 2))
    }

    /// Text copied by "Copy Frequency", such as "7.074500 MHz".
    public static func copyText(frequency: Double) -> String {
        String(format: "%.6f MHz", frequency / 1e6)
    }
}

// MARK: The foot of the spectrum

extension StationController {
    /// Height the marker chip takes above the frequency labels.
    public var markerChipRow: CGFloat { markers.isEmpty ? 0 : 26 }

    /// Height taken above the frequency labels by the marker chip and, over
    /// it, the "receiver center" caption. Comb marks start above this, since
    /// they come and go and the others shouldn't move with them.
    public var spectrumFootHeight: CGFloat {
        let caption: CGFloat = receiverCenterZone.map { $0.overlaps(viewport.visible) } == true ? 16 : 0
        return markerChipRow + caption
    }
}

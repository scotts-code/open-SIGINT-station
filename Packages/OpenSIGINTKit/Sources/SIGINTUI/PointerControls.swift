// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import SIGINTCore

/// Modifier keys that change what the pointer does on the display.
/// Control is left alone: on a Mac, Control-click is a right-click.
public struct PointerModifiers: OptionSet, Sendable, Hashable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let shift = PointerModifiers(rawValue: 1)
    public static let option = PointerModifiers(rawValue: 2)
    public static let command = PointerModifiers(rawValue: 4)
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
        case .measure: return ("⌥ MEASURE", "click to place marker A, then B")
        case .view: return ("⌘ VIEW", "scroll or pinch to zoom, drag to pan")
        }
    }

    /// One line for the status bar while the set is active.
    public var legend: String {
        switch self {
        case .navigate:
            return "Click: listen · Drag or scroll sideways: slide tuner · Double-click spectrum: tune · Right-click: menu"
        case .analyze:
            return "⇧ Drag on waterfall: time × frequency box (sets the band) · on spectrum: band only · at a band edge: move it"
        case .measure:
            return "⌥ Click: place marker A, then B (Δf, Δt) · a third click starts again"
        case .view:
            return "⌘ Scroll or pinch: zoom at pointer · ⌘ Drag: pan · ⌘[ back · ⌘0 full span"
        }
    }
}

/// A measurement marker: a frequency and, when placed on the waterfall, the
/// time of that line; when placed on the spectrum, the level there.
public struct MeasureMarker: Equatable, Sendable {
    public var frequency: Double
    /// Seconds from the start of the stream, for markers on the waterfall.
    public var time: Double?
    /// Spectrum level in dBFS, for markers on the spectrum.
    public var levelDB: Float?

    public init(frequency: Double, time: Double? = nil, levelDB: Float? = nil) {
        self.frequency = frequency
        self.time = time
        self.levelDB = levelDB
    }
}

extension StationController {
    public var pointerSet: PointerSet { PointerSet(heldModifiers) }

    // MARK: Markers

    /// Places a marker: the first is A, the second B; a third starts again.
    public func placeMarker(_ marker: MeasureMarker) {
        if markers.count >= 2 { markers = [] }
        markers.append(marker)
        if markers.count == 2, let readout = markerReadout {
            log("Markers: " + readout)
        }
    }

    /// A marker on the waterfall at `frequency`, `fraction` of the way down
    /// from the newest line.
    public func placeWaterfallMarker(frequency: Double, fraction: Double) {
        placeMarker(MeasureMarker(frequency: frequency, time: lineTime(atFraction: fraction)))
    }

    /// A marker on the spectrum at `frequency`, with the level there.
    public func placeSpectrumMarker(frequency: Double) {
        placeMarker(MeasureMarker(frequency: frequency, levelDB: spectrumLevel(at: frequency)))
    }

    public func clearMarkers() { markers = [] }

    /// "Δf 1.600 kHz · Δt 0.832 s · ΔdB 12.3", for the two markers.
    public var markerReadout: String? {
        guard markers.count == 2 else { return nil }
        let a = markers[0]
        let b = markers[1]
        var parts = ["Δf " + FrequencyFormatting.string(hertz: abs(b.frequency - a.frequency), decimals: 3)]
        if let t0 = a.time, let t1 = b.time {
            let dt = abs(t1 - t0)
            parts.append(dt < 1 ? String(format: "Δt %.1f ms", dt * 1_000) : String(format: "Δt %.3f s", dt))
        }
        if let l0 = a.levelDB, let l1 = b.levelDB {
            parts.append(String(format: "ΔdB %.1f", Double(l1 - l0)))
        }
        return parts.joined(separator: " · ")
    }

    /// Time of the waterfall line `fraction` of the way down (0 is the
    /// newest line at the top), in seconds from the start of the stream.
    public func lineTime(atFraction fraction: Double) -> Double? {
        let age = Int((min(max(fraction, 0), 1) * Double(history.capacity)).rounded(.down))
        guard let row = history.row(age: min(age, history.capacity - 1)), row.sampleRate > 0 else { return nil }
        return Double(row.sampleIndex) / row.sampleRate
    }

    /// The averaged spectrum's level at `frequency`, if it is on screen.
    public func spectrumLevel(at frequency: Double) -> Float? {
        guard !spectrum.isEmpty else { return nil }
        let span = viewport.span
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

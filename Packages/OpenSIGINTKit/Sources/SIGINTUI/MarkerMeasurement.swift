// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore
import SIGINTDisplay

/// A kept measurement bar between two markers: drawn across the spectrum
/// with the gap between them (Δf, and Δt for waterfall markers) and each
/// signal's peak and average level. It follows its markers when they move
/// and goes when either is removed.
public struct MeasurementBar: Identifiable, Equatable, Codable, Sendable {
    public var id: UUID
    public var fromID: UUID
    public var toID: UUID

    public init(id: UUID = UUID(), fromID: UUID, toID: UUID) {
        self.id = id
        self.fromID = fromID
        self.toID = toID
    }
}

/// A delta measurement between two markers, read off the last second of the
/// spectrum about twice a second (MarkerReading).
public struct MarkerMeasurement: Equatable, Sendable {
    public var from: MeasureMarker
    public var to: MeasureMarker
    /// The signal at each marker (its peak, average and band), or nil when
    /// nothing there stands over the noise.
    public var fromSignal: SpectrumLevels?
    public var toSignal: SpectrumLevels?
    /// The band between the two markers.
    public var between: SpectrumLevels?
    /// Both markers stand in one signal: each has the levels of the part
    /// around it, not the whole signal's.
    public var sameSignal = false
    /// What the receiver covers, when a marker lies outside it: there is
    /// nothing to read there, and the band between was received only in part.
    public var received: ClosedRange<Double>?
    /// "dBm" when the levels were calibrated through the chain, else "dBFS".
    public var unit: String
    /// dB added to each dBFS level to make it `unit` (0 for dBFS).
    public var fromOffsetDB: Double
    public var toOffsetDB: Double
    public var betweenOffsetDB: Double

    /// The markers outside what the receiver covers.
    public var notReceived: [MeasureMarker] {
        guard let received else { return [] }
        return [from, to].filter { !received.contains($0.frequency) }
    }

    /// Signed, `to` minus `from`, in Hz.
    public var deltaHz: Double { to.frequency - from.frequency }
    /// Seconds between the two markers' waterfall lines, when both have one.
    public var deltaTime: Double? {
        guard let t0 = from.time, let t1 = to.time else { return nil }
        return t1 - t0
    }

    public var fromPeak: Double? { fromSignal.map { $0.peakDB + fromOffsetDB } }
    public var toPeak: Double? { toSignal.map { $0.peakDB + toOffsetDB } }
    public var fromAverage: Double? { fromSignal.map { $0.averageDB + fromOffsetDB } }
    public var toAverage: Double? { toSignal.map { $0.averageDB + toOffsetDB } }
    public var deltaPeakDB: Double? {
        guard let a = fromPeak, let b = toPeak else { return nil }
        return b - a
    }
    public var deltaAverageDB: Double? {
        guard let a = fromAverage, let b = toAverage else { return nil }
        return b - a
    }

    /// "B−A"
    public var title: String { to.name + "−" + from.name }

    /// The bar's main label: "B−A Δf +12.500 kHz · Δpk −6.2 dB · Δavg −4.1 dB".
    public var headline: String {
        var parts = ["Δf " + (deltaHz < 0 ? "−" : "+") + FrequencyFormatting.string(hertz: abs(deltaHz), decimals: 3)]
        if let dt = deltaTime {
            parts.append(abs(dt) < 1 ? String(format: "Δt %.1f ms", abs(dt) * 1_000) : String(format: "Δt %.3f s", abs(dt)))
        }
        if let d = deltaPeakDB { parts.append("Δpk " + Self.signed(d) + " dB") }
        if let d = deltaAverageDB { parts.append("Δavg " + Self.signed(d) + " dB") }
        return title + "  " + parts.joined(separator: " · ")
    }

    /// `headline` for the bar on the display, with numbers of a fixed width,
    /// so the text holds still while the levels change. Without a signal at
    /// a marker it says so instead of the levels.
    public var barHeadline: String { barHeadline(levels: missingSignalNote ?? Self.deltas(deltaPeakDB ?? 0, deltaAverageDB ?? 0)) }

    /// `barHeadline` with levels in it, whether or not there are any now: its
    /// width places the text, so the start doesn't move when a signal comes
    /// or goes.
    public var barHeadlineWithLevels: String { barHeadline(levels: Self.deltas(0, 0)) }

    private func barHeadline(levels: String) -> String {
        var parts = ["Δf " + (deltaHz < 0 ? "−" : "+") + FrequencyFormatting.string(hertz: abs(deltaHz), decimals: 3)]
        if let dt = deltaTime {
            parts.append(abs(dt) < 1 ? String(format: "Δt %.1f ms", abs(dt) * 1_000) : String(format: "Δt %.3f s", abs(dt)))
        }
        parts.append(levels)
        return title + "  " + parts.joined(separator: " · ")
    }

    private static func deltas(_ peak: Double, _ average: Double) -> String {
        "Δpk " + steady(peak, signed: true) + " dB · Δavg " + steady(average, signed: true) + " dB"
    }

    /// "no signal at A or C" when nothing at a marker stands over the noise,
    /// nil when both have a signal.
    public var missingSignalNote: String? {
        let missing = [(from, fromSignal), (to, toSignal)].filter { $0.1 == nil }.map { $0.0.name }
        return missing.isEmpty ? nil : "no signal at " + missing.joined(separator: " or ")
    }

    /// One marker's levels under its end of the bar, "B pk −69.9 avg −71.2",
    /// as steady as `barHeadline`, or "B: no signal". For a marker
    /// `offScreen` it says so, and where it is.
    public func barLevels(for marker: MeasureMarker, offScreen: Bool = false) -> String {
        let isFrom = marker.id == from.id
        var levels = "no signal"
        if let peak = isFrom ? fromPeak : toPeak, let average = isFrom ? fromAverage : toAverage {
            levels = "pk " + Self.steady(peak, signed: false) + " avg " + Self.steady(average, signed: false)
        }
        if offScreen {
            return marker.name + " is off screen at " + FrequencyFormatting.string(hertz: marker.frequency, decimals: 3) + ", " + levels
        }
        return marker.name + (levels == "no signal" ? ": " : " ") + levels
    }

    /// A level padded with spaces as wide as a digit to 5 characters, as in
    /// "−69.9": a level past 100 dB takes one more.
    static func steady(_ value: Double, signed: Bool) -> String {
        let sign = value < 0 ? "−" : (signed ? "+" : "")
        let text = sign + String(format: "%.1f", abs(value))
        return String(repeating: "\u{2007}", count: max(5 - text.count, 0)) + text
    }

    /// One marker's levels: "A pk −42.1 · avg −55.3 dBFS over 2.4 kHz",
    /// or "A no signal over the noise".
    public func detail(for marker: MeasureMarker) -> String {
        if let received, !received.contains(marker.frequency) {
            return marker.name + "  not received: outside " + StationController.rangeText(received)
        }
        let isFrom = marker.id == from.id
        guard let signal = isFrom ? fromSignal : toSignal else { return marker.name + "  no signal over the noise" }
        let offset = isFrom ? fromOffsetDB : toOffsetDB
        return marker.name + "  " + String(format: "pk %.1f · avg %.1f ", signal.peakDB + offset, signal.averageDB + offset)
            + unit + (sameSignal ? " in the " : " over ") + FrequencyFormatting.string(hertz: signal.widthHz, decimals: 1)
            + (sameSignal ? " around it" : "")
    }

    /// The band between the markers: "Band A–B −38.2 dBFS total · avg
    /// −71.0 dBFS", or that it can't be measured.
    public var betweenDetail: String? {
        let missing = notReceived.map(\.name)
        if !missing.isEmpty {
            return "Band " + from.name + "–" + to.name + "  can't be measured: " + missing.joined(separator: " and ")
                + (missing.count == 1 ? " is" : " are") + " not received"
        }
        guard let between else { return nil }
        return "Band " + from.name + "–" + to.name + "  "
            + String(format: "%.1f ", between.bandPowerDB + betweenOffsetDB) + unit + " total"
            + String(format: " · avg %.1f ", between.averageDB + betweenOffsetDB) + unit
    }

    /// Every line, for the marker list and Copy Measurement.
    public var text: String {
        var lines = [headline, detail(for: from), detail(for: to)]
        if let betweenDetail { lines.append(betweenDetail) }
        return lines.joined(separator: "\n")
    }

    static func signed(_ value: Double) -> String {
        (value < 0 ? "−" : "+") + String(format: "%.1f", abs(value))
    }
}

extension StationController {
    // MARK: Measurement bars

    /// The measurement between two markers, or nil when either is gone. All
    /// text about the two is made from this, so it all says the same.
    public func measurement(from fromID: UUID, to toID: UUID) -> MarkerMeasurement? {
        guard fromID != toID, let from = marker(id: fromID), let to = marker(id: toID) else { return nil }
        let reading = reading(from, to)
        let low = min(from.frequency, to.frequency), high = max(from.frequency, to.frequency)
        // dBm only when every level can be referred to the chosen plane.
        let offsets = [from.frequency, to.frequency, (low + high) / 2].map { calibratedLevelOffset(atHz: $0) }
        let calibrated = offsets.allSatisfy { $0 != nil }
        let partly = !spectrum.isEmpty && !(viewport.span.contains(low) && viewport.span.contains(high))
        /// Just past the edge, a signal inside it is near enough to be found.
        func signal(_ marker: MeasureMarker) -> SpectrumLevels? {
            partly && !viewport.span.contains(marker.frequency) ? nil : reading.signals[marker.id]
        }
        return MarkerMeasurement(from: from, to: to, fromSignal: signal(from), toSignal: signal(to),
                                 between: partly ? nil : reading.between, sameSignal: reading.sameSignal,
                                 received: partly ? viewport.span : nil,
                                 unit: calibrated ? "dBm" : "dBFS",
                                 fromOffsetDB: calibrated ? offsets[0]! : 0,
                                 toOffsetDB: calibrated ? offsets[1]! : 0,
                                 betweenOffsetDB: calibrated ? offsets[2]! : 0)
    }

    /// The signals to mark on the trace for `measurement`, from the latest
    /// line, so the marks move with the trace. Only signals the text has,
    /// and from the text's reading when the latest line has lost one.
    public func signalMarks(for measurement: MarkerMeasurement) -> [SpectrumLevels] {
        let from = measurement.from.frequency, to = measurement.to.frequency
        let (levels, span) = finestSpectrum(covering: min(from, to) ... max(from, to))
        let enbw = waterfall.window.enbwBins(size: waterfall.fftSize)
        let noise = markerNoise(levels, span: span, whole: spectrum, wholeSpan: viewport.span)
        return [(from, measurement.fromSignal), (to, measurement.toSignal)].compactMap { frequency, shown in
            guard let shown else { return nil }
            if measurement.sameSignal {
                return SpectrumLevels.band(shown.lowerHz ... shown.upperHz, in: levels, span: span, enbwBins: enbw, noise: noise) ?? shown
            }
            return MarkerReading.signal(at: frequency, over: MarkerReading.leaveDB, in: levels, span: span, enbwBins: enbw, noise: noise) ?? shown
        }
    }

    /// The readout pair's measurement.
    public var pairMeasurement: MarkerMeasurement? {
        guard let pair = markerPair else { return nil }
        return measurement(from: pair.reference.id, to: pair.other.id)
    }

    /// Kept bars and the live pair's bar (when shown and not already kept),
    /// for drawing.
    public var visibleMeasurements: [(bar: MeasurementBar?, measurement: MarkerMeasurement)] {
        var shown: [(bar: MeasurementBar?, measurement: MarkerMeasurement)] = []
        for bar in measurementBars {
            if let measurement = measurement(from: bar.fromID, to: bar.toID) { shown.append((bar, measurement)) }
        }
        if waterfall.showMarkerBar, let pair = markerPair, !hasMeasurementBar(pair.reference.id, pair.other.id),
           let measurement = measurement(from: pair.reference.id, to: pair.other.id) {
            shown.append((nil, measurement))
        }
        return shown
    }

    func hasMeasurementBar(_ a: UUID, _ b: UUID) -> Bool {
        measurementBars.contains { ($0.fromID == a && $0.toID == b) || ($0.fromID == b && $0.toID == a) }
    }

    /// Keeps a bar between the readout's two markers, so it stays on screen
    /// while other markers are placed and compared.
    @discardableResult
    public func keepMeasurementBar() -> MeasurementBar? {
        guard let pair = markerPair else { return nil }
        return keepMeasurementBar(from: pair.reference.id, to: pair.other.id)
    }

    @discardableResult
    public func keepMeasurementBar(from fromID: UUID, to toID: UUID) -> MeasurementBar? {
        undoable("Keep Measurement Bar") {
            guard fromID != toID, marker(id: fromID) != nil, marker(id: toID) != nil,
                  !hasMeasurementBar(fromID, toID) else { return nil }
            let bar = MeasurementBar(fromID: fromID, toID: toID)
            measurementBars.append(bar)
            if let measurement = measurement(from: fromID, to: toID) { log("Measurement: " + measurement.headline) }
            return bar
        }
    }

    public func removeMeasurementBar(id: UUID) {
        undoable("Remove Measurement Bar") {
            measurementBars.removeAll { $0.id == id }
        }
    }

    public func clearMeasurementBars() {
        undoable("Clear Measurement Bars") {
            measurementBars = []
        }
    }

    /// Drops bars whose markers are gone.
    func pruneMeasurementBars() {
        let ids = Set(markers.map(\.id))
        measurementBars.removeAll { !ids.contains($0.fromID) || !ids.contains($0.toID) }
    }

    /// Shows or hides the bar for the readout's pair (kept bars stay).
    public func setShowsMarkerBar(_ shown: Bool) {
        waterfall.showMarkerBar = shown
    }

    // MARK: Peak search
    // All read `peakSearchSpectrum(covering:)`: the receiver's center spike never
    // counts as a peak.

    /// Where a ⌥-click at `frequency` puts a marker: on the strongest
    /// signal within `tolerance` Hz when Snap Markers to Peaks is on and one
    /// stands 10 dB over the noise there, else where clicked.
    public func markerFrequency(near frequency: Double, tolerance: Double) -> Double {
        guard waterfall.snapMarkersToPeaks, !spectrum.isEmpty else { return frequency }
        let shown = peakSearchSpectrum(covering: (frequency - tolerance) ... (frequency + tolerance))
        return PeakSnap.nearest(in: shown.levels, span: shown.span, near: frequency, tolerance: tolerance) ?? frequency
    }

    public func setSnapMarkersToPeaks(_ on: Bool) {
        waterfall.snapMarkersToPeaks = on
    }

    /// The marker Peak Search and Next Peak move: the active one, else the newest.
    var searchMarkerID: UUID? { activeMarkerID.flatMap(marker(id:))?.id ?? markers.last?.id }

    /// Peak Search: moves the active marker to the strongest peak on screen,
    /// or places a marker there when there is none or it is locked. Returns false when no
    /// peak stands 10 dB over the noise.
    @discardableResult
    public func markerToHighestPeak() -> Bool {
        let (spectrum, span) = peakSearchSpectrum(covering: viewport.visible)
        guard let peak = SpectrumPeaks.highest(in: spectrum, span: span, within: viewport.visible) else { return false }
        moveSearchMarker(to: peak)
        return true
    }

    /// Moves the active marker to `peak`. A locked one stays, and a new
    /// marker goes there, measured from it.
    private func moveSearchMarker(to peak: Double) {
        if let id = searchMarkerID, marker(id: id)?.locked == false {
            moveMarker(id: id, to: peak)
        } else {
            placeSpectrumMarker(frequency: peak)
        }
    }

    /// Next Peak Left / Right: moves the active marker to the next peak on
    /// screen that way (Peak Search when there is no marker).
    @discardableResult
    public func markerToNextPeak(_ direction: SpectrumPeaks.Direction) -> Bool {
        guard let current = searchMarkerID.flatMap(marker(id:)) else { return markerToHighestPeak() }
        let (spectrum, span) = peakSearchSpectrum(covering: viewport.visible)
        guard let peak = SpectrumPeaks.next(in: spectrum, span: span, from: current.frequency,
                                            direction: direction, within: viewport.visible) else { return false }
        moveSearchMarker(to: peak)
        return true
    }

    /// Places a new marker on the next peak to the right of the active
    /// marker (left when there is none to the right), so the readout
    /// measures from the old marker to the new one.
    @discardableResult
    public func addMarkerAtNextPeak() -> Bool {
        undoable("Add Marker") {
            guard let id = searchMarkerID, let current = marker(id: id) else { return markerToHighestPeak() }
            let visible = viewport.visible
            let (spectrum, span) = peakSearchSpectrum(covering: visible)
            guard let peak = SpectrumPeaks.next(in: spectrum, span: span, from: current.frequency, direction: .right, within: visible)
                ?? SpectrumPeaks.next(in: spectrum, span: span, from: current.frequency, direction: .left, within: visible)
            else { return false }
            referenceMarkerID = nil
            placeSpectrumMarker(frequency: peak)
            return true
        }
    }

    /// Places markers on the two strongest peaks on screen (lower frequency
    /// first) and keeps a bar between them. Returns false when there are
    /// not two peaks.
    @discardableResult
    public func measureTwoStrongestPeaks() -> Bool {
        undoable("Measure Two Peaks") {
            let (spectrum, span) = peakSearchSpectrum(covering: viewport.visible)
            let peaks = SpectrumPeaks.peaks(in: spectrum, span: span, within: viewport.visible)
            guard peaks.count >= 2 else { return false }
            let strongest = peaks.sorted { (spectrumLevel(at: $0) ?? -.infinity) > (spectrumLevel(at: $1) ?? -.infinity) }
            let two = strongest.prefix(2).sorted()
            referenceMarkerID = nil
            let first = placeSpectrumMarker(frequency: two[0])
            let second = placeSpectrumMarker(frequency: two[1])
            keepMeasurementBar(from: first.id, to: second.id)
            return true
        }
    }
}

// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTDisplay

/// The mean spectrum, in power, over about the last second, so a level read
/// off it can be read as text and a weak steady line stands clear of the
/// noise's ripple. A plain mean, not a fading one: a strong signal that
/// stops is gone from it after a second, however strong it was.
struct RecentSpectrum {
    static let blockSeconds = 0.25
    static let blockCount = 4
    /// Large spectra are sampled this often instead of at every line.
    private static let largeCount = 16_384
    private static let largeInterval = 0.1

    private struct Block {
        var start: Double
        var sum: [Float]
        var lines = 1
    }

    private(set) var span: ClosedRange<Double> = 0 ... 0
    private var segment = 0
    private var blocks: [Block] = []
    private var firstTime = 0.0
    private var lastTime = 0.0

    var isEmpty: Bool { blocks.isEmpty }
    /// Seconds of lines taken since it last started over.
    var seconds: Double { isEmpty ? 0 : lastTime - firstTime }

    mutating func clear() { blocks = [] }

    /// Adds a line. Starts over when the bins or `segment` (the settings
    /// that move every level, such as gain) change.
    mutating func add(_ levels: [Float], span: ClosedRange<Double>, segment: Int, time: Double) {
        if let first = blocks.first,
           first.sum.count != levels.count || span != self.span || segment != self.segment || time < lastTime {
            blocks = []
        }
        if blocks.isEmpty {
            self.span = span
            self.segment = segment
            firstTime = time
        } else if levels.count > Self.largeCount, time - lastTime < Self.largeInterval {
            return
        }
        lastTime = time
        if let last = blocks.indices.last, time - blocks[last].start < Self.blockSeconds {
            for i in levels.indices { blocks[last].sum[i] += Self.power(levels[i]) }
            blocks[last].lines += 1
        } else {
            blocks.append(Block(start: time, sum: levels.map(Self.power)))
            // Blocks from before a pause in the lines are too old as well.
            let oldest = time - Self.blockSeconds * Double(Self.blockCount)
            blocks.removeAll { $0.start < oldest }
            if blocks.count > Self.blockCount { blocks.removeFirst(blocks.count - Self.blockCount) }
        }
    }

    /// The mean, in dB.
    var levels: [Float] {
        guard var sum = blocks.first?.sum else { return [] }
        for block in blocks.dropFirst() {
            for i in sum.indices { sum[i] += block.sum[i] }
        }
        let lines = Float(blocks.reduce(0) { $0 + $1.lines })
        for i in sum.indices { sum[i] = 10 * log10(max(sum[i] / lines, 1e-30)) }
        return sum
    }

    private static func power(_ decibels: Float) -> Float {
        decibels.isFinite ? exp(decibels * 0.230_258_51) : 0
    }
}

/// What the text about two markers shows: the signal at each and the band
/// between them. It is replaced about twice a second, and one reading
/// serves the bar, the badge and the list, so they always agree.
struct MarkerReading: Equatable {
    static let refreshSeconds = 0.5
    /// A signal shows once it stands this far over the noise, and stays
    /// until it is under `leaveDB`...
    static let enterDB: Float = 5
    static let leaveDB: Float = 3
    /// ...with either change lasting this long first.
    static let holdSeconds = 1.5

    /// The markers' frequencies when read; a moved marker is read afresh.
    var frequencies: [UUID: Double]
    var signals: [UUID: SpectrumLevels] = [:]
    var between: SpectrumLevels?
    /// Both markers stand in one signal. Its levels would be the same for
    /// both, so each has those of the part around it instead.
    var sameSignal = false
    private var sameSignalChangedAt: Double?
    /// When a marker's signal was first seen to have come or gone, while
    /// that has not lasted long enough to show.
    private var changedAt: [UUID: Double] = [:]

    /// Reads `spectrum` at the two markers. `previous` is what is shown now:
    /// nil to take what the spectrum says at once. `noise` is the noise
    /// floor, read off the spectrum if not given.
    init(_ a: MeasureMarker, _ b: MeasureMarker, previous: MarkerReading?, spectrum: [Float], span: ClosedRange<Double>,
         enbwBins: Double, noise: Float? = nil, time: Double) {
        frequencies = [a.id: a.frequency, b.id: b.frequency]
        guard !spectrum.isEmpty else { return }
        let previous = previous?.frequencies == frequencies ? previous : nil
        let noise = noise ?? SpectrumPeaks.quietFloor(spectrum)
        var whole: [SpectrumLevels] = []
        for marker in [a, b] {
            let shown = previous?.signals[marker.id]
            let limit = previous != nil && shown != nil ? Self.leaveDB : Self.enterDB
            let found = Self.signal(at: marker.frequency, over: limit, in: spectrum, span: span, enbwBins: enbwBins, noise: noise)
            if let found { whole.append(found) }
            guard let previous, (found == nil) != (shown == nil) else {
                signals[marker.id] = found
                continue
            }
            let since = previous.changedAt[marker.id] ?? time
            if time - since >= Self.holdSeconds {
                signals[marker.id] = found
            } else {
                signals[marker.id] = shown
                changedAt[marker.id] = since
            }
        }
        // As with a signal, a change must last: a dip that cuts the signal in
        // two for a moment doesn't change what is read.
        sameSignal = previous?.sameSignal ?? false
        if whole.count == 2 {
            let one = whole[0].lowerHz < whole[1].upperHz && whole[1].lowerHz < whole[0].upperHz
            if let previous, one != previous.sameSignal {
                let since = previous.sameSignalChangedAt ?? time
                if time - since >= Self.holdSeconds { sameSignal = one } else { sameSignalChangedAt = since }
            } else {
                sameSignal = one
            }
        }
        if sameSignal {
            for (marker, other) in [(a, b), (b, a)] where signals[marker.id] != nil {
                let around = Self.surroundings(of: marker.frequency, other: other.frequency, span: span)
                signals[marker.id] = SpectrumLevels.band(around, in: spectrum, span: span, enbwBins: enbwBins, noise: noise)
            }
        }
        let low = min(a.frequency, b.frequency), high = max(a.frequency, b.frequency)
        between = high > low ? SpectrumLevels.band(low ... high, in: spectrum, span: span, enbwBins: enbwBins) : nil
    }

    /// The part of a wide signal read for a marker: 1/50 of the span, less
    /// when the other marker is so near that the two would overlap.
    static func surroundings(of frequency: Double, other: Double, span: ClosedRange<Double>) -> ClosedRange<Double> {
        let half = min((span.upperBound - span.lowerBound) / 100, abs(frequency - other) / 2)
        return (frequency - half) ... (frequency + half)
    }

    /// The signal at a marker. Its band is the bins 6 dB over the noise, or
    /// for a weaker one those over `limit`.
    static func signal(at frequency: Double, over limit: Float, in spectrum: [Float], span: ClosedRange<Double>,
                       enbwBins: Double, noise: Float?) -> SpectrumLevels? {
        guard !spectrum.isEmpty else { return nil }
        let width = span.upperBound - span.lowerBound
        // Look within a few bins, or 1/400 of the span when that is wider: a
        // marker dropped by eye on a narrow peak lands a little off it.
        let tolerance = max(3 * width / Double(spectrum.count), width / 400)
        func read(_ edge: Float) -> SpectrumLevels? {
            SpectrumLevels.signal(near: frequency, tolerance: tolerance, in: spectrum, span: span, enbwBins: enbwBins, edgeDB: edge, noise: noise)
        }
        return read(6) ?? read(limit)
    }
}

extension StationController {
    /// The mean spectrum to read `range` off: the zoomed-in part when it
    /// reaches that far, else the whole capture's, else the latest line.
    private func steadySpectrum(covering range: ClosedRange<Double>) -> (levels: [Float], span: ClosedRange<Double>, seconds: Double) {
        if !recentDetail.isEmpty, recentDetail.span.lowerBound <= range.lowerBound, recentDetail.span.upperBound >= range.upperBound {
            return (recentDetail.levels, recentDetail.span, recentDetail.seconds)
        }
        if !recentSpectrum.isEmpty { return (recentSpectrum.levels, recentSpectrum.span, recentSpectrum.seconds) }
        let latest = finestSpectrum(covering: range)
        return (latest.levels, latest.span, 0)
    }

    /// The noise floor under `levels`. Zoomed inside one wide signal there is
    /// no quiet part to read it from, so the whole capture's is used there,
    /// for the narrower bins.
    func markerNoise(_ levels: [Float], span: ClosedRange<Double>, whole: [Float], wholeSpan: ClosedRange<Double>) -> Float? {
        guard let own = SpectrumPeaks.quietFloor(levels) else { return nil }
        guard span != wholeSpan, let outer = SpectrumPeaks.quietFloor(whole) else { return own }
        let bin = (span.upperBound - span.lowerBound) / Double(levels.count)
        let wholeBin = (wholeSpan.upperBound - wholeSpan.lowerBound) / Double(whole.count)
        guard bin > 0, wholeBin > 0 else { return own }
        let expected = outer + Float(10 * log10(bin / wholeBin))
        return own - expected >= 6 ? expected : own
    }

    private func read(_ a: MeasureMarker, _ b: MeasureMarker, previous: MarkerReading?, time: Double) -> MarkerReading {
        let steady = steadySpectrum(covering: min(a.frequency, b.frequency) ... max(a.frequency, b.frequency))
        let whole = recentSpectrum.levels
        return MarkerReading(a, b,
                             // What a line or two said is not worth holding on to.
                             previous: steady.seconds < MarkerReading.refreshSeconds ? nil : previous,
                             spectrum: steady.levels, span: steady.span,
                             enbwBins: waterfall.window.enbwBins(size: waterfall.fftSize),
                             noise: markerNoise(steady.levels, span: steady.span, whole: whole, wholeSpan: recentSpectrum.span), time: time)
    }

    /// The reading shown for two markers. One just placed or moved has none
    /// until the next line, and is read off what there is.
    func reading(_ a: MeasureMarker, _ b: MeasureMarker) -> MarkerReading {
        let shown = markerReadings[[a.id, b.id]]
        if let shown, shown.frequencies == [a.id: a.frequency, b.id: b.frequency] { return shown }
        return read(a, b, previous: nil, time: 0)
    }

    /// Takes the latest line into the markers' readings.
    func updateMarkerReadings() {
        guard !markers.isEmpty else {
            clearMarkerReadings()
            return
        }
        let time = markerClock()
        recentSpectrum.add(spectrum, span: viewport.span, segment: historySegment, time: time)
        if let detail = spectrumDetail {
            recentDetail.add(detail.powerDB, span: detail.span, segment: historySegment, time: time)
        } else {
            recentDetail.clear()
        }
        var pairs = measurementBars.compactMap { bar -> (MeasureMarker, MeasureMarker)? in
            guard let a = marker(id: bar.fromID), let b = marker(id: bar.toID) else { return nil }
            return (a, b)
        }
        if let pair = markerPair, !hasMeasurementBar(pair.reference.id, pair.other.id) { pairs.append((pair.reference, pair.other)) }
        let elapsed = time - markerReadingsTime
        let due = elapsed >= MarkerReading.refreshSeconds || elapsed < 0
        var readings: [Set<UUID>: MarkerReading] = [:]
        for (a, b) in pairs {
            let key: Set<UUID> = [a.id, b.id]
            let shown = markerReadings[key]
            if !due, let shown, shown.frequencies == [a.id: a.frequency, b.id: b.frequency] {
                readings[key] = shown
            } else {
                readings[key] = read(a, b, previous: shown, time: time)
            }
        }
        if due { markerReadingsTime = time }
        // Observed: written only when it changes, so the text isn't redrawn
        // with every line.
        if readings != markerReadings { markerReadings = readings }
    }

    func clearMarkerReadings() {
        recentSpectrum.clear()
        recentDetail.clear()
        if !markerReadings.isEmpty { markerReadings = [:] }
    }
}

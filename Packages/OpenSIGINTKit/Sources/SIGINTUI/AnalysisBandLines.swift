// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import SIGINTAnalysis
import SIGINTDisplay
import SIGINTStation

/// One of the two yellow lines of the analysis band.
public enum AnalysisBandEdge: Sendable { case lower, upper }

/// A number of the analysis band that can be typed.
public enum AnalysisBandNumber: Sendable { case lower, upper, center, width }

/// What a ⇧-drag does, by where it starts.
public enum AnalyzeDrag: Equatable, Sendable {
    /// Draws a time and frequency box.
    case box
    /// Sets a new analysis band.
    case newBand
    /// Moves one of the band's lines.
    case edge(AnalysisBandEdge)
}

extension StationController {
    /// The limits of the analysis band when one was set, nil when the whole
    /// capture is analyzed.
    public var manualBand: ClosedRange<Double>? {
        guard case .manual(let lower, let upper) = analysisBand.mode else { return nil }
        return min(lower, upper) ... max(lower, upper)
    }

    /// The active box's band, when it is on the tuner shown and overlaps
    /// what the receiver captures now.
    var selectedBand: ClosedRange<Double>? {
        guard let selection, selection.channel == displayedChannel, selection.bandwidth > 0,
              displayHistory.newest?.span.overlaps(selection.frequency) ?? true else { return nil }
        return selection.frequency
    }

    /// What the side plot and Inspect Band Live look at: the analysis band
    /// when one was set, else the active box's band. Nil when there is
    /// neither, for what is on screen.
    var chosenBand: ClosedRange<Double>? { manualBand ?? selectedBand }

    /// The name of that, for help texts.
    var chosenBandName: String {
        if manualBand != nil { return "the analysis band" }
        if selectedBand != nil, let activeSelection { return "the band of " + activeSelection.name }
        return "everything on screen"
    }

    /// The band that turning Auto off starts from: the middle half of what
    /// is on screen.
    var startingBand: ClosedRange<Double> {
        let quarter = viewport.visibleWidth / 4
        let middle = viewport.frequency(atFraction: 0.5)
        return (middle - quarter) ... (middle + quarter)
    }

    /// Sets the analysis band between two frequencies, in either order. It
    /// stops at the edges of a saved box's band, as a box does.
    public func setAnalysisBand(_ a: Double, _ b: Double) {
        guard a.isFinite, b.isFinite, let kept = Self.clamp(a, b, to: savedBand), kept.upperBound > kept.lowerBound else { return }
        undoable("Analysis Band", key: "band") { analysisBand.mode = .manual(lower: kept.lowerBound, upper: kept.upperBound) }
    }

    /// The narrowest band that can be typed or set with the slider, hertz.
    static let narrowestAnalysisBand = 10.0

    /// The widest: what the receiver captures.
    var widestAnalysisBand: Double {
        max(captureRate > 0 ? captureRate : viewport.visibleWidth, Self.narrowestAnalysisBand * 10)
    }

    /// Changes one number of the analysis band. With no band set, it starts
    /// from `startingBand`.
    /// - An edge leaves the other edge where it is. Past the other edge, the
    ///   whole band moves and keeps its width.
    /// - The center keeps the width, and the width keeps the center.
    public func setAnalysisBand(_ number: AnalysisBandNumber, to hertz: Double) {
        guard hertz.isFinite else { return }
        let band = manualBand ?? startingBand
        let width = band.upperBound - band.lowerBound
        let center = (band.lowerBound + band.upperBound) / 2
        switch number {
        case .lower:
            setAnalysisBand(hertz, hertz < band.upperBound ? band.upperBound : hertz + width)
        case .upper:
            setAnalysisBand(hertz > band.lowerBound ? band.lowerBound : hertz - width, hertz)
        case .center:
            setAnalysisBand(hertz - width / 2, hertz + width / 2)
        case .width:
            var half = min(max(hertz, Self.narrowestAnalysisBand), widestAnalysisBand) / 2
            // Both sides stop together at a saved box's band, so the center stays.
            if let savedBand, savedBand.contains(center) {
                half = min(half, center - savedBand.lowerBound, savedBand.upperBound - center)
            }
            setAnalysisBand(center - half, center + half)
        }
    }

    /// Back to analyzing the whole capture; the two lines go.
    public func removeAnalysisBand() { undoable("Remove Analysis Band") { analysisBand.mode = .auto } }

    /// Makes the active box's band the analysis band. Drawing a box alone
    /// doesn't.
    public func useSelectionAsAnalysisBand() {
        guard let selectedBand else { return }
        undoable("Analysis Band") { analysisBand.mode = .manual(lower: selectedBand.lowerBound, upper: selectedBand.upperBound) }
    }

    /// Zooms to the analysis band, or without one to the active box, with a
    /// little margin.
    public func zoomToChosenBand() {
        guard let chosenBand else { return }
        let margin = (chosenBand.upperBound - chosenBand.lowerBound) * 0.1
        zoom(to: (chosenBand.lowerBound - margin) ... (chosenBand.upperBound + margin))
    }

    /// The band's line within 8 points of `x`, on a display `width` points
    /// wide: the nearer one.
    public func analysisBandEdge(nearX x: Double, width: Double) -> AnalysisBandEdge? {
        guard let band = manualBand, width > 0 else { return nil }
        let lower = abs(viewport.fraction(of: band.lowerBound) * width - x)
        let upper = abs(viewport.fraction(of: band.upperBound) * width - x)
        guard min(lower, upper) < 8 else { return nil }
        return lower <= upper ? .lower : .upper
    }

    /// What a ⇧-drag from `x` does. On the waterfall it always draws a box,
    /// also when it starts at one of the band's lines; those move from the
    /// spectrum.
    public func analyzeDrag(fromX x: Double, width: Double, inWaterfall: Bool) -> AnalyzeDrag {
        if inWaterfall { return .box }
        return analysisBandEdge(nearX: x, width: width).map { .edge($0) } ?? .newBand
    }
}
#endif

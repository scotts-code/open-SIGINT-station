// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import SIGINTAnalysis
import SIGINTDisplay
import SIGINTStation

/// One of the two yellow lines of the analysis band.
public enum AnalysisBandEdge: Sendable { case lower, upper }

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

    /// Back to analyzing the whole capture; the two lines go.
    public func removeAnalysisBand() { analysisBand.mode = .auto }

    /// Makes the active box's band the analysis band. Drawing a box alone
    /// doesn't.
    public func useSelectionAsAnalysisBand() {
        guard let selectedBand else { return }
        analysisBand.mode = .manual(lower: selectedBand.lowerBound, upper: selectedBand.upperBound)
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

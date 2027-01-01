// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTDisplay
#if canImport(SwiftUI)
import SwiftUI
#endif

/// Waterfall lines that came from a saved box: a file cut to the box's band.
/// The sides of its spectrum, beyond that band, are only what the cutting
/// filter left.
struct SavedBandRun: Equatable {
    var band: ClosedRange<Double>
    var firstLine: Int
    /// Nil while the file is still open.
    var lastLine: Int?

    func contains(line: Int) -> Bool { line >= firstLine && line <= lastLine ?? .max }
}

extension StationController {
    /// What the sides are called everywhere.
    nonisolated static let artifactWarning = "Processing artifacts: do not use"

    /// Follows `savedBand`: ends the run being shown and starts the next.
    func noteSavedBand() {
        if let last = savedBandRuns.indices.last, savedBandRuns[last].lastLine == nil {
            savedBandRuns[last].lastLine = displayHistory.appendedCount - 1
        }
        let oldest = displayHistory.oldestNumber ?? 0
        savedBandRuns.removeAll { ($0.lastLine ?? .max) < max(oldest, $0.firstLine) }
        if let savedBand { savedBandRuns.append(SavedBandRun(band: savedBand, firstLine: displayHistory.appendedCount)) }
    }

    /// The saved box's band that line `number` was cut to, where the line is
    /// drawn, or nil when its whole width is signal.
    func savedBand(ofLine number: Int) -> ClosedRange<Double>? {
        guard let run = savedBandRuns.last(where: { $0.contains(line: number) }) else { return nil }
        return drawnBand(of: run)
    }

    /// A run's band where its lines are drawn: with "follow tuning" off, old
    /// lines sit at the present center.
    func drawnBand(of run: SavedBandRun) -> ClosedRange<Double> {
        guard !waterfall.historyFollowsTuning, let center = captureCenter,
              let old = displayHistory.line(number: max(run.firstLine, displayHistory.oldestNumber ?? 0))?.centerFrequency else { return run.band }
        return run.band.lowerBound + center - old ... run.band.upperBound + center - old
    }

    /// The levels Auto range fits a spectrum to. The shaded sides of a saved
    /// box are left out: they lie 100 dB and more under the signal, and with
    /// them in, the whole box turns the brightest color.
    nonisolated static func fittedScale(_ levels: [Float], span: ClosedRange<Double>, savedBand: ClosedRange<Double>?) -> DisplayScale? {
        let width = span.upperBound - span.lowerBound
        guard let savedBand, width > 0, !levels.isEmpty else { return DisplayScale.fitted(to: levels) }
        func bin(_ hertz: Double) -> Double { min(max((hertz - span.lowerBound) / width, 0), 1) * Double(levels.count) }
        let first = Int(bin(savedBand.lowerBound).rounded(.up)), end = Int(bin(savedBand.upperBound).rounded(.down))
        // Nothing but sides on screen: show them as they are.
        guard end - first >= 8 else { return DisplayScale.fitted(to: levels) }
        return end - first == levels.count ? DisplayScale.fitted(to: levels) : DisplayScale.fitted(to: Array(levels[first ..< end]))
    }

    /// Two frequencies kept inside a band, or nil when nothing is left.
    static func clamp(_ f0: Double, _ f1: Double, to band: ClosedRange<Double>?) -> ClosedRange<Double>? {
        guard let band else { return min(f0, f1) ... max(f0, f1) }
        let low = max(min(f0, f1), band.lowerBound), high = min(max(f0, f1), band.upperBound)
        return low < high ? low ... high : nil
    }
}

/// Where the warning goes in a shaded side: on one line, wrapped to two or
/// three, or turned sideways, whichever is the first to fit.
enum ArtifactLabel: Equatable {
    case lines([String])
    case sideways

    static let choices: [ArtifactLabel] = [
        .lines(["Processing artifacts: do not use"]),
        .lines(["Processing artifacts:", "do not use"]),
        .lines(["Processing", "artifacts:", "do not use"]),
        .sideways,
    ]

    /// - Parameters:
    ///   - lineWidth: the drawn width of a line of text.
    ///   - lineHeight: and its height.
    static func fitting(_ space: CGSize, lineHeight: CGFloat, lineWidth: (String) -> CGFloat) -> ArtifactLabel? {
        choices.first { choice in
            switch choice {
            case .lines(let lines):
                return (lines.map(lineWidth).max() ?? 0) + 8 <= space.width && CGFloat(lines.count) * lineHeight + 4 <= space.height
            case .sideways:
                return lineHeight + 2 <= space.width && lineWidth(StationController.artifactWarning) + 8 <= space.height
            }
        }
    }
}

#if canImport(SwiftUI)
/// Grays out the sides of a played-back saved box, on the spectrum and on
/// the waterfall lines that came from it, with a line at each edge. Under
/// the markers and labels, over the picture.
struct SavedBandShade: View {
    let controller: StationController

    var body: some View {
        if !controller.savedBandRuns.isEmpty {
            // Redrawn with the waterfall, so the shade moves with the lines.
            FollowsWaterfall(redraw: controller.waterfallRedraw) { redraw in
                Canvas { context, size in
                    let _ = redraw.count
                    draw(context, size: size)
                }
            }
            .allowsHitTesting(false)
            .accessibilityLabel(StationController.artifactWarning)
        }
    }

    private func draw(_ context: GraphicsContext, size: CGSize) {
        let bars = controller.barGeometry(height: Double(size.height))
        let split = CGFloat(bars.split), top = CGFloat(bars.waterfallTop)
        if let band = controller.savedBand {
            // Clear of the level labels at the left.
            shade(context, band: band, y0: 0, y1: split, width: size.width, leftInset: 40)
        }
        guard size.height - top > 1, let newest = controller.displayHistory.newestNumber else { return }
        for run in controller.savedBandRuns where run.firstLine <= newest {
            let last = min(run.lastLine ?? newest, newest)
            guard last >= run.firstLine, let from = controller.fraction(ofLine: last),
                  let to = controller.fraction(ofLine: run.firstLine - 1) else { continue }
            let y0 = top + CGFloat(min(max(from, 0), 1)) * (size.height - top)
            let y1 = top + CGFloat(min(max(to, 0), 1)) * (size.height - top)
            guard y1 - y0 >= 1 else { continue }
            // Clear of the clock times.
            shade(context, band: controller.drawnBand(of: run), y0: y0, y1: y1, width: size.width, leftInset: 76)
        }
    }

    private func shade(_ context: GraphicsContext, band: ClosedRange<Double>, y0: CGFloat, y1: CGFloat, width: CGFloat, leftInset: CGFloat) {
        let low: CGFloat = min(max(CGFloat(controller.viewport.fraction(of: band.lowerBound)) * width, 0), width)
        let high: CGFloat = min(max(CGFloat(controller.viewport.fraction(of: band.upperBound)) * width, 0), width)
        side(context, CGRect(x: 0, y: y0, width: low, height: y1 - y0), edge: low, clear: leftInset)
        side(context, CGRect(x: high, y: y0, width: width - high, height: y1 - y0), edge: high, clear: 0)
    }

    private func side(_ context: GraphicsContext, _ rect: CGRect, edge: CGFloat, clear: CGFloat) {
        guard rect.width >= 1 else { return }
        context.fill(Path(rect), with: .color(Color(white: 0.3).opacity(0.85)))
        var line = Path()
        line.move(to: CGPoint(x: edge, y: rect.minY))
        line.addLine(to: CGPoint(x: edge, y: rect.maxY))
        context.stroke(line, with: .color(Color.white.opacity(0.8)), lineWidth: 1)

        func resolved(_ string: String) -> GraphicsContext.ResolvedText {
            context.resolve(Text(string).font(.caption.weight(.semibold)).foregroundColor(.white))
        }
        func measured(_ string: String) -> CGSize { resolved(string).measure(in: CGSize(width: 1_000, height: 40)) }
        let lineHeight: CGFloat = measured(StationController.artifactWarning).height
        let room = CGRect(x: rect.minX + clear, y: rect.minY, width: rect.width - clear, height: rect.height)
        guard room.width > 0,
              let label = ArtifactLabel.fitting(room.size, lineHeight: lineHeight, lineWidth: { measured($0).width }) else { return }
        switch label {
        case .lines(let lines):
            let first: CGFloat = room.midY - CGFloat(lines.count - 1) * lineHeight / 2
            for (index, string) in lines.enumerated() {
                context.draw(resolved(string), at: CGPoint(x: room.midX, y: first + CGFloat(index) * lineHeight), anchor: .center)
            }
        case .sideways:
            var turned = context
            turned.translateBy(x: room.midX, y: room.midY)
            turned.rotate(by: .degrees(-90))
            turned.draw(resolved(StationController.artifactWarning), at: .zero, anchor: .center)
        }
    }
}
#endif

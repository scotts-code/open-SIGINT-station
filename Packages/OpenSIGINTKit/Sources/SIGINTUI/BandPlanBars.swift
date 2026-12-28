// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(Observation)
import Foundation

extension StationController {
    /// Where the spectrum ends, the band plan bars lie and the waterfall
    /// starts, in a display `height` points tall. Everything drawn on the
    /// waterfall starts at `waterfallTop`, not at the spectrum's bottom.
    public func barGeometry(height: Double) -> BandBarGeometry {
        BandBarGeometry(split: height * spectrumFraction, showsBands: displayChoices.showBandNames,
                        showsModes: displayChoices.showExpectedModes)
    }
}
#endif

/// The entry whose details are shown, and where it was pointed at.
struct BandBarPick: Equatable {
    var entry: BandBarEntry
    var hertz: Double
    /// Clicked: the details stay until closed.
    var isPinned: Bool
}

#if canImport(MetalKit) && canImport(SwiftUI)
import SIGINTDisplay
import SwiftUI

/// The band plan bars between the spectrum and the waterfall: band names,
/// then the modes to expect. Only drawn here; the overlay above takes the
/// pointer.
struct BandPlanBars: View {
    let controller: StationController
    let pick: BandBarPick?

    private static let background = Color(red: 0.09, green: 0.094, blue: 0.106)
    private static let modeFill = Color(red: 0.212, green: 0.224, blue: 0.255)
    private static let modeHighlight = Color(red: 0.353, green: 0.369, blue: 0.408)
    private static let modeEdge = Color(red: 0.663, green: 0.678, blue: 0.718)
    private static let channelFill = Color(red: 0.91, green: 0.757, blue: 0.353)

    var body: some View {
        let visible = controller.viewport.visible
        GeometryReader { geometry in
            let bars = controller.barGeometry(height: Double(geometry.size.height))
            if bars.barsHeight > 0 {
                Canvas { context, size in
                    let layout = BandBarLayout(plan: .us, lowHz: visible.lowerBound, highHz: visible.upperBound,
                                               width: Double(size.width)) { text in
                        let resolved = context.resolve(Self.text(text, .white))
                        return Double(resolved.measure(in: CGSize(width: 1_000, height: 40)).width)
                    }
                    if bars.showsBands { drawBands(context, layout, y: CGFloat(bars.split), width: size.width) }
                    if bars.showsModes { drawModes(context, layout, y: CGFloat(bars.modesTop), width: size.width) }
                }
                .accessibilityLabel("Band plan bars")
            }
        }
        .allowsHitTesting(false)
    }

    private static func text(_ string: String, _ color: Color) -> Text {
        Text(string).font(.system(size: 11)).foregroundColor(color)
    }

    private static let height = CGFloat(BandBarGeometry.barHeight)

    private func block(_ lower: Double, _ upper: Double, y: CGFloat) -> CGRect {
        CGRect(x: CGFloat(lower), y: y, width: max(CGFloat(upper - lower), 1), height: Self.height - 1)
    }

    private func draw(_ context: GraphicsContext, _ label: BandBarLayout.Label, y: CGFloat, color: Color) {
        context.draw(Self.text(label.text, color), at: CGPoint(x: CGFloat(label.x), y: y + Self.height / 2 - 0.5), anchor: .center)
    }

    private func drawTag(_ context: GraphicsContext, _ name: String, y: CGFloat) {
        context.fill(Path(CGRect(x: 0, y: y, width: CGFloat(BandBarLayout.tagWidth), height: Self.height - 1)),
                     with: .color(Color(white: 0.05)))
        context.draw(Self.text(name, Color(white: 0.77)), at: CGPoint(x: 6, y: y + Self.height / 2 - 0.5), anchor: .leading)
    }

    private func drawBands(_ context: GraphicsContext, _ layout: BandBarLayout, y: CGFloat, width: CGFloat) {
        context.fill(Path(CGRect(x: 0, y: y, width: width, height: Self.height)), with: .color(Self.background))
        for band in layout.bands {
            let rect = block(band.lower, band.upper, y: y)
            context.fill(Path(rect), with: .color(Self.color(of: band.entry)))
            context.fill(Path(CGRect(x: rect.maxX - 0.5, y: y, width: 1, height: Self.height)), with: .color(.black))
            if pick?.entry == band.entry {
                context.stroke(Path(rect.insetBy(dx: 0.5, dy: 0.5)), with: .color(.white), lineWidth: 1)
            }
            if let label = band.label { draw(context, label, y: y, color: .white) }
        }
        drawTag(context, "Band", y: y)
    }

    private func drawModes(_ context: GraphicsContext, _ layout: BandBarLayout, y: CGFloat, width: CGFloat) {
        context.fill(Path(CGRect(x: 0, y: y, width: width, height: Self.height)), with: .color(Self.background))
        for block in layout.modes {
            let rect = self.block(block.lower, block.upper, y: y)
            let picked = block.count == 1 && pick?.entry == block.entry
            context.fill(Path(rect), with: .color(picked ? Self.modeHighlight : Self.modeFill))
            // Dotted edges where the division is voluntary.
            let dotted = block.count == 1 && block.entry.basis == .plan
            var edges = Path()
            for x in [rect.minX, rect.maxX] {
                edges.move(to: CGPoint(x: x, y: rect.minY))
                edges.addLine(to: CGPoint(x: x, y: rect.maxY))
            }
            context.stroke(edges, with: .color(Self.modeEdge), style: StrokeStyle(lineWidth: 1, dash: dotted ? [2, 2] : []))
        }
        for x in layout.ruleEdges {
            context.fill(Path(CGRect(x: CGFloat(x) - 0.75, y: y, width: 1.5, height: Self.height - 1)), with: .color(.white))
        }
        for mark in layout.marks {
            let rect = block(mark.lower, mark.upper, y: y).insetBy(dx: 0, dy: 1)
            context.fill(Path(rect), with: .color(pick?.entry == mark.entry ? .white : Self.channelFill))
        }
        for mark in layout.markLabels {
            if !mark.isOnMark {
                let half = mark.label.width / 2 + 3
                context.fill(Path(block(mark.label.x - half, mark.label.x + half, y: y)), with: .color(Self.modeFill))
            }
            draw(context, mark.label, y: y, color: mark.isOnMark ? .black : Color(red: 1, green: 0.88, blue: 0.54))
        }
        for block in layout.modes {
            if let label = block.label { draw(context, label, y: y, color: Color(white: 0.94)) }
        }
        drawTag(context, "Expect", y: y)
    }

    private static func color(of entry: BandBarEntry) -> Color {
        guard case .band(let kind) = entry.role else { return Color(white: 0.33) }
        let rgb: (Double, Double, Double)
        switch kind {
        case "amateur": rgb = (0.173, 0.373, 0.541)
        case "broadcast": rgb = (0.42, 0.29, 0.525)
        case "aviation": rgb = (0.184, 0.42, 0.4)
        case "marine": rgb = (0.165, 0.365, 0.612)
        case "land": rgb = (0.416, 0.353, 0.208)
        case "private": rgb = (0.478, 0.247, 0.271)
        case "satellite": rgb = (0.29, 0.333, 0.588)
        case "science": rgb = (0.247, 0.427, 0.275)
        case "personal": rgb = (0.502, 0.349, 0.173)
        case "ism": rgb = (0.361, 0.416, 0.184)
        case "time": rgb = (0.427, 0.373, 0.478)
        default: rgb = (0.341, 0.357, 0.388)
        }
        return Color(red: rgb.0, green: rgb.1, blue: rgb.2)
    }
}

/// The details of the entry under the pointer, below the bars. A click on
/// the bar keeps them open with their buttons.
struct BandBarCard: View {
    let controller: StationController
    @Binding var pick: BandBarPick?

    private static let width: CGFloat = 330

    var body: some View {
        GeometryReader { geometry in
            let bars = controller.barGeometry(height: Double(geometry.size.height))
            let visible = controller.viewport.visible
            if let pick, bars.barsHeight > 0, pick.entry.upperHz >= visible.lowerBound, pick.entry.lowerHz <= visible.upperBound {
                let x = CGFloat(controller.viewport.fraction(of: pick.hertz)) * geometry.size.width - Self.width / 2
                card(pick, BandBarDetails(pick.entry, plan: .us))
                    .offset(x: max(min(x, geometry.size.width - Self.width - 8), 8), y: CGFloat(bars.waterfallTop) + 8)
                    .allowsHitTesting(pick.isPinned)
            }
        }
        .onChange(of: controller.displayChoices.showBandNames) { pick = nil }
        .onChange(of: controller.displayChoices.showExpectedModes) { pick = nil }
    }

    private func card(_ pick: BandBarPick, _ details: BandBarDetails) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(details.title).font(.headline)
            Text(details.range).monospacedDigit()
            Text(details.basis)
            if let rule = details.rule { Text(rule) }
            if let note = details.note { Text(note) }
            if let letters = details.letterBand { Text(letters) }
            Text(BandBarDetails.disclaimer + " Source: " + details.source)
                .font(.caption)
                .foregroundStyle(Color(white: 0.77))
            if pick.isPinned {
                HStack(spacing: 8) {
                    Button("Zoom to This") {
                        controller.zoom(to: pick.entry.zoomRange)
                        self.pick = nil
                    }
                    .help("Shows this stretch, as far as the receiver hears it now. It doesn't retune.")
                    Button("Close") { self.pick = nil }
                }
                .padding(.top, 4)
            }
        }
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 13)
        .padding(.vertical, 11)
        .frame(width: Self.width, alignment: .leading)
        .background(Color(red: 0.204, green: 0.212, blue: 0.235), in: RoundedRectangle(cornerRadius: 8))
        .foregroundStyle(Color.white)
        .environment(\.colorScheme, .dark)
        .shadow(color: .black.opacity(0.6), radius: 12, y: 6)
    }
}
#endif

// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import SIGINTAudio
import SIGINTCore

extension StationController {
    /// Where the spectrum ends, the band plan bars lie and the waterfall
    /// starts, in a display `height` points tall. Everything drawn on the
    /// waterfall starts at `waterfallTop`, not at the spectrum's bottom.
    public func barGeometry(height: Double) -> BandBarGeometry {
        BandBarGeometry(split: height * spectrumFraction, showsBands: displayChoices.showBandNames,
                        showsModes: displayChoices.showExpectedModes,
                        // By the captured span, not the view, so zooming and
                        // panning never move the waterfall.
                        showsChannels: displayChoices.showChannels && BandBarPlan.us.hasChannels(in: viewport.span))
    }

    /// The mode and filter to use at a place on the band plan bars, or nil
    /// where the plan does not say.
    public func usualListening(at hertz: Double) -> BandPlan.UsualListening? {
        BandPlan.usualListening(at: hertz, policy: privacyPolicy)
    }

    /// Listens at `hertz` with the mode and filter the band plan expects
    /// there, or the current ones where it does not say. Moves the receiver
    /// only when it can't hear that frequency now.
    public func listenAsExpected(at hertz: Double) {
        // The one mode suggestion, from the band plan alone here; it keeps
        // the mode, and says so, where the plan has nothing.
        applyListenSuggestion(Self.suggestListening(estimate: nil, width: nil, at: hertz, usual: usualListening(at: hertz)),
                              at: hertz)
        if canListen(at: hertz) {
            listen(at: hertz)
        } else {
            moveReceiver(toListenAt: hertz)
        }
    }

    /// Why "Listen Here" on the bars would not work at `hertz`, or nil.
    public func listenRefusal(at hertz: Double) -> String? {
        if privacyPolicy.blocksListening, privacyPolicy.blockedBands.contains(where: { $0.lowerHz <= hertz && hertz <= $0.upperHz }) {
            return "Listening is off in private bands."
        }
        if !canListen(at: hertz) && !receiverCanReach(hertz) { return "This source doesn't cover that frequency." }
        return nil
    }
}
#endif

/// The entry whose details are shown, and where it was pointed at.
struct BandBarPick: Equatable {
    var entry: BandBarEntry
    var hertz: Double
    /// Clicked: the details stay until closed.
    var isPinned: Bool

    /// Where "Listen Here" goes: a channel's own frequency, else the place
    /// that was clicked.
    var listenHertz: Double {
        if case .channel(let channel) = entry.role { return channel }
        return hertz
    }
}

#if canImport(MetalKit) && canImport(SwiftUI)
import SIGINTDisplay
import SIGINTIdentify
import SwiftUI

extension BandBarColors.Swatch {
    var color: Color { Color(red: red, green: green, blue: blue) }
}

/// The band plan bars between the spectrum and the waterfall: band names,
/// the modes to expect, then channels. Only drawn here; the overlay above takes the
/// pointer.
struct BandPlanBars: View {
    let controller: StationController
    let pick: BandBarPick?

    private static let background = Color(red: 0.09, green: 0.094, blue: 0.106)
    private static let channelBackground = Color(white: 0.05)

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
                    if let y = bars.top(of: .bands) { drawBands(context, layout, y: CGFloat(y), width: size.width) }
                    if let y = bars.top(of: .modes) { drawModes(context, layout, y: CGFloat(y), width: size.width) }
                    if let y = bars.top(of: .channels) { drawChannels(context, layout, y: CGFloat(y), width: size.width) }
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
        context.draw(Self.text(name, Color(white: 0.77)), at: CGPoint(x: 5, y: y + Self.height / 2 - 0.5), anchor: .leading)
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
        for piece in layout.modePieces {
            let rect = block(piece.lower, piece.upper, y: y)
            context.fill(Path(rect), with: .color(BandBarColors.swatch(piece.entry.family).color))
            if pick?.entry == piece.entry {
                context.stroke(Path(rect.insetBy(dx: 1, dy: 1)), with: .color(.white), lineWidth: 2)
            }
        }
        for block in layout.modes {
            // Dotted edges where the division is voluntary.
            let dotted = block.count == 1 && block.entry.basis == .plan
            var edges = Path()
            for x in [CGFloat(block.lower), CGFloat(block.upper)] {
                edges.move(to: CGPoint(x: x, y: y))
                edges.addLine(to: CGPoint(x: x, y: y + Self.height - 1))
            }
            context.stroke(edges, with: .color(Self.background), style: StrokeStyle(lineWidth: 1, dash: dotted ? [2, 2] : []))
        }
        for x in layout.ruleEdges {
            context.fill(Path(CGRect(x: CGFloat(x) - 2, y: y, width: 4, height: Self.height - 1)), with: .color(.black))
            context.fill(Path(CGRect(x: CGFloat(x) - 1, y: y, width: 2, height: Self.height - 1)), with: .color(.white))
        }
        for block in layout.modes {
            guard let label = block.label else { continue }
            if block.count > 1 {
                // Several colors lie under it.
                let half = label.width / 2 + 5
                context.fill(Path(self.block(label.x - half, label.x + half, y: y).insetBy(dx: 0, dy: 1)), with: .color(Self.background))
            }
            draw(context, label, y: y, color: block.count > 1 ? .white : .black)
        }
        drawTag(context, "Expect", y: y)
    }

    private func drawChannels(_ context: GraphicsContext, _ layout: BandBarLayout, y: CGFloat, width: CGFloat) {
        context.fill(Path(CGRect(x: 0, y: y, width: width, height: Self.height)), with: .color(Self.channelBackground))
        for mark in layout.channels {
            let picked = pick?.entry == mark.entry
            let color: Color = picked ? .white : BandBarColors.swatch(mark.entry.family).color
            let rect = block(mark.lower, mark.upper, y: y)
            if mark.entry.isBoxed, let number = mark.number {
                let box = CGRect(x: CGFloat(number.x - number.width / 2) - 3.5, y: y + 1.5, width: CGFloat(number.width) + 7, height: Self.height - 4)
                context.stroke(Path(box), with: .color(color), lineWidth: 1)
            } else if mark.entry.isMinor {
                // A line as wide as the channel, and a tick where there is no number.
                context.fill(Path(CGRect(x: rect.minX, y: y + Self.height - 4, width: rect.width, height: 2)),
                             with: .color(color.opacity(picked ? 1 : 0.6)))
                if mark.number == nil {
                    context.fill(Path(CGRect(x: rect.midX - 0.75, y: y + 4, width: 1.5, height: Self.height - 6)),
                                 with: .color(color.opacity(picked ? 1 : 0.6)))
                }
            } else {
                var box = rect.insetBy(dx: 0, dy: 1)
                if let number = mark.number, CGFloat(number.width) + 4 > box.width {
                    box = CGRect(x: CGFloat(number.x - number.width / 2) - 2, y: box.minY, width: CGFloat(number.width) + 4, height: box.height)
                }
                context.fill(Path(box), with: .color(color))
            }
        }
        // Text last: a name may cover plain marks.
        for mark in layout.channels {
            if let number = mark.number { draw(context, number, y: mark.entry.isMinor ? y - 1 : y, color: mark.entry.isMinor ? .white : .black) }
            if let name = mark.name {
                let half = name.width / 2 + 3
                context.fill(Path(CGRect(x: CGFloat(name.x - half), y: y, width: CGFloat(half * 2), height: Self.height)),
                             with: .color(Self.channelBackground))
                draw(context, name, y: y, color: BandBarColors.swatch(mark.entry.family).color)
            }
        }
        drawTag(context, "Channel", y: y)
    }

    private static func color(of entry: BandBarEntry) -> Color {
        guard case .band(let kind) = entry.role, let swatch = BandBarColors.swatch(kind: kind) else { return Color(white: 0.33) }
        return swatch.color
    }
}

/// What the bars' colors and lines mean.
struct BandColorKey: View {
    let controller: StationController

    var body: some View {
        GeometryReader { geometry in
            let bars = controller.barGeometry(height: Double(geometry.size.height))
            if controller.showBandColorKey, bars.barsHeight > 0 {
                key.offset(x: 8, y: CGFloat(bars.waterfallTop) + 8)
            }
        }
    }

    private var key: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Expect and Channel").font(.headline)
                    ForEach(BandPlanTable.Family.allCases, id: \.self) { row(BandBarColors.swatch($0)) }
                    Text("White line: FCC rule change")
                    Text("Dotted edge: voluntary plan")
                    Text("Boxed number: GMRS only, not FRS")
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Band").font(.headline)
                    ForEach(BandBarColors.kinds, id: \.kind) { row($0.swatch) }
                }
            }
            Button("Close") { controller.showBandColorKey = false }
        }
        .font(.callout)
        .fixedSize()
        .bandCard()
    }

    private func row(_ swatch: BandBarColors.Swatch) -> some View {
        HStack(spacing: 8) {
            Rectangle().fill(swatch.color).frame(width: 26, height: 12)
            Text(swatch.name)
        }
    }
}

extension View {
    /// The dark panel the bars' details and color key share.
    fileprivate func bandCard() -> some View {
        padding(.horizontal, 13)
            .padding(.vertical, 11)
            .background(Color(red: 0.204, green: 0.212, blue: 0.235), in: RoundedRectangle(cornerRadius: 8))
            .foregroundStyle(Color.white)
            .environment(\.colorScheme, .dark)
            .shadow(color: .black.opacity(0.6), radius: 12, y: 6)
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
        .onChange(of: controller.displayChoices.showChannels) { pick = nil }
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
                let refusal = controller.listenRefusal(at: pick.listenHertz)
                if let refusal { Text(refusal) }
                HStack(spacing: 8) {
                    Button("Listen Here") {
                        controller.listenAsExpected(at: pick.listenHertz)
                        self.pick = nil
                    }
                    .disabled(refusal != nil)
                    .help(listenHelp(pick))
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
        .frame(width: Self.width - 26, alignment: .leading)
        .bandCard()
    }

    private func listenHelp(_ pick: BandBarPick) -> String {
        let place = FrequencyFormatting.string(hertz: pick.listenHertz)
        guard let usual = controller.usualListening(at: pick.listenHertz) else {
            return "Listen at \(place) with the mode and filter you have now. The band plan has no usual mode here."
        }
        let width = FrequencyFormatting.compact(hertz: usual.filterWidth ?? usual.mode.defaultBandwidth)
        return "Listen at \(place) in \(usual.mode.name) with a \(width) filter, as usual for \(usual.entry)."
    }
}
#endif

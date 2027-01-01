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
                        showsChannels: displayChoices.showChannels && bandPlan.bars.hasChannels(in: viewport.span),
                        showsMine: displayChoices.showMine && bandPlan.bars.hasMine(in: viewport.span),
                        showsMemories: displayChoices.showMemories && !memories.onBar(in: viewport.span).isEmpty,
                        // While one is switched on, not only while it runs, so
                        // tuning does not move the waterfall either.
                        showsDecoders: displayChoices.showDecoderMarks && decoders.anyOn)
    }

    /// The marks to draw: none while they are switched off.
    var shownDecoderMarks: [DecoderMark] { displayChoices.showDecoderMarks ? decoders.marks : [] }

    /// The running decoders' name tags on their bar, for a display `width` points wide.
    func decoderTags(width: Double) -> DecoderTagLayout {
        let visible = viewport.visible
        return DecoderTagLayout(marks: shownDecoderMarks, lowHz: visible.lowerBound, highHz: visible.upperBound, width: width,
                                leftEdge: BandBarLayout.tagWidth + 2, showsOutside: true)
    }

    /// The mode and filter to use at a place on the band plan bars, or nil
    /// where the plan does not say.
    public func usualListening(at hertz: Double) -> BandPlan.UsualListening? {
        BandPlan.usualListening(at: hertz, policy: privacyPolicy, table: bandPlan.table)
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

extension BandBarSwatch {
    var color: Color { Color(red: red, green: green, blue: blue) }
}

/// The band plan bars between the spectrum and the waterfall: band names,
/// the modes to expect, channels, the user's own entries, saved memories, then the running decoders. Only drawn here; the overlay above takes the
/// pointer.
struct BandPlanBars: View {
    let controller: StationController
    let pick: BandBarPick?

    var body: some View {
        let visible = controller.viewport.visible
        // Read here, so that a change draws the bars again.
        let place = controller.memories.place
        let memoryPick = controller.memories.pick
        GeometryReader { geometry in
            let bars = controller.barGeometry(height: Double(geometry.size.height))
            if bars.barsHeight > 0 {
                Canvas { context, size in
                    let painter = BandBarPainter(context: context, colors: controller.displayChoices.bandPlanColors, picked: pick?.entry.id)
                    let layout = BandBarLayout(plan: controller.bandPlan.bars, lowHz: visible.lowerBound, highHz: visible.upperBound,
                                               width: Double(size.width), measure: painter.measure)
                    if let y = bars.top(of: .bands) { painter.drawBands(layout, y: CGFloat(y), width: size.width) }
                    if let y = bars.top(of: .modes) { painter.drawModes(layout, y: CGFloat(y), width: size.width) }
                    if let y = bars.top(of: .channels) { painter.drawChannels(layout, y: CGFloat(y), width: size.width) }
                    if let y = bars.top(of: .mine) { painter.drawMine(layout, y: CGFloat(y), width: size.width) }
                    if let y = bars.top(of: .memories) {
                        painter.drawMemories(controller.memoryBarLayout(width: size.width), y: CGFloat(y), width: size.width,
                                             current: place, picked: memoryPick)
                    }
                    if let y = bars.top(of: .decoders) {
                        painter.drawDecoders(controller.decoderTags(width: Double(size.width)).tags, y: CGFloat(y), width: size.width)
                    }
                }
                .accessibilityLabel("Band plan bars")
            }
        }
        .allowsHitTesting(false)
    }
}

/// Draws laid out bars, for the main display and the Band Plan window.
struct BandBarPainter {
    let context: GraphicsContext
    let colors: BandPlanColors
    /// The id of the entry to outline.
    var picked: String?
    /// The ids that keep their colors; nil lights everything.
    var lit: Set<String>?
    var height = CGFloat(BandBarGeometry.barHeight)

    static let background = Color(red: 0.09, green: 0.094, blue: 0.106)
    private static let channelBackground = Color(white: 0.05)
    private static let dim = Color(red: 0.149, green: 0.157, blue: 0.176)
    private static let dimText = Color(white: 0.62)

    /// An entry's color, or gray when it is not lit.
    func fill(_ entry: BandBarEntry) -> Color { isLit(entry) ? colors.swatch(of: entry).color : Self.dim }

    /// The text color on `fill`.
    private func ink(_ entry: BandBarEntry) -> Color { isLit(entry) ? colors.swatch(of: entry).ink.color : Self.dimText }

    /// White with a dark line inside, so it shows on any color.
    private func outline(_ rect: CGRect) {
        context.stroke(Path(rect.insetBy(dx: 1, dy: 1)), with: .color(.white), lineWidth: 2)
        guard rect.width > 6 else { return }
        context.stroke(Path(rect.insetBy(dx: 2.5, dy: 2.5)), with: .color(.black), lineWidth: 1)
    }

    func isLit(_ entry: BandBarEntry) -> Bool { lit?.contains(entry.id) ?? true }

    func measure(_ text: String) -> Double {
        Double(context.resolve(Self.text(text, .white)).measure(in: CGSize(width: 1_000, height: 40)).width)
    }

    /// The thin line that marks an entry the user added or changed.
    private func underline(_ entry: BandBarEntry, _ rect: CGRect, color: Color) {
        guard entry.isOwn else { return }
        context.fill(Path(CGRect(x: rect.minX + 2, y: rect.maxY - 3, width: max(rect.width - 4, 2), height: 1.5)), with: .color(color))
    }

    private static func text(_ string: String, _ color: Color) -> Text {
        Text(string).font(.system(size: 11)).foregroundColor(color)
    }

    private func block(_ lower: Double, _ upper: Double, y: CGFloat) -> CGRect {
        CGRect(x: CGFloat(lower), y: y, width: max(CGFloat(upper - lower), 1), height: height - 1)
    }

    private func draw(_ label: BandBarLayout.Label, y: CGFloat, color: Color) {
        context.draw(Self.text(label.text, color), at: CGPoint(x: CGFloat(label.x), y: y + height / 2 - 0.5), anchor: .center)
    }

    func drawTag(_ name: String, y: CGFloat) {
        context.fill(Path(CGRect(x: 0, y: y, width: CGFloat(BandBarLayout.tagWidth), height: height - 1)),
                     with: .color(Color(white: 0.05)))
        context.draw(Self.text(name, Color(white: 0.77)), at: CGPoint(x: 5, y: y + height / 2 - 0.5), anchor: .leading)
    }

    func drawBands(_ layout: BandBarLayout, y: CGFloat, width: CGFloat) {
        context.fill(Path(CGRect(x: 0, y: y, width: width, height: height)), with: .color(Self.background))
        for band in layout.bands {
            let rect = block(band.lower, band.upper, y: y)
            context.fill(Path(rect), with: .color(fill(band.entry)))
            context.fill(Path(CGRect(x: rect.maxX - 0.5, y: y, width: 1, height: height)), with: .color(.black))
            if picked == band.entry.id { outline(rect) }
            if let label = band.label { draw(label, y: y, color: ink(band.entry)) }
            underline(band.entry, rect, color: ink(band.entry))
        }
        drawTag("Band", y: y)
    }

    func drawModes(_ layout: BandBarLayout, y: CGFloat, width: CGFloat) {
        context.fill(Path(CGRect(x: 0, y: y, width: width, height: height)), with: .color(Self.background))
        for piece in layout.modePieces {
            let rect = block(piece.lower, piece.upper, y: y)
            context.fill(Path(rect), with: .color(fill(piece.entry)))
            underline(piece.entry, rect, color: ink(piece.entry))
            if picked == piece.entry.id { outline(rect) }
        }
        for block in layout.modes {
            // Dotted edges where the division is voluntary.
            let dotted = block.count == 1 && block.entry.basis == .plan
            var edges = Path()
            for x in [CGFloat(block.lower), CGFloat(block.upper)] {
                edges.move(to: CGPoint(x: x, y: y))
                edges.addLine(to: CGPoint(x: x, y: y + height - 1))
            }
            context.stroke(edges, with: .color(Self.background), style: StrokeStyle(lineWidth: 1, dash: dotted ? [2, 2] : []))
        }
        for x in layout.ruleEdges {
            context.fill(Path(CGRect(x: CGFloat(x) - 2, y: y, width: 4, height: height - 1)), with: .color(.black))
            context.fill(Path(CGRect(x: CGFloat(x) - 1, y: y, width: 2, height: height - 1)), with: .color(.white))
        }
        for block in layout.modes {
            guard let label = block.label else { continue }
            if block.count > 1 {
                // Several colors lie under it.
                let half = label.width / 2 + 5
                context.fill(Path(self.block(label.x - half, label.x + half, y: y).insetBy(dx: 0, dy: 1)), with: .color(Self.background))
            }
            draw(label, y: y, color: block.count > 1 ? .white : ink(block.entry))
        }
        drawTag("Expect", y: y)
    }

    func drawChannels(_ layout: BandBarLayout, y: CGFloat, width: CGFloat) {
        context.fill(Path(CGRect(x: 0, y: y, width: width, height: height)), with: .color(Self.channelBackground))
        drawMarks(layout.channels, y: y)
        drawTag("Channel", y: y)
    }

    /// The user's own bands and uses, with their channels on top.
    func drawMine(_ layout: BandBarLayout, y: CGFloat, width: CGFloat) {
        context.fill(Path(CGRect(x: 0, y: y, width: width, height: height)), with: .color(Self.channelBackground))
        for piece in layout.mineBlocks {
            let rect = block(piece.lower, piece.upper, y: y)
            context.fill(Path(rect), with: .color(fill(piece.entry)))
            context.fill(Path(CGRect(x: rect.maxX - 0.5, y: y, width: 1, height: height)), with: .color(.black))
            if picked == piece.entry.id { outline(rect) }
            if let label = piece.label { draw(label, y: y, color: ink(piece.entry)) }
        }
        drawMarks(layout.mineChannels, y: y)
        drawTag("Mine", y: y)
    }

    /// The running decoders' name tags.
    func drawDecoders(_ tags: [DecoderTagLayout.Tag], y: CGFloat, width: CGFloat) {
        context.fill(Path(CGRect(x: 0, y: y, width: width, height: height)), with: .color(Self.channelBackground))
        for tag in tags { DecoderMark.drawTag(context, tag, y: y + 1, height: height - 3) }
        if tags.isEmpty {
            context.draw(Self.text("No decoder has a place to read in this capture", Color(white: 0.77)),
                         at: CGPoint(x: CGFloat(BandBarLayout.tagWidth) + 8, y: y + height / 2 - 0.5), anchor: .leading)
        }
        drawTag("Decode", y: y)
    }

    private func drawMarks(_ marks: [BandBarLayout.Mark], y: CGFloat) {
        for mark in marks {
            let isPicked = picked == mark.entry.id
            let color: Color = isPicked ? .white : isLit(mark.entry) ? colors.swatch(of: mark.entry).color : Color(white: 0.3)
            let rect = block(mark.lower, mark.upper, y: y)
            if mark.entry.isBoxed, let number = mark.number {
                let box = CGRect(x: CGFloat(number.x - number.width / 2) - 3.5, y: y + 1.5, width: CGFloat(number.width) + 7, height: height - 4)
                context.stroke(Path(box), with: .color(color), lineWidth: 1)
            } else if mark.entry.isMinor {
                // A line as wide as the channel, and a tick where there is no number.
                context.fill(Path(CGRect(x: rect.minX, y: y + height - 4, width: rect.width, height: 2)),
                             with: .color(color.opacity(isPicked ? 1 : 0.6)))
                if mark.number == nil {
                    context.fill(Path(CGRect(x: rect.midX - 0.75, y: y + 4, width: 1.5, height: height - 6)),
                                 with: .color(color.opacity(isPicked ? 1 : 0.6)))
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
        for mark in marks {
            if let number = mark.number {
                let onDark = mark.entry.isMinor || !isLit(mark.entry)
                let color: Color = onDark ? .white : picked == mark.entry.id ? .black : ink(mark.entry)
                draw(number, y: mark.entry.isMinor ? y - 1 : y, color: color)
            }
            if let name = mark.name {
                let half = name.width / 2 + 3
                context.fill(Path(CGRect(x: CGFloat(name.x - half), y: y, width: CGFloat(half * 2), height: height)),
                             with: .color(Self.channelBackground))
                draw(name, y: y, color: colors.swatch(of: mark.entry).color)
                // On the user's own bar everything is theirs.
                guard !mark.entry.isAdded else { continue }
                underline(mark.entry, CGRect(x: CGFloat(name.x - name.width / 2), y: y, width: CGFloat(name.width), height: height), color: .white)
            }
        }
    }
}

/// Picks the color scheme for the bars and the Band Plan window. One setting
/// serves both, wherever this is shown. Reads `displayChoices`, not
/// `waterfall`, which Auto range changes many times a second: an open menu
/// could then not be clicked.
struct BandPlanColorsPicker: View {
    let title: String
    let controller: StationController

    var body: some View {
        Picker(title, selection: Binding(get: { controller.displayChoices.bandPlanColors },
                                         set: { controller.waterfall.bandPlanColors = $0 })) {
            ForEach(BandPlanColors.allCases) { Text($0.name).tag($0) }
        }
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
        let colors = controller.displayChoices.bandPlanColors
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Expect and Channel").font(.headline)
                    ForEach(BandPlanColors.families, id: \.self) { row(BandPlanColors.name($0), colors.swatch($0)) }
                    Text("White line: FCC rule change")
                    Text("Dotted edge: voluntary plan")
                    Text("Boxed number: GMRS only, not FRS")
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Band").font(.headline)
                    ForEach(BandPlanColors.kinds, id: \.kind) { kind in
                        if let swatch = colors.swatch(kind: kind.kind) { row(kind.name, swatch) }
                    }
                }
            }
            Button("Close") { controller.showBandColorKey = false }
        }
        .font(.callout)
        .fixedSize()
        .bandCard()
    }

    private func row(_ name: String, _ swatch: BandBarSwatch) -> some View {
        HStack(spacing: 8) {
            Rectangle().fill(swatch.color).frame(width: 26, height: 12)
            Text(name)
        }
    }
}

extension View {
    /// The dark panel the bars' and decoder marks' details and color key share.
    func bandCard() -> some View {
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
                card(pick, BandBarDetails(pick.entry, plan: controller.bandPlan.bars))
                    .offset(x: max(min(x, geometry.size.width - Self.width - 8), 8), y: CGFloat(bars.waterfallTop) + 8)
                    .allowsHitTesting(pick.isPinned)
            }
        }
        .onChange(of: controller.displayChoices.showBandNames) { pick = nil }
        .onChange(of: controller.displayChoices.showExpectedModes) { pick = nil }
        .onChange(of: controller.displayChoices.showChannels) { pick = nil }
        .onChange(of: controller.displayChoices.showMine) { pick = nil }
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

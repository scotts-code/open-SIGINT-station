// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(MetalKit) && canImport(SwiftUI)
import SIGINTCore
import SIGINTDisplay
import SwiftUI

/// Drawn over the waterfall: the time axis, how far back raw IQ reaches,
/// event marks, the selected region with its tool bar, the hover readout and
/// the Live button while scrolled back.
struct HistoryOverlay: View {
    let controller: StationController
    let hover: CGPoint?
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let split = size.height * CGFloat(controller.spectrumFraction)
            ZStack(alignment: .topLeading) {
                // Redrawn every frame so marks and times move with the
                // waterfall line by line.
                TimelineView(.animation) { _ in
                    Canvas { context, canvasSize in
                        let annotations = annotationLayout(size: canvasSize, split: split)
                        drawAnnotationShade(context, layout: annotations)
                        drawZones(context, size: canvasSize, split: split)
                        drawTimeAxis(context, size: canvasSize, split: split)
                        drawSettingsChanges(context, size: canvasSize, split: split)
                        let tag = drawAnnotations(context, layout: annotations)
                        drawEvents(context, size: canvasSize, split: split)
                        drawSelection(context, size: canvasSize, split: split)
                        if controller.boxLabel == nil { drawHover(context, size: canvasSize, split: split, avoiding: tag) }
                        drawBarHover(context, size: canvasSize, split: split)
                        drawLevelPlaneTag(context, size: canvasSize, split: split)
                        // Last, so no other label covers it.
                        drawBoxLabel(context, size: canvasSize, split: split)
                    }
                }
                .allowsHitTesting(false)

                if let anchor = controller.historyAnchor {
                    liveButton(anchor: anchor)
                        .position(x: size.width - 170, y: split + 22)
                }
                if !controller.selections.isEmpty {
                    // While live the boxes scroll down with the waterfall,
                    // so their names and the tool bar are placed afresh.
                    TimelineView(.periodic(from: .now, by: controller.isFollowingLive ? 1.0 / 15 : 1)) { _ in
                        selectionControls(size: size, split: split)
                    }
                }
            }
        }
    }

    /// Every box's name (a click makes that box the active one) and the
    /// active box's tool bar.
    private func selectionControls(size: CGSize, split: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            Color.clear.allowsHitTesting(false)
            ForEach(controller.selections.filter { !$0.isHidden }) { item in
                if let box = visibleRect(of: item.region, size: size, split: split) {
                    SelectionTag(controller: controller, selection: item)
                        .offset(x: min(max(box.minX, 6), size.width - 240), y: max(box.minY, split) + 3)
                }
            }
            if let active = controller.activeSelection, let box = visibleRect(of: active.region, size: size, split: split) {
                SelectionBar(controller: controller, selection: active, width: SelectionBar.width(in: size.width)) { id in
                    openWindow(id: InspectorScene.windowID, value: id)
                }
                .position(barPosition(box: box, size: size))
            }
        }
    }

    /// Where a box is drawn, or nil when it is off screen.
    private func visibleRect(of region: WaterfallRegion, size: CGSize, split: CGFloat) -> CGRect? {
        guard let box = rect(of: region, size: size, split: split), box.maxY > split, box.minY < size.height,
              box.maxX > 0, box.minX < size.width else { return nil }
        return box
    }

    // MARK: Background zones

    /// Background zones as faint teal strips with a dashed edge.
    private func drawZones(_ context: GraphicsContext, size: CGSize, split: CGFloat) {
        let zones = controller.activeBackgroundZones
        guard !zones.isEmpty else { return }
        for zone in zones {
            let x0 = x(of: zone.lowerBound, width: size.width)
            let x1 = x(of: zone.upperBound, width: size.width)
            guard x1 > 0, x0 < size.width else { continue }
            let strip = CGRect(x: x0, y: split, width: max(x1 - x0, 1), height: size.height - split)
            if controller.historySettings.tintOverlays { context.fill(Path(strip), with: .color(Color.teal.opacity(0.10))) }
            context.fill(Path(CGRect(x: x0, y: split, width: max(x1 - x0, 1), height: 3)), with: .color(Color.teal.opacity(0.8)))
            var edges = Path()
            edges.move(to: CGPoint(x: x0, y: split))
            edges.addLine(to: CGPoint(x: x0, y: size.height))
            edges.move(to: CGPoint(x: x1, y: split))
            edges.addLine(to: CGPoint(x: x1, y: size.height))
            context.stroke(edges, with: .color(Color.teal.opacity(0.6)), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
        }
    }

    // MARK: Geometry

    private func y(ofLine number: Int, size: CGSize, split: CGFloat) -> CGFloat? {
        guard let fraction = controller.fraction(ofLine: number) else { return nil }
        return split + CGFloat(fraction) * (size.height - split)
    }

    private func x(of frequency: Double, width: CGFloat) -> CGFloat {
        CGFloat(controller.viewport.fraction(of: frequency)) * width
    }

    private func rect(of region: WaterfallRegion, size: CGSize, split: CGFloat) -> CGRect? {
        guard let top = y(ofLine: region.lines.upperBound, size: size, split: split),
              let bottom = y(ofLine: region.lines.lowerBound - 1, size: size, split: split) else { return nil }
        let x0 = x(of: region.frequency.lowerBound, width: size.width)
        let x1 = x(of: region.frequency.upperBound, width: size.width)
        return CGRect(x: x0, y: top, width: max(x1 - x0, 1), height: max(bottom - top, 1))
    }

    private func barPosition(box: CGRect, size: CGSize) -> CGPoint {
        let half = SelectionBar.width(in: size.width) / 2
        let x = min(max(box.minX + half, half + 4), max(size.width - half - 4, half))
        let below = box.maxY + 8 + SelectionBar.height / 2
        let y = below + SelectionBar.height / 2 < size.height ? below : max(box.minY - 8 - SelectionBar.height / 2, SelectionBar.height / 2)
        return CGPoint(x: x, y: y)
    }

    // MARK: Drawing

    private func label(_ context: GraphicsContext, _ string: String, at point: CGPoint, anchor: UnitPoint,
                       color: Color = .white) {
        let text = context.resolve(Text(string).font(.caption2.monospacedDigit()).foregroundColor(color))
        let measured = text.measure(in: CGSize(width: 400, height: 40))
        let origin = CGPoint(x: point.x - anchor.x * measured.width, y: point.y - anchor.y * measured.height)
        let back = CGRect(origin: origin, size: measured).insetBy(dx: -3, dy: -1)
        context.fill(Path(roundedRect: back, cornerRadius: 3), with: .color(Color.black.opacity(0.65)))
        context.draw(text, at: point, anchor: anchor)
    }

    private func drawTimeAxis(_ context: GraphicsContext, size: CGSize, split: CGFloat) {
        let height = size.height - split
        guard height > 40, let top = controller.topLineNumber else { return }
        // Raw IQ: a green strip down the left edge as far as it reaches.
        let cutoff = controller.firstLineWithoutIQ()
        let iqBottom: CGFloat
        if let cutoff, let edge = y(ofLine: cutoff, size: size, split: split) {
            iqBottom = min(max(edge, split), size.height)
        } else {
            iqBottom = size.height
        }
        context.fill(Path(CGRect(x: 0, y: split, width: 4, height: iqBottom - split)), with: .color(Color.green.opacity(0.85)))
        context.fill(Path(CGRect(x: 0, y: iqBottom, width: 4, height: size.height - iqBottom)), with: .color(Color.gray.opacity(0.6)))
        // The limit's tag goes in front of the times, and a time it would
        // half cover keeps only its tick.
        let limitTag = cutoff != nil && iqBottom > split + 1 ? (iqBottom - 8) ... (iqBottom + 26) : nil
        // Times fixed to their lines, at round clock times: they scroll
        // down with the waterfall, and with it when scrolling the history.
        for tick in controller.timeTicks(height: Double(height)) {
            guard let yy = y(ofLine: tick.line, size: size, split: split), yy >= split, yy <= size.height else { continue }
            var mark = Path()
            mark.move(to: CGPoint(x: 4, y: yy))
            mark.addLine(to: CGPoint(x: 12, y: yy))
            context.stroke(mark, with: .color(Color.white.opacity(0.8)), lineWidth: 1)
            if let limitTag, limitTag.contains(yy) { continue }
            let anchor: UnitPoint = yy < split + 8 ? .topLeading : (yy > size.height - 8 ? .bottomLeading : .leading)
            label(context, HistoryFormat.clock(tick.time), at: CGPoint(x: 14, y: yy), anchor: anchor)
        }
        drawIQLimit(context, size: size, split: split, iqBottom: iqBottom, limited: cutoff != nil)
        if controller.historyAnchor != nil, let newest = controller.displayHistory.newest, let time = controller.time(ofLine: top) {
            label(context, "Paused, " + HistoryFormat.ago(newest.time - time), at: CGPoint(x: 90, y: split + 2),
                  anchor: .topLeading, color: .orange)
        }
    }

    /// A dotted white line where the FFT size, window, averaging, rate,
    /// tuning or gain changed: levels above and below it do not compare.
    /// The raw IQ limit: a thin line across the waterfall with its reach, an
    /// orange strip down the right edge below it, and a banner when the
    /// whole view is below it.
    private func drawIQLimit(_ context: GraphicsContext, size: CGSize, split: CGFloat, iqBottom: CGFloat, limited: Bool) {
        guard limited else { return }
        let reach = HistoryFormat.seconds(controller.iqReach)
        if iqBottom > split + 1 && iqBottom < size.height - 1 {
            var line = Path()
            line.move(to: CGPoint(x: 0, y: iqBottom))
            line.addLine(to: CGPoint(x: size.width, y: iqBottom))
            context.stroke(line, with: .color(Color.black.opacity(0.7)), lineWidth: 4)
            context.stroke(line, with: .color(Color.green), style: StrokeStyle(lineWidth: 1.5, dash: [8, 4]))
            tag(context, "raw IQ limit, \(reach): display data only below", at: CGPoint(x: 8, y: iqBottom + 3),
                anchor: .topLeading, color: .green)
        }
        // The waterfall's colors are never changed: below the limit only the
        // edge strips say so (gray on the left, orange on the right).
        let top = max(iqBottom, split)
        if top < size.height {
            context.fill(Path(CGRect(x: size.width - 4, y: top, width: 4, height: size.height - top)),
                         with: .color(Color.orange.opacity(0.9)))
        }
        if iqBottom <= split + 1 {
            tag(context, "Display data only, no raw IQ (the buffer holds the last \(reach))",
                at: CGPoint(x: size.width / 2, y: split + 26), anchor: .top, color: .orange)
        }
    }

    private func drawSettingsChanges(_ context: GraphicsContext, size: CGSize, split: CGFloat) {
        // Newest first. Changes closer together than a label's height (a
        // tuning drag makes one per retune) share one label, the newest's,
        // with a count, instead of printing over each other.
        var labelY: CGFloat?
        var labelText = ""
        var hidden = 0
        func flush() {
            guard let at = labelY else { return }
            let text = hidden > 0 ? labelText + " (+\(hidden) more)" : labelText
            label(context, text, at: CGPoint(x: size.width - 8, y: at - 2), anchor: .bottomTrailing, color: .white)
        }
        for number in controller.settingsChanges.sorted(by: >) {
            guard let yy = y(ofLine: number, size: size, split: split), yy > split, yy < size.height else { continue }
            var line = Path()
            line.move(to: CGPoint(x: 0, y: yy))
            line.addLine(to: CGPoint(x: size.width, y: yy))
            context.stroke(line, with: .color(Color.white.opacity(0.8)), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
            if let at = labelY, yy - at < 16 {
                hidden += 1
                continue
            }
            flush()
            labelY = yy
            labelText = controller.settingsChangeNotes[number] ?? "settings changed"
            hidden = 0
        }
        flush()
    }

    /// Event marks: a bright dashed line or box over a dark halo, so it
    /// stands out on any color map, with a label tag. The one under the
    /// pointer, or selected, is drawn heavier.
    private func drawEvents(_ context: GraphicsContext, size: CGSize, split: CGFloat) {
        guard controller.historySettings.showEventMarks, let top = controller.topLineNumber else { return }
        let bottom = top - controller.linesOnScreen
        let halo = Color.black.opacity(0.75)
        for event in controller.shownEvents where event.lastLine >= bottom && event.firstLine <= top {
            let color = event.kind.color
            let flashing = controller.flashEventID == event.id
            switch event.kind {
            case .impulse:
                guard let yy = y(ofLine: (event.firstLine + event.lastLine) / 2, size: size, split: split) else { continue }
                let near = hover.map { abs($0.y - yy) <= 4 } ?? false
                let heavy = near || flashing || event.id == controller.selectedEventID
                var line = Path()
                line.move(to: CGPoint(x: 0, y: yy))
                line.addLine(to: CGPoint(x: size.width, y: yy))
                context.stroke(line, with: .color(halo), lineWidth: heavy ? 5 : 3)
                context.stroke(line, with: .color(flashing ? .white : color), style: StrokeStyle(lineWidth: heavy ? 2.5 : 1.2, dash: [6, 4]))
                if yy > split + 10 {
                    tag(context, String(format: "impulse +%.1f dB", event.peakExcessDB), at: CGPoint(x: 90, y: yy - 3),
                        anchor: .bottomLeading, color: color)
                }
                if near, let point = hover { popup(context, for: event, at: point, size: size) }
            case .newCarrier:
                guard let y0 = y(ofLine: event.lastLine, size: size, split: split),
                      let y1 = y(ofLine: event.firstLine, size: size, split: split) else { continue }
                let x0 = x(of: event.frequency.lowerBound, width: size.width) - 4
                let x1 = x(of: event.frequency.upperBound, width: size.width) + 4
                let box = CGRect(x: x0, y: max(y0, split), width: max(x1 - x0, 8), height: max(y1 - max(y0, split), 3))
                let near = hover.map { box.insetBy(dx: -4, dy: -4).contains($0) } ?? false
                let heavy = near || flashing || event.id == controller.selectedEventID
                context.stroke(Path(box), with: .color(halo), lineWidth: heavy ? 5 : 3)
                context.stroke(Path(box), with: .color(flashing ? .white : color), style: StrokeStyle(lineWidth: heavy ? 2.5 : 1.2, dash: [4, 3]))
                tag(context, "carrier " + FrequencyFormatting.string(hertz: event.centerFrequency, decimals: 3),
                    at: CGPoint(x: box.maxX + 3, y: box.minY), anchor: .topLeading, color: color)
                if near, let point = hover { popup(context, for: event, at: point, size: size) }
            }
        }
    }

    // MARK: Recording annotations

    /// Where the recording's annotations lie on the waterfall now; one
    /// without frequency edges spans the whole width.
    private func annotationLayout(size: CGSize, split: CGFloat) -> AnnotationLayout {
        let area = CGRect(x: 0, y: split, width: size.width, height: max(size.height - split, 0))
        var layout = AnnotationLayout(boxes: [], area: area)
        let boxes = controller.annotationBoxes()
        guard !boxes.isEmpty, let annotations = controller.shownAnnotations else { return layout }
        let lineHeight = (size.height - split) / CGFloat(max(controller.linesOnScreen, 1))
        for box in boxes {
            let item = annotations.items[box.index]
            guard let top = y(ofLine: box.topLine, size: size, split: split),
                  let bottom = y(ofLine: box.bottomLine, size: size, split: split) else { continue }
            let y0 = max(top, split)
            let y1 = min(bottom + lineHeight, size.height)
            guard y1 > y0 else { continue }
            var x0: CGFloat = 1
            var x1: CGFloat = size.width - 1
            if let low = item.lowerFrequency, let high = item.upperFrequency {
                x0 = x(of: low, width: size.width)
                x1 = x(of: high, width: size.width)
            }
            guard x1 >= 0, x0 <= size.width else { continue }
            let rect = CGRect(x: x0, y: y0, width: max(x1 - x0, 3), height: max(y1 - y0, 2))
            layout.boxes.append(AnnotationLayout.Box(item: box.index, rect: rect))
        }
        return layout
    }

    /// Grays out the waterfall except the annotation under the pointer.
    private func drawAnnotationShade(_ context: GraphicsContext, layout: AnnotationLayout) {
        guard let point = hover, let box = layout.box(at: point) else { return }
        var path = Path()
        for rect in layout.shade(around: box) { path.addRect(rect) }
        context.fill(path, with: .color(Color(white: 0.3).opacity(0.75)))
    }

    /// A SigMF recording's annotations as thin orange boxes, labeled when
    /// there is room. With the pointer on one, its comment shows and the
    /// others fade. Returns where the comment's tag went, if any.
    private func drawAnnotations(_ context: GraphicsContext, layout: AnnotationLayout) -> CGRect? {
        guard !layout.boxes.isEmpty, let annotations = controller.shownAnnotations else { return nil }
        let color = Color.orange
        let current = hover.flatMap { layout.box(at: $0) }
        for box in layout.boxes where box != current {
            let faded: Double = current == nil ? 1 : 0.35
            context.stroke(Path(box.rect), with: .color(Color.black.opacity(0.6 * faded)), lineWidth: 2.5)
            context.stroke(Path(box.rect), with: .color(color.opacity(faded)), lineWidth: 1)
        }
        guard let hovered = current, let point = hover else {
            var taken: [CGRect] = []
            for box in layout.boxes {
                guard box.rect.height > 14, let label = annotations.items[box.item].label else { continue }
                let text = context.resolve(Text(label).font(.caption2.monospacedDigit().weight(.semibold)).foregroundColor(color))
                let measured = text.measure(in: CGSize(width: 400, height: 40))
                let padded = CGSize(width: measured.width + 6, height: measured.height + 2)
                guard let place = layout.labelPlace(for: box, size: padded, taken: taken) else { continue }
                taken.append(place)
                context.fill(Path(roundedRect: place, cornerRadius: 3), with: .color(Color.black.opacity(0.7)))
                context.draw(text, in: place.insetBy(dx: 3, dy: 1))
            }
            return nil
        }
        context.stroke(Path(hovered.rect), with: .color(Color.black.opacity(0.6)), lineWidth: 4)
        context.stroke(Path(hovered.rect), with: .color(color), lineWidth: 2)
        let text = annotations.items[hovered.item].hoverText
        return text.isEmpty ? nil : hoverTag(context, text, near: point, layout: layout, color: color)
    }

    /// A tag beside the pointer that wraps long lines instead of cutting
    /// them, and stays inside the waterfall. Returns where it went.
    private func hoverTag(_ context: GraphicsContext, _ string: String, near point: CGPoint, layout: AnnotationLayout,
                          color: Color) -> CGRect {
        let text = context.resolve(Text(string).font(.caption2.monospacedDigit().weight(.semibold)).foregroundColor(color))
        let maxWidth = min(320, max(layout.area.width - 24, 80))
        let measured = text.measure(in: CGSize(width: maxWidth, height: .greatestFiniteMagnitude))
        let rect = layout.tagPlace(at: point, size: CGSize(width: measured.width + 8, height: measured.height + 4))
        context.fill(Path(roundedRect: rect, cornerRadius: 4), with: .color(Color.black.opacity(0.85)))
        context.draw(text, in: rect.insetBy(dx: 4, dy: 2))
        return rect
    }

    /// The popup for an event tick under the pointer on the history bar,
    /// at the right edge of the waterfall.
    private func drawBarHover(_ context: GraphicsContext, size: CGSize, split: CGFloat) {
        if let change = controller.barHoverChange {
            let y = split + CGFloat(change.fraction) * (size.height - split)
            let text = context.resolve(Text(changeDescription(line: change.line))
                .font(.caption.monospacedDigit()).foregroundColor(.white))
            let measured = text.measure(in: CGSize(width: 320, height: 200))
            let x = size.width - measured.width - 24
            let top = min(max(y - measured.height / 2, split + 4), size.height - measured.height - 12)
            let rect = CGRect(x: x, y: top, width: measured.width + 12, height: measured.height + 8)
            context.fill(Path(roundedRect: rect, cornerRadius: 5), with: .color(Color.black.opacity(0.85)))
            context.stroke(Path(roundedRect: rect, cornerRadius: 5), with: .color(.white), lineWidth: 1)
            context.draw(text, in: CGRect(x: x + 6, y: top + 4, width: measured.width, height: measured.height))
        }
        guard let hovered = controller.barHoverEvent,
              let event = controller.shownEvents.first(where: { $0.id == hovered.id }) else { return }
        let y = split + CGFloat(hovered.fraction) * (size.height - split)
        popup(context, for: event, at: CGPoint(x: size.width - 4, y: y), size: size)
    }

    /// When a settings-change line is and what changed.
    private func changeDescription(line number: Int) -> String {
        var parts: [String] = []
        if let time = controller.time(ofLine: number) { parts.append(HistoryFormat.clock(time)) }
        parts.append(controller.settingsChangeNotes[number] ?? "settings changed")
        parts.append("Levels above and below this line do not compare.")
        return parts.joined(separator: "\n")
    }

    /// What an event is, beside the pointer.
    private func popup(_ context: GraphicsContext, for event: SpectrumEvent, at point: CGPoint, size: CGSize) {
        let lines = HistoryFormat.describe(event, iq: controller.iqState(of: event))
        let text = context.resolve(Text(lines).font(.caption.monospacedDigit()).foregroundColor(.white))
        let measured = text.measure(in: CGSize(width: 320, height: 200))
        var x = point.x + 14, y = point.y + 14
        if x + measured.width + 12 > size.width { x = point.x - measured.width - 20 }
        if y + measured.height + 10 > size.height { y = point.y - measured.height - 20 }
        let rect = CGRect(x: x, y: y, width: measured.width + 12, height: measured.height + 8)
        context.fill(Path(roundedRect: rect, cornerRadius: 5), with: .color(Color.black.opacity(0.85)))
        context.stroke(Path(roundedRect: rect, cornerRadius: 5), with: .color(event.kind.color), lineWidth: 1)
        context.draw(text, in: CGRect(x: x + 6, y: y + 4, width: measured.width, height: measured.height))
    }

    /// A label on a dark tag.
    private func tag(_ context: GraphicsContext, _ string: String, at point: CGPoint, anchor: UnitPoint, color: Color) {
        let text = context.resolve(Text(string).font(.caption2.monospacedDigit().weight(.semibold)).foregroundColor(color))
        let measured = text.measure(in: CGSize(width: 400, height: 40))
        let x = point.x - anchor.x * measured.width
        let y = point.y - anchor.y * measured.height
        let rect = CGRect(x: x - 3, y: y - 1, width: measured.width + 6, height: measured.height + 2)
        context.fill(Path(roundedRect: rect, cornerRadius: 3), with: .color(Color.black.opacity(0.7)))
        context.draw(text, in: CGRect(x: x, y: y, width: measured.width, height: measured.height))
    }

    private func drawSelection(_ context: GraphicsContext, size: CGSize, split: CGFloat) {
        for item in controller.selections where !item.isHidden {
            let region = item.region
            guard let box = rect(of: region, size: size, split: split) else { continue }
            let active = item.id == controller.activeSelectionID
            let color = item.color
            if active && controller.historySettings.tintOverlays { context.fill(Path(box), with: .color(color.opacity(0.1))) }
            context.stroke(Path(box), with: .color(color.opacity(active ? 1 : 0.8)), lineWidth: active ? 2 : 1)
            guard active else { continue }
            let text = String(format: "%@ to %@, %@ wide, %@", FrequencyFormatting.string(hertz: region.frequency.lowerBound, decimals: 3),
                              FrequencyFormatting.string(hertz: region.frequency.upperBound, decimals: 3),
                              region.widthText, HistoryFormat.clock(region.time.lowerBound))
            label(context, text, at: CGPoint(x: box.minX, y: max(box.minY - 2, split + 2)), anchor: .bottomLeading, color: color)
        }
    }

    /// A small tag in the spectrum's lower right corner when readouts are
    /// calibrated, saying whether they are at the antenna or RX input.
    private func drawLevelPlaneTag(_ context: GraphicsContext, size: CGSize, split: CGFloat) {
        guard split > 30, let tag = controller.levelPlaneTag else { return }
        label(context, tag, at: CGPoint(x: size.width - 6, y: split - 4), anchor: .bottomTrailing,
              color: .white.opacity(0.75))
    }

    /// How much the box being drawn covers.
    private func drawBoxLabel(_ context: GraphicsContext, size: CGSize, split: CGFloat) {
        guard let label = controller.boxLabel else { return }
        let text = context.resolve(Text(label.text).font(.callout.monospacedDigit().bold()).foregroundColor(Color.yellow))
        let measured = text.measure(in: CGSize(width: 400, height: 40))
        // The Live button is a control on top of this drawing.
        let live = controller.historyAnchor == nil ? nil : CGRect(x: size.width - 300, y: split, width: 260, height: 44)
        let place = label.place(size: CGSize(width: measured.width + 8, height: measured.height + 4),
                                area: CGRect(x: 0, y: split, width: size.width, height: size.height - split), avoiding: live)
        context.fill(Path(roundedRect: place, cornerRadius: 3), with: .color(Color.black.opacity(0.9)))
        context.draw(text, in: place.insetBy(dx: 4, dy: 2))
    }

    private func drawHover(_ context: GraphicsContext, size: CGSize, split: CGFloat, avoiding tag: CGRect?) {
        guard let point = hover, point.x >= 0, point.x <= size.width, point.y >= 0, point.y <= size.height else { return }
        let frequency = controller.viewport.frequency(atFraction: Double(point.x / max(size.width, 1)))
        let decimals = controller.captureCenter == nil ? 1 : 4
        var lines = [FrequencyFormatting.string(hertz: frequency, decimals: decimals)]
        if point.y > split {
            let fraction = Double((point.y - split) / max(size.height - split, 1))
            if let number = controller.lineNumber(atFraction: fraction), let stored = controller.displayHistory.line(number: number) {
                let line = stored.placed(followingTuning: controller.waterfall.historyFollowsTuning,
                                         currentCenter: controller.captureCenter)
                lines.insert(HistoryFormat.clock(line.time), at: 0)
                if let level = line.level(at: frequency) { lines.append(controller.levelText(dBFS: Double(level), atHz: frequency)) }
            }
        } else if let level = spectrumLevel(at: frequency) {
            lines.append(controller.levelText(dBFS: Double(level), atHz: frequency))
        }
        var cross = Path()
        cross.move(to: CGPoint(x: point.x, y: 0))
        cross.addLine(to: CGPoint(x: point.x, y: size.height))
        if point.y > split {
            cross.move(to: CGPoint(x: 0, y: point.y))
            cross.addLine(to: CGPoint(x: size.width, y: point.y))
        }
        context.stroke(cross, with: .color(Color.white.opacity(0.35)), lineWidth: 1)
        if let tag {
            let text = context.resolve(Text(lines.joined(separator: "  ")).font(.caption2.monospacedDigit()).foregroundColor(.white))
            let measured = text.measure(in: CGSize(width: 400, height: 40))
            let place = AnnotationLayout.readoutPlace(at: point, size: CGSize(width: measured.width + 6, height: measured.height + 2),
                                                      tag: tag, bounds: CGRect(origin: .zero, size: size))
            context.fill(Path(roundedRect: place, cornerRadius: 3), with: .color(Color.black.opacity(0.65)))
            context.draw(text, in: place.insetBy(dx: 3, dy: 1))
            return
        }
        let flip = point.x > size.width - 160
        label(context, lines.joined(separator: "  "), at: CGPoint(x: point.x + (flip ? -10 : 10), y: point.y + 12),
              anchor: flip ? .topTrailing : .topLeading)
    }

    private func spectrumLevel(at frequency: Double) -> Float? {
        let spectrum = controller.spectrum
        let span = controller.viewport.span
        let width = span.upperBound - span.lowerBound
        guard !spectrum.isEmpty, width > 0, span.contains(frequency) else { return nil }
        let index = min(Int((frequency - span.lowerBound) / width * Double(spectrum.count)), spectrum.count - 1)
        return spectrum[index]
    }

    private func liveButton(anchor: Int) -> some View {
        Button {
            controller.goLive()
        } label: {
            // Says how far behind live the view is, and with a green dot
            // whether new lines are still arriving, so a scrolled-back view
            // is never mistaken for a stopped waterfall.
            TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                let now = Date().timeIntervalSinceReferenceDate
                let newest = controller.displayHistory.newest?.time
                let arriving = newest.map { now - $0 < 2 } ?? false
                let behind = newest.flatMap { n in controller.time(ofLine: anchor).map { n - $0 } } ?? 0
                HStack(spacing: 6) {
                    Circle()
                        .fill(arriving ? Color.green : Color.gray)
                        .frame(width: 8, height: 8)
                    Label("Live", systemImage: "arrow.up.to.line")
                    if behind >= 1 {
                        Text(HistoryFormat.ago(behind).replacingOccurrences(of: " ago", with: " of new lines"))
                            .font(.caption.monospacedDigit())
                    }
                }
            }
                .font(.callout.weight(.semibold))
                .foregroundStyle(Color.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(Capsule().fill(Color.blue))
                .overlay(Capsule().stroke(Color.white.opacity(0.8), lineWidth: 1))
                .shadow(color: .black.opacity(0.6), radius: 3)
        }
        .buttonStyle(.plain)
        .help("Back to the newest line (End). The dot is green while new lines are arriving; the time is how much has arrived since the line at the top.")
    }
}

/// The tool bar under a selected region: how much raw signal it has, and
/// what to do with it.
struct SelectionBar: View {
    let controller: StationController
    let selection: WaterfallSelection
    let width: CGFloat
    let openInspector: (Int) -> Void
    static let height: CGFloat = 104

    /// Narrower on a narrow waterfall, where some buttons move to a menu.
    static func width(in available: CGFloat) -> CGFloat { min(680, max(available - 8, 460)) }

    var body: some View {
        let region = selection.region
        let coverage = controller.coverage(of: region)
        let hasIQ = coverage.state != .displayOnly
        VStack(alignment: .leading, spacing: 6) {
            Text(controller.signalSummary(of: selection) + (hasIQ ? "" : " Track Sweep still works; a longer Raw IQ buffer keeps the signal for full analysis."))
                .font(.caption)
                .foregroundStyle(coverage.state == .full ? Color.green : Color.orange)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            if let track = controller.sweepTrack, track.region == region {
                Text(track.summary)
                    .font(.caption.monospacedDigit())
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            HStack(spacing: 8) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        mainButtons(region, hasIQ: hasIQ)
                        moreButtons(region)
                    }
                    HStack(spacing: 8) {
                        mainButtons(region, hasIQ: hasIQ)
                        Menu("More") { moreButtons(region) }.fixedSize()
                    }
                }
                Spacer(minLength: 0)
                Button {
                    controller.hideSelection(id: selection.id)
                } label: {
                    Image(systemName: "xmark")
                }
                .accessibilityLabel("Hide selection")
                .help("Hides \(selection.name) and keeps its raw signal. Analysis > Selections shows it again or deletes it.")
                .keyboardShortcut(.cancelAction)
            }
        }
        .padding(8)
        .frame(width: width, height: Self.height)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(white: 0.12).opacity(0.95)))
        .environment(\.colorScheme, .dark)
    }

    @ViewBuilder
    private func mainButtons(_ region: WaterfallRegion, hasIQ: Bool) -> some View {
        Button("Inspect") { openInspector(controller.openInspector(for: region)) }
            .disabled(!hasIQ)
            .help("Opens the region in its own window, zoomed, with measurements and its modulation spectrum.")
        RadarAnalysisButton(controller: controller, id: selection.id)
        Button("Save as SigMF") { Task { await controller.saveSelection() } }
            .disabled(!hasIQ)
    }

    @ViewBuilder
    private func moreButtons(_ region: WaterfallRegion) -> some View {
        Button("Track Sweep") { Task { await controller.trackSweep(region) } }
            .help("Measures a sweep's rate, start and stop from the display data, even after the raw signal has left the IQ buffer.")
        Button("Add as Background Zone") { controller.addSelectionAsBackgroundZone() }
            .help("Uses the box's frequency range as a signal-free zone for the trace, impulse marks and modulation spectrum.")
    }
}
#endif

// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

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
            // Everything here is on the waterfall, so `split` is its top,
            // below the band plan bars; only the level plane's tag belongs
            // to the spectrum.
            let bars = controller.barGeometry(height: Double(size.height))
            let split = CGFloat(bars.waterfallTop)
            ZStack(alignment: .topLeading) {
                // Redrawn with the waterfall so marks and times move with it
                // line by line.
                FollowsWaterfall(redraw: controller.waterfallRedraw) { redraw in
                    Canvas { context, canvasSize in
                        let _ = redraw.count
                        let annotations = annotationLayout(size: canvasSize, split: split)
                        drawAnnotationShade(context, layout: annotations)
                        drawZones(context, size: canvasSize, split: split)
                        // The Live button, the boxes' names and the tool
                        // bar keep their places; each label after them
                        // steps aside from what is already there.
                        let marks = selectionMarks(context, size: canvasSize, split: split)
                        var taken = marks.flatMap(\.labels)
                        if let live = liveButtonRect(size: canvasSize, split: split) { taken.append(live) }
                        if let bar = activeBarPlace(size: canvasSize, split: split) { taken.append(bar.frame) }
                        let limit = iqLimitLabel(context, size: canvasSize, split: split, avoiding: taken)
                        if let limit { taken.append(limit.place) }
                        drawTimeAxis(context, size: canvasSize, split: split, avoiding: taken)
                        drawSettingsChanges(context, size: canvasSize, split: split, avoiding: taken)
                        let tag = drawAnnotations(context, layout: annotations, obstacles: taken)
                        drawEvents(context, size: canvasSize, split: split, avoiding: taken)
                        // Over the annotations' outlines.
                        if let limit { draw(context, limit) }
                        drawSelection(context, marks: marks)
                        let onBars = hover.map { bars.bar(at: Double($0.y)) != nil } ?? false
                        if controller.boxLabel == nil, !onBars {
                            drawHover(context, size: canvasSize, split: split, avoiding: tag, obstacles: taken)
                        }
                        drawBarHover(context, size: canvasSize, split: split)
                        drawLevelPlaneTag(context, size: canvasSize, split: CGFloat(bars.split))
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
            .onChange(of: size, initial: true) { controller.mainDisplaySize = (Double(size.width), Double(size.height)) }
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
                        .offset(nameOffset(box: box, size: size, split: split))
                }
            }
            if let active = controller.activeSelection, let bar = activeBarPlace(size: size, split: split) {
                SelectionBar(controller: controller, selection: active, width: bar.frame.width) { id in
                    openWindow(id: InspectorScene.windowID, value: id)
                }
                // As tall as its content, kept against the box.
                .frame(height: bar.frame.height, alignment: bar.atTop ? .top : .bottom)
                .position(x: bar.frame.midX, y: bar.frame.midY)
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

    /// Where the active box's tool bar goes, if the box is on screen.
    private func activeBarPlace(size: CGSize, split: CGFloat) -> (frame: CGRect, atTop: Bool)? {
        // The details pane has its buttons while it is open.
        guard !controller.layout.showsDetails, let active = controller.activeSelection, !active.isHidden,
              let box = visibleRect(of: active.region, size: size, split: split) else { return nil }
        let corner = nameOffset(box: box, size: size, split: split)
        let name = CGRect(x: corner.width, y: corner.height, width: 234, height: 18)
        let details = detailsPlace(box: box, name: name, text: CGSize(width: 334, height: 14), size: size, split: split)
        // The markers' readout is at the foot of the spectrum.
        let top = controller.markers.isEmpty ? 0 : split
        return AnnotationLayout.barPlace(size: CGSize(width: SelectionBar.width(in: size.width),
                                                      height: SelectionBar.height(in: size.width, result: controller.decoders.boxResults[active.id])),
                                         box: box, labels: [name, details], live: liveButtonRect(size: size, split: split), view: size, top: top)
    }

    /// Where the active box's frequencies and time go: above the box, or
    /// below its name where there is no room or the Live button is.
    private func detailsPlace(box: CGRect, name: CGRect, text: CGSize, size: CGSize, split: CGFloat) -> CGRect {
        var place = CGRect(x: min(max(box.minX, 4), max(size.width - text.width - 10, 4)), y: box.minY - 4 - text.height,
                           width: text.width + 6, height: text.height + 2)
        let covered = liveButtonRect(size: size, split: split).map { $0.intersects(place) } ?? false
        if place.minY < split + 2 || covered { place.origin.y = name.maxY + 3 }
        return place
    }

    /// Where the Live button is, while there is one.
    private func liveButtonRect(size: CGSize, split: CGFloat) -> CGRect? {
        controller.historyAnchor == nil ? nil : CGRect(x: size.width - 300, y: split, width: 260, height: 40)
    }

    /// Where a box's name goes: in its top left corner, or below the Live
    /// button when that is in the way.
    private func nameOffset(box: CGRect, size: CGSize, split: CGFloat) -> CGSize {
        let x = min(max(box.minX, 6), size.width - 240)
        let y = max(box.minY, split) + 3
        if let live = liveButtonRect(size: size, split: split), live.intersects(CGRect(x: x, y: y, width: 234, height: 18)) {
            return CGSize(width: x, height: live.maxY + 3)
        }
        return CGSize(width: x, height: y)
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

    /// Where the raw IQ ends on the waterfall, and whether it ends at all.
    private func iqLimit(size: CGSize, split: CGFloat) -> (bottom: CGFloat, limited: Bool) {
        guard let cutoff = controller.firstLineWithoutIQ() else { return (size.height, false) }
        guard let edge = y(ofLine: cutoff, size: size, split: split) else { return (size.height, true) }
        return (min(max(edge, split), size.height), true)
    }

    private func drawTimeAxis(_ context: GraphicsContext, size: CGSize, split: CGFloat, avoiding taken: [CGRect]) {
        let height = size.height - split
        guard height > 40, controller.topLineNumber != nil else { return }
        // Raw IQ: a green strip down the left edge as far as it reaches.
        let limit = iqLimit(size: size, split: split)
        let iqBottom = limit.bottom
        context.fill(Path(CGRect(x: 0, y: split, width: 4, height: iqBottom - split)), with: .color(Color.green.opacity(0.85)))
        context.fill(Path(CGRect(x: 0, y: iqBottom, width: 4, height: size.height - iqBottom)), with: .color(Color.gray.opacity(0.6)))
        // Times fixed to their lines, at round clock times: they scroll
        // down with the waterfall, and with it when scrolling the history.
        // A time that something else would half cover keeps only its tick.
        for tick in controller.timeTicks(height: Double(height)) {
            guard let yy = y(ofLine: tick.line, size: size, split: split), yy >= split, yy <= size.height else { continue }
            var mark = Path()
            mark.move(to: CGPoint(x: 4, y: yy))
            mark.addLine(to: CGPoint(x: 12, y: yy))
            context.stroke(mark, with: .color(Color.white.opacity(0.8)), lineWidth: 1)
            let anchor: UnitPoint = yy < split + 8 ? .topLeading : (yy > size.height - 8 ? .bottomLeading : .leading)
            let covers = CGRect(x: 11, y: yy - 8 - (anchor.y - 0.5) * 16, width: 60, height: 16)
            if taken.contains(where: { $0.intersects(covers) }) { continue }
            label(context, controller.clockText(tick.time, onLine: tick.line), at: CGPoint(x: 14, y: yy), anchor: anchor)
        }
        // (How far back a paused view is: the Live button says it.)
        if limit.limited { drawIQLimit(context, size: size, split: split, iqBottom: iqBottom) }
    }

    /// The raw IQ limit: a thin line across the waterfall, and an orange
    /// strip down the right edge below it.
    private func drawIQLimit(_ context: GraphicsContext, size: CGSize, split: CGFloat, iqBottom: CGFloat) {
        if iqBottom > split + 1 && iqBottom < size.height - 1 {
            var line = Path()
            line.move(to: CGPoint(x: 0, y: iqBottom))
            line.addLine(to: CGPoint(x: size.width, y: iqBottom))
            context.stroke(line, with: .color(Color.black.opacity(0.7)), lineWidth: 4)
            context.stroke(line, with: .color(Color.green), style: StrokeStyle(lineWidth: 1.5, dash: [8, 4]))
        }
        // The waterfall's colors are never changed: below the limit only the
        // edge strips say so (gray on the left, orange on the right).
        let top = max(iqBottom, split)
        if top < size.height {
            context.fill(Path(CGRect(x: size.width - 4, y: top, width: 4, height: size.height - top)),
                         with: .color(Color.orange.opacity(0.9)))
        }
    }

    /// Text on a dark tag, and where it goes.
    private struct PlacedTag {
        var text: GraphicsContext.ResolvedText
        var place: CGRect
        var opacity = 0.7
    }

    private func draw(_ context: GraphicsContext, _ tag: PlacedTag) {
        context.fill(Path(roundedRect: tag.place, cornerRadius: 3), with: .color(Color.black.opacity(tag.opacity)))
        context.draw(tag.text, in: tag.place.insetBy(dx: 3, dy: 1))
    }

    /// What the raw IQ limit means: beside its line, or as a banner when the
    /// whole view is below it. Nil without a limit on screen, or when other
    /// things leave no room by the line.
    private func iqLimitLabel(_ context: GraphicsContext, size: CGSize, split: CGFloat, avoiding taken: [CGRect]) -> PlacedTag? {
        guard size.height - split > 40, controller.topLineNumber != nil else { return nil }
        let limit = iqLimit(size: size, split: split)
        guard limit.limited, limit.bottom < size.height - 1 else { return nil }
        let reach = HistoryFormat.seconds(controller.iqReach)
        let banner = limit.bottom <= split + 1
        let string: String
        if controller.pausedShortfall == .limit {
            let most = HistorySettings.pausedLimitText(controller.historySettings.pausedLimitGB)
            string = banner ? "Display data only, no raw IQ (\(most) pause limit reached)" : "raw IQ limit, \(most) while paused: display data only below"
        } else if controller.pausedSignals.isEmpty {
            string = banner ? "Display data only, no raw IQ (the buffer holds the last \(reach))" : "raw IQ limit, \(reach): display data only below"
        } else {
            string = banner ? "Display data only, no raw IQ" : "raw IQ limit: display data only below"
        }
        let text = context.resolve(Text(string).font(.caption2.monospacedDigit().weight(.semibold)).foregroundColor(banner ? Color.orange : Color.green))
        let measured = text.measure(in: CGSize(width: 400, height: 40))
        let padded = CGSize(width: measured.width + 6, height: measured.height + 2)
        var places: [CGRect] = []
        if banner {
            let x = max((size.width - padded.width) / 2, 0)
            for row in 0 ..< 8 {
                places.append(CGRect(origin: CGPoint(x: x, y: split + 25 + CGFloat(row) * 20), size: padded))
            }
        } else {
            for x in [5, (size.width - padded.width) / 2, size.width - padded.width - 8] {
                places.append(CGRect(origin: CGPoint(x: x, y: limit.bottom + 2), size: padded))
                places.append(CGRect(origin: CGPoint(x: x, y: limit.bottom - 3 - padded.height), size: padded))
            }
        }
        let waterfall = CGRect(x: 0, y: split, width: size.width, height: size.height - split)
        return AnnotationLayout.firstFree(places, in: waterfall, avoiding: taken).map { PlacedTag(text: text, place: $0, opacity: 0.85) }
    }

    /// A dotted white line where the FFT size, window, averaging, rate,
    /// tuning or gain changed: levels above and below it do not compare.
    /// Also where a recording was moved or started over: its times do not
    /// carry on across it.
    private func drawSettingsChanges(_ context: GraphicsContext, size: CGSize, split: CGFloat, avoiding taken: [CGRect]) {
        // Newest first. Changes closer together than a label's height (a
        // tuning drag makes one per retune) share one label, the newest's,
        // with a count, instead of printing over each other.
        var labelY: CGFloat?
        var labelText = ""
        var hidden = 0
        func flush() {
            guard let at = labelY else { return }
            let text = hidden > 0 ? labelText + " (+\(hidden) more)" : labelText
            sideLabel(context, text, x: size.width - 8, trailing: true, line: at, size: size, split: split, avoiding: taken)
        }
        for number in (controller.settingsChanges + controller.recordingStartLines).sorted(by: >) {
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

    /// A label just above a line across the waterfall, or below it where
    /// something else is. Left out when both are taken.
    private func sideLabel(_ context: GraphicsContext, _ string: String, x: CGFloat, trailing: Bool, line: CGFloat, color: Color = .white,
                           size: CGSize, split: CGFloat, avoiding taken: [CGRect]) {
        let text = context.resolve(Text(string).font(.caption2.monospacedDigit().weight(.semibold)).foregroundColor(color))
        let measured = text.measure(in: CGSize(width: 400, height: 40))
        let padded = CGSize(width: measured.width + 6, height: measured.height + 2)
        let left = trailing ? x - padded.width : x
        let places = [line - 2 - padded.height, line + 2].map { CGRect(origin: CGPoint(x: left, y: $0), size: padded) }
        let view = CGRect(x: 0, y: split, width: size.width, height: size.height - split)
        guard let place = AnnotationLayout.firstFree(places, in: view, avoiding: taken) else { return }
        draw(context, PlacedTag(text: text, place: place))
    }

    /// Event marks: a bright dashed line or box over a dark halo, so it
    /// stands out on any color map, with a label tag. The one under the
    /// pointer, or selected, is drawn heavier.
    private func drawEvents(_ context: GraphicsContext, size: CGSize, split: CGFloat, avoiding taken: [CGRect]) {
        guard controller.historySettings.showEventMarks, let top = controller.topLineNumber else { return }
        let bottom = top - controller.linesOnScreen
        let halo = Color.black.opacity(0.75)
        let shown = controller.shownEvents.filter { $0.lastLine >= bottom && $0.firstLine <= top }
        drawImpulses(context, shown.filter { $0.kind == .impulse }, size: size, split: split, avoiding: taken)
        for event in shown {
            let color = event.kind.color
            let flashing = controller.flashEventID == event.id
            switch event.kind {
            case .impulse:
                continue
            case .burstySignal:
                // An outline round the whole run, named inside it.
                guard let y0 = y(ofLine: event.lastLine, size: size, split: split),
                      let y1 = y(ofLine: event.firstLine, size: size, split: split) else { continue }
                let x0 = x(of: event.frequency.lowerBound, width: size.width)
                let x1 = x(of: event.frequency.upperBound, width: size.width)
                let boxTop = max(y0, split)
                let box = CGRect(x: x0, y: boxTop, width: max(x1 - x0, 8), height: max(y1 - boxTop, 3))
                // Only along its edge: it can fill the display.
                let near = hover.map { box.insetBy(dx: -4, dy: -4).contains($0) && !box.insetBy(dx: 4, dy: 4).contains($0) } ?? false
                let heavy = near || flashing || event.id == controller.selectedEventID
                context.stroke(Path(box), with: .color(halo), lineWidth: heavy ? 5 : 3)
                context.stroke(Path(box), with: .color(flashing ? .white : color), style: StrokeStyle(lineWidth: heavy ? 2.5 : 1.2, dash: [8, 4]))
                if box.maxX > 90, box.minX < size.width {
                    let name = event.bursts?.fillsSpan == true ? "across the whole span: " : "bursty signal, "
                    sideLabel(context, name + HistoryFormat.bursts(event), x: max(box.minX + 6, 87), trailing: false,
                              line: box.minY, color: color, size: size, split: split, avoiding: taken)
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

    /// Impulses: a dashed line and label each, or for a crowded run its first
    /// and last line, a tick at both sides for each one between, and one
    /// label with the count. The one under the pointer, selected or flashing
    /// always gets its whole line.
    private func drawImpulses(_ context: GraphicsContext, _ events: [SpectrumEvent], size: CGSize, split: CGFloat,
                              avoiding taken: [CGRect]) {
        let marks: [(event: SpectrumEvent, y: CGFloat)] = events.compactMap { event in
            guard let yy = y(ofLine: (event.firstLine + event.lastLine) / 2, size: size, split: split),
                  yy >= split, yy <= size.height else { return nil }
            return (event, yy)
        }
        let color = SpectrumEventKind.impulse.color
        let halo = Color.black.opacity(0.75)
        // Only the nearest: in a crowded run several are within reach.
        let near: Int? = hover.flatMap { point -> Int? in
            guard let closest = marks.min(by: { abs($0.y - point.y) < abs($1.y - point.y) }),
                  abs(closest.y - point.y) <= 4 else { return nil }
            return closest.event.id
        }
        // As far apart as a label is tall.
        for group in MarkGroup.groups(at: marks.map { Double($0.y) }, gap: 16) {
            let crowded = group.members.count > 2
            for (position, index) in group.members.enumerated() {
                let (event, yy) = marks[index]
                let flashing = controller.flashEventID == event.id
                let heavy = near == event.id || flashing || event.id == controller.selectedEventID
                let whole = heavy || !crowded || position == 0 || position == group.members.count - 1
                var line = Path()
                if whole {
                    // Right of the clock times, so they stay readable.
                    line.move(to: CGPoint(x: 74, y: yy))
                    line.addLine(to: CGPoint(x: size.width, y: yy))
                } else {
                    line.move(to: CGPoint(x: 74, y: yy))
                    line.addLine(to: CGPoint(x: 86, y: yy))
                    line.move(to: CGPoint(x: size.width - 18, y: yy))
                    line.addLine(to: CGPoint(x: size.width - 6, y: yy))
                }
                context.stroke(line, with: .color(halo), lineWidth: heavy ? 5 : 3)
                context.stroke(line, with: .color(flashing ? .white : color),
                               style: StrokeStyle(lineWidth: heavy ? 2.5 : 1.2, dash: whole ? [6, 4] : []))
            }
            let strongest = group.members.map { marks[$0].event.peakExcessDB }.max() ?? 0
            let text = group.members.count == 1 ? String(format: "impulse +%.1f dB", strongest)
                : String(format: "%d impulses, up to +%.1f dB", group.members.count, strongest)
            sideLabel(context, text, x: 87, trailing: false, line: CGFloat(group.top), color: color,
                      size: size, split: split, avoiding: taken)
        }
        if let point = hover, let mark = marks.first(where: { $0.event.id == near }) {
            popup(context, for: mark.event, at: point, size: size)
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
    private func drawAnnotations(_ context: GraphicsContext, layout: AnnotationLayout, obstacles: [CGRect]) -> CGRect? {
        guard !layout.boxes.isEmpty, let annotations = controller.shownAnnotations else { return nil }
        let color = Color.orange
        let current = hover.flatMap { layout.box(at: $0) }
        for box in layout.boxes where box != current {
            let faded: Double = current == nil ? 1 : 0.35
            context.stroke(Path(box.rect), with: .color(Color.black.opacity(0.6 * faded)), lineWidth: 2.5)
            context.stroke(Path(box.rect), with: .color(color.opacity(faded)), lineWidth: 1)
        }
        guard let hovered = current, let point = hover else {
            var taken = obstacles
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
        return text.isEmpty ? nil : hoverTag(context, text, near: point, layout: layout, obstacles: obstacles, color: color)
    }

    /// A tag beside the pointer that wraps long lines instead of cutting
    /// them, and stays inside the waterfall. Returns where it went.
    private func hoverTag(_ context: GraphicsContext, _ string: String, near point: CGPoint, layout: AnnotationLayout,
                          obstacles: [CGRect], color: Color) -> CGRect {
        let text = context.resolve(Text(string).font(.caption2.monospacedDigit().weight(.semibold)).foregroundColor(color))
        let maxWidth = min(320, max(layout.area.width - 24, 80))
        let measured = text.measure(in: CGSize(width: maxWidth, height: .greatestFiniteMagnitude))
        let tagSize = CGSize(width: measured.width + 8, height: measured.height + 4)
        let rect = AnnotationLayout.clearPlace(at: point, size: tagSize, bounds: layout.area, avoiding: obstacles)
            ?? layout.tagPlace(at: point, size: tagSize)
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
        if let clock = controller.clockText(ofLine: number) { parts.append(clock) }
        parts.append(controller.settingsChangeNotes[number] ?? "settings changed")
        if !controller.playbackJumpLines.contains(number) { parts.append("Levels above and below this line do not compare.") }
        return parts.joined(separator: "\n")
    }

    /// What an event is, beside the pointer.
    private func popup(_ context: GraphicsContext, for event: SpectrumEvent, at point: CGPoint, size: CGSize) {
        let lines = HistoryFormat.describe(event, iq: controller.iqState(of: event), clock: controller.clockText(startOf: event))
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

    /// A box as drawn: its outline and where its labels are.
    private struct SelectionMark {
        var item: WaterfallSelection
        var box: CGRect
        /// Its name, a button drawn by `selectionControls`.
        var name: CGRect
        /// The active box's frequencies and time.
        var details: (text: GraphicsContext.ResolvedText, place: CGRect)?

        var labels: [CGRect] { [name] + (details.map { [$0.place] } ?? []) }
    }

    private func selectionMarks(_ context: GraphicsContext, size: CGSize, split: CGFloat) -> [SelectionMark] {
        controller.selections.filter { !$0.isHidden }.compactMap { item -> SelectionMark? in
            let region = item.region
            guard let box = visibleRect(of: region, size: size, split: split) else { return nil }
            let title = context.resolve(Text(SelectionTag.title(item, controller: controller)).font(SelectionTag.font))
                .measure(in: CGSize(width: 400, height: 40))
            let corner = nameOffset(box: box, size: size, split: split)
            let name = CGRect(x: corner.width, y: corner.height, width: title.width + 10, height: title.height + 2)
            var mark = SelectionMark(item: item, box: box, name: name)
            guard item.id == controller.activeSelectionID else { return mark }
            let string = String(format: "%@, %@ wide, %@",
                                StationController.edgesText(region.frequency, visibleWidth: controller.viewport.visibleWidth),
                                region.widthText, controller.clockText(startOf: region))
            let text = context.resolve(Text(string).font(.caption2.monospacedDigit()).foregroundColor(item.color))
            let measured = text.measure(in: CGSize(width: 400, height: 40))
            let place = detailsPlace(box: box, name: name, text: measured, size: size, split: split)
            mark.details = (text, place)
            return mark
        }
    }

    private func drawSelection(_ context: GraphicsContext, marks: [SelectionMark]) {
        for mark in marks {
            let active = mark.item.id == controller.activeSelectionID
            let color = mark.item.color
            if active && controller.historySettings.tintOverlays { context.fill(Path(mark.box), with: .color(color.opacity(0.1))) }
            context.stroke(Path(mark.box), with: .color(color.opacity(active ? 1 : 0.8)), lineWidth: active ? 2 : 1)
            guard let details = mark.details else { continue }
            context.fill(Path(roundedRect: details.place, cornerRadius: 3), with: .color(Color.black.opacity(0.65)))
            context.draw(details.text, in: details.place.insetBy(dx: 3, dy: 1))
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
        let live = liveButtonRect(size: size, split: split)
        let place = label.place(size: CGSize(width: measured.width + 8, height: measured.height + 4),
                                area: CGRect(x: 0, y: split, width: size.width, height: size.height - split), avoiding: live)
        context.fill(Path(roundedRect: place, cornerRadius: 3), with: .color(Color.black.opacity(0.9)))
        context.draw(text, in: place.insetBy(dx: 4, dy: 2))
    }

    private func drawHover(_ context: GraphicsContext, size: CGSize, split: CGFloat, avoiding tag: CGRect?,
                           obstacles: [CGRect]) {
        guard let point = hover, point.x >= 0, point.x <= size.width, point.y >= 0, point.y <= size.height else { return }
        let frequency = controller.viewport.frequency(atFraction: Double(point.x / max(size.width, 1)))
        let decimals = controller.captureCenter == nil ? 1 : (controller.viewport.visibleWidth < 50_000 ? 5 : 4)
        var lines = [FrequencyFormatting.string(hertz: frequency, decimals: decimals)]
        var savedBand = controller.savedBand
        if point.y > split {
            savedBand = nil
            let fraction = Double((point.y - split) / max(size.height - split, 1))
            if let number = controller.lineNumber(atFraction: fraction), let stored = controller.displayHistory.line(number: number) {
                lines.insert(controller.clockText(of: stored), at: 0)
                savedBand = controller.savedBand(ofLine: number)
                if let level = controller.shownLevel(ofLine: number, at: frequency) { lines.append(controller.levelText(dBFS: Double(level), atHz: frequency)) }
            }
        } else if let level = controller.spectrumLevel(at: frequency) {
            lines.append(controller.levelText(dBFS: Double(level), atHz: frequency))
        }
        if controller.analysisBandEdge(nearX: Double(point.x), width: Double(size.width)) != nil {
            lines.append(point.y > split ? "analysis band" : "analysis band: ⇧-drag to move")
        }
        // A side too narrow for its label says it here.
        if let savedBand, !savedBand.contains(frequency) { lines.append(StationController.artifactWarning) }
        var cross = Path()
        cross.move(to: CGPoint(x: point.x, y: 0))
        cross.addLine(to: CGPoint(x: point.x, y: size.height))
        if point.y > split {
            cross.move(to: CGPoint(x: 0, y: point.y))
            cross.addLine(to: CGPoint(x: size.width, y: point.y))
        }
        context.stroke(cross, with: .color(Color.white.opacity(0.35)), lineWidth: 1)
        let text = context.resolve(Text(lines.joined(separator: "  ")).font(.caption2.monospacedDigit()).foregroundColor(.white))
        let measured = text.measure(in: CGSize(width: 400, height: 40))
        let readout = CGSize(width: measured.width + 6, height: measured.height + 2)
        let bounds = CGRect(origin: .zero, size: size)
        let place: CGRect
        if let tag {
            let beside = AnnotationLayout.readoutPlace(at: point, size: readout, tag: tag, bounds: bounds)
            place = obstacles.contains { $0.intersects(beside) }
                ? AnnotationLayout.clearPlace(at: point, size: readout, bounds: bounds, avoiding: obstacles + [tag]) ?? beside : beside
        } else {
            place = AnnotationLayout.clearPlace(at: point, size: readout, bounds: bounds, avoiding: obstacles)
                ?? CGRect(origin: CGPoint(x: min(point.x + 10, max(size.width - readout.width, 0)), y: point.y + 12), size: readout)
        }
        context.fill(Path(roundedRect: place, cornerRadius: 3), with: .color(Color.black.opacity(0.65)))
        context.draw(text, in: place.insetBy(dx: 3, dy: 1))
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
        // On this button, not the sidebar's, which goes away with its tab.
        .keyboardShortcut(.end, modifiers: [])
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
    /// The most it takes; it is only as tall as its content. On a narrow
    /// waterfall Discard Selection gets a row of its own.
    static func height(in available: CGFloat, result: BoxDecode? = nil) -> CGFloat {
        let width = width(in: available)
        return (width < 680 ? 134 : 104) + (result.map { CGFloat($0.height(width: Double(textWidth(in: width)))) + 6 } ?? 0)
    }

    /// What a decoder's result has for a line.
    private static func textWidth(in width: CGFloat) -> CGFloat { width - 28 }

    /// Narrower on a narrow waterfall.
    static func width(in available: CGFloat) -> CGFloat { min(680, max(available - 8, 460)) }

    var body: some View {
        let region = selection.region
        let coverage = controller.coverage(of: region)
        let hasIQ = coverage.state != .displayOnly
        VStack(alignment: .leading, spacing: 6) {
            Text(controller.signalSummary(of: selection) + (hasIQ ? "" : " Track Sweep still works; a longer Raw I/Q buffer keeps the signal for full analysis."))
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
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    toolButtons(region, hasIQ: hasIQ)
                    Spacer(minLength: 0)
                    discardButton
                    hideButton
                }
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        mainButtons(region, hasIQ: hasIQ)
                        Spacer(minLength: 0)
                        hideButton
                    }
                    HStack(spacing: 8) {
                        Menu("More") { SelectionMoreItems(controller: controller, region: region) }.fixedSize()
                        discardButton
                    }
                }
            }
            if let result = controller.decoders.boxResults[selection.id] {
                BoxResultView(controller: controller, selection: selection.id, result: result, width: Self.textWidth(in: width))
            }
        }
        .padding(8)
        .frame(width: width)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(white: 0.12).opacity(0.95)))
        .environment(\.colorScheme, .dark)
    }

    @ViewBuilder
    private func toolButtons(_ region: WaterfallRegion, hasIQ: Bool) -> some View {
        mainButtons(region, hasIQ: hasIQ)
        Menu("More") { SelectionMoreItems(controller: controller, region: region) }.fixedSize()
    }

    private var discardButton: some View {
        Button("Discard Selection", role: .destructive) { controller.removeSelection(id: selection.id) }
            .help("Removes \(selection.name) and its raw signal (\(StationController.megabytes(selection.heldBytes))). Undo (⌘Z) brings the box back, with its raw signal for \(StationController.discardedSignalMinutes) minutes. Files you saved from it stay.")
    }

    private var hideButton: some View {
        Button {
            controller.hideSelection(id: selection.id)
        } label: {
            Image(systemName: "xmark")
        }
        .accessibilityLabel("Hide selection")
        .help("Hides \(selection.name) and keeps its raw signal. Analysis > Selections shows it again or discards it.")
        .keyboardShortcut(.cancelAction)
    }

    @ViewBuilder
    private func mainButtons(_ region: WaterfallRegion, hasIQ: Bool) -> some View {
        Button("Inspect") { openInspector(controller.openInspector(for: region)) }
            .disabled(!hasIQ)
            .help("Opens the region in its own window, zoomed, with measurements and its modulation spectrum.")
        Button("Identify") { openInspector(controller.openIdentified(for: region)) }
            .disabled(!hasIQ)
            .help("Opens the same inspector as Inspect and presses Measure for you: finds the signals in the box and lists what each may be.")
        DecodeBoxMenu(controller: controller).disabled(!hasIQ)
        RadarAnalysisButton(controller: controller, id: selection.id)
        SaveSignalButton(controller: controller, region: region,
                         help: "Saves the raw I/Q inside the box, its frequencies and times only, as a SigMF recording.") { await controller.saveSelection() }
            .disabled(!hasIQ && controller.savedFile(of: region) == nil)
    }
}

/// The More menu of the active box, in its tool bar and the details pane.
struct SelectionMoreItems: View {
    let controller: StationController
    let region: WaterfallRegion

    var body: some View {
        Button("Track Sweep") { Task { await controller.trackSweep(region) } }
            .help("Measures a sweep's rate, start and stop from the display data, even after the raw signal has left the IQ buffer.")
        Button("Use as Analysis Band") { controller.useSelectionAsAnalysisBand() }
        Button("Add as Background Zone") { controller.addSelectionAsBackgroundZone() }
            .help("Uses the box's frequency range as a signal-free zone for the trace, impulse marks and modulation spectrum.")
    }
}
#endif

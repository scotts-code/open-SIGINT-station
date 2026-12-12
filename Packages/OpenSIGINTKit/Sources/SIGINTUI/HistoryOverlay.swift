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
            let split = size.height * WaterfallRenderer.spectrumFraction
            ZStack(alignment: .topLeading) {
                // Redrawn every frame so marks and times move with the
                // waterfall line by line.
                TimelineView(.animation) { _ in
                    Canvas { context, canvasSize in
                        drawZones(context, size: canvasSize, split: split)
                        drawTimeAxis(context, size: canvasSize, split: split)
                        drawSettingsChanges(context, size: canvasSize, split: split)
                        drawEvents(context, size: canvasSize, split: split)
                        drawSelection(context, size: canvasSize, split: split)
                        drawHover(context, size: canvasSize, split: split)
                    }
                }
                .allowsHitTesting(false)

                if let anchor = controller.historyAnchor {
                    liveButton(anchor: anchor)
                        .position(x: size.width - 120, y: split + 22)
                }
                if let region = controller.selection, let box = rect(of: region, size: size, split: split) {
                    SelectionBar(controller: controller, region: region) { id in
                        openWindow(id: InspectorScene.windowID, value: id)
                    }
                    .position(barPosition(box: box, size: size))
                }
            }
        }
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
            context.fill(Path(strip), with: .color(Color.teal.opacity(0.10)))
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
        let half = SelectionBar.width / 2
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
        if iqBottom < size.height - 12 && iqBottom > split + 12 {
            label(context, "raw IQ above", at: CGPoint(x: 8, y: iqBottom), anchor: .leading, color: .green)
        }
        // Times every 100 points or so.
        let steps = max(Int(height / 100), 1)
        for i in 0 ... steps {
            let fraction = Double(i) / Double(steps)
            guard let number = controller.lineNumber(atFraction: fraction), let time = controller.time(ofLine: number) else { continue }
            let yy = split + CGFloat(fraction) * height
            let anchor: UnitPoint = i == 0 ? .topLeading : (i == steps ? .bottomLeading : .leading)
            label(context, HistoryFormat.clock(time), at: CGPoint(x: 8, y: yy), anchor: anchor)
        }
        if controller.historyAnchor != nil, let newest = controller.displayHistory.newest, let time = controller.time(ofLine: top) {
            label(context, "Paused, " + HistoryFormat.ago(newest.time - time), at: CGPoint(x: 90, y: split + 2),
                  anchor: .topLeading, color: .orange)
        }
    }

    /// A dotted white line where the FFT size, window, averaging, rate,
    /// tuning or gain changed: levels above and below it do not compare.
    private func drawSettingsChanges(_ context: GraphicsContext, size: CGSize, split: CGFloat) {
        for number in controller.settingsChanges {
            guard let yy = y(ofLine: number, size: size, split: split), yy > split, yy < size.height else { continue }
            var line = Path()
            line.move(to: CGPoint(x: 0, y: yy))
            line.addLine(to: CGPoint(x: size.width, y: yy))
            context.stroke(line, with: .color(Color.white.opacity(0.8)), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
            label(context, controller.settingsChangeNotes[number] ?? "settings changed", at: CGPoint(x: size.width - 8, y: yy - 2), anchor: .bottomTrailing, color: .white)
        }
    }

    private func drawEvents(_ context: GraphicsContext, size: CGSize, split: CGFloat) {
        guard let top = controller.topLineNumber else { return }
        let bottom = top - controller.linesOnScreen
        for event in controller.shownEvents where event.lastLine >= bottom && event.firstLine <= top {
            let selected = event.id == controller.selectedEventID
            let color = event.kind.color
            switch event.kind {
            case .impulse:
                guard let yy = y(ofLine: (event.firstLine + event.lastLine) / 2, size: size, split: split) else { continue }
                var line = Path()
                line.move(to: CGPoint(x: 0, y: yy))
                line.addLine(to: CGPoint(x: size.width, y: yy))
                context.stroke(line, with: .color(color.opacity(selected ? 1 : 0.6)),
                               style: StrokeStyle(lineWidth: selected ? 2 : 1, dash: [6, 4]))
                if yy > split + 10 {
                    label(context, String(format: "impulse +%.1f dB", event.peakExcessDB), at: CGPoint(x: 90, y: yy - 2),
                          anchor: .bottomLeading, color: color)
                }
            case .newCarrier:
                guard let y0 = y(ofLine: event.lastLine, size: size, split: split),
                      let y1 = y(ofLine: event.firstLine, size: size, split: split) else { continue }
                let x0 = x(of: event.frequency.lowerBound, width: size.width) - 3
                let x1 = x(of: event.frequency.upperBound, width: size.width) + 3
                let box = CGRect(x: x0, y: max(y0, split), width: max(x1 - x0, 6), height: max(y1 - max(y0, split), 2))
                context.stroke(Path(box), with: .color(color.opacity(selected ? 1 : 0.7)), lineWidth: selected ? 2 : 1)
            }
        }
    }

    private func drawSelection(_ context: GraphicsContext, size: CGSize, split: CGFloat) {
        guard let region = controller.selection, let box = rect(of: region, size: size, split: split) else { return }
        context.fill(Path(box), with: .color(Color.yellow.opacity(0.1)))
        context.stroke(Path(box), with: .color(Color.yellow), lineWidth: 1.5)
        let text = String(format: "%@ to %@, %@, %@", FrequencyFormatting.string(hertz: region.frequency.lowerBound, decimals: 3),
                          FrequencyFormatting.string(hertz: region.frequency.upperBound, decimals: 3),
                          HistoryFormat.clock(region.time.lowerBound), HistoryFormat.seconds(region.duration))
        label(context, text, at: CGPoint(x: box.minX, y: max(box.minY - 2, split + 2)), anchor: .bottomLeading, color: .yellow)
    }

    private func drawHover(_ context: GraphicsContext, size: CGSize, split: CGFloat) {
        guard let point = hover, point.x >= 0, point.x <= size.width, point.y >= 0, point.y <= size.height else { return }
        let frequency = controller.viewport.frequency(atFraction: Double(point.x / max(size.width, 1)))
        let decimals = controller.captureCenter == nil ? 1 : 4
        var lines = [FrequencyFormatting.string(hertz: frequency, decimals: decimals)]
        if point.y > split {
            let fraction = Double((point.y - split) / max(size.height - split, 1))
            if let number = controller.lineNumber(atFraction: fraction), let line = controller.displayHistory.line(number: number) {
                lines.insert(HistoryFormat.clock(line.time), at: 0)
                if let level = line.level(at: frequency) { lines.append(String(format: "%.1f dBFS", level)) }
            }
        } else if let level = spectrumLevel(at: frequency) {
            lines.append(String(format: "%.1f dBFS", level))
        }
        var cross = Path()
        cross.move(to: CGPoint(x: point.x, y: 0))
        cross.addLine(to: CGPoint(x: point.x, y: size.height))
        if point.y > split {
            cross.move(to: CGPoint(x: 0, y: point.y))
            cross.addLine(to: CGPoint(x: size.width, y: point.y))
        }
        context.stroke(cross, with: .color(Color.white.opacity(0.35)), lineWidth: 1)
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
            Label("Live", systemImage: "arrow.up.to.line")
        }
        .buttonStyle(.borderedProminent)
        .help("Back to the newest line")
    }
}

/// The tool bar under a selected region: how much raw signal it has, and
/// what to do with it.
struct SelectionBar: View {
    let controller: StationController
    let region: WaterfallRegion
    let openInspector: (Int) -> Void
    static let width: CGFloat = 480
    static let height: CGFloat = 78

    var body: some View {
        let coverage = controller.coverage(of: region)
        let hasIQ = coverage.state != .displayOnly
        VStack(alignment: .leading, spacing: 6) {
            Text(coverage.summary)
                .font(.caption)
                .foregroundStyle(coverage.state == .full ? Color.green : Color.orange)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button("Inspect") { openInspector(controller.openInspector(for: region)) }
                    .disabled(!hasIQ)
                    .help("Opens the region in its own window, zoomed, with measurements and its modulation spectrum.")
                Button("Save as SigMF") { Task { await controller.saveSelection() } }
                    .disabled(!hasIQ)
                Button("Add as Background Zone") { controller.addSelectionAsBackgroundZone() }
                    .help("Uses the box's frequency range as a signal-free zone for the trace, impulse marks and modulation spectrum.")
                Spacer()
                Button {
                    controller.clearSelection()
                } label: {
                    Image(systemName: "xmark")
                }
                .accessibilityLabel("Clear selection")
                .keyboardShortcut(.cancelAction)
            }
        }
        .padding(8)
        .frame(width: Self.width, height: Self.height)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(white: 0.12).opacity(0.95)))
        .environment(\.colorScheme, .dark)
    }
}
#endif

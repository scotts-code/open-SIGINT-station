// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(MetalKit) && canImport(SwiftUI)
import MetalKit
import SIGINTAudio
import SIGINTCore
import SIGINTDisplay
import SIGINTMeasure
import SwiftUI

/// The Metal spectrum and waterfall, with a SwiftUI overlay for the axes and
/// the analysis band.
///
/// Gestures: click anywhere to move the audio VFO (when listening); drag the
/// VFO filter's edge to change its width; drag across the waterfall to set
/// an analysis band (A-02), drag a band edge to move it; drag the spectrum
/// to pan; pinch (or the zoom buttons) to zoom; double-click the spectrum to
/// retune the receiver there.
public struct WaterfallView: View {
    @Bindable var controller: StationController
    @State private var hover: CGPoint?

    public init(controller: StationController) {
        self.controller = controller
    }

    public var body: some View {
        HStack(spacing: 0) {
            if controller.historySettings.traceSide == .left {
                IntensityTraceStrip(controller: controller)
            }
            ZStack {
                MetalWaterfall(controller: controller)
                WaterfallOverlay(controller: controller)
                HistoryOverlay(controller: controller, hover: hover)
            }
            .onContinuousHover { phase in
                switch phase {
                case .active(let location): hover = location
                case .ended: hover = nil
                }
            }
            if controller.historySettings.traceSide == .right {
                IntensityTraceStrip(controller: controller)
            }
            HistoryBar(controller: controller)
        }
        .background(Color.black)
    }
}

// MARK: Metal view

#if os(macOS)
private struct MetalWaterfall: NSViewRepresentable {
    let controller: StationController

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: MTLCreateSystemDefaultDevice())
        configure(view, coordinator: context.coordinator, controller: controller)
        return view
    }

    func updateNSView(_ view: MTKView, context: Context) {}
}
#else
private struct MetalWaterfall: UIViewRepresentable {
    let controller: StationController

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: MTLCreateSystemDefaultDevice())
        configure(view, coordinator: context.coordinator, controller: controller)
        return view
    }

    func updateUIView(_ view: MTKView, context: Context) {}
}
#endif

/// Keeps the renderer alive for as long as the view.
private final class Coordinator {
    var renderer: WaterfallRenderer?
}

@MainActor
private func configure(_ view: MTKView, coordinator: Coordinator, controller: StationController) {
    view.colorPixelFormat = .bgra8Unorm
    view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
    view.preferredFramesPerSecond = 60
    view.enableSetNeedsDisplay = false
    view.isPaused = false
    coordinator.renderer = WaterfallRenderer(view: view, controller: controller)
    view.delegate = coordinator.renderer
}

// MARK: Overlay

/// Frequency and dB axes, the analysis band and the gestures.
private struct WaterfallOverlay: View {
    @Bindable var controller: StationController
    @State private var dragStart: Double?
    @State private var draggedEdge: Edge?
    @State private var panStart: FrequencyViewport?
    @State private var zoomStart: FrequencyViewport?
    @State private var draggingFilter = false
    /// The box being drawn in Analyze mode, in the waterfall area's points.
    @State private var boxStart: CGPoint?
    @State private var boxEnd: CGPoint?

    private enum Edge { case lower, upper }
    private static let space = "waterfallOverlay"

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let split = size.height * WaterfallRenderer.spectrumFraction
            ZStack(alignment: .topLeading) {
                Canvas { context, canvasSize in
                    drawBand(context, size: canvasSize)
                    drawVFO(context, size: canvasSize)
                    drawFrequencyAxis(context, size: canvasSize, split: split)
                    drawLevelAxis(context, split: split)
                    drawBoxInProgress(context, split: split)
                }
                .allowsHitTesting(false)

                // Spectrum area: pan and double-click to tune.
                Color.clear
                    .contentShape(Rectangle())
                    .frame(width: size.width, height: split)
                    .gesture(panGesture(width: size.width))
                    .onTapGesture(count: 2) { location in
                        // Centre on the clicked frequency, rounded to 1 kHz.
                        let clicked = controller.viewport.frequency(atFraction: Double(location.x / max(size.width, 1)))
                        controller.tune(to: (clicked / 1_000).rounded() * 1_000)
                    }
                    .onTapGesture(count: 1) { location in
                        setVFO(atX: location.x, width: size.width)
                    }

                // Waterfall area: set and adjust the analysis band.
                Color.clear
                    .contentShape(Rectangle())
                    .frame(width: size.width, height: max(size.height - split, 0))
                    .background(scrollCatcher(height: max(size.height - split, 1)))
                    .offset(y: split)
                    .gesture(bandGesture(width: size.width, height: max(size.height - split, 1), split: split))
                    .onTapGesture { location in
                        setVFO(atX: location.x, width: size.width)
                    }
            }
            .gesture(zoomGesture(width: size.width))
            .coordinateSpace(name: Self.space)
        }
    }

    // MARK: Gestures

    private func frequency(atX x: CGFloat, width: CGFloat) -> Double {
        controller.viewport.frequency(atFraction: Double(x / max(width, 1)))
    }

    private func bandGesture(width: CGFloat, height: CGFloat, split: CGFloat) -> some Gesture {
        // Read in the whole overlay's space and made relative to the top of
        // the waterfall here, so the box lands under the pointer whatever
        // the offset of the view that takes the gesture.
        DragGesture(minimumDistance: 3, coordinateSpace: .named(Self.space))
            .onChanged { value in
                let startPoint = WaterfallGeometry.waterfallPoint(value.startLocation, split: split)
                let point = WaterfallGeometry.waterfallPoint(value.location, split: split)
                let here = frequency(atX: value.location.x, width: width)
                if dragStart == nil && draggedEdge == nil && !draggingFilter && boxStart == nil {
                    draggingFilter = nearFilterEdge(value.startLocation.x, width: width)
                }
                if draggingFilter {
                    setFilterWidth(edgeAt: here)
                    return
                }
                if boxStart != nil || (dragStart == nil && draggedEdge == nil && Self.shiftIsDown) {
                    if boxStart == nil { boxStart = startPoint }
                    boxEnd = point
                    return
                }
                if dragStart == nil && draggedEdge == nil {
                    let start = frequency(atX: value.startLocation.x, width: width)
                    draggedEdge = edge(near: value.startLocation.x, width: width)
                    if draggedEdge == nil { dragStart = start }
                }
                if let edge = draggedEdge, case .manual(let lower, let upper) = controller.analysisBand.mode {
                    switch edge {
                    case .lower: setBand(here, upper)
                    case .upper: setBand(lower, here)
                    }
                } else if let start = dragStart {
                    setBand(start, here)
                }
            }
            .onEnded { _ in
                if let start = boxStart, let end = boxEnd {
                    commitBox(from: start, to: end, width: width, height: height)
                }
                boxStart = nil
                boxEnd = nil
                dragStart = nil
                draggedEdge = nil
                draggingFilter = false
            }
    }

    // MARK: Box selection and scrolling

    /// Shift-drag draws a time and frequency box (the app's mouse scheme).
    private static var shiftIsDown: Bool {
        #if os(macOS)
        NSEvent.modifierFlags.contains(.shift)
        #else
        false
        #endif
    }

    private func commitBox(from start: CGPoint, to end: CGPoint, width: CGFloat, height: CGFloat) {
        let top = WaterfallGeometry.fraction(ofWaterfallY: min(start.y, end.y), height: height)
        let bottom = WaterfallGeometry.fraction(ofWaterfallY: max(start.y, end.y), height: height)
        guard let newer = controller.lineNumber(atFraction: top),
              let older = controller.lineNumber(atFraction: bottom) else { return }
        let f0 = frequency(atX: start.x, width: width)
        let f1 = frequency(atX: end.x, width: width)
        controller.selectRegion(fromLine: older, toLine: newer, frequencies: f0, f1)
    }

    private func drawBoxInProgress(_ context: GraphicsContext, split: CGFloat) {
        guard let start = boxStart, let end = boxEnd else { return }
        let rect = CGRect(x: min(start.x, end.x), y: split + min(start.y, end.y),
                          width: abs(end.x - start.x), height: abs(end.y - start.y))
        context.fill(Path(rect), with: .color(Color.yellow.opacity(0.12)))
        context.stroke(Path(rect), with: .color(Color.yellow), style: StrokeStyle(lineWidth: 1.5, dash: [5, 3]))
    }

    @ViewBuilder
    private func scrollCatcher(height: CGFloat) -> some View {
        #if os(macOS)
        VerticalScrollCatcher { points, precise in
            let linesPerPoint = precise ? Double(controller.linesOnScreen) / Double(height) : 30
            let lines = Int((Double(points) * linesPerPoint).rounded())
            if lines != 0 { controller.scrollHistory(byLines: lines) }
        }
        #else
        Color.clear
        #endif
    }

    // MARK: VFO

    private func setVFO(atX x: CGFloat, width: CGFloat) {
        guard controller.audio.enabled else { return }
        controller.setVFO(frequency(atX: x, width: width))
    }

    /// The listening filter's edges, absolute Hz.
    private var filterEdges: (low: Double, high: Double)? {
        guard controller.audio.enabled else { return nil }
        let demod = controller.audio.demod
        let passband = demod.mode.passband(bandwidth: demod.bandwidth)
        return (demod.vfoFrequency + passband.low, demod.vfoFrequency + passband.high)
    }

    private func nearFilterEdge(_ x: CGFloat, width: CGFloat) -> Bool {
        guard let edges = filterEdges else { return false }
        let lowX = CGFloat(controller.viewport.fraction(of: edges.low)) * width
        let highX = CGFloat(controller.viewport.fraction(of: edges.high)) * width
        return abs(x - lowX) < 6 || abs(x - highX) < 6
    }

    private func setFilterWidth(edgeAt frequency: Double) {
        let demod = controller.audio.demod
        let distance = abs(frequency - demod.vfoFrequency)
        switch demod.mode {
        case .usb, .lsb: controller.setFilterWidth(distance - AudioDemodulator.ssbLowCut)
        default: controller.setFilterWidth(2 * distance)
        }
    }

    private func drawVFO(_ context: GraphicsContext, size: CGSize) {
        guard let edges = filterEdges else { return }
        let demod = controller.audio.demod
        let view = controller.viewport
        let x0 = CGFloat(view.fraction(of: edges.low)) * size.width
        let x1 = CGFloat(view.fraction(of: edges.high)) * size.width
        let xv = CGFloat(view.fraction(of: demod.vfoFrequency)) * size.width
        let fill = CGRect(x: min(x0, x1), y: 0, width: max(abs(x1 - x0), 1), height: size.height)
        context.fill(Path(fill), with: .color(Color.cyan.opacity(0.18)))
        for x in [x0, x1] {
            var edge = Path()
            edge.move(to: CGPoint(x: x, y: 0))
            edge.addLine(to: CGPoint(x: x, y: size.height))
            context.stroke(edge, with: .color(Color.cyan.opacity(0.6)), lineWidth: 1)
        }
        var line = Path()
        line.move(to: CGPoint(x: xv, y: 0))
        line.addLine(to: CGPoint(x: xv, y: size.height))
        context.stroke(line, with: .color(Color.orange), lineWidth: 1.5)
        let label = FrequencyFormatting.string(hertz: demod.vfoFrequency, decimals: 3) + " " + demod.mode.name
        context.draw(Text(label).font(.caption.monospacedDigit()).foregroundColor(.orange),
                     at: CGPoint(x: xv + 6, y: 4), anchor: .topLeading)
    }

    private func setBand(_ a: Double, _ b: Double) {
        let lower = min(a, b)
        let upper = max(a, b)
        guard upper > lower else { return }
        controller.analysisBand.mode = .manual(lower: lower, upper: upper)
    }

    /// The band edge within a few points of `x`, if any.
    private func edge(near x: CGFloat, width: CGFloat) -> Edge? {
        guard case .manual(let lower, let upper) = controller.analysisBand.mode else { return nil }
        let lowerX = CGFloat(controller.viewport.fraction(of: lower)) * width
        let upperX = CGFloat(controller.viewport.fraction(of: upper)) * width
        if abs(x - lowerX) < 8 { return .lower }
        if abs(x - upperX) < 8 { return .upper }
        return nil
    }

    private func panGesture(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 3)
            .onChanged { value in
                if panStart == nil { panStart = controller.viewport }
                guard var view = panStart else { return }
                let hertz = -Double(value.translation.width / max(width, 1)) * view.visibleWidth
                view.pan(by: hertz)
                controller.viewport = view
            }
            .onEnded { _ in panStart = nil }
    }

    private func zoomGesture(width: CGFloat) -> some Gesture {
        MagnifyGesture()
            .onChanged { value in
                if zoomStart == nil { zoomStart = controller.viewport }
                guard var view = zoomStart else { return }
                let anchor = view.frequency(atFraction: Double(value.startAnchor.x))
                view.zoom(by: Double(value.magnification), around: anchor)
                controller.viewport = view
            }
            .onEnded { _ in zoomStart = nil }
    }

    // MARK: Drawing

    private func drawBand(_ context: GraphicsContext, size: CGSize) {
        guard case .manual(let lower, let upper) = controller.analysisBand.mode else { return }
        let x0 = CGFloat(controller.viewport.fraction(of: lower)) * size.width
        let x1 = CGFloat(controller.viewport.fraction(of: upper)) * size.width
        // Outline only over the waterfall, so the colors inside the band are
        // never changed; the tint, if on, covers the spectrum only.
        let split = size.height * WaterfallRenderer.spectrumFraction
        let low = min(x0, x1), width = abs(x1 - x0)
        context.fill(Path(CGRect(x: low, y: 0, width: width, height: split)),
                     with: .color(Color.yellow.opacity(controller.historySettings.tintOverlays ? 0.12 : 0.06)))
        context.fill(Path(CGRect(x: low, y: split, width: width, height: 4)), with: .color(Color.yellow.opacity(0.8)))
        for x in [x0, x1] {
            var line = Path()
            line.move(to: CGPoint(x: x, y: 0))
            line.addLine(to: CGPoint(x: x, y: size.height))
            context.stroke(line, with: .color(Color.yellow.opacity(0.8)), lineWidth: 1.5)
        }
    }

    private func drawFrequencyAxis(_ context: GraphicsContext, size: CGSize, split: CGFloat) {
        let grid = Color.white.opacity(0.15)
        let label = Color.white.opacity(0.75)
        let divisions = 10
        for i in 0 ... divisions {
            let fraction = Double(i) / Double(divisions)
            let x = CGFloat(fraction) * size.width
            var line = Path()
            line.move(to: CGPoint(x: x, y: 0))
            line.addLine(to: CGPoint(x: x, y: split))
            context.stroke(line, with: .color(grid), lineWidth: 1)
            if i % 2 == 0 {
                let hertz = controller.viewport.frequency(atFraction: fraction)
                let text = controller.captureCenter == nil
                    ? FrequencyFormatting.string(hertz: hertz, decimals: 1)
                    : FrequencyFormatting.string(hertz: hertz, decimals: 3)
                let anchor: UnitPoint = i == 0 ? .bottomLeading : (i == divisions ? .bottomTrailing : .bottom)
                context.draw(Text(text).font(.caption2.monospacedDigit()).foregroundColor(label),
                             at: CGPoint(x: x, y: split - 2), anchor: anchor)
            }
        }
        var divider = Path()
        divider.move(to: CGPoint(x: 0, y: split))
        divider.addLine(to: CGPoint(x: size.width, y: split))
        context.stroke(divider, with: .color(Color.white.opacity(0.4)), lineWidth: 1)
    }

    private func drawLevelAxis(_ context: GraphicsContext, split: CGFloat) {
        let scale = controller.waterfall.scale
        let span = scale.ceilingDB - scale.floorDB
        guard span > 0, split > 20 else { return }
        let step: Float = span > 80 ? 20 : 10
        var db = (scale.floorDB / step).rounded(.up) * step
        while db <= scale.ceilingDB {
            let y = split - CGFloat(scale.level(db)) * split
            context.draw(Text("\(Int(db))").font(.caption2.monospacedDigit()).foregroundColor(Color.white.opacity(0.6)),
                         at: CGPoint(x: 4, y: y), anchor: .leading)
            db += step
        }
    }
}
#endif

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
/// VFO filter's edge to change its width. On the waterfall, the mouse mode
/// decides what a drag does: Tune slides the receiver's center frequency
/// (as does the scroll wheel), Analyze sets an analysis band (A-02) or moves
/// its edges. Drag the spectrum to pan; pinch (or the zoom buttons) to zoom;
/// double-click the spectrum to retune the receiver there.
public struct WaterfallView: View {
    @Bindable var controller: StationController

    public init(controller: StationController) {
        self.controller = controller
    }

    public var body: some View {
        ZStack {
            MetalWaterfall(controller: controller)
            WaterfallOverlay(controller: controller)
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

// MARK: Scroll wheel

#if os(macOS)
/// Watches sideways scrolling over the waterfall (trackpad, or Shift with a
/// mouse wheel) without taking clicks: Tune mode slides the receiver with it. Scrolls are summed
/// and applied at most 20 times a second. Vertical scrolling with ⌘ held zooms.
private struct ScrollWheelCatcher: NSViewRepresentable {
    /// Called with the scroll distance in points; returns true if it was used.
    let onScroll: @MainActor (CGFloat) -> Bool
    /// Called for vertical scrolling with ⌘ held: a zoom factor (above 1 zooms
    /// in) and the pointer's horizontal position, 0 at the left edge.
    let onZoom: @MainActor (Double, Double) -> Void

    func makeNSView(context: Context) -> CatcherView {
        let view = CatcherView()
        view.onScroll = onScroll
        view.onZoom = onZoom
        return view
    }

    func updateNSView(_ view: CatcherView, context: Context) {
        view.onScroll = onScroll
        view.onZoom = onZoom
    }

    final class CatcherView: NSView {
        var onScroll: (@MainActor (CGFloat) -> Bool)?
        var onZoom: (@MainActor (Double, Double) -> Void)?
        private var monitor: Any?
        private var pending: CGFloat = 0
        private var scheduled = false

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                // Local monitors run on the main thread.
                MainActor.assumeIsolated { () -> NSEvent? in
                    guard let self, event.window === self.window else { return event }
                    let point = self.convert(event.locationInWindow, from: nil)
                    guard self.bounds.contains(point) else { return event }
                    // ⌘ with vertical scrolling zooms at the pointer.
                    if event.modifierFlags.contains(.command), let onZoom = self.onZoom,
                       abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX) {
                        let step: Double = event.hasPreciseScrollingDeltas
                            ? Double(event.scrollingDeltaY) * 0.01
                            : (event.scrollingDeltaY > 0 ? 0.2 : -0.2)
                        guard step != 0 else { return nil }
                        let fraction = Double(point.x / max(self.bounds.width, 1))
                        onZoom(exp(step), min(max(fraction, 0), 1))
                        return nil
                    }
                    // Horizontal only (a trackpad swipe, or Shift with a mouse wheel):
                    // vertical scrolling is left for the waterfall's history.
                    guard abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) else { return event }
                    var delta = event.scrollingDeltaX
                    if !event.hasPreciseScrollingDeltas { delta *= 12 }
                    return self.add(delta) ? nil : event
                }
            }
        }

        private func add(_ delta: CGFloat) -> Bool {
            // A zero scroll asks whether scrolling is wanted now (Tune mode).
            guard let onScroll, onScroll(0) else { return false }
            pending += delta
            if !scheduled {
                scheduled = true
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(50))
                    guard let self else { return }
                    self.scheduled = false
                    let amount = self.pending
                    self.pending = 0
                    _ = self.onScroll?(amount)
                }
            }
            return true
        }
    }
}
#endif

// MARK: Divider

/// The draggable line between the spectrum and the waterfall. Double-click
/// puts it back.
private struct SplitHandle: View {
    let controller: StationController
    let height: CGFloat
    @State private var start: Double?

    var body: some View {
        Color.clear
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { value in
                        if start == nil { start = controller.spectrumFraction }
                        let base = start ?? controller.spectrumFraction
                        controller.spectrumFraction = base + Double(value.translation.height / max(height, 1))
                    }
                    .onEnded { _ in start = nil }
            )
            .onTapGesture(count: 2) { controller.spectrumFraction = Double(WaterfallRenderer.spectrumFraction) }
            #if os(macOS)
            .onHover { inside in
                if inside { NSCursor.resizeUpDown.push() } else { NSCursor.pop() }
            }
            #endif
            .help("Drag to change how much height the spectrum gets. Double-click to reset.")
    }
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
    @State private var tuneDrag: (center: Double, span: Double)?
    @State private var lastTuneSent = Date.distantPast

    private enum Edge { case lower, upper }

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let split = size.height * CGFloat(controller.spectrumFraction)
            ZStack(alignment: .topLeading) {
                Canvas { context, canvasSize in
                    drawBand(context, size: canvasSize)
                    drawVFO(context, size: canvasSize)
                    drawFrequencyAxis(context, size: canvasSize, split: split)
                    drawLevelAxis(context, split: split)
                }
                .allowsHitTesting(false)

                // Spectrum area: pan and double-click to tune.
                Color.clear
                    .contentShape(Rectangle())
                    .frame(width: size.width, height: split)
                    .gesture(panGesture(width: size.width))
                    .onTapGesture(count: 2) { location in
                        controller.tune(to: controller.viewport.frequency(atFraction: Double(location.x / max(size.width, 1))))
                    }
                    .onTapGesture(count: 1) { location in
                        setVFO(atX: location.x, width: size.width)
                    }

                // Waterfall area: set and adjust the analysis band.
                Color.clear
                    .contentShape(Rectangle())
                    .frame(width: size.width, height: max(size.height - split, 0))
                    .offset(y: split)
                    .gesture(bandGesture(width: size.width))
                    .onTapGesture { location in
                        setVFO(atX: location.x, width: size.width)
                    }
            }
            .overlay(alignment: .topTrailing) {
                if controller.isZoomed {
                    ZoomChip(controller: controller)
                        .padding(.top, 6)
                        .padding(.trailing, 8)
                }
            }
            .overlay(alignment: .topLeading) {
                SplitHandle(controller: controller, height: size.height)
                    .frame(width: size.width, height: 9)
                    .offset(y: split - 4.5)
            }
            .gesture(zoomGesture(width: size.width))
            #if os(macOS)
            .background(ScrollWheelCatcher(onScroll: { delta in
                guard controller.mouseMode == .tune, controller.receiver != nil else { return false }
                controller.slideTuner(by: -Double(delta / max(size.width, 1)) * controller.viewport.visibleWidth)
                return true
            }, onZoom: { factor, fraction in
                let anchor = controller.viewport.frequency(atFraction: fraction)
                controller.zoom(by: factor, around: anchor)
            }))
            #endif
        }
    }

    // MARK: Gestures

    private func frequency(atX x: CGFloat, width: CGFloat) -> Double {
        controller.viewport.frequency(atFraction: Double(x / max(width, 1)))
    }

    private func bandGesture(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 3)
            .onChanged { value in
                let here = frequency(atX: value.location.x, width: width)
                if dragStart == nil && draggedEdge == nil && !draggingFilter {
                    draggingFilter = nearFilterEdge(value.startLocation.x, width: width)
                }
                if draggingFilter {
                    setFilterWidth(edgeAt: here)
                    return
                }
                if controller.mouseMode == .tune {
                    slideTuner(translation: value.translation.width, width: width, final: false)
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
            .onEnded { value in
                if controller.mouseMode == .tune && !draggingFilter && tuneDrag != nil {
                    slideTuner(translation: value.translation.width, width: width, final: true)
                }
                dragStart = nil
                draggedEdge = nil
                draggingFilter = false
                tuneDrag = nil
            }
    }

    // MARK: Tune mode

    /// Grab-and-drag tuning: the spectrum follows the pointer. Retunes at most
    /// 20 times a second while dragging.
    private func slideTuner(translation: CGFloat, width: CGFloat, final: Bool) {
        guard let center = controller.displayedSettings?.centerFrequencyHz else { return }
        if tuneDrag == nil { tuneDrag = (center, controller.viewport.visibleWidth) }
        guard let start = tuneDrag else { return }
        let target = start.center - Double(translation / max(width, 1)) * start.span
        let now = Date()
        guard final || now.timeIntervalSince(lastTuneSent) > 0.05 else { return }
        lastTuneSent = now
        controller.slideTuner(by: target - center)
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
                controller.zoom(to: view.visible)
            }
            .onEnded { _ in zoomStart = nil }
    }

    // MARK: Drawing

    private func drawBand(_ context: GraphicsContext, size: CGSize) {
        guard case .manual(let lower, let upper) = controller.analysisBand.mode else { return }
        let x0 = CGFloat(controller.viewport.fraction(of: lower)) * size.width
        let x1 = CGFloat(controller.viewport.fraction(of: upper)) * size.width
        let rect = CGRect(x: min(x0, x1), y: 0, width: abs(x1 - x0), height: size.height)
        context.fill(Path(rect), with: .color(Color.yellow.opacity(0.12)))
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
// MARK: Zoom chip

/// Shown on the spectrum while zoomed: the visible range, a back step and
/// a way back to the whole capture.
private struct ZoomChip: View {
    @Bindable var controller: StationController

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
            Text("Zoomed: " + controller.describeVisible())
                .monospacedDigit()
            if controller.canZoomBack {
                Button { controller.zoomBack() } label: { Image(systemName: "arrow.uturn.backward") }
                    .buttonStyle(.borderless)
                    .help("Back to the previous zoom (⌘[).")
            }
            Button("Full span") { controller.zoomToFullSpan() }
                .buttonStyle(.borderless)
                .keyboardShortcut(.cancelAction)
                .help("Show the whole capture (Esc or ⌘0).")
        }
        .font(.caption)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(.regularMaterial, in: Capsule())
    }
}

#endif

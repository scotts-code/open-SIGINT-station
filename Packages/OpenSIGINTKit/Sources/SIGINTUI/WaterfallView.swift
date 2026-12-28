// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(MetalKit) && canImport(SwiftUI)
import MetalKit
import SIGINTAudio
import SIGINTCore
import SIGINTDisplay
import SIGINTMeasure
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// The Metal spectrum and waterfall, with a SwiftUI overlay for the axes and
/// the analysis band.
///
/// Pointer commands come in sets chosen by a modifier key (`PointerSet`):
/// plain clicks and drags navigate and listen (click moves the audio VFO,
/// drag or sideways scroll slides the tuner, double-click on the spectrum
/// retunes there, drag the filter's edge to change its width); ⇧ draws or
/// adjusts the analysis band (A-02); ⌥ places measurement markers; ⌘ works
/// the view (scroll or pinch zooms at the pointer, drag pans). Right-click
/// opens a context menu. Everything works on a trackpad.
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
                    .id(controller.sideRefresh)
            }
            ZStack {
                MetalWaterfall(controller: controller)
                WaterfallOverlay(controller: controller)
                CombMarks(controller: controller)
                // The divider's drag owns the pointer: no crosshair readout meanwhile.
                HistoryOverlay(controller: controller, hover: controller.dividerActive ? nil : hover)
            }
            .overlay(alignment: .top) { PointerModeBadge(set: controller.pointerSet) }
            .onContinuousHover { phase in
                switch phase {
                case .active(let location): hover = location
                case .ended: hover = nil
                }
                if !controller.dividerActive { PointerCursor.update(controller.pointerSet, inside: hover != nil) }
            }
            .onChange(of: controller.pointerSet) {
                PointerCursor.update(controller.pointerSet, inside: hover != nil)
            }
            if controller.historySettings.traceSide == .right {
                IntensityTraceStrip(controller: controller)
                    .id(controller.sideRefresh)
            }
            if controller.propagation.settings.enabled && controller.propagation.settings.showOnTimeline {
                PropagationStrip(controller: controller)
            }
            HistoryBar(controller: controller)
                .id(controller.sideRefresh)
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
    private var observers: [NSObjectProtocol] = []

    #if os(macOS)
    /// After sleep, a screen waking or the displays changing, the view's
    /// display link can stop: restart it.
    @MainActor
    func watchWake(of view: MTKView) {
        let kick: @Sendable (Notification) -> Void = { [weak view] _ in
            Task { @MainActor in
                guard let view else { return }
                view.isPaused = true
                view.isPaused = false
            }
        }
        let workspace = NSWorkspace.shared.notificationCenter
        observers.append(workspace.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main, using: kick))
        observers.append(workspace.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main, using: kick))
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                                object: nil, queue: .main, using: kick))
    }
    #endif

    deinit {
        #if os(macOS)
        for observer in observers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            NotificationCenter.default.removeObserver(observer)
        }
        #endif
    }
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
    #if os(macOS)
    controller.displayProbe.isOnScreen = { [weak view] in view?.window?.occlusionState.contains(.visible) ?? false }
    coordinator.watchWake(of: view)
    #endif
}

// MARK: Scroll wheel

#if os(macOS)
/// Watches sideways scrolling over the waterfall (trackpad, or Shift with a
/// mouse wheel) without taking clicks: it slides the receiver. Scrolls are summed
/// and applied at most 20 times a second. Vertical scrolling with ⌘ held zooms.
/// Also reports modifier keys (for the status-bar legend) and where a
/// right-click lands (for the context menu).
private struct ScrollWheelCatcher: NSViewRepresentable {
    /// Called with the scroll distance in points; returns true if it was used.
    let onScroll: @MainActor (CGFloat) -> Bool
    /// Called for vertical scrolling with ⌘ held: a zoom factor (above 1 zooms
    /// in) and the pointer's horizontal position, 0 at the left edge.
    let onZoom: @MainActor (Double, Double) -> Void
    /// Called when the modifier keys change while the window is active.
    let onModifiers: @MainActor (PointerModifiers) -> Void
    /// Called on a right-click (or Control-click) over the display, with the
    /// point as fractions of its size, (0, 0) at the top left.
    let onRightClick: @MainActor (CGPoint) -> Void
    /// Called for vertical scrolling with ⌥ held: whole tuning steps for the
    /// listening VFO (one per wheel notch or 12 points of trackpad travel).
    /// Returns true if it was used.
    var onFineTune: (@MainActor (Int) -> Bool)? = nil

    func makeNSView(context: Context) -> CatcherView {
        let view = CatcherView()
        update(view)
        return view
    }

    func updateNSView(_ view: CatcherView, context: Context) {
        update(view)
    }

    private func update(_ view: CatcherView) {
        view.onScroll = onScroll
        view.onZoom = onZoom
        view.onModifiers = onModifiers
        view.onRightClick = onRightClick
        view.onFineTune = onFineTune
    }

    final class CatcherView: NSView {
        var onScroll: (@MainActor (CGFloat) -> Bool)?
        var onZoom: (@MainActor (Double, Double) -> Void)?
        var onModifiers: (@MainActor (PointerModifiers) -> Void)?
        var onRightClick: (@MainActor (CGPoint) -> Void)?
        var onFineTune: (@MainActor (Int) -> Bool)?
        private var fineTunePending: CGFloat = 0
        private var monitors: [Any] = []
        private var pending: CGFloat = 0
        private var scheduled = false

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            for monitor in monitors { NSEvent.removeMonitor(monitor) }
            monitors = []
            guard window != nil else { return }
            let flags = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
                let consumed = MainActor.assumeIsolated { () -> Bool in
                    guard let self, event.window === self.window else { return false }
                    var modifiers: PointerModifiers = []
                    if event.modifierFlags.contains(.shift) { modifiers.insert(.shift) }
                    if event.modifierFlags.contains(.option) { modifiers.insert(.option) }
                    if event.modifierFlags.contains(.command) { modifiers.insert(.command) }
                    self.onModifiers?(modifiers)
                    return false
                }
                return consumed ? nil : event
            }
            let clicks = NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown, .leftMouseDown]) { [weak self] event in
                let consumed = MainActor.assumeIsolated { () -> Bool in
                    guard let self, event.window === self.window else { return false }
                    let isMenuClick = event.type == .rightMouseDown || event.modifierFlags.contains(.control)
                    guard isMenuClick else { return false }
                    let point = self.convert(event.locationInWindow, from: nil)
                    guard self.bounds.contains(point), self.bounds.width > 0, self.bounds.height > 0 else { return false }
                    let x = point.x / self.bounds.width
                    let y = self.isFlipped ? point.y / self.bounds.height : 1 - point.y / self.bounds.height
                    self.onRightClick?(CGPoint(x: x, y: y))
                    return false
                }
                return consumed ? nil : event
            }
            if let flags { monitors.append(flags) }
            if let clicks { monitors.append(clicks) }
            let scroll = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                // Local monitors run on the main thread.
                let consumed = MainActor.assumeIsolated { () -> Bool in
                    guard let self, event.window === self.window else { return false }
                    let point = self.convert(event.locationInWindow, from: nil)
                    guard self.bounds.contains(point) else { return false }
                    // ⌥ with vertical scrolling fine-tunes the listening VFO.
                    if event.modifierFlags.contains(.option), let onFineTune = self.onFineTune,
                       abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX) {
                        var steps = 0
                        if event.hasPreciseScrollingDeltas {
                            self.fineTunePending += event.scrollingDeltaY
                            steps = Int((self.fineTunePending / 12).rounded(.towardZero))
                            self.fineTunePending -= CGFloat(steps) * 12
                        } else if event.scrollingDeltaY != 0 {
                            steps = event.scrollingDeltaY > 0 ? 1 : -1
                        }
                        if steps == 0 { return true }
                        return onFineTune(steps)
                    }
                    // ⌘ with vertical scrolling zooms at the pointer.
                    if event.modifierFlags.contains(.command), let onZoom = self.onZoom,
                       abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX) {
                        let step: Double = event.hasPreciseScrollingDeltas
                            ? Double(event.scrollingDeltaY) * 0.01
                            : (event.scrollingDeltaY > 0 ? 0.2 : -0.2)
                        guard step != 0 else { return true }
                        let fraction = Double(point.x / max(self.bounds.width, 1))
                        onZoom(exp(step), min(max(fraction, 0), 1))
                        return true
                    }
                    // Horizontal only (a trackpad swipe, or Shift with a mouse wheel):
                    // vertical scrolling is left for the waterfall's history.
                    guard abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) else { return false }
                    var delta = event.scrollingDeltaX
                    if !event.hasPreciseScrollingDeltas { delta *= 12 }
                    return self.add(delta)
                }
                return consumed ? nil : event
            }
            if let scroll { monitors.append(scroll) }
        }

        private func add(_ delta: CGFloat) -> Bool {
            // A zero scroll asks whether scrolling is wanted now (a receiver is open).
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

/// The draggable bar between the spectrum and the waterfall. Double-click
/// puts it back.
///
/// The grab zone is 14 points tall with a visible grip. The drag follows
/// the pointer's position in the whole display (not the handle's own
/// moving frame, which made the bar slip away from the pointer), and while
/// the pointer is over it or dragging it the resize cursor stays and the
/// waterfall's crosshair and readout stand aside.
private struct SplitHandle: View {
    let controller: StationController
    let height: CGFloat
    let space: String
    static let grabHeight: CGFloat = 14
    @State private var hovering = false
    @State private var dragging = false

    var body: some View {
        let active = hovering || dragging
        ZStack {
            Rectangle()
                .fill(Color.white.opacity(active ? 0.55 : 0.18))
                .frame(height: active ? 2 : 1)
            Capsule()
                .fill(Color(white: active ? 0.85 : 0.55))
                .frame(width: 44, height: 5)
                .overlay(Capsule().stroke(Color.black.opacity(0.6), lineWidth: 0.5))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .named(space))
                .onChanged { value in
                    if !dragging { setDragging(true) }
                    controller.spectrumFraction = Double(value.location.y / max(height, 1))
                    showResizeCursor()
                }
                .onEnded { _ in setDragging(false) }
        )
        .onTapGesture(count: 2) { controller.spectrumFraction = Double(WaterfallRenderer.spectrumFraction) }
        .onContinuousHover { phase in
            switch phase {
            case .active:
                if !hovering { hovering = true; updateActive() }
                showResizeCursor()
            case .ended:
                hovering = false
                updateActive()
            }
        }
        .help("Drag to change how much height the spectrum gets. Double-click to reset.")
    }

    private func setDragging(_ value: Bool) {
        dragging = value
        updateActive()
    }

    private func updateActive() {
        let active = hovering || dragging
        if controller.dividerActive != active { controller.dividerActive = active }
    }

    private func showResizeCursor() {
        #if os(macOS)
        NSCursor.resizeUpDown.set()
        #endif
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
    @State private var tuneDrag: (center: Double, span: Double)?
    @State private var lastTuneSent = Date.distantPast
    @State private var dragAction: DragAction?
    /// When the passband or a filter edge was grabbed: the VFO, the filter
    /// width and the frequency under the pointer, and which side of the VFO
    /// the grab was.
    @State private var filterGrab: (vfo: Double, width: Double, frequency: Double, side: Double)?
    /// Where the last right-click landed, as fractions of the display (0, 0
    /// top left), for the context menu's commands.
    @State private var menuPoint = CGPoint(x: 0.5, y: 0.5)
    /// The box being drawn with ⇧ on the waterfall, in the waterfall area's points.
    @State private var boxStart: CGPoint?
    @State private var boxEnd: CGPoint?
    /// The view was live until this box was started.
    @State private var boxHeldView = false
    /// Scrolling not yet worth a whole waterfall line.
    @State private var scrollRemainder = ScrollAccumulator()

    private enum Edge { case lower, upper }
    private static let space = "waterfallOverlay"
    private enum DragAction: Equatable { case filter, passband, band, box, pan, tune, marker(UUID), ignore }

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let split = size.height * CGFloat(controller.spectrumFraction)
            ZStack(alignment: .topLeading) {
                Canvas { context, canvasSize in
                    drawStopbands(context, size: canvasSize, split: split)
                    drawReceiverCenter(context, size: canvasSize, split: split)
                    drawBand(context, size: canvasSize)
                    drawListenZoomSpan(context, size: canvasSize, split: split)
                    drawVFO(context, size: canvasSize)
                    drawMarkers(context, size: canvasSize)
                    drawMeasurementBars(context, size: canvasSize, split: split)
                    drawFrequencyAxis(context, size: canvasSize, split: split)
                    drawLevelAxis(context, split: split)
                    drawBoxInProgress(context, split: split)
                }
                .allowsHitTesting(false)

                // Spectrum area: double-click retunes there.
                Color.clear
                    .contentShape(Rectangle())
                    .frame(width: size.width, height: split)
                    .gesture(dragGesture(width: size.width, height: max(split, 1), inWaterfall: false, split: 0))
                    .onTapGesture(count: 2) { location in
                        guard currentModifiers().isEmpty else { return }
                        // Center on the clicked frequency, rounded to 1 kHz.
                        controller.tune(to: (frequency(atX: location.x, width: size.width) / 1_000).rounded() * 1_000)
                    }
                    .onTapGesture(count: 1) { location in
                        click(at: location, size: size, split: split, inWaterfall: false)
                    }

                // Waterfall area.
                Color.clear
                    .contentShape(Rectangle())
                    .frame(width: size.width, height: max(size.height - split, 0))
                    .background(scrollCatcher(height: max(size.height - split, 1)))
                    .offset(y: split)
                    .gesture(dragGesture(width: size.width, height: max(size.height - split, 1), inWaterfall: true, split: split))
                    .onTapGesture { location in
                        let point = CGPoint(x: location.x, y: location.y + split)
                        click(at: point, size: size, split: split, inWaterfall: true)
                    }
            }
            .contextMenu { contextMenu }
            .overlay(alignment: .bottomLeading) {
                if !controller.markers.isEmpty {
                    MarkerChip(controller: controller)
                        .padding(.leading, 8)
                        .padding(.bottom, 6)
                }
            }
            .overlay(alignment: .topTrailing) {
                if controller.captureRate > 0 {
                    ZoomChip(controller: controller)
                        .padding(.top, 6)
                        .padding(.trailing, 8)
                }
            }
            .overlay(alignment: .topLeading) {
                SplitHandle(controller: controller, height: size.height, space: Self.space)
                    .frame(width: size.width, height: SplitHandle.grabHeight)
                    .offset(y: split - SplitHandle.grabHeight / 2)
            }
            .gesture(zoomGesture(width: size.width))
            .coordinateSpace(name: Self.space)
            #if os(macOS)
            .background(ScrollWheelCatcher(onScroll: { delta in
                guard controller.receiver != nil else { return false }
                controller.slideTuner(by: -Double(delta / max(size.width, 1)) * controller.viewport.visibleWidth)
                return true
            }, onZoom: { factor, fraction in
                let anchor = controller.viewport.frequency(atFraction: fraction)
                controller.zoom(by: factor, around: anchor)
            }, onModifiers: { modifiers in
                if controller.heldModifiers != modifiers { controller.heldModifiers = modifiers }
            }, onRightClick: { point in
                menuPoint = point
            }, onFineTune: { steps in
                guard controller.audio.enabled else { return false }
                controller.stepVFO(by: steps)
                return true
            }))
            #endif
        }
    }

    // MARK: Gestures

    private func frequency(atX x: CGFloat, width: CGFloat) -> Double {
        controller.viewport.frequency(atFraction: Double(x / max(width, 1)))
    }

    /// The modifier keys held now.
    private func currentModifiers() -> PointerModifiers {
        #if os(macOS)
        let flags = NSEvent.modifierFlags
        var modifiers: PointerModifiers = []
        if flags.contains(.shift) { modifiers.insert(.shift) }
        if flags.contains(.option) { modifiers.insert(.option) }
        if flags.contains(.command) { modifiers.insert(.command) }
        return modifiers
        #else
        return controller.heldModifiers
        #endif
    }

    /// A single click: plain moves the audio VFO, ⌥ places a marker.
    private func click(at point: CGPoint, size: CGSize, split: CGFloat, inWaterfall: Bool) {
        let here = frequency(atX: point.x, width: size.width)
        switch PointerSet(currentModifiers()) {
        case .navigate:
            // Snaps to a signal within 8 points when Snap is on.
            let hertzPerPoint = controller.viewport.visibleWidth / Double(max(size.width, 1))
            controller.clickVFO(at: here, tolerance: 8 * hertzPerPoint)
        case .measure:
            // Onto the strongest signal within 8 points when Snap Markers
            // to Peaks is on.
            let hertzPerPoint = controller.viewport.visibleWidth / Double(max(size.width, 1))
            let snapped = controller.markerFrequency(near: here, tolerance: 8 * hertzPerPoint)
            if inWaterfall {
                let fraction = Double((point.y - split) / max(size.height - split, 1))
                controller.placeWaterfallMarker(frequency: snapped, fraction: fraction)
            } else {
                controller.placeSpectrumMarker(frequency: snapped)
            }
        case .analyze, .view:
            break
        }
    }

    /// One drag for the whole display; the modifier held when it starts
    /// picks what it does. `height` is the area's height (spectrum or
    /// waterfall); locations are in that area's points.
    private func dragGesture(width: CGFloat, height: CGFloat, inWaterfall: Bool, split: CGFloat = 0) -> some Gesture {
        // Read in the whole overlay's space (x is the same as the area's);
        // box points are made relative to the top of the waterfall, so the
        // box lands under the pointer whatever the offset of the area.
        DragGesture(minimumDistance: 3, coordinateSpace: .named(Self.space))
            .onChanged { value in
                if dragAction == nil {
                    dragAction = startDrag(at: value.startLocation.x, width: width, inWaterfall: inWaterfall)
                }
                let here = frequency(atX: value.location.x, width: width)
                switch dragAction {
                case .filter:
                    dragFilterEdge(to: here)
                case .passband:
                    if let grab = filterGrab { controller.setVFOInsideCapture(grab.vfo + here - grab.frequency) }
                case .band:
                    if let edge = draggedEdge, case .manual(let lower, let upper) = controller.analysisBand.mode {
                        switch edge {
                        case .lower: setBand(here, upper)
                        case .upper: setBand(lower, here)
                        }
                    } else if let start = dragStart {
                        setBand(start, here)
                    }
                case .box:
                    if boxStart == nil {
                        // Hold the view still while the box is drawn and
                        // used, so it doesn't scroll away under the pointer.
                        boxHeldView = controller.isFollowingLive
                        controller.holdViewForSelection()
                        boxStart = WaterfallGeometry.waterfallPoint(value.startLocation, split: split)
                    }
                    boxEnd = WaterfallGeometry.waterfallPoint(value.location, split: split)
                    updateBoxLabel(width: width, height: height, split: split)
                case .pan:
                    if panStart == nil { panStart = controller.viewport }
                    guard var view = panStart else { return }
                    view.pan(by: -Double(value.translation.width / max(width, 1)) * view.visibleWidth)
                    controller.viewport = view
                case .tune:
                    slideTuner(translation: value.translation.width, width: width, final: false)
                case .marker(let id):
                    let fraction = inWaterfall ? Double((value.location.y - split) / max(height, 1)) : nil
                    controller.moveMarker(id: id, to: here, waterfallFraction: fraction)
                case .ignore, nil:
                    break
                }
            }
            .onEnded { value in
                if dragAction == .tune && tuneDrag != nil {
                    slideTuner(translation: value.translation.width, width: width, final: true)
                }
                if dragAction == .box, let start = boxStart, let end = boxEnd {
                    commitBox(from: start, to: end, width: width, height: height)
                }
                boxStart = nil
                boxEnd = nil
                controller.boxLabel = nil
                dragAction = nil
                dragStart = nil
                draggedEdge = nil
                panStart = nil
                tuneDrag = nil
                filterGrab = nil
            }
    }

    private func startDrag(at x: CGFloat, width: CGFloat, inWaterfall: Bool) -> DragAction {
        switch PointerSet(currentModifiers()) {
        case .navigate:
            if let hit = filterHit(x, width: width) {
                let demod = controller.audio.demod
                let here = frequency(atX: x, width: width)
                filterGrab = (demod.vfoFrequency, demod.bandwidth, here, here >= demod.vfoFrequency ? 1 : -1)
                return hit == .edge ? .filter : .passband
            }
            if let id = marker(near: x, width: width) { return .marker(id) }
            // With nothing to retune (a recording), a plain drag pans.
            return controller.receiver != nil ? .tune : .pan
        case .analyze:
            // Near a band edge: move it. On the waterfall: a time and
            // frequency box (which also sets the band). On the spectrum: a
            // band with no time limits.
            draggedEdge = edge(near: x, width: width)
            if draggedEdge != nil { return .band }
            if inWaterfall { return .box }
            dragStart = frequency(atX: x, width: width)
            return .band
        case .view:
            return .pan
        case .measure:
            if let id = marker(near: x, width: width) { return .marker(id) }
            return .ignore
        }
    }

    /// The marker whose line is within a few points of `x`, nearest first.
    private func marker(near x: CGFloat, width: CGFloat) -> UUID? {
        let near = controller.markers.map { marker in
            (marker.id, abs(CGFloat(controller.viewport.fraction(of: marker.frequency)) * width - x))
        }
        .filter { $0.1 < 6 }
        return near.min { $0.1 < $1.1 }?.0
    }

    // MARK: Context menu

    @ViewBuilder
    private var contextMenu: some View {
        let here = controller.viewport.frequency(atFraction: Double(menuPoint.x))
        let split = controller.spectrumFraction
        Text(FrequencyFormatting.string(hertz: here, decimals: 3))
        Button("Listen Here") { controller.listen(at: here) }
        if controller.receiver != nil {
            Button("Tune Here") { controller.tune(to: here) }
        }
        Button("Zoom In Here") { controller.zoomIn(at: here) }
        if controller.isZoomed {
            Button("Full Span") { controller.zoomToFullSpan() }
        }
        Divider()
        Button("Place Marker") {
            if Double(menuPoint.y) > split {
                let fraction = (Double(menuPoint.y) - split) / max(1 - split, 0.01)
                controller.placeWaterfallMarker(frequency: here, fraction: fraction)
            } else {
                controller.placeSpectrumMarker(frequency: here)
            }
        }
        Menu("Peak Search") { PeakSearchMenuItems(controller: controller) }
        if !controller.markers.isEmpty {
            MarkerMenuItems(controller: controller)
        }
        if controller.selection != nil {
            Button("Add Selection as Background Zone") { controller.addSelectionAsBackgroundZone() }
        }
        Divider()
        Menu("Detection") { DetectionMenuItems(controller: controller) }
        Divider()
        Button("Copy Frequency") {
            #if os(macOS)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(StationController.copyText(frequency: here), forType: .string)
            #else
            UIPasteboard.general.string = StationController.copyText(frequency: here)
            #endif
        }
    }

    // MARK: Tuning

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

    // MARK: Box selection and scrolling

    private func commitBox(from start: CGPoint, to end: CGPoint, width: CGFloat, height: CGFloat) {
        guard WaterfallGeometry.isBox(from: start, to: end), let lines = boxLines(from: start, to: end, height: height) else {
            if boxHeldView { controller.goLive() }
            return
        }
        let f0 = frequency(atX: start.x, width: width)
        let f1 = frequency(atX: end.x, width: width)
        controller.selectRegion(fromLine: lines.older, toLine: lines.newer, frequencies: f0, f1)
    }

    /// The lines at a box's bottom and top edges.
    private func boxLines(from start: CGPoint, to end: CGPoint, height: CGFloat) -> (older: Int, newer: Int)? {
        let top = WaterfallGeometry.fraction(ofWaterfallY: min(start.y, end.y), height: height)
        let bottom = WaterfallGeometry.fraction(ofWaterfallY: max(start.y, end.y), height: height)
        guard let newer = controller.lineNumber(atFraction: top),
              let older = controller.lineNumber(atFraction: bottom) else { return nil }
        return (older, newer)
    }

    private func drawBoxInProgress(_ context: GraphicsContext, split: CGFloat) {
        guard let start = boxStart, let end = boxEnd, WaterfallGeometry.isBox(from: start, to: end) else { return }
        let rect = CGRect(x: min(start.x, end.x), y: split + min(start.y, end.y),
                          width: abs(end.x - start.x), height: abs(end.y - start.y))
        context.fill(Path(rect), with: .color(Color.yellow.opacity(0.12)))
        context.stroke(Path(rect), with: .color(Color.yellow), style: StrokeStyle(lineWidth: 1.5, dash: [5, 3]))
    }

    /// What the box being dragged covers, for the label the overlay above
    /// draws, where nothing hides it.
    private func updateBoxLabel(width: CGFloat, height: CGFloat, split: CGFloat) {
        guard let start = boxStart, let end = boxEnd, WaterfallGeometry.isBox(from: start, to: end), let lines = boxLines(from: start, to: end, height: height),
              let region = controller.region(fromLine: lines.older, toLine: lines.newer,
                                             frequencies: frequency(atX: start.x, width: width),
                                             frequency(atX: end.x, width: width)) else {
            controller.boxLabel = nil
            return
        }
        let rect = CGRect(x: min(start.x, end.x), y: split + min(start.y, end.y),
                          width: abs(end.x - start.x), height: abs(end.y - start.y))
        controller.boxLabel = BoxLabel(box: rect, text: controller.drawingSummary(of: region))
    }

    @ViewBuilder
    private func scrollCatcher(height: CGFloat) -> some View {
        #if os(macOS)
        // The catcher sums the scroll and reports it once a frame; whole
        // lines move, the remainder carries over, so a slow trackpad scroll
        // moves steadily instead of rounding to nothing.
        VerticalScrollCatcher { points, precise in
            let linesPerPoint = precise ? Double(controller.linesOnScreen) / Double(height) : 30
            let lines = scrollRemainder.add(points: Double(points), linesPerPoint: linesPerPoint)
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

    private enum FilterHit { case edge, inside }

    /// What a plain drag starting at `x` grabs: a filter edge, the passband
    /// (to move it), or neither. However far out the display is zoomed, the
    /// passband gets a grab zone at least 12 points wide and each edge 8
    /// points beyond it, so a 12.5 kHz filter on a 2 MHz span (9 points)
    /// can still be moved and widened.
    private func filterHit(_ x: CGFloat, width: CGFloat) -> FilterHit? {
        guard let edges = filterEdges else { return nil }
        let lowX = CGFloat(controller.viewport.fraction(of: edges.low)) * width
        let highX = CGFloat(controller.viewport.fraction(of: edges.high)) * width
        let low = min(lowX, highX), high = max(lowX, highX)
        if high - low >= 24 {
            if abs(x - low) < 6 || abs(x - high) < 6 { return .edge }
            return x > low && x < high ? .inside : nil
        }
        let middle = (low + high) / 2
        let inner = max((high - low) / 2, 6)
        if abs(x - middle) <= inner { return .inside }
        if abs(x - middle) <= inner + 8 { return .edge }
        return nil
    }

    /// Widens or narrows the filter by how far the grabbed edge has been
    /// dragged, so grabbing a few points off a narrow filter does not make
    /// it jump to the pointer.
    private func dragFilterEdge(to frequency: Double) {
        guard let grab = filterGrab else { return }
        let moved = (frequency - grab.frequency) * grab.side
        switch controller.audio.demod.mode {
        case .usb, .lsb: controller.setFilterWidth(grab.width + moved)
        default: controller.setFilterWidth(grab.width + 2 * moved)
        }
    }

    /// The Listen Zoom's span on the main display: a bracket along the top
    /// of the spectrum with faint edges down through it, so the strip below
    /// is easy to place. Never narrower than 9 points, so it still shows at
    /// full span.
    private func drawListenZoomSpan(_ context: GraphicsContext, size: CGSize, split: CGFloat) {
        guard let range = controller.listenZoomRange else { return }
        let view = controller.viewport
        let x0 = CGFloat(view.fraction(of: range.lowerBound)) * size.width
        let x1 = CGFloat(view.fraction(of: range.upperBound)) * size.width
        guard x1 >= 0, x0 <= size.width else { return }
        let middle = (x0 + x1) / 2
        let half = max(x1 - x0, 9) / 2
        let left = middle - half
        let right = middle + half
        let colour = Color.white.opacity(0.6)
        let top: CGFloat = 1
        var bracket = Path()
        bracket.move(to: CGPoint(x: left, y: top + 7))
        bracket.addLine(to: CGPoint(x: left, y: top))
        bracket.addLine(to: CGPoint(x: right, y: top))
        bracket.addLine(to: CGPoint(x: right, y: top + 7))
        context.stroke(bracket, with: .color(colour), lineWidth: 1.5)
        var edges = Path()
        for x in [left, right] {
            edges.move(to: CGPoint(x: x, y: top + 7))
            edges.addLine(to: CGPoint(x: x, y: split))
        }
        context.stroke(edges, with: .color(Color.white.opacity(0.25)), style: StrokeStyle(lineWidth: 1, dash: [3, 4]))
    }

    private func drawVFO(_ context: GraphicsContext, size: CGSize) {
        guard let edges = filterEdges else { return }
        let demod = controller.audio.demod
        let view = controller.viewport
        let x0 = CGFloat(view.fraction(of: edges.low)) * size.width
        let x1 = CGFloat(view.fraction(of: edges.high)) * size.width
        let xv = CGFloat(view.fraction(of: demod.vfoFrequency)) * size.width
        // Never thinner than 3 points, so a narrow filter at full span still shows.
        let fillWidth = max(abs(x1 - x0), 3)
        let fill = CGRect(x: (x0 + x1) / 2 - fillWidth / 2, y: 0, width: fillWidth, height: size.height)
        context.fill(Path(fill), with: .color(Color.cyan.opacity(0.18)))
        // Grips at the top of the edges, pushed apart when the filter is
        // narrow, showing where to grab.
        let spread = max(abs(x1 - x0), 10) / 2
        for gx in [(x0 + x1) / 2 - spread, (x0 + x1) / 2 + spread] {
            context.fill(Path(roundedRect: CGRect(x: gx - 3, y: 0, width: 6, height: 12), cornerRadius: 2),
                         with: .color(Color.cyan))
        }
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

    /// Marker lines: dashed, solid when pinned; the two the readout
    /// compares are brighter, the one it measures to thicker.
    private func drawMarkers(_ context: GraphicsContext, size: CGSize) {
        let pair = controller.markerPair
        for marker in controller.markers {
            let x = CGFloat(controller.viewport.fraction(of: marker.frequency)) * size.width
            guard x >= 0, x <= size.width else { continue }
            let inPair = pair.map { marker.id == $0.reference.id || marker.id == $0.other.id } ?? true
            let color = Color.pink.opacity(inPair ? 1 : 0.55)
            var line = Path()
            line.move(to: CGPoint(x: x, y: 0))
            line.addLine(to: CGPoint(x: x, y: size.height))
            let width: CGFloat = marker.id == pair?.other.id ? 1.75 : 1
            context.stroke(line, with: .color(color),
                           style: StrokeStyle(lineWidth: width, dash: marker.pinned ? [] : [4, 3]))
            context.draw(Text(marker.name).font(.caption.bold()).foregroundColor(color),
                         at: CGPoint(x: x + 4, y: 18), anchor: .topLeading)
        }
    }

    /// Measurement bars: a line with end ticks across the spectrum between
    /// two markers, just over the stronger signal, labelled with the
    /// measurement; at each marker a diamond on the signal's peak and a
    /// dashed line at its average level across its band. Kept bars are
    /// solid, the live pair's bar is dashed.
    private func drawMeasurementBars(_ context: GraphicsContext, size: CGSize, split: CGFloat) {
        let shown = controller.visibleMeasurements
        guard !shown.isEmpty, split > 40 else { return }
        let view = controller.viewport
        let scale = controller.waterfall.scale
        func x(_ f: Double) -> CGFloat { CGFloat(view.fraction(of: f)) * size.width }
        func y(_ db: Double) -> CGFloat { split - CGFloat(scale.level(Float(db))) * split }
        for (index, item) in shown.enumerated() {
            let m = item.measurement
            let color = Color.pink
            let kept = item.bar != nil
            // Signal marks: diamond at the peak, dashed average across the band.
            for signal in [m.fromSignal, m.toSignal].compactMap({ $0 }) {
                let px = x(signal.peakHz), py = y(signal.peakDB)
                var diamond = Path()
                diamond.move(to: CGPoint(x: px, y: py - 5))
                diamond.addLine(to: CGPoint(x: px + 4, y: py))
                diamond.addLine(to: CGPoint(x: px, y: py + 5))
                diamond.addLine(to: CGPoint(x: px - 4, y: py))
                diamond.closeSubpath()
                context.fill(diamond, with: .color(color))
                let ay = y(signal.averageDB)
                var average = Path()
                average.move(to: CGPoint(x: min(x(signal.lowerHz), px - 6), y: ay))
                average.addLine(to: CGPoint(x: max(x(signal.upperHz), px + 6), y: ay))
                context.stroke(average, with: .color(color.opacity(0.8)), style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
            }
            // The bar, over the stronger of the two signals, stacked when
            // there are several, never over the marker names at the top.
            let x0 = x(m.from.frequency), x1 = x(m.to.frequency)
            let peaks = [m.fromSignal?.peakDB, m.toSignal?.peakDB].compactMap { $0 }
            let top = peaks.map(y).min() ?? split / 2
            let stack: CGFloat = CGFloat(index) * 30
            let lowest: CGFloat = 44 + stack
            let wanted: CGFloat = top - 22 - stack
            let barY: CGFloat = min(max(wanted, lowest), split - 8)
            var bar = Path()
            bar.move(to: CGPoint(x: x0, y: barY))
            bar.addLine(to: CGPoint(x: x1, y: barY))
            for end in [x0, x1] {
                bar.move(to: CGPoint(x: end, y: barY - 5))
                bar.addLine(to: CGPoint(x: end, y: barY + 5))
            }
            context.stroke(bar, with: .color(color), style: StrokeStyle(lineWidth: kept ? 1.5 : 1, dash: kept ? [] : [5, 3]))
            let center: CGFloat = (x0 + x1) / 2
            let mid: CGFloat = min(max(center, 160), max(size.width - 160, 160))
            context.draw(Text(m.headline).font(.caption.monospacedDigit().bold()).foregroundColor(color),
                         at: CGPoint(x: mid, y: barY - 3), anchor: .bottom)
            // Each end's levels under the bar, outside it.
            let (left, right) = x0 <= x1 ? (m.from, m.to) : (m.to, m.from)
            let levels: (MeasureMarker) -> String = { marker in
                let isFrom = marker.id == m.from.id
                guard let peak = isFrom ? m.fromPeak : m.toPeak, let average = isFrom ? m.fromAverage : m.toAverage
                else { return marker.name + " –" }
                return marker.name + String(format: " pk %.1f avg %.1f", peak, average)
            }
            context.draw(Text(levels(left)).font(.caption2.monospacedDigit()).foregroundColor(color),
                         at: CGPoint(x: min(x0, x1) - 3, y: barY + 3), anchor: .topTrailing)
            context.draw(Text(levels(right)).font(.caption2.monospacedDigit()).foregroundColor(color),
                         at: CGPoint(x: max(x0, x1) + 3, y: barY + 3), anchor: .topLeading)
        }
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

    /// Where the signal chain or the receiver's filters cut the band by
    /// 10 dB or more: a dashed outline over the spectrum with a label, so
    /// a quiet stretch there is not read as an empty band. The waterfall's
    /// colors are left alone.
    private func drawStopbands(_ context: GraphicsContext, size: CGSize, split: CGFloat) {
        let bands = controller.stopbands(in: controller.viewport.visible)
        guard !bands.isEmpty, split > 20 else { return }
        let color = Color.gray
        for band in bands {
            let x0 = CGFloat(controller.viewport.fraction(of: band.range.lowerHz)) * size.width
            let x1 = CGFloat(controller.viewport.fraction(of: band.range.upperHz)) * size.width
            guard x1 > 0, x0 < size.width else { continue }
            let box = CGRect(x: max(x0, 0), y: 1, width: max(min(x1, size.width) - max(x0, 0), 1), height: split - 2)
            if controller.historySettings.tintOverlays {
                context.fill(Path(box), with: .color(color.opacity(0.12)))
            }
            context.stroke(Path(box), with: .color(color.opacity(0.8)), style: StrokeStyle(lineWidth: 1, dash: [5, 3]))
            let text: Text = Text(String(format: "Filtered: %.0f dB+", band.attenuationDB))
                .font(.caption2)
                .foregroundColor(Color.white.opacity(0.8))
            // Below the capsules along the top of the spectrum (the mode
            // banner and the zoom span), which would hide it at the top.
            if box.width > 70 {
                context.draw(text, at: CGPoint(x: box.midX, y: min(46, split / 2)), anchor: .center)
            }
        }
    }

    /// The receiver's own center spike (zero-IF receivers): a faint dashed
    /// band, at least 3 points wide, with a "receiver center" caption low in
    /// the spectrum so nobody takes it for a signal.
    private func drawReceiverCenter(_ context: GraphicsContext, size: CGSize, split: CGFloat) {
        guard let zone = controller.receiverCenterZone, split > 20 else { return }
        let x0 = CGFloat(controller.viewport.fraction(of: zone.lowerBound)) * size.width
        let x1 = CGFloat(controller.viewport.fraction(of: zone.upperBound)) * size.width
        guard x1 > 0, x0 < size.width else { return }
        let middle = (x0 + x1) / 2
        let width = max(x1 - x0, 3)
        let box = CGRect(x: middle - width / 2, y: 0, width: width, height: size.height)
        let color = Color.gray
        context.fill(Path(box), with: .color(color.opacity(0.10)))
        for x in [box.minX, box.maxX] {
            var line = Path()
            line.move(to: CGPoint(x: x, y: 0))
            line.addLine(to: CGPoint(x: x, y: size.height))
            context.stroke(line, with: .color(color.opacity(0.45)), style: StrokeStyle(lineWidth: 1, dash: [2, 4]))
        }
        let text: Text = Text("receiver center")
            .font(.caption2)
            .foregroundColor(Color.white.opacity(0.65))
        context.draw(text, at: CGPoint(x: middle + width / 2 + 4, y: max(split - 12, 12)), anchor: .leading)
    }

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
// MARK: Pointer mode

/// While ⇧, ⌥ or ⌘ is held: a colored outline around the display and a
/// badge naming what the mouse does now.
private struct PointerModeBadge: View {
    let set: PointerSet

    var body: some View {
        if let badge = set.badge {
            ZStack(alignment: .top) {
                Rectangle()
                    .strokeBorder(PointerModeBadge.tint(set).opacity(0.8), lineWidth: 2)
                HStack(spacing: 6) {
                    Text(badge.title).bold()
                    Text(badge.hint)
                }
                .font(.caption)
                .foregroundStyle(.black)
                .padding(.horizontal, 10)
                .padding(.vertical, 3)
                .background(PointerModeBadge.tint(set), in: Capsule())
                .padding(.top, 6)
            }
            .allowsHitTesting(false)
            .transition(.opacity)
        }
    }

    static func tint(_ set: PointerSet) -> Color {
        switch set {
        case .navigate: return .clear
        case .analyze: return .yellow
        case .measure: return .pink
        case .view: return .cyan
        }
    }
}

/// The pointer's shape over the display: a crosshair while ⇧ (analysis) or
/// ⌥ (measurement) is held, an open hand while ⌘ (view: drag pans).
@MainActor
private enum PointerCursor {
    static func update(_ set: PointerSet, inside: Bool) {
        #if os(macOS)
        guard inside else { return }
        switch set {
        case .navigate: NSCursor.arrow.set()
        case .analyze, .measure: NSCursor.crosshair.set()
        case .view: NSCursor.openHand.set()
        }
        #endif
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
            // Always shown, so Full Span is where you look for it; at full
            // span it only states the range.
            Text((controller.isZoomed ? "Zoomed: " : "Full span: ") + controller.describeVisible())
                .monospacedDigit()
                .foregroundStyle(controller.isZoomed ? .primary : .secondary)
            if controller.canZoomBack {
                Button { controller.zoomBack() } label: { Image(systemName: "arrow.uturn.backward") }
                    .buttonStyle(.borderless)
                    .help("Back to the previous zoom (⌘[).")
            }
            if controller.isZoomed {
                Button("Full span") { controller.zoomToFullSpan() }
                    .buttonStyle(.borderless)
                    .keyboardShortcut(.cancelAction)
                    .help("Show the whole capture (Esc or ⌘0).")
            }
        }
        .font(.caption)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(.regularMaterial, in: Capsule())
    }
}

#endif

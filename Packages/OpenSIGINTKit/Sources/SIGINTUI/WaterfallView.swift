// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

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
/// drag or sideways scroll moves a zoomed view inside the capture and slides
/// the tuner past its edge or at full span, double-click on the spectrum
/// retunes there, drag the filter's edge to change its width); ⇧ draws or
/// adjusts the analysis band (A-02); ⌥ places measurement markers; ⌘ works
/// the view (scroll or pinch zooms at the pointer, drag pans). Right-click
/// opens a context menu. Everything works on a trackpad.
public struct WaterfallView: View {
    @Bindable var controller: StationController
    @State private var hover: CGPoint?
    @State private var displaySize = CGSize.zero
    @State private var barPick: BandBarPick?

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
                SavedBandShade(controller: controller)
                BandPlanBars(controller: controller, pick: barPick)
                WaterfallOverlay(controller: controller, barPick: $barPick)
                CombMarks(controller: controller)
                MadeLineMarks(controller: controller)
                // The divider's drag owns the pointer: no crosshair readout meanwhile.
                HistoryOverlay(controller: controller, hover: controller.dividerActive ? nil : hover)
                BandColorKey(controller: controller)
                BandBarCard(controller: controller, pick: $barPick)
                MemoryBarCard(controller: controller)
            }
            .overlay(alignment: .top) { PointerModeBadge(set: controller.pointerSet) }
            .background(GeometryReader { geometry in
                Color.clear
                    .onAppear { displaySize = geometry.size }
                    .onChange(of: geometry.size) { displaySize = geometry.size }
            })
            .onContinuousHover { phase in
                switch phase {
                case .active(let location): hover = location
                case .ended: hover = nil
                }
                if !controller.dividerActive { updateCursor() }
            }
            .onChange(of: controller.pointerSet) { updateCursor() }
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

    /// The pointer for what a drag from here would do.
    private func updateCursor() {
        let width = Double(displaySize.width)
        let grab = hover.flatMap { controller.markerGrab(atX: Double($0.x), width: width) }
        // Above the waterfall, a ⇧-drag moves the analysis band's lines.
        let top = controller.barGeometry(height: Double(displaySize.height)).waterfallTop
        let onEdge = hover.map { Double($0.y) < top && controller.analysisBandEdge(nearX: Double($0.x), width: width) != nil } ?? false
        PointerCursor.update(controller.pointerSet, inside: hover != nil, over: grab, onBandEdge: onEdge)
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
                (view.delegate as? WaterfallRenderer)?.redraw()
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
    /// Milliseconds to gather scrolling for before reporting it: a frame
    /// while it only moves the view, longer while it retunes the receiver.
    let scrollDelay: @MainActor (CGFloat) -> Int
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
    /// Called for Esc in this window or a popover of it. Returns true if it
    /// closed something.
    var onEscape: (@MainActor () -> Bool)? = nil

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
        view.scrollDelay = scrollDelay
        view.onZoom = onZoom
        view.onModifiers = onModifiers
        view.onRightClick = onRightClick
        view.onFineTune = onFineTune
        view.onEscape = onEscape
    }

    final class CatcherView: NSView {
        var onScroll: (@MainActor (CGFloat) -> Bool)?
        var scrollDelay: (@MainActor (CGFloat) -> Int)?
        var onZoom: (@MainActor (Double, Double) -> Void)?
        var onModifiers: (@MainActor (PointerModifiers) -> Void)?
        var onRightClick: (@MainActor (CGPoint) -> Void)?
        var onFineTune: (@MainActor (Int) -> Bool)?
        var onEscape: (@MainActor () -> Bool)?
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
            // Esc closes what is open over the display before it does
            // anything else here. A text field being edited, or the popover,
            // still gets it too, and a drag in progress keeps it.
            let escape = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                let consumed = MainActor.assumeIsolated { () -> Bool in
                    guard event.keyCode == 53, let self, let window = self.window, let target = event.window,
                          target === window || target.parent === window, window.attachedSheet == nil,
                          NSEvent.pressedMouseButtons == 0 else { return false }
                    let closed = self.onEscape?() ?? false
                    return closed && target === window && !(window.firstResponder is NSText)
                }
                return consumed ? nil : event
            }
            if let escape { monitors.append(escape) }
            if let flags { monitors.append(flags) }
            if let clicks { monitors.append(clicks) }
            let scroll = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                // Local monitors run on the main thread.
                let consumed = MainActor.assumeIsolated { () -> Bool in
                    guard let self, event.window === self.window else { return false }
                    let point = self.convert(event.locationInWindow, from: nil)
                    guard self.bounds.contains(point) else { return false }
                    // ⌥⌘ is the waterfall's time zoom (VerticalScrollCatcher).
                    if event.modifierFlags.contains([.option, .command]) { return false }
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
            // A zero scroll asks whether scrolling is wanted now (a receiver
            // is open, or a recording is zoomed).
            guard let onScroll, onScroll(0) else { return false }
            pending += delta
            if !scheduled {
                scheduled = true
                let delay = scrollDelay?(pending) ?? 50
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(delay))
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
    /// How far down the grab zone the line is: the middle, or near the
    /// bottom when a bar with its own clicks starts right below it.
    let lineY: CGFloat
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
        .offset(y: lineY - Self.grabHeight / 2)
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
    /// The band plan bar entry whose details are shown.
    @Binding var barPick: BandBarPick?
    @State private var dragStart: Double?
    @State private var draggedEdge: AnalysisBandEdge?
    @State private var panStart: FrequencyViewport?
    @State private var zoomStart: FrequencyViewport?
    @State private var tuneDrag: Double?
    @State private var lastTuneSent = Date.distantPast
    @Environment(\.undoManager) private var undoManager
    @State private var dragAction: DragAction?
    /// When the passband or a filter edge was grabbed: the VFO, the filter
    /// width and the frequency under the pointer, and which side of the VFO
    /// the grab was.
    @State private var filterGrab: (vfo: Double, width: Double, frequency: Double, side: Double)?
    /// Where the last right-click landed, as fractions of the display (0, 0
    /// top left), for the context menu's commands.
    @State private var menuPoint = CGPoint(x: 0.5, y: 0.5)
    /// The display's height at that click.
    @State private var menuHeight: CGFloat = 1
    /// What its notch commands act on.
    @State private var menuNotch: NotchController.Target?
    /// Points either side of a right-click searched for a spike to notch.
    private static let notchReach: CGFloat = 8
    /// The box being drawn with ⇧ on the waterfall, in the waterfall area's points.
    @State private var boxStart: CGPoint?
    @State private var boxEnd: CGPoint?
    /// The view was live until this box was started.
    @State private var boxHeldView = false
    /// Scrolling not yet worth a whole waterfall line.
    @State private var scrollRemainder = ScrollAccumulator()
    /// The decoder whose name tag the pointer is on.
    @State private var decoderHover: String?

    private static let space = "waterfallOverlay"
    private enum DragAction: Equatable { case filter, passband, band, box, pan, tune, marker(UUID), ignore }

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            // `split` is the bottom of the spectrum, `top` the top of the
            // waterfall; the band plan bars lie between them.
            let bars = controller.barGeometry(height: Double(size.height))
            let split = CGFloat(bars.split)
            let top = CGFloat(bars.waterfallTop)
            ZStack(alignment: .topLeading) {
                Canvas { context, canvasSize in
                    drawReceiverCenter(context, size: canvasSize, split: split)
                    drawBand(context, size: canvasSize, split: split, top: top)
                    drawListenZoomSpan(context, size: canvasSize, split: split)
                    drawDecoders(context, size: canvasSize, bars: bars)
                    drawVFO(context, size: canvasSize)
                    drawNotches(context, size: canvasSize, split: split, top: top)
                    drawMarkers(context, size: canvasSize)
                    let belowBars = drawMeasurementBars(context, size: canvasSize, split: split)
                    drawStopbands(context, size: canvasSize, split: split, labelY: belowBars)
                    drawFrequencyAxis(context, size: canvasSize, split: split)
                    drawLevelAxis(context, split: split)
                    drawBoxInProgress(context, size: canvasSize, split: top)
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

                if bars.barsHeight > 0 { barArea(bars, size: size) }

                decoderCard(top: top, width: size.width)

                // Waterfall area.
                Color.clear
                    .contentShape(Rectangle())
                    .frame(width: size.width, height: max(size.height - top, 0))
                    .background(scrollCatcher(height: max(size.height - top, 1)))
                    .offset(y: top)
                    .gesture(dragGesture(width: size.width, height: max(size.height - top, 1), inWaterfall: true, split: top))
                    .onTapGesture(count: 1, coordinateSpace: .named(Self.space)) { location in
                        click(at: location, size: size, split: top, inWaterfall: true)
                    }
            }
            .contextMenu { contextMenu }
            .overlay(alignment: .topLeading) {
                if !controller.markers.isEmpty {
                    // At the bottom left of the spectrum, above the frequency
                    // labels and right of the level labels.
                    MarkerChip(controller: controller)
                        .padding(.leading, 40)
                        .frame(height: max(split - 20, 24), alignment: .bottomLeading)
                }
            }
            .overlay(alignment: .topLeading) { AnalysisBandChip(controller: controller, width: size.width, split: split) }
            .overlay(alignment: .topTrailing) {
                if controller.captureRate > 0 {
                    VStack(alignment: .trailing, spacing: 4) {
                        ZoomChip(controller: controller)
                        HiddenNotchesChip(controller: controller)
                    }
                    .padding(.top, 6)
                    .padding(.trailing, 8)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if controller.captureRate > 0 {
                    TimeScaleChip(controller: controller)
                        .padding(.bottom, 6)
                        .padding(.trailing, 8)
                }
            }
            .overlay(alignment: .topLeading) {
                let lineY = bars.barsHeight > 0 ? SplitHandle.grabHeight - 3 : SplitHandle.grabHeight / 2
                SplitHandle(controller: controller, height: size.height, space: Self.space, lineY: lineY)
                    .frame(width: size.width, height: SplitHandle.grabHeight)
                    .offset(y: split - lineY)
            }
            .gesture(zoomGesture(width: size.width))
            .coordinateSpace(name: Self.space)
            // Clearing markers can be taken back with Edit > Undo (⌘Z).
            .onChange(of: controller.markerClearCount) {
                undoManager?.registerUndo(withTarget: controller) { station in
                    MainActor.assumeIsolated { station.restoreClearedMarkers() }
                }
                undoManager?.setActionName("Clear Markers")
            }
            #if os(macOS)
            .background(ScrollWheelCatcher(onScroll: { delta in
                guard controller.receiver != nil || controller.isZoomed else { return false }
                if delta != 0 { controller.slideView(to: slideTarget(from: controller.slideCenter, moved: delta, width: size.width)) }
                return true
            }, scrollDelay: { delta in
                controller.slideRetunes(to: slideTarget(from: controller.slideCenter, moved: delta, width: size.width)) ? 50 : 16
            }, onZoom: { factor, fraction in
                let anchor = controller.viewport.frequency(atFraction: fraction)
                controller.zoom(by: factor, around: anchor)
            }, onModifiers: { modifiers in
                if controller.heldModifiers != modifiers { controller.heldModifiers = modifiers }
            }, onRightClick: { point in
                menuPoint = point
                menuHeight = size.height
                findNotch(at: point.x, width: size.width)
            }, onFineTune: { steps in
                guard controller.audio.enabled else { return false }
                controller.stepVFO(by: steps)
                return true
            }, onEscape: {
                guard controller.showingMarkerList else { return false }
                controller.showingMarkerList = false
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

    /// Takes the pointer on the band plan bars: point for details, click to
    /// keep them. Dragging and modified clicks work as on the spectrum.
    private func barArea(_ bars: BandBarGeometry, size: CGSize) -> some View {
        Color.clear
            .contentShape(Rectangle())
            .frame(width: size.width, height: CGFloat(bars.barsHeight))
            .offset(y: CGFloat(bars.split))
            .gesture(dragGesture(width: size.width, height: max(CGFloat(bars.split), 1), inWaterfall: false, split: 0))
            .onTapGesture(count: 2, coordinateSpace: .named(Self.space)) { location in
                // On the Memory bar a double-click jumps.
                guard currentModifiers().isEmpty, let flag = memoryFlag(at: location, bars: bars, width: size.width) else { return }
                if flag.stations.count == 1 {
                    controller.jump(to: flag.stations[0])
                } else {
                    controller.memories.pick = MemoryPick(stations: flag.stations, isPinned: true)
                }
            }
            .onTapGesture(count: 1, coordinateSpace: .named(Self.space)) { location in
                if currentModifiers().isEmpty {
                    pinBar(at: location, bars: bars, width: size.width)
                } else {
                    click(at: location, size: size, split: CGFloat(bars.waterfallTop), inWaterfall: false)
                }
            }
            .onContinuousHover(coordinateSpace: .named(Self.space)) { phase in
                switch phase {
                case .active(let location): pointAtBar(location, bars: bars, width: size.width)
                case .ended:
                    decoderHover = nil
                    if barPick?.isPinned == false { barPick = nil }
                    if controller.memories.pick?.isPinned == false { controller.memories.pick = nil }
                }
            }
    }

    /// The flag at a point of the display on the Memory bar.
    private func memoryFlag(at point: CGPoint, bars: BandBarGeometry, width: CGFloat) -> MemoryBarLayout.Flag? {
        guard bars.bar(at: Double(point.y)) == .memories, Double(point.x) >= BandBarLayout.tagWidth else { return nil }
        return controller.memoryBarLayout(width: width).flag(at: Double(point.x))
    }

    /// The band plan entry at a point of the display on the bars.
    private func barEntry(at point: CGPoint, bars: BandBarGeometry, width: CGFloat) -> BandBarEntry? {
        guard let bar = bars.bar(at: Double(point.y)), Double(point.x) >= BandBarLayout.tagWidth else { return nil }
        let visible = controller.viewport.visible
        // Labels don't matter here, so nothing needs measuring.
        let layout = BandBarLayout(plan: controller.bandPlan.bars, lowHz: visible.lowerBound, highHz: visible.upperBound, width: Double(width)) { _ in .infinity }
        return layout.entry(at: Double(point.x), in: bar)
    }

    private func pointAtBar(_ point: CGPoint, bars: BandBarGeometry, width: CGFloat) {
        if controller.memories.pick?.isPinned != true {
            let pick = memoryFlag(at: point, bars: bars, width: width).map { MemoryPick(stations: $0.stations, isPinned: false) }
            if pick != controller.memories.pick { controller.memories.pick = pick }
        }
        let onDecoder = bars.bar(at: Double(point.y)) == .decoders
            ? controller.decoderTags(width: Double(width)).mark(at: Double(point.x))?.id : nil
        if decoderHover != onDecoder { decoderHover = onDecoder }
        guard barPick?.isPinned != true else { return }
        let entry = barEntry(at: point, bars: bars, width: width)
        guard entry != barPick?.entry else { return }
        barPick = entry.map { BandBarPick(entry: $0, hertz: frequency(atX: point.x, width: width), isPinned: false) }
    }

    /// Keeps the details open; a second click on the same entry closes them.
    private func pinBar(at point: CGPoint, bars: BandBarGeometry, width: CGFloat) {
        let old = controller.memories.pick
        if old != nil { controller.memories.pick = nil }
        if bars.bar(at: Double(point.y)) == .memories {
            barPick = nil
            guard let flag = memoryFlag(at: point, bars: bars, width: width) else { return }
            let pick = MemoryPick(stations: flag.stations, isPinned: true)
            if pick != old { controller.memories.pick = pick }
            return
        }
        if bars.bar(at: Double(point.y)) == .decoders {
            barPick = nil
            let mark = controller.decoderTags(width: Double(width)).mark(at: Double(point.x))
            // Beside the tags, a click does nothing.
            if mark != nil || Double(point.x) < BandBarLayout.tagWidth { controller.decoders.show(mark) }
            return
        }
        // The tags at the left open the color key.
        if Double(point.x) < BandBarLayout.tagWidth {
            barPick = nil
            controller.showBandColorKey.toggle()
            return
        }
        let entry = barEntry(at: point, bars: bars, width: width)
        if let old = barPick, old.isPinned, old.entry == entry {
            barPick = nil
        } else {
            barPick = entry.map { BandBarPick(entry: $0, hertz: frequency(atX: point.x, width: width), isPinned: true) }
        }
    }

    /// A single click: plain moves the audio VFO, ⌥ places a marker.
    private func click(at point: CGPoint, size: CGSize, split: CGFloat, inWaterfall: Bool) {
        if barPick != nil { barPick = nil }
        if controller.memories.pick != nil { controller.memories.pick = nil }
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
            // A marker's line comes before the passband it stands in: one
            // often marks the very signal being listened to.
            let grabbed = controller.markerGrab(atX: Double(x), width: Double(width))
            if case .marker(let id) = grabbed { return .marker(id) }
            if let hit = filterHit(x, width: width) {
                let demod = controller.audio.demod
                let here = frequency(atX: x, width: width)
                filterGrab = (demod.vfoFrequency, demod.bandwidth, here, here >= demod.vfoFrequency ? 1 : -1)
                return hit == .edge ? .filter : .passband
            }
            // A locked marker stays, and so does the tuning under it.
            if grabbed != nil { return .ignore }
            // With nothing to retune (a recording), a plain drag pans.
            return controller.receiver != nil ? .tune : .pan
        case .analyze:
            // On the waterfall: always a time and frequency box. On the
            // spectrum: a band with no time limits, or near one of its
            // lines, that line.
            switch controller.analyzeDrag(fromX: Double(x), width: Double(width), inWaterfall: inWaterfall) {
            case .box: return .box
            case .edge(let edge): draggedEdge = edge
            case .newBand: dragStart = frequency(atX: x, width: width)
            }
            return .band
        case .view:
            return .pan
        case .measure:
            if case .marker(let id) = controller.markerGrab(atX: Double(x), width: Double(width)) { return .marker(id) }
            return .ignore
        }
    }

    // MARK: Context menu

    @ViewBuilder
    private var contextMenu: some View {
        let here = controller.viewport.frequency(atFraction: Double(menuPoint.x))
        let top = controller.barGeometry(height: Double(menuHeight)).waterfallTop / Double(max(menuHeight, 1))
        Text(FrequencyFormatting.string(hertz: here, decimals: 3))
        Button("Listen Here") { controller.listenSuggested(at: here) }
        if controller.receiver != nil {
            Button("Tune Here") { controller.tune(to: here) }
        }
        Button("Zoom In Here") { controller.zoomIn(at: here) }
        if controller.isZoomed {
            Button("Full Span") { controller.zoomToFullSpan() }
        }
        Divider()
        Button("Place Marker") {
            if Double(menuPoint.y) > top {
                let fraction = (Double(menuPoint.y) - top) / max(1 - top, 0.01)
                controller.placeWaterfallMarker(frequency: here, fraction: fraction)
            } else {
                controller.placeSpectrumMarker(frequency: here)
            }
        }
        if controller.receiver != nil {
            Button("Check Signal Here") {
                controller.checkSignal(near: here)
            }
        }
        NotchMenuItems(controller: controller, target: menuNotch ?? .place(here), fromZoom: false)
        Menu("Peak Search") { PeakSearchMenuItems(controller: controller) }
        if !controller.markers.isEmpty {
            MarkerMenuItems(controller: controller)
        }
        if controller.selection != nil {
            Button("Use Selection as Analysis Band") { controller.useSelectionAsAnalysisBand() }
            Button("Add Selection as Background Zone") { controller.addSelectionAsBackgroundZone() }
        }
        if controller.manualBand != nil {
            Button("Remove Analysis Band") { controller.removeAnalysisBand() }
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

    /// Where the middle of the view goes when the display is moved `moved`
    /// points to the right.
    private func slideTarget(from center: Double, moved: CGFloat, width: CGFloat) -> Double {
        center - Double(moved / max(width, 1)) * controller.viewport.visibleWidth
    }

    /// Grab-and-drag: the spectrum follows the pointer. A zoomed view moves
    /// inside the capture; past its edge, and at full span, the receiver is
    /// retuned, at most 20 times a second while dragging.
    private func slideTuner(translation: CGFloat, width: CGFloat, final: Bool) {
        if tuneDrag == nil { tuneDrag = controller.slideCenter }
        guard let start = tuneDrag else { return }
        let target = slideTarget(from: start, moved: translation, width: width)
        if controller.slideRetunes(to: target) {
            let now = Date()
            guard final || now.timeIntervalSince(lastTuneSent) > 0.05 else { return }
            lastTuneSent = now
        }
        controller.slideView(to: target)
    }

    // MARK: Box selection and scrolling

    private func commitBox(from start: CGPoint, to end: CGPoint, width: CGFloat, height: CGFloat) {
        guard WaterfallGeometry.isBox(from: start, to: end), let lines = boxLines(from: start, to: end, height: height) else {
            if boxHeldView { controller.goLive() }
            return
        }
        let f0 = frequency(atX: start.x, width: width)
        let f1 = frequency(atX: end.x, width: width)
        guard controller.region(fromLine: lines.older, toLine: lines.newer, frequencies: f0, f1) != nil else {
            // Wholly in the grayed-out side of a saved box.
            if boxHeldView { controller.goLive() }
            return
        }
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

    /// The box being drawn, stopped at the edges of a saved box's band. It
    /// has no width when it lies wholly outside them.
    private func boxRect(from start: CGPoint, to end: CGPoint, newerLine: Int?, width: CGFloat, split: CGFloat) -> CGRect {
        var x0 = min(start.x, end.x), x1 = max(start.x, end.x)
        if let band = newerLine.flatMap({ controller.savedBand(ofLine: $0) }) {
            let low: CGFloat = CGFloat(controller.viewport.fraction(of: band.lowerBound)) * width
            let high: CGFloat = CGFloat(controller.viewport.fraction(of: band.upperBound)) * width
            x0 = min(max(x0, low), high)
            x1 = min(max(x1, low), high)
        }
        return CGRect(x: x0, y: split + min(start.y, end.y), width: x1 - x0, height: abs(end.y - start.y))
    }

    private func drawBoxInProgress(_ context: GraphicsContext, size: CGSize, split: CGFloat) {
        guard let start = boxStart, let end = boxEnd, WaterfallGeometry.isBox(from: start, to: end) else { return }
        let lines = boxLines(from: start, to: end, height: size.height - split)
        let rect = boxRect(from: start, to: end, newerLine: lines?.newer, width: size.width, split: split)
        guard rect.width > 0 else { return }
        context.fill(Path(rect), with: .color(Color.yellow.opacity(0.12)))
        context.stroke(Path(rect), with: .color(Color.yellow), style: StrokeStyle(lineWidth: 1.5, dash: [5, 3]))
    }

    /// What the box being dragged covers, for the label the overlay above
    /// draws, where nothing hides it.
    private func updateBoxLabel(width: CGFloat, height: CGFloat, split: CGFloat) {
        guard let start = boxStart, let end = boxEnd, WaterfallGeometry.isBox(from: start, to: end),
              let lines = boxLines(from: start, to: end, height: height) else {
            controller.boxLabel = nil
            return
        }
        let rect = boxRect(from: start, to: end, newerLine: lines.newer, width: width, split: split)
        if rect.width <= 0 {
            controller.boxLabel = BoxLabel(box: rect, text: StationController.artifactWarning)
            return
        }
        guard let region = controller.region(fromLine: lines.older, toLine: lines.newer,
                                             frequencies: frequency(atX: start.x, width: width),
                                             frequency(atX: end.x, width: width)) else {
            controller.boxLabel = nil
            return
        }
        controller.boxLabel = BoxLabel(box: rect, text: controller.drawingSummary(of: region))
    }

    @ViewBuilder
    private func scrollCatcher(height: CGFloat) -> some View {
        #if os(macOS)
        // The catcher sums the scroll and reports it once a frame; whole
        // lines move, the remainder carries over, so a slow trackpad scroll
        // moves steadily instead of rounding to nothing.
        VerticalScrollCatcher(onScroll: { points, precise in
            // A wheel notch moves 30 rows, however many lines they hold.
            let linesPerPoint = precise ? Double(controller.linesOnScreen) / Double(height) : 30 * Double(controller.timeScale.linesPerRow)
            let lines = scrollRemainder.add(points: Double(points), linesPerPoint: linesPerPoint)
            if lines != 0 { controller.scrollHistory(byLines: lines) }
        }, onTimeZoom: { steps, fraction in
            controller.changeTimeScale(by: steps, keeping: fraction)
        })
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

    /// Where each running decoder reads: lines at its band's edges over the
    /// spectrum and the waterfall, whether Listen is on or not. The names are
    /// on the bar between them.
    private func drawDecoders(_ context: GraphicsContext, size: CGSize, bars: BandBarGeometry) {
        for tag in controller.decoderTags(width: Double(size.width)).tags {
            DecoderMark.drawLines(context, tag, from: 0, to: CGFloat(bars.split), width: size.width)
            DecoderMark.drawLines(context, tag, from: CGFloat(bars.waterfallTop), to: size.height, width: size.width)
        }
    }

    /// Details of the decoder under the pointer, below its tag.
    @ViewBuilder
    private func decoderCard(top: CGFloat, width: CGFloat) -> some View {
        if let id = decoderHover, let tag = controller.decoderTags(width: Double(width)).tags.first(where: { $0.mark.id == id }) {
            let x = CGFloat(tag.left + tag.width / 2) - DecoderMarkCard.width / 2
            DecoderMarkCard(mark: tag.mark)
                .offset(x: max(min(x, width - DecoderMarkCard.width - 8), 8), y: top + 8)
                .allowsHitTesting(false)
        }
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
        let label = FrequencyFormatting.string(hertz: demod.vfoFrequency, decimals: 3) + " " + controller.audio.mode.name
        context.draw(Text(label).font(.caption.monospacedDigit()).foregroundColor(.orange),
                     at: CGPoint(x: xv + 6, y: 4), anchor: .topLeading)
    }

    /// What a right-click's notch commands act on. `x`: as a fraction of the width.
    private func findNotch(at x: CGFloat, width: CGFloat) {
        let view = controller.viewport
        let here = view.frequency(atFraction: Double(x))
        let reach = Double(Self.notchReach / max(width, 1)) * view.visibleWidth
        menuNotch = controller.notches.target(at: here, reach: reach, fromZoom: false)
    }

    /// The notches: a pink mark at the top, and their width where it is wide
    /// enough to see. Hidden ones are covered, but never the band plan bars.
    private func drawNotches(_ context: GraphicsContext, size: CGSize, split: CGFloat, top: CGFloat) {
        let hides = controller.audio.placedNotches.hidden
        let view = controller.viewport
        for band in controller.notches.bands {
            let x0 = CGFloat(view.fraction(of: band.range.lowerBound)) * size.width
            let x1 = CGFloat(view.fraction(of: band.range.upperBound)) * size.width
            guard x1 > -6, x0 < size.width + 6 else { continue }
            let drawing = NotchDrawing(low: x0, high: x1, isHidden: hides)
            drawing.draw(context, from: 0, to: split)
            drawing.draw(context, from: top, to: size.height)
            drawing.drawMark(context)
        }
    }

    /// Marker lines: dashed, solid when locked; the two the readout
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
                           style: StrokeStyle(lineWidth: width, dash: marker.locked ? [] : [4, 3]))
            context.draw(Text(marker.name).font(.caption.bold()).foregroundColor(color),
                         at: CGPoint(x: x + 4, y: 30), anchor: .topLeading)
        }
    }

    /// Measurement bars: a line with end ticks across the spectrum between
    /// two markers, near the top of the spectrum, labelled with the
    /// measurement; at each marker a diamond on the signal's peak and a
    /// dashed line at its average level across its band. Kept bars are
    /// solid, the live pair's bar is dashed. Returns the middle of the next
    /// free line of text below them.
    private func drawMeasurementBars(_ context: GraphicsContext, size: CGSize, split: CGFloat) -> CGFloat {
        var nextBarY: CGFloat = 64
        let shown = controller.visibleMeasurements
        guard !shown.isEmpty, split > 40 else { return nextBarY - 12 }
        let view = controller.viewport
        let scale = controller.waterfall.scale
        func x(_ f: Double) -> CGFloat { CGFloat(view.fraction(of: f)) * size.width }
        func y(_ db: Double) -> CGFloat { split - CGFloat(scale.level(Float(db))) * split }
        for item in shown {
            let m = item.measurement
            let color = Color.pink
            let kept = item.bar != nil
            // Signal marks: diamond at the peak, dashed average across the
            // band, moving with the trace while the text holds still.
            for signal in controller.signalMarks(for: m) {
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
            // To a marker the receiver doesn't cover there is nothing to
            // measure across; the chip and the list say so.
            guard m.notReceived.isEmpty else { continue }
            // The bar and its text, at a fixed height under the badges and
            // marker names, so they hold still while the levels change; the
            // next bar goes below. Nothing to draw when the whole bar is off
            // to one side.
            let x0 = min(x(m.from.frequency), x(m.to.frequency)), x1 = max(x(m.from.frequency), x(m.to.frequency))
            guard x1 >= 0, x0 <= size.width else { continue }
            let (left, right) = m.from.frequency <= m.to.frequency ? (m.from, m.to) : (m.to, m.from)
            let leftOff = x0 < 0, rightOff = x1 > size.width
            let barY = min(nextBarY, split - 8)
            nextBarY += leftOff || rightOff ? 52 : 38
            let start = max(x0, 0), end = min(x1, size.width)
            var bar = Path()
            bar.move(to: CGPoint(x: start, y: barY))
            bar.addLine(to: CGPoint(x: end, y: barY))
            let ticks: [(x: CGFloat, off: Bool)] = [(x0, leftOff), (x1, rightOff)]
            for (tick, off) in ticks where !off {
                bar.move(to: CGPoint(x: tick, y: barY - 5))
                bar.addLine(to: CGPoint(x: tick, y: barY + 5))
            }
            context.stroke(bar, with: .color(color), style: StrokeStyle(lineWidth: kept ? 1.5 : 1, dash: kept ? [] : [5, 3]))
            // An arrowhead where the bar runs off to a marker off screen.
            let heads: [(tip: CGFloat, back: CGFloat, off: Bool)] = [(start, start + 8, leftOff), (end, end - 8, rightOff)]
            for (tip, back, off) in heads where off {
                var head = Path()
                head.move(to: CGPoint(x: tip, y: barY))
                head.addLine(to: CGPoint(x: back, y: barY - 5))
                head.addLine(to: CGPoint(x: back, y: barY + 5))
                head.closeSubpath()
                context.fill(head, with: .color(color))
            }
            // Over the middle of the part on screen.
            let headline = context.resolve(Text(m.barHeadline).font(.caption.monospacedDigit().bold()).foregroundColor(color))
            let widest = context.resolve(Text(m.barHeadlineWithLevels).font(.caption.monospacedDigit().bold()))
            let headlineX: CGFloat = (start + end) / 2 - widest.measure(in: size).width / 2
            drawBacked(context, headline, x: headlineX, bottom: barY - 3, size: size)
            // Each end's levels under the bar, outside it; those of a marker
            // off screen a line lower, at the edge it is past.
            let ends: [(marker: MeasureMarker, off: Bool, isLeft: Bool)] = [(left, leftOff, true), (right, rightOff, false)]
            for (marker, off, isLeft) in ends {
                let levels = context.resolve(Text(m.barLevels(for: marker, offScreen: off)).font(.caption2.monospacedDigit())
                    .foregroundColor(color))
                let measured = levels.measure(in: size)
                let textX: CGFloat
                if off {
                    textX = isLeft ? 0 : size.width
                } else {
                    textX = isLeft ? x0 - 4 - measured.width : x1 + 4
                }
                let lower: CGFloat = off ? 14 : 0
                let bottom: CGFloat = barY + 3 + measured.height + lower
                drawBacked(context, levels, x: textX, bottom: bottom, size: size)
            }
        }
        return nextBarY - 12
    }

    /// Text over the spectrum on a dark plate, so the trace behind it
    /// doesn't blur it, kept inside the display.
    private func drawBacked(_ context: GraphicsContext, _ text: GraphicsContext.ResolvedText, x: CGFloat, bottom: CGFloat, size: CGSize) {
        let measured = text.measure(in: size)
        let left = max(min(x, size.width - measured.width - 6), 6)
        let box = CGRect(x: left, y: bottom - measured.height, width: measured.width, height: measured.height)
        context.fill(Path(roundedRect: box.insetBy(dx: -3, dy: 0), cornerRadius: 3), with: .color(Color.black.opacity(0.6)))
        context.draw(text, at: box.origin, anchor: .topLeading)
    }

    private func setBand(_ a: Double, _ b: Double) {
        // Stops at the edges of a saved box's band, as a box does.
        guard let kept = StationController.clamp(a, b, to: controller.savedBand), kept.upperBound > kept.lowerBound else { return }
        controller.analysisBand.mode = .manual(lower: kept.lowerBound, upper: kept.upperBound)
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
    private func drawStopbands(_ context: GraphicsContext, size: CGSize, split: CGFloat, labelY: CGFloat) {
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
            // Below the badges, marker names and measurement bars along the
            // top of the spectrum.
            if box.width > 70 {
                context.draw(text, at: CGPoint(x: box.midX, y: min(labelY, split - 40)), anchor: .center)
            }
        }
    }

    /// The receiver's own center spike (zero-IF receivers): a faint dashed
    /// band, at least 3 points wide, with a "receiver center" caption low in
    /// the spectrum, above the frequency labels, so nobody takes it for a
    /// signal.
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
        let caption = context.resolve(text)
        let captionSize = caption.measure(in: size)
        // The frequency labels stand on the divider, as tall as this caption.
        // With markers, the marker chip is on the line above those.
        let y: CGFloat = split - 5 - captionSize.height - 4 - captionSize.height / 2 - controller.markerChipRow
        guard y > captionSize.height / 2,
              let x = ReceiverCenter.captionStart(zone: Double(box.minX) ... Double(box.maxX), captionWidth: Double(captionSize.width),
                                                  displayWidth: Double(size.width)) else { return }
        context.draw(caption, at: CGPoint(x: x, y: y), anchor: .leading)
    }

    private func drawBand(_ context: GraphicsContext, size: CGSize, split: CGFloat, top: CGFloat) {
        guard case .manual(let lower, let upper) = controller.analysisBand.mode else { return }
        let x0 = CGFloat(controller.viewport.fraction(of: lower)) * size.width
        let x1 = CGFloat(controller.viewport.fraction(of: upper)) * size.width
        // Outline only over the waterfall, so the colors inside the band are
        // never changed; the tint, if on, covers the spectrum only.
        let low = min(x0, x1), width = abs(x1 - x0)
        context.fill(Path(CGRect(x: low, y: 0, width: width, height: split)),
                     with: .color(Color.yellow.opacity(controller.historySettings.tintOverlays ? 0.12 : 0.06)))
        context.fill(Path(CGRect(x: low, y: top, width: width, height: 4)), with: .color(Color.yellow.opacity(0.8)))
        for x in [x0, x1] {
            var line = Path()
            line.move(to: CGPoint(x: x, y: 0))
            line.addLine(to: CGPoint(x: x, y: size.height))
            context.stroke(line, with: .color(Color.yellow.opacity(0.8)), lineWidth: 1.5)
            // A grip on the spectrum, where ⇧-drag moves the line.
            let grip = CGRect(x: x - 3, y: 0, width: 6, height: 12)
            context.fill(Path(roundedRect: grip, cornerRadius: 2), with: .color(Color.yellow))
        }
    }

    private func drawFrequencyAxis(_ context: GraphicsContext, size: CGSize, split: CGFloat) {
        let grid = Color.white.opacity(0.15)
        let label = Color.white.opacity(0.75)
        // Room for a label such as "14.1702 MHz" and a gap, points.
        let labelWidth: CGFloat = 110
        let half: CGFloat = 36
        let ticks = FrequencyTicks(visible: controller.viewport.visible, maximumLabels: max(Int(size.width / labelWidth), 1))
        for tick in ticks.ticks {
            let x = CGFloat(controller.viewport.fraction(of: tick.frequency)) * size.width
            var line = Path()
            line.move(to: CGPoint(x: x, y: 0))
            line.addLine(to: CGPoint(x: x, y: split))
            context.stroke(line, with: .color(grid), lineWidth: 1)
            // Clear of the level labels on the left, the right edge and the
            // divider's grip below.
            if let text = tick.label, x >= half + 30, x <= size.width - half {
                context.draw(Text(text).font(.caption2.monospacedDigit()).foregroundColor(label),
                             at: CGPoint(x: x, y: split - 5), anchor: .bottom)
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
                // Between the level labels and the zoom chip; without the
                // hint when there isn't room for it.
                ViewThatFits(in: .horizontal) {
                    capsule(badge.title, hint: badge.hint)
                    capsule(badge.title, hint: nil)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 40)
                .padding(.trailing, 290)
                .padding(.top, 6)
            }
            .allowsHitTesting(false)
            .transition(.opacity)
        }
    }

    private func capsule(_ title: String, hint: String?) -> some View {
        HStack(spacing: 6) {
            Text(title).bold()
            if let hint { Text(hint) }
        }
        .font(.caption)
        .lineLimit(1)
        .fixedSize()
        .foregroundStyle(.black)
        .padding(.horizontal, 10)
        .padding(.vertical, 3)
        .background(PointerModeBadge.tint(set), in: Capsule())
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
    static func update(_ set: PointerSet, inside: Bool, over grab: MarkerGrab? = nil, onBandEdge: Bool = false) {
        #if os(macOS)
        guard inside else { return }
        // Over a marker's line: a drag moves it, or it is locked.
        if set == .navigate || set == .measure, let grab {
            switch grab {
            case .marker: NSCursor.resizeLeftRight.set()
            case .locked: NSCursor.operationNotAllowed.set()
            }
            return
        }
        switch set {
        case .navigate: NSCursor.arrow.set()
        case .analyze where onBandEdge: NSCursor.resizeLeftRight.set()
        case .analyze, .measure: NSCursor.crosshair.set()
        case .view: NSCursor.openHand.set()
        }
        #endif
    }
}

// MARK: Analysis band chip

/// Names the two yellow lines, on the spectrum between them or beside a
/// narrow band, with a button that removes them.
private struct AnalysisBandChip: View {
    let controller: StationController
    let width: CGFloat
    /// The bottom of the spectrum.
    let split: CGFloat
    @State private var chipWidth: CGFloat = 130

    var body: some View {
        if let band = controller.manualBand, split > 90 {
            let x0: CGFloat = CGFloat(controller.viewport.fraction(of: band.lowerBound)) * width
            let x1: CGFloat = CGFloat(controller.viewport.fraction(of: band.upperBound)) * width
            if x1 > 0, x0 < width {
                HStack(spacing: 5) {
                    Text("Analysis band " + FrequencyFormatting.string(hertz: band.upperBound - band.lowerBound))
                        .monospacedDigit()
                        .foregroundStyle(Color.yellow)
                    Button { controller.removeAnalysisBand() } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(Color.white.opacity(0.85))
                    }
                    .buttonStyle(.plain)
                    .help("Remove the analysis band and its two yellow lines. The whole capture is analyzed again.")
                    .accessibilityLabel("Remove Analysis Band")
                }
                .font(.caption)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.black.opacity(0.75), in: Capsule())
                .background(GeometryReader { geometry in
                    Color.clear
                        .onAppear { chipWidth = geometry.size.width }
                        .onChange(of: geometry.size.width) { chipWidth = geometry.size.width }
                })
                .help("The two yellow lines limit what the side plot, Inspect Band Live and live radar analysis look at. To move a line, ⇧-drag it here on the spectrum. Boxes drawn on the waterfall have limits of their own.")
                // Above the frequency labels, the receiver center caption
                // and the marker chip.
                .offset(x: place(from: x0, to: x1), y: split - 64 - controller.markerChipRow)
            }
        }
    }

    /// Between the lines when there is room, else right of them, else left.
    private func place(from x0: CGFloat, to x1: CGFloat) -> CGFloat {
        let left: CGFloat = max(x0, 40), right: CGFloat = min(x1, width)
        if right - left >= chipWidth + 12 { return (left + right - chipWidth) / 2 }
        if x1 + 8 + chipWidth <= width { return x1 + 8 }
        return max(x0 - 8 - chipWidth, 0)
    }
}

// MARK: Time zoom

/// A pop-up button at the bottom right of the waterfall: how much time it
/// shows, and the choices.
private struct TimeScaleChip: View {
    let controller: StationController

    var body: some View {
        Menu {
            TimeScaleMenuItems(controller: controller)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "clock")
                Text("Time on screen: " + controller.timeStepText())
                    .monospacedDigit()
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 8, weight: .semibold))
            }
            .font(.caption)
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Color(white: 0.12).opacity(0.9), in: Capsule())
            .contentShape(Capsule())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("How many lines each row of the waterfall stands for, and in parentheses the time that shows from top to bottom. The time also depends on the window's height. More lines squeeze more time in: each row averages about a second and keeps the strongest, so short signals stay visible. What is recorded doesn't change. Also ⌥⌘-scroll over the waterfall.")
    }
}

/// The amounts of time to choose from, most first.
struct TimeScaleMenuItems: View {
    let controller: StationController

    var body: some View {
        Picker("Time on Screen", selection: Binding(get: { controller.timeScale.step },
                                                    set: { controller.setTimeScale(step: $0) })) {
            ForEach(controller.timeSteps, id: \.self) { step in
                Text(controller.timeStepText(step))
                    .tag(step)
            }
        }
        .pickerStyle(.inline)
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

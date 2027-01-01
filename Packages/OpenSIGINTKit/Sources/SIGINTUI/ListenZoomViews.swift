// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(SwiftUI) && canImport(CoreGraphics)
import CoreGraphics
import Foundation
import Observation
import QuartzCore
#if os(macOS)
import AppKit
#endif
import SIGINTAnalysis
import SIGINTAudio
import SIGINTCore
import SIGINTDisplay
import SwiftUI

// MARK: Docked strip

/// The listening zoom docked under the main waterfall while listening: a
/// header with the fine-tuning controls, then the zoom display. Folds to
/// its header; the top edge drags to change its height.
struct ListenZoomStrip: View {
    @Bindable var controller: StationController

    private var state: ListenZoomState { controller.listenZoom }

    var body: some View {
        VStack(spacing: 0) {
            resizeHandle
            ListenZoomHeader(controller: controller, docked: true)
            if !state.folded {
                ListenZoomDisplay(controller: controller)
                    .frame(height: state.dockedHeight)
            }
        }
        .background(Color.black)
    }

    private var resizeHandle: some View {
        StripResizeHandle(height: state.dockedHeight, standard: ListenZoomState.defaultHeight,
                          help: "Drag to make the Listen Zoom taller or shorter; double-click for the default height.") { height in
            guard !state.folded else { return }
            state.dockedHeight = min(max(height, ListenZoomState.minimumHeight), ListenZoomState.maximumHeight)
        }
    }
}

// MARK: Header

/// Title, readout and fine-tuning buttons above the zoom display.
struct ListenZoomHeader: View {
    @Bindable var controller: StationController
    /// In the main window (fold and pop-out buttons) or in the Listen
    /// window (a dock button).
    let docked: Bool
    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    #endif
    /// Dock, when the header is hosted where the window environment does
    /// not reach (the pop-out window's first-click host).
    var onDock: (() -> Void)? = nil

    private var state: ListenZoomState { controller.listenZoom }
    private var demod: DemodSettings { controller.audio.demod }

    var body: some View {
        // Several widths. The group names Tune, Filter and Zoom stay at
        // every width; first the extras drop to icons, then they move into
        // a "More" menu. Never wraps: each piece keeps one line. The docked
        // strip and the Listen window keep the same order.
        ViewThatFits(in: .horizontal) {
            row(.full)
            row(.icons)
            row(.menu)
            row(.tight)
            row(.bare)
        }
        // Narrower still, the row is cut off at the right instead of making
        // the whole window wider than the screen (which pushed the sidebar
        // off its left edge).
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .clipped()
        .controlSize(.small)
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        // Only behind the header itself: a ShapeStyle background otherwise
        // runs up under the Listen window's title bar, splitting it into
        // the sidebar's colour and this grey.
        .background(.bar, ignoresSafeAreaEdges: [])
    }

    /// How much room the header has.
    enum Fit {
        /// Everything, labelled.
        case full
        /// Snap, Main zoom and Window as icons; no "Listen Zoom" title.
        case icons
        /// Center, Snap, Main zoom and Window in a "More" menu.
        case menu
        /// As `menu`, and the filter's arrows and reset leave the header
        /// (Narrower and Wider stay in the filter's pop-up button).
        case tight
        /// As `tight`, without the S meter, which the sidebar shows too.
        case bare
    }

    private func row(_ fit: Fit) -> some View {
        HStack(spacing: fit == .full ? 10 : 6) {
            if docked {
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) { state.folded.toggle() }
                } label: {
                    Image(systemName: state.folded ? "chevron.right" : "chevron.down").font(.caption.bold())
                }
                .buttonStyle(.borderless)
                .help(state.folded ? "Show the listening zoom." : "Fold the listening zoom to this line.")
            }
            // The Listen window's title already says so; leave the room
            // for the controls there.
            if docked && fit == .full { Text("Listen Zoom").font(.headline).oneLine() }
            // Bold in the primary text color, easy to read in light and dark
            // (orange text was hard to see); the orange dot keeps the tie
            // to the orange VFO line.
            HStack(spacing: 4) {
                Circle().fill(Color.orange).frame(width: 8, height: 8)
                Text(FrequencyFormatting.string(hertz: demod.vfoFrequency, decimals: 3) + " " + controller.audio.mode.name)
                    .font(.callout.monospacedDigit().weight(.bold))
                    .foregroundStyle(.primary)
            }
            .oneLine()
            // The full note and its button stay with the Listen controls;
            // this only makes sure it is seen.
            if let alert = controller.listenAlert {
                Label("Check Listen", systemImage: "exclamationmark.triangle.fill")
                    .compactLabel(fit != .full)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.orange))
                    .oneLine()
                    .help(alert)
            }
            if fit != .bare { SMeterStrip(controller: controller) }
            Spacer(minLength: 8)
            tuning(withCenter: fit == .full || fit == .icons).controlGroupBox()
            filter(arrows: fit != .tight && fit != .bare).controlGroupBox()
            zoom.controlGroupBox()
            divider
            if fit == .menu || fit == .tight || fit == .bare {
                moreMenu
            } else {
                snapToggle(compact: fit == .icons)
                mainZoomButton(compact: fit == .icons)
                windowButton(compact: fit == .icons)
            }
        }
    }

    private var divider: some View {
        Rectangle().fill(Color.secondary.opacity(0.6)).frame(width: 2, height: 18)
    }

    /// A group's name, always shown so − and + can't be mistaken for zoom.
    private func groupName(_ name: String) -> some View {
        Text(name).foregroundStyle(.secondary).oneLine()
    }

    /// Tune: step down, the step, step up, and snap onto the signal.
    private func tuning(withCenter: Bool) -> some View {
        HStack(spacing: 2) {
            groupName("Tune")
            Button { controller.stepVFO(by: -1) } label: { Image(systemName: "chevron.left") }
                .help("Tune down\nOne step lower (← with the zoom selected, or ⌥⌘←; with ⇧, ten steps).")
            Text(Self.stepText(controller.vfoStep))
                .font(.caption.monospacedDigit())
                .oneLine()
                .frame(minWidth: 44)
                .help("The fine-tuning step for this mode.")
            Button { controller.stepVFO(by: 1) } label: { Image(systemName: "chevron.right") }
                .help("Tune up\nOne step higher (→ with the zoom selected, or ⌥⌘→; with ⇧, ten steps).")
            if withCenter { centerButton.padding(.leading, 4) }
        }
        // Outlined, so it's plain where each button starts and ends.
        .buttonStyle(.bordered)
    }

    private var centerButton: some View {
        Button { controller.snapVFOToSignal() } label: {
            // A word, never just an icon: no symbol said this clearly.
            Text("Center").oneLine()
        }
        .accessibilityLabel("To carrier center")
        .help("To carrier center\nMoves the listening frequency to the right spot on the nearest signal for the mode you're using: the carrier, or the middle of an FM signal. If there's no signal nearby, nothing changes. (⌥⌘J)")
    }

    /// Filter: its name and a pop-up button of usual widths for the mode,
    /// showing the width in cyan like the passband. No bare − and +, which
    /// read as zoom; ↑/↓ and dragging the passband edge still step it.
    private func filter(arrows: Bool) -> some View {
        HStack(spacing: 4) {
            groupName("Filter")
            // Arrows that close in and spread out show what happens to the
            // passband (Scott's idea), and can't be taken for Zoom's − and +.
            if arrows { narrowerButton }
            filterMenu
            if arrows {
                widerButton
                FilterResetButton(controller: controller, outlined: true)
            }
        }
        .buttonStyle(.bordered)
        // A digital mode has one width.
        .disabled(controller.audio.digital != nil)
    }

    private var narrowerButton: some View {
        Button { controller.stepFilter(by: -1) } label: {
            Image(systemName: "arrow.right.and.line.vertical.and.arrow.left")
        }
        .accessibilityLabel("Narrower filter")
        .help("Narrower filter\nNarrows the filter one step (⌥⌘↓).")
    }

    private var filterMenu: some View {
        Menu {
            ForEach(StationController.usualFilterWidths(for: demod.mode), id: \.self) { width in
                Button(FrequencyFormatting.string(hertz: width, decimals: width < 10_000 ? 1 : 0)) {
                    controller.setFilterWidth(width)
                }
            }
            Divider()
            Button("Narrower (↓)") { controller.stepFilter(by: -1) }
            Button("Wider (↑)") { controller.stepFilter(by: 1) }
        } label: {
            Text(FrequencyFormatting.string(hertz: demod.bandwidth, decimals: 1))
                .monospacedDigit()
                .foregroundStyle(.cyan)
                .oneLine()
        }
        .menuStyle(.button)
        .fixedSize() // never cut off the unit ("199.4 kHz")
        .help("Filter width\nWhat you hear: the cyan passband. Pick a usual width for the mode; ↑/↓ with the zoom selected (or ⌥⌘↑/↓) step it, and so does dragging the passband's edge.")
    }

    private var widerButton: some View {
        Button { controller.stepFilter(by: 1) } label: {
            Image(systemName: "arrow.left.and.line.vertical.and.arrow.right")
        }
        .accessibilityLabel("Wider filter")
        .help("Wider filter\nWidens the filter one step (⌥⌘↑).")
    }

    /// Zoom: out, the span shown (a pop-up button), in. Changes only what
    /// the zoom shows, never what you hear.
    private var zoom: some View {
        HStack(spacing: 2) {
            groupName("Zoom")
            Button { controller.stepZoomSpan(by: 1) } label: { zoomSign("minus") }
                .accessibilityLabel("Zoom out")
                .help("Zoom out\nShow a wider span around the listening frequency (⌘-scroll or pinch on the zoom).")
            Menu {
                Button("Auto (fits the filter)") { state.span = nil }
                Divider()
                ForEach(VFOZoomAnalyzer.spans, id: \.self) { span in
                    Button(FrequencyFormatting.compact(hertz: span)) { state.span = span }
                }
            } label: {
                Text(spanLabel).monospacedDigit().oneLine()
            }
            .menuStyle(.button)
            .fixedSize()
            .help("Zoom span\nHow much the zoom shows around the listening frequency. It doesn't change what you hear; the filter does.")
            Button { controller.stepZoomSpan(by: -1) } label: { zoomSign("plus") }
                .accessibilityLabel("Zoom in")
                .help("Zoom in\nShow a narrower span around the listening frequency (⌘-scroll or pinch on the zoom).")
        }
        .buttonStyle(.bordered)
    }

    /// A plain, bold − or + (Scott found the ones inside magnifier icons too
    /// small to tell apart). The group's "Zoom" name sits just before them.
    private func zoomSign(_ name: String) -> some View {
        Image(systemName: name)
            .font(.body.weight(.bold))
            .frame(minWidth: 14)
    }

    private func snapToggle(compact: Bool) -> some View {
        Toggle(compact ? "Snap" : "Snap clicks", isOn: Binding(get: { state.snapClicks }, set: { state.snapClicks = $0 }))
            #if os(macOS)
            .toggleStyle(.checkbox)
            #endif
            .oneLine()
            .help("Snap clicks\nClick near a signal to tune to its center. If there's no signal nearby, you tune exactly where you clicked. Click again inside the signal to tune to that exact spot.")
    }

    private func mainZoomButton(compact: Bool) -> some View {
        Button {
            controller.toggleZoomToVFO()
        } label: {
            Label(controller.isZoomedOnVFO ? "Main: zoom out" : "Main: zoom here",
                  systemImage: controller.isZoomedOnVFO ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                .compactLabel(compact)
        }
        .buttonStyle(.bordered)
        .help(controller.isZoomedOnVFO
              ? "Main: zoom out\nZoom the main display back out (⌥⌘Z)."
              : "Main: zoom here\nZoom the main display in around the listening frequency (⌥⌘Z).")
    }

    @ViewBuilder
    private func windowButton(compact: Bool) -> some View {
        #if os(macOS)
        if docked {
            Button {
                openWindow(id: ListenScene.windowID)
            } label: {
                Label("Window", systemImage: "macwindow.on.rectangle").compactLabel(compact)
            }
            .buttonStyle(.bordered)
            .help("Window\nOpen the zoom and the Listen controls in their own window, for a second screen.")
        } else {
            Button {
                dock()
            } label: {
                Label("Dock", systemImage: "rectangle.bottomhalf.inset.filled").compactLabel(compact)
            }
            .buttonStyle(.bordered)
            .help("Dock\nClose this window and put the zoom and the Listen controls back in the main window.")
        }
        #endif
    }

    #if os(macOS)
    private func dock() {
        if let onDock { onDock() } else { dismissWindow(id: ListenScene.windowID) }
    }
    #endif

    /// The less-used controls, when the strip is narrow.
    private var moreMenu: some View {
        Menu {
            Button("Center on the Carrier (⌥⌘J)") { controller.snapVFOToSignal() }
            Toggle("Snap Clicks", isOn: Binding(get: { state.snapClicks }, set: { state.snapClicks = $0 }))
            Button(controller.isZoomedOnVFO ? "Main Display: Zoom Out (⌥⌘Z)" : "Main Display: Zoom Here (⌥⌘Z)") {
                controller.toggleZoomToVFO()
            }
            #if os(macOS)
            if docked {
                Button("Open in a Window") { openWindow(id: ListenScene.windowID) }
            } else {
                Button("Dock in the Main Window") { dock() }
            }
            #endif
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .menuStyle(.button)
        .fixedSize()
        .accessibilityLabel("More")
        .help("More\nCenter, Snap clicks, the main display's zoom and the window.")
    }

    /// "10 Hz", "100 Hz", "1 kHz", "2.5 kHz", "50 kHz".
    static func stepText(_ hertz: Double) -> String {
        hertz < 1_000 ? String(format: "%.0f Hz", hertz) : String(format: "%g kHz", hertz / 1_000)
    }

    private var spanLabel: String {
        let rate = controller.captureRate > 0 ? controller.captureRate : 2_000_000
        let span = controller.listenZoom.feed.span(for: demod, sampleRate: rate)
        return (state.span == nil ? "Auto · " : "") + FrequencyFormatting.compact(hertz: span)
    }
}

extension View {
    /// Tune, Filter and Zoom each sit in their own outlined box, so which
    /// buttons belong to which is plain at a glance (Scott wanted stronger
    /// separation than thin lines). Semantic colors keep it clear in light
    /// and dark appearance.
    func controlGroupBox() -> some View {
        padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.06)))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.secondary.opacity(0.55), lineWidth: 1))
    }

    /// One line at its natural width: never wrapped into a letter column.
    func oneLine() -> some View {
        lineLimit(1).fixedSize()
    }
}

private extension Label where Title == Text, Icon == Image {
    /// Title and icon, or the icon alone when space is short.
    @ViewBuilder
    func compactLabel(_ compact: Bool) -> some View {
        if compact { labelStyle(.iconOnly) } else { labelStyle(.titleAndIcon).oneLine() }
    }
}

// MARK: Display

/// The zoom's spectrum and waterfall, centered on the VFO, with the
/// passband in cyan, the VFO and its mode in orange and the analysis band
/// in yellow, as on the main display.
///
/// Mouse: click moves the VFO (snapping to a signal when Snap is on); drag
/// across empty spectrum to set a new passband; drag inside the passband to
/// move it; drag an edge to change the filter width. ⌘-scroll or pinch zooms the span. Scroll tunes by steps,
/// ⌥-scroll changes the filter width, ⇧ makes either ten times coarser.
/// With the display selected (click it), the arrow keys do the same.
struct ListenZoomDisplay: View {
    @Bindable var controller: StationController
    @State private var cache = ZoomPicture()
    @State private var redraw = ZoomRedraw()
    @State private var drag: DragKind?
    @State private var dragStartVFO: Double?
    @State private var dragStartAxis: (center: Double, span: Double)?
    @State private var newPassband: (Double, Double)?
    @State private var hover: CGPoint?
    /// Where the last right-click was, as a fraction of the width.
    @State private var menuX: CGFloat = 0.5
    /// What the menu's notch commands act on.
    @State private var menuNotch: NotchController.Target?
    /// Span steps already taken by the pinch under way.
    @State private var pinchSteps = 0
    @FocusState private var focused: Bool
    @Environment(\.displayScale) private var displayScale

    private enum DragKind: Equatable {
        case edge, move, draw
        case notchEdge(PlacedNotch.ID)
        /// `offset`: from the notch's middle to where it was grabbed, Hz.
        case notchMove(PlacedNotch.ID, offset: Double)
    }

    /// Share of the height given to the spectrum.
    private static let spectrumShare: CGFloat = 0.4
    /// Points within which a filter edge is grabbed.
    private static let edgeReach: CGFloat = 8

    var body: some View {
        // Redrawn when the waterfall layer shows a new line (and a few times
        // a second regardless), not on SwiftUI's timeline: that only ran
        // while something else redrew the window, such as moving the mouse.
        let _ = redraw.count
        GeometryReader { geometry in
            let size = geometry.size
            let split = (size.height * Self.spectrumShare).rounded()
            ZStack(alignment: .topLeading) {
                // The waterfall is a layer that takes each new line itself,
                // on a main-thread timer at the screen's rate (as the Metal
                // main waterfall runs its own loop); drawn into the Canvas
                // below on SwiftUI's timeline, it lagged on the Mac.
                ZoomWaterfallLayer(timing: controller.listenZoom.timing, redraw: redraw) {
                    waterfallPicture(size: size, split: split)
                }
                .frame(width: size.width, height: max(size.height - split, 0))
                .offset(y: split)
                .allowsHitTesting(false)
                ZStack(alignment: .bottomLeading) {
                    Canvas { context, canvasSize in
                        // Read here, not only in the body: a Canvas redraws
                        // when what its own drawing read changes (which is
                        // why it followed the pointer, read for the
                        // crosshair, and froze otherwise).
                        let _ = redraw.count
                        draw(context, size: canvasSize)
                    }
                    if ListenZoomState.showsTiming, controller.audio.enabled {
                        Text(controller.listenZoom.timing.text())
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 4)
                            .background(Color.black.opacity(0.6))
                            .padding(4)
                            .allowsHitTesting(false)
                    }
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let location): hover = location
                case .ended: hover = nil
                }
            }
            .gesture(dragGesture(width: size.width))
            .onTapGesture { location in
                focused = true
                let axis = currentAxis()
                if Self.tagRow(split: split).contains(location.y),
                   let mark = decoderTags(width: size.width, axis: axis).mark(at: Double(location.x)) {
                    controller.decoders.show(mark)
                    return
                }
                let hzPerPoint = axis.span / Double(max(size.width, 1))
                let row = controller.listenZoom.feed.snapshot().rows.last
                let range = row.map { ($0.centerFrequency - $0.span / 2) ... ($0.centerFrequency + $0.span / 2) }
                controller.clickVFO(at: frequency(atX: location.x, width: size.width, axis: axis),
                                    tolerance: Double(Self.edgeReach) * hzPerPoint,
                                    spectrum: row?.powerDB, span: range)
            }
            .contextMenu { contextMenu(width: size.width) }
            #if os(macOS)
            .background(ZoomScrollCatcher(onSteps: { steps, kind in
                switch kind {
                case .tune: controller.stepVFO(by: steps)
                case .filter: controller.stepFilter(by: steps)
                // Scrolling up zooms in (a narrower span).
                case .zoom: controller.stepZoomSpan(by: -steps)
                }
            }, onRightClick: { rightClicked(at: $0, width: size.width) }))
            #endif
            // Pinch to zoom: one span step per quarter more or less.
            .simultaneousGesture(MagnifyGesture()
                .onChanged { value in
                    let steps = Int((log(value.magnification) / log(1.25)).rounded(.towardZero)) - pinchSteps
                    if steps != 0 {
                        controller.stepZoomSpan(by: -steps)
                        pinchSteps += steps
                    }
                }
                .onEnded { _ in pinchSteps = 0 })
            .overlay(alignment: .bottomTrailing) {
                if !controller.audio.enabled || controller.sourceName == nil {
                    Text("Turn listening on to see the zoom.")
                        .font(.caption).foregroundStyle(.secondary).padding(8)
                }
            }
        }
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
            let steps = press.modifiers.contains(.shift) ? 10 : 1
            switch press.key {
            case .leftArrow: controller.stepVFO(by: -steps)
            case .rightArrow: controller.stepVFO(by: steps)
            case .upArrow: controller.stepFilter(by: steps)
            case .downArrow: controller.stepFilter(by: -steps)
            default: return .ignored
            }
            return .handled
        }
        .overlay {
            if focused {
                Rectangle().strokeBorder(Color.orange.opacity(0.5), lineWidth: 1).allowsHitTesting(false)
            }
        }
        .onAppear { controller.listenZoom.feed.displayAppeared() }
        .onDisappear { controller.listenZoom.feed.displayDisappeared() }
        .accessibilityLabel("Listening zoom")
    }

    // MARK: Axis

    /// The display's center (the VFO now) and span (the latest line's, or
    /// the span that will be computed).
    private func currentAxis() -> (center: Double, span: Double) {
        if let axis = dragStartAxis { return axis }
        let demod = controller.audio.demod
        let rate = controller.captureRate > 0 ? controller.captureRate : 2_000_000
        let span = controller.listenZoom.feed.snapshot().rows.last?.span
            ?? controller.listenZoom.feed.span(for: demod, sampleRate: rate)
        return (demod.vfoFrequency, max(span, 1))
    }

    private func frequency(atX x: CGFloat, width: CGFloat, axis: (center: Double, span: Double)) -> Double {
        axis.center - axis.span / 2 + Double(x / max(width, 1)) * axis.span
    }

    private func x(of frequency: Double, width: CGFloat, axis: (center: Double, span: Double)) -> CGFloat {
        CGFloat((frequency - (axis.center - axis.span / 2)) / axis.span) * width
    }

    private var passband: (low: Double, high: Double) {
        let demod = controller.audio.demod
        let band = demod.mode.passband(bandwidth: demod.bandwidth)
        return (demod.vfoFrequency + band.low, demod.vfoFrequency + band.high)
    }

    // MARK: Gestures

    private func dragGesture(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 3)
            .onChanged { value in
                guard controller.audio.enabled else { return }
                if drag == nil {
                    focused = true
                    // Hold the axis still while dragging, so the passband
                    // follows the pointer instead of the view sliding under it.
                    dragStartAxis = currentAxis()
                    dragStartVFO = controller.audio.demod.vfoFrequency
                    drag = startKind(at: value.startLocation.x, width: width)
                }
                guard let axis = dragStartAxis else { return }
                let here = frequency(atX: value.location.x, width: width, axis: axis)
                switch drag {
                case .edge:
                    setFilterWidth(edgeAt: here)
                case .move:
                    let start = frequency(atX: value.startLocation.x, width: width, axis: axis)
                    controller.setVFOInsideCapture((dragStartVFO ?? axis.center) + here - start)
                case .draw:
                    let start = frequency(atX: value.startLocation.x, width: width, axis: axis)
                    newPassband = (start, here)
                case .notchEdge(let id):
                    guard let notch = controller.notches.notches.first(where: { $0.id == id }) else { return }
                    controller.notches.drag(id, width: (2 * abs(here - notch.frequency)).rounded())
                case .notchMove(let id, let offset):
                    controller.notches.drag(id, frequency: here - offset)
                case nil:
                    break
                }
            }
            .onEnded { _ in
                if drag == .draw, let dragged = newPassband, abs(dragged.1 - dragged.0) > 0 {
                    controller.setPassband(from: dragged.0, to: dragged.1)
                }
                controller.notches.dragEnded()
                drag = nil
                dragStartVFO = nil
                dragStartAxis = nil
                newPassband = nil
            }
    }

    private func startKind(at x: CGFloat, width: CGFloat) -> DragKind {
        guard let axis = dragStartAxis else { return .draw }
        let edges = passband
        let lowX = self.x(of: edges.low, width: width, axis: axis)
        let highX = self.x(of: edges.high, width: width, axis: axis)
        if let notch = notchKind(at: x, width: width, axis: axis, besides: min(abs(x - lowX), abs(x - highX))) { return notch }
        if abs(x - lowX) <= Self.edgeReach || abs(x - highX) <= Self.edgeReach { return .edge }
        if x > min(lowX, highX), x < max(lowX, highX) { return .move }
        return .draw
    }

    /// The notch grabbed at `x`, if one is: by its edge, or by its middle to
    /// move it. A filter edge that is closer goes first.
    private func notchKind(at x: CGFloat, width: CGFloat, axis: (center: Double, span: Double), besides filterEdge: CGFloat) -> DragKind? {
        guard controller.audio.placedNotches.isOn else { return nil }
        for notch in controller.notches.notches where notch.isOn {
            let middle = self.x(of: notch.frequency, width: width, axis: axis)
            let half = CGFloat(notch.width / axis.span) * width / 2
            guard let part = NotchDrawing.part(distance: abs(x - middle), half: half), filterEdge > abs(abs(x - middle) - half) else { continue }
            controller.notches.selected = notch.id
            switch part {
            case .edge: return .notchEdge(notch.id)
            case .middle: return .notchMove(notch.id, offset: frequency(atX: x, width: width, axis: axis) - notch.frequency)
            }
        }
        return nil
    }

    /// `x`: as a fraction of the width.
    private func rightClicked(at x: CGFloat, width: CGFloat) {
        menuX = x
        let axis = currentAxis()
        let here = frequency(atX: x * width, width: width, axis: axis)
        let reach = Double(Self.edgeReach / max(width, 1)) * axis.span
        menuNotch = controller.notches.target(at: here, reach: reach, fromZoom: true)
    }

    @ViewBuilder
    private func contextMenu(width: CGFloat) -> some View {
        let axis = currentAxis()
        let here = frequency(atX: menuX * width, width: width, axis: axis)
        Text(FrequencyFormatting.string(hertz: here, decimals: 6))
        Button("Listen Here") { controller.setVFOInsideCapture(here) }
        Divider()
        NotchMenuItems(controller: controller, target: menuNotch ?? .place(here), fromZoom: true)
    }

    private func setFilterWidth(edgeAt frequency: Double) {
        let demod = controller.audio.demod
        let distance = abs(frequency - demod.vfoFrequency)
        switch demod.mode {
        case .usb, .lsb: controller.setFilterWidth(distance - AudioDemodulator.ssbLowCut)
        default: controller.setFilterWidth(2 * distance)
        }
    }

    // MARK: Drawing

    /// The waterfall picture for the zoom layer, and its height in points.
    /// One line per screen pixel, newest at the top, from the first line on:
    /// the waterfall scrolls at the same rate before and after it fills.
    private func waterfallPicture(size: CGSize, split: CGFloat) -> (image: CGImage?, height: CGFloat) {
        let axis = currentAxis()
        let snapshot = controller.listenZoom.feed.snapshot()
        let pixelsPerPoint = max(displayScale, 1)
        let waterfallHeight = max(size.height - split, 0)
        let picture = cache.update(rows: snapshot.rows, generation: snapshot.generation,
                                   firstNumber: snapshot.firstNumber, center: axis.center, span: axis.span,
                                   maximumRows: Int(waterfallHeight * pixelsPerPoint),
                                   colors: controller.waterfall.colors)
        return (picture.image, min(CGFloat(picture.rows) / pixelsPerPoint, waterfallHeight))
    }

    /// The spectrum, grid and marks over the waterfall layer.
    private func draw(_ context: GraphicsContext, size: CGSize) {
        controller.listenZoom.timing.swiftUIFrame()
        let axis = currentAxis()
        let split = (size.height * Self.spectrumShare).rounded()
        let pixelsPerPoint = max(displayScale, 1)
        // The picture the waterfall layer made last (its newest line is the
        // spectrum).
        let picture = cache.latest

        // Spectrum.
        drawGrid(context, size: size, split: split, axis: axis)
        if let line = picture.spectrum, line.count > 1 {
            var path = Path()
            var drawing = false
            for (index, db) in line.enumerated() {
                // Columns the line doesn't reach (the span is still
                // changing): a gap, not a drop to the floor.
                guard db > VFOZoomRow.noData + 1 else { drawing = false; continue }
                let px = (CGFloat(index) + 0.5) / CGFloat(line.count) * size.width
                let py = split - CGFloat(picture.scale.level(db)) * (split - 14)
                if drawing { path.addLine(to: CGPoint(x: px, y: py)) } else { path.move(to: CGPoint(x: px, y: py)) }
                drawing = true
            }
            context.stroke(path, with: .color(Color(red: 0.35, green: 0.85, blue: 1)), lineWidth: 1)
        }

        drawAnalysisBand(context, size: size, axis: axis)
        drawDecoders(context, size: size, split: split, axis: axis)
        drawPassband(context, size: size, axis: axis)
        drawNotches(context, size: size, axis: axis)
        drawCrosshair(context, size: size, split: split, axis: axis, picture: picture, pixelsPerPoint: pixelsPerPoint)
        if let dragged = newPassband {
            let (a, b) = dragged
            let x0 = x(of: a, width: size.width, axis: axis)
            let x1 = x(of: b, width: size.width, axis: axis)
            let box = CGRect(x: min(x0, x1), y: 0, width: abs(x1 - x0), height: size.height)
            context.fill(Path(box), with: .color(Color.cyan.opacity(0.12)))
            context.stroke(Path(box), with: .color(Color.cyan), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
        }
    }

    /// The pointer's crosshair and readout, as on the main display: the
    /// frequency, its offset from the VFO and the level there (the latest
    /// line over the spectrum, that line over the waterfall).
    private func drawCrosshair(_ context: GraphicsContext, size: CGSize, split: CGFloat,
                               axis: (center: Double, span: Double), picture: ZoomPicture.Result,
                               pixelsPerPoint: CGFloat) {
        guard drag == nil, let point = hover, point.x >= 0, point.x <= size.width,
              point.y >= 0, point.y <= size.height else { return }
        let hz = frequency(atX: point.x, width: size.width, axis: axis)
        let offset = hz - controller.audio.demod.vfoFrequency
        var lines = [FrequencyFormatting.string(hertz: hz, decimals: hz >= 1e6 ? 6 : 3),
                     (offset >= 0 ? "+" : "−") + FrequencyFormatting.string(hertz: abs(offset), decimals: abs(offset) >= 1_000 ? 3 : 0)]
        let column = Int(point.x / max(size.width, 1) * CGFloat(picture.columns))
        let row = point.y > split ? Int((point.y - split) * pixelsPerPoint) : 0
        if let level = cache.level(row: row, column: column) {
            lines.append(controller.levelText(dBFS: Double(level), atHz: hz))
        }
        var cross = Path()
        cross.move(to: CGPoint(x: point.x, y: 0))
        cross.addLine(to: CGPoint(x: point.x, y: size.height))
        if point.y > split {
            cross.move(to: CGPoint(x: 0, y: point.y))
            cross.addLine(to: CGPoint(x: size.width, y: point.y))
        }
        context.stroke(cross, with: .color(Color.white.opacity(0.35)), lineWidth: 1)

        let text = context.resolve(Text(lines.joined(separator: "  ")).font(.caption2.monospacedDigit())
            .foregroundColor(.white))
        let measured = text.measure(in: CGSize(width: 500, height: 40))
        let flipX = point.x + 10 + measured.width > size.width
        let flipY = point.y + 12 + measured.height > size.height
        let anchor = UnitPoint(x: flipX ? 1 : 0, y: flipY ? 1 : 0)
        let at = CGPoint(x: point.x + (flipX ? -10 : 10), y: point.y + (flipY ? -8 : 12))
        let origin = CGPoint(x: at.x - anchor.x * measured.width, y: at.y - anchor.y * measured.height)
        let back = CGRect(origin: origin, size: measured).insetBy(dx: -3, dy: -1)
        context.fill(Path(roundedRect: back, cornerRadius: 3), with: .color(Color.black.opacity(0.65)))
        context.draw(text, at: at, anchor: anchor)
    }

    private func drawGrid(_ context: GraphicsContext, size: CGSize, split: CGFloat, axis: (center: Double, span: Double)) {
        let grid = Color.white.opacity(0.15)
        let label = Color.white.opacity(0.7)
        let step = Self.gridStep(span: axis.span)
        let low = axis.center - axis.span / 2
        var offset = (( low - axis.center) / step).rounded(.up) * step
        while axis.center + offset <= axis.center + axis.span / 2 {
            let px = x(of: axis.center + offset, width: size.width, axis: axis)
            var line = Path()
            line.move(to: CGPoint(x: px, y: 0))
            line.addLine(to: CGPoint(x: px, y: split))
            context.stroke(line, with: .color(grid), lineWidth: 1)
            if offset != 0 {
                let text = (offset > 0 ? "+" : "−") + FrequencyFormatting.string(hertz: abs(offset), decimals: 1)
                context.draw(Text(text).font(.caption2.monospacedDigit()).foregroundColor(label),
                             at: CGPoint(x: px, y: split - 2), anchor: .bottom)
            }
            offset += step
        }
        var divider = Path()
        divider.move(to: CGPoint(x: 0, y: split))
        divider.addLine(to: CGPoint(x: size.width, y: split))
        context.stroke(divider, with: .color(Color.white.opacity(0.4)), lineWidth: 1)
    }

    /// About eight grid lines across, at 1, 2 or 5 times a power of ten.
    static func gridStep(span: Double) -> Double {
        let rough = max(span / 8, 1)
        let decade = pow(10, log10(rough).rounded(.down))
        let mantissa = rough / decade
        let nice: Double = mantissa < 1.5 ? 1 : (mantissa < 3.5 ? 2 : (mantissa < 7.5 ? 5 : 10))
        return nice * decade
    }

    /// Where the decoders' name tags are: along the top of the waterfall,
    /// clear of the filter's grips and the frequency labels.
    private static func tagRow(split: CGFloat) -> ClosedRange<CGFloat> { (split + 3) ... (split + 18) }

    private func decoderTags(width: CGFloat, axis: (center: Double, span: Double)) -> DecoderTagLayout {
        DecoderTagLayout(marks: controller.shownDecoderMarks, lowHz: axis.center - axis.span / 2, highHz: axis.center + axis.span / 2,
                         width: Double(width), showsOutside: false)
    }

    private func drawDecoders(_ context: GraphicsContext, size: CGSize, split: CGFloat, axis: (center: Double, span: Double)) {
        let tags = decoderTags(width: size.width, axis: axis).tags
        for tag in tags { DecoderMark.drawLines(context, tag, from: 0, to: size.height, width: size.width) }
        let row = Self.tagRow(split: split)
        for tag in tags { DecoderMark.drawTag(context, tag, y: row.lowerBound, height: row.upperBound - row.lowerBound) }
    }

    private func drawPassband(_ context: GraphicsContext, size: CGSize, axis: (center: Double, span: Double)) {
        guard controller.audio.enabled else { return }
        let demod = controller.audio.demod
        let edges = passband
        let x0 = x(of: edges.low, width: size.width, axis: axis)
        let x1 = x(of: edges.high, width: size.width, axis: axis)
        let xv = x(of: demod.vfoFrequency, width: size.width, axis: axis)
        context.fill(Path(CGRect(x: min(x0, x1), y: 0, width: max(abs(x1 - x0), 1), height: size.height)),
                     with: .color(Color.cyan.opacity(0.16)))
        for px in [x0, x1] {
            var edge = Path()
            edge.move(to: CGPoint(x: px, y: 0))
            edge.addLine(to: CGPoint(x: px, y: size.height))
            context.stroke(edge, with: .color(Color.cyan.opacity(0.8)), lineWidth: 1.5)
            // A grip at the top, so the edge reads as something to drag.
            let grip = CGRect(x: px - 3, y: 0, width: 6, height: 12)
            context.fill(Path(roundedRect: grip, cornerRadius: 2), with: .color(Color.cyan))
        }
        var line = Path()
        line.move(to: CGPoint(x: xv, y: 0))
        line.addLine(to: CGPoint(x: xv, y: size.height))
        context.stroke(line, with: .color(Color.orange), lineWidth: 1.5)
        let label = FrequencyFormatting.string(hertz: demod.vfoFrequency, decimals: 3) + " " + controller.audio.mode.name
        context.draw(Text(label).font(.caption.monospacedDigit()).foregroundColor(.orange),
                     at: CGPoint(x: xv + 6, y: 14), anchor: .topLeading)
    }

    private func drawNotches(_ context: GraphicsContext, size: CGSize, axis: (center: Double, span: Double)) {
        let notches = controller.notches
        let hides = controller.audio.placedNotches.hidden
        for band in notches.bands {
            let x0 = x(of: band.range.lowerBound, width: size.width, axis: axis)
            let x1 = x(of: band.range.upperBound, width: size.width, axis: axis)
            guard x1 > -6, x0 < size.width + 6 else { continue }
            let drawing = NotchDrawing(low: x0, high: x1, isHidden: hides)
            drawing.draw(context, from: 0, to: size.height)
            drawing.drawEdges(context, height: size.height)
            drawing.drawMark(context)
        }
        guard controller.audio.placedNotches.isOn, let id = notches.selected,
              let notch = notches.notches.first(where: { $0.id == id && $0.isOn }) else { return }
        let right = x(of: notch.band.range.upperBound, width: size.width, axis: axis)
        context.draw(Text(NotchFormat.width(notch.width)).font(.caption.monospacedDigit()).foregroundColor(NotchDrawing.color),
                     at: CGPoint(x: right + 5, y: 32), anchor: .topLeading)
    }

    private func drawAnalysisBand(_ context: GraphicsContext, size: CGSize, axis: (center: Double, span: Double)) {
        guard case .manual(let lower, let upper) = controller.analysisBand.mode else { return }
        let x0 = x(of: lower, width: size.width, axis: axis)
        let x1 = x(of: upper, width: size.width, axis: axis)
        guard x1 > 0, x0 < size.width else { return }
        let split = size.height * Self.spectrumShare
        context.fill(Path(CGRect(x: x0, y: 0, width: x1 - x0, height: split)),
                     with: .color(Color.yellow.opacity(controller.historySettings.tintOverlays ? 0.12 : 0.06)))
        for px in [x0, x1] where px >= 0 && px <= size.width {
            var line = Path()
            line.move(to: CGPoint(x: px, y: 0))
            line.addLine(to: CGPoint(x: px, y: size.height))
            context.stroke(line, with: .color(Color.yellow.opacity(0.8)), lineWidth: 1.5)
        }
    }
}

// MARK: Picture cache

/// The zoom waterfall as an image, rebuilt only when a line arrives, the
/// VFO or span changes, or the colours do.
///
/// Each line is drawn at its own frequencies on the current axis
/// (`VFOZoomRow.resampled`): a signal stays put on screen while you tune
/// past it, and lines made before a filter or span change keep showing,
/// stretched or squeezed to the new scale, instead of the waterfall
/// starting over. Work is kept per line: a new line costs one line's
/// resampling and colouring, and the rest is copied. All lines are
/// recoloured only when the automatic level scale has moved by more than
/// half a decibel.
@MainActor
final class ZoomPicture {
    struct Result {
        var image: CGImage?
        var rows: Int
        var columns: Int
        var spectrum: [Float]?
        var scale: DisplayScale
    }

    private struct Axis: Equatable {
        var center: Double
        var span: Double
        var columns: Int
    }

    private var generation = -1
    private var axis: Axis?
    private var maximumRows = 0
    private var colors: WaterfallColors?
    private var table: [UInt8] = []
    private var result = Result(image: nil, rows: 0, columns: 0, spectrum: nil, scale: .default)
    /// The last picture made.
    var latest: Result { result }
    private var scale: DisplayScale?
    private var colouredScale: DisplayScale?
    /// Each line on the current axis, by line number.
    private var levels: [Int: [Float]] = [:]
    /// The picture's pixels, newest line on top, coloured at
    /// `colouredScale`. Kept between lines: a new line moves the rest down
    /// one row and colours only itself, so a line costs the same with a
    /// full history as with an empty one.
    private var image: [UInt8] = []
    /// Lines in `image`, the number of its top line, and its width; no
    /// lines when it must be coloured again from scratch.
    private var imageRows = 0
    private var imageTop = 0
    private var imageColumns = 0
    /// Line numbers in the image, top (newest) first.
    private var shown: [Int] = []
    /// Lines below this number are no longer kept.
    private var forgottenBelow = 0

    /// Widest image built, in columns.
    static let maximumColumns = 1_024
    /// How far the level scale may drift before every line is recoloured,
    /// dB; until then new lines are coloured at the same scale as the rest.
    /// At 0.5 dB the whole picture was recoloured several times a second,
    /// since the scale follows each line's peak.
    static let recolourStep: Float = 3

    /// - Parameters:
    ///   - firstNumber: the line number of `rows[0]`.
    ///   - center, span: the axis now.
    ///   - maximumRows: lines that fit (one per screen pixel).
    func update(rows: [VFOZoomRow], generation: Int, firstNumber: Int, center: Double, span: Double,
                maximumRows: Int, colors: WaterfallColors) -> Result {
        if colors != self.colors {
            self.colors = colors
            table = colors.rgbaTable()
            imageRows = 0
            self.generation = -1
        }
        guard let latest = rows.last, latest.powerDB.count > 1, span > 0 else {
            levels.removeAll()
            imageRows = 0
            shown = []
            self.generation = generation
            result = Result(image: nil, rows: 0, columns: 0, spectrum: nil, scale: scale ?? .default)
            return result
        }
        let columns = min(latest.powerDB.count, Self.maximumColumns)
        let axis = Axis(center: center, span: span, columns: columns)
        guard generation != self.generation || axis != self.axis || maximumRows != self.maximumRows else { return result }
        let newLine = generation != self.generation
        if axis != self.axis {
            levels.removeAll(keepingCapacity: true)
            imageRows = 0
        }
        self.generation = generation
        self.axis = axis
        self.maximumRows = maximumRows

        // Forget lines that aged out of the feed.
        if firstNumber > forgottenBelow {
            for number in max(forgottenBelow, firstNumber - 4 * VFOZoomFeed.depth) ..< firstNumber {
                levels[number] = nil
            }
            forgottenBelow = firstNumber
        }

        func lineLevels(_ number: Int) -> [Float] {
            if let known = levels[number] { return known }
            let made = rows[number - firstNumber].resampled(axisCenter: center, axisSpan: span, columns: columns)
            levels[number] = made
            return made
        }

        let newest = firstNumber + rows.count - 1
        let spectrum = lineLevels(newest)
        if newLine, let fitted = DisplayScale.fitted(to: spectrum.filter { $0 > VFOZoomRow.noData + 1 }) {
            scale = scale.map { $0.easing(towards: fitted, fraction: 0.05) } ?? fitted
        }
        let scale = self.scale ?? .default
        if let coloured = colouredScale,
           abs(coloured.floorDB - scale.floorDB) <= Self.recolourStep,
           abs(coloured.ceilingDB - scale.ceilingDB) <= Self.recolourStep {
            // Close enough: keep the coloured lines.
        } else {
            colouredScale = scale
            imageRows = 0
        }
        let colours = colouredScale ?? scale

        let count = min(max(maximumRows, 1), rows.count)
        shown = Array((0 ..< count).map { newest - $0 })
        let rowBytes = 4 * columns
        // Rows of the old picture that stay: they move down by the number of
        // new lines. Everything else is coloured here.
        let moved = newest - imageTop
        let kept = imageColumns == columns && moved >= 0 ? max(min(imageRows, count - moved), 0) : 0
        if image.count != rowBytes * count {
            if image.count > rowBytes * count {
                image.removeLast(image.count - rowBytes * count)
            } else {
                image.append(contentsOf: repeatElement(0, count: rowBytes * count - image.count))
            }
        }
        image.withUnsafeMutableBufferPointer { bytes in
            guard let base = bytes.baseAddress else { return }
            if kept > 0, moved > 0 {
                memmove(base + moved * rowBytes, base, kept * rowBytes)
            }
            for y in 0 ..< count where y < moved || y >= moved + kept {
                colour(lineLevels(newest - y), scale: colours, into: base + y * rowBytes)
            }
        }
        imageRows = count
        imageTop = newest
        imageColumns = columns
        var cgImage: CGImage?
        if let provider = CGDataProvider(data: Data(image) as CFData) {
            cgImage = CGImage(width: columns, height: count, bitsPerComponent: 8, bitsPerPixel: 32,
                              bytesPerRow: rowBytes, space: CGColorSpaceCreateDeviceRGB(),
                              bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                              provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        }
        result = Result(image: cgImage, rows: count, columns: columns, spectrum: spectrum, scale: scale)
        return result
    }

    /// The level under the pointer: `row` lines down from the newest, in
    /// `column`. Nil where no line reaches.
    func level(row: Int, column: Int) -> Float? {
        guard shown.indices.contains(row), let line = levels[shown[row]], line.indices.contains(column),
              line[column] > VFOZoomRow.noData + 1 else { return nil }
        return line[column]
    }

    /// Colours one line into `out` (4 bytes a column).
    private func colour(_ values: [Float], scale: DisplayScale, into out: UnsafeMutablePointer<UInt8>) {
        let last = table.count / 4 - 1
        table.withUnsafeBufferPointer { table in
            values.withUnsafeBufferPointer { values in
                for column in 0 ..< values.count {
                    let value = values[column]
                    let pixel = out + 4 * column
                    pixel[3] = 255 // unused byte
                    // No line here: black.
                    guard value > VFOZoomRow.noData + 1 else {
                        pixel[0] = 0; pixel[1] = 0; pixel[2] = 0
                        continue
                    }
                    let level = Int(scale.level(value) * Float(last))
                    let entry = 4 * min(max(level, 0), last)
                    // Blue, green, red, unused: the screen's own pixel order,
                    // so drawing needs no conversion.
                    pixel[0] = table[entry + 2]
                    pixel[1] = table[entry + 1]
                    pixel[2] = table[entry]
                }
            }
        }
    }
}

// MARK: Waterfall layer

/// The zoom waterfall as a Core Animation layer that fetches its picture on
/// its own main-thread timer (60 a second), outside SwiftUI's redraws, and
/// reports the timing readout's screen side.
#if os(macOS)
private struct ZoomWaterfallLayer: NSViewRepresentable {
    let timing: ZoomTiming
    let redraw: ZoomRedraw
    let picture: @MainActor () -> (image: CGImage?, height: CGFloat)

    init(timing: ZoomTiming, redraw: ZoomRedraw, picture: @escaping @MainActor () -> (image: CGImage?, height: CGFloat)) {
        self.timing = timing
        self.redraw = redraw
        self.picture = picture
    }

    func makeNSView(context: Context) -> ZoomWaterfallNSView {
        let view = ZoomWaterfallNSView()
        view.content.timing = timing
        view.content.redraw = redraw
        view.content.picture = picture
        return view
    }

    func updateNSView(_ view: ZoomWaterfallNSView, context: Context) {
        view.content.timing = timing
        view.content.redraw = redraw
        view.content.picture = picture
        view.content.refresh(width: view.bounds.width)
    }
}

final class ZoomWaterfallNSView: NSView {
    let content = ZoomLayerContent()
    private var timer: Timer?

    override init(frame: NSRect) {
        super.init(frame: frame)
        // Layer-hosting: the view's layer is ours, AppKit draws nothing in it.
        layer = content.host
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        timer?.invalidate()
        timer = nil
        guard window != nil else { return }
        let timer = Timer(timeInterval: 1.0 / 60, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    @objc private func tick() {
        content.tick(width: bounds.width)
    }
}
#elseif canImport(UIKit)
private struct ZoomWaterfallLayer: UIViewRepresentable {
    let timing: ZoomTiming
    let redraw: ZoomRedraw
    let picture: @MainActor () -> (image: CGImage?, height: CGFloat)

    init(timing: ZoomTiming, redraw: ZoomRedraw, picture: @escaping @MainActor () -> (image: CGImage?, height: CGFloat)) {
        self.timing = timing
        self.redraw = redraw
        self.picture = picture
    }

    func makeUIView(context: Context) -> ZoomWaterfallUIView {
        let view = ZoomWaterfallUIView()
        view.content.timing = timing
        view.content.redraw = redraw
        view.content.picture = picture
        return view
    }

    func updateUIView(_ view: ZoomWaterfallUIView, context: Context) {
        view.content.timing = timing
        view.content.redraw = redraw
        view.content.picture = picture
        view.content.refresh(width: view.bounds.width)
    }
}

final class ZoomWaterfallUIView: UIView {
    let content = ZoomLayerContent()
    private var timer: Timer?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        layer.addSublayer(content.host)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        content.host.frame = bounds
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        timer?.invalidate()
        timer = nil
        guard window != nil else { return }
        let timer = Timer(timeInterval: 1.0 / 60, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    @objc private func tick() {
        content.tick(width: bounds.width)
    }
}
#endif

/// Bumped to redraw the zoom's spectrum and marks: the waterfall layer's
/// timer drives the whole display.
@MainActor
@Observable
final class ZoomRedraw {
    var count = 0
}

/// The layers and the work shared by the macOS and iOS waterfall views.
@MainActor
final class ZoomLayerContent {
    let host = CALayer()
    private let pictureLayer = CALayer()
    var timing: ZoomTiming?
    var picture: (@MainActor () -> (image: CGImage?, height: CGFloat))?
    weak var redraw: ZoomRedraw?
    private var lastTick: CFTimeInterval?
    private var ticks = 0

    init() {
        #if os(macOS)
        // Top-left origin, as in SwiftUI (iOS layers already have it).
        host.isGeometryFlipped = true
        #endif
        host.masksToBounds = true
        pictureLayer.magnificationFilter = .nearest
        pictureLayer.contentsGravity = .resize
        pictureLayer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
        host.addSublayer(pictureLayer)
    }

    func tick(width: CGFloat) {
        let now = CACurrentMediaTime()
        if let lastTick { timing?.mainThreadTick(gap: now - lastTick) }
        lastTick = now
        ticks += 1
        let changed = refresh(width: width)
        // The spectrum follows each new line; the marks and the timing
        // readout are redrawn four times a second even with no lines.
        if changed || ticks % 15 == 0 { redraw?.count &+= 1 }
    }

    /// Fetches the picture; true when it changed.
    @discardableResult
    func refresh(width: CGFloat) -> Bool {
        guard let picture else { return false }
        let start = CACurrentMediaTime()
        let made = picture()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let changed = (pictureLayer.contents as AnyObject?) !== (made.image as AnyObject?)
        if changed {
            pictureLayer.contents = made.image
            timing?.picture(seconds: CACurrentMediaTime() - start)
        }
        // Newest line at the top whichever way AppKit set the layer's
        // geometry (it can unflip a hosted layer: the picture then sat at
        // the bottom until it filled the strip).
        let top = host.contentsAreFlipped() ? 0 : host.bounds.height - made.height
        pictureLayer.frame = CGRect(x: 0, y: top, width: width, height: made.height)
        CATransaction.commit()
        return changed
    }
}

// MARK: Scroll wheel

#if os(macOS)
/// Turns scrolling over the zoom into whole tuning steps: one per mouse
/// wheel notch, or per 12 points of trackpad travel. Reports whether ⌥ was
/// held (filter width instead of tuning); ⇧ multiplies by ten. Takes no
/// clicks.
private struct ZoomScrollCatcher: NSViewRepresentable {
    enum Kind { case tune, filter, zoom }
    let onSteps: @MainActor (Int, Kind) -> Void
    /// A right-click (or Control-click), as a fraction of the width.
    let onRightClick: @MainActor (CGFloat) -> Void

    func makeNSView(context: Context) -> CatcherView {
        let view = CatcherView()
        view.onSteps = onSteps
        view.onRightClick = onRightClick
        return view
    }

    func updateNSView(_ view: CatcherView, context: Context) {
        view.onSteps = onSteps
        view.onRightClick = onRightClick
    }

    final class CatcherView: NSView {
        var onSteps: (@MainActor (Int, Kind) -> Void)?
        var onRightClick: (@MainActor (CGFloat) -> Void)?
        private var monitor: Any?
        private var clicks: Any?
        private var pending: CGFloat = 0

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            if let clicks { NSEvent.removeMonitor(clicks) }
            clicks = nil
            guard window != nil else { return }
            clicks = NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown, .leftMouseDown]) { [weak self] event in
                MainActor.assumeIsolated {
                    guard let self, event.window === self.window,
                          event.type == .rightMouseDown || event.modifierFlags.contains(.control) else { return }
                    let point = self.convert(event.locationInWindow, from: nil)
                    guard self.bounds.contains(point) else { return }
                    self.onRightClick?(point.x / max(self.bounds.width, 1))
                }
                return event
            }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                // Local monitors run on the main thread.
                let consumed = MainActor.assumeIsolated { () -> Bool in
                    guard let self, event.window === self.window else { return false }
                    let point = self.convert(event.locationInWindow, from: nil)
                    guard self.bounds.contains(point) else { return false }
                    // Shift turns a mouse wheel's scroll sideways: take either axis.
                    let raw = abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX) ? event.scrollingDeltaY : event.scrollingDeltaX
                    let coarse = event.modifierFlags.contains(.shift) ? 10 : 1
                    let kind: Kind = event.modifierFlags.contains(.command) ? .zoom
                        : event.modifierFlags.contains(.option) ? .filter : .tune
                    // A zoom step is a big change: take more travel for one.
                    let travel: CGFloat = kind == .zoom ? 30 : 12
                    var steps = 0
                    if event.hasPreciseScrollingDeltas {
                        self.pending += raw
                        steps = Int((self.pending / travel).rounded(.towardZero))
                        self.pending -= CGFloat(steps) * travel
                    } else if raw != 0 {
                        steps = raw > 0 ? 1 : -1
                    }
                    // Scrolling up (or right) tunes up.
                    if steps != 0 { self.onSteps?(kind == .zoom ? steps : steps * coarse, kind) }
                    return true
                }
                return consumed ? nil : event
            }
        }

        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
            if let clicks { NSEvent.removeMonitor(clicks) }
        }
    }
}
#endif

// MARK: Listen window

/// The Listen window: the Listen controls beside a large zoom, for a second
/// screen. While it is open the main window shows neither; closing it (or
/// Dock) puts them back.
public struct ListenScene: Scene {
    public static let windowID = "listen"
    let controller: StationController

    public init(controller: StationController) {
        self.controller = controller
    }

    public var body: some Scene {
        #if os(macOS)
        Window("Listen", id: Self.windowID) {
            ListenWindow(controller: controller)
                .secondaryWindow()
                .frame(minWidth: 1_000, minHeight: 360)
        }
        .defaultSize(width: 1_100, height: 520)
        #else
        WindowGroup("Listen", id: Self.windowID) {
            ListenWindow(controller: controller)
        }
        #endif
    }
}

struct ListenWindow: View {
    @Bindable var controller: StationController
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        HStack(spacing: 0) {
            ScrollView {
                ListenControls(controller: controller, isComplete: true)
                    .padding(12)
                    .frame(width: 300, alignment: .leading)
            }
            .frame(width: 300)
            Divider()
            // A click acts at once even while another window is in front;
            // otherwise the first click on Center or the zoom only brought
            // this window forward.
            FirstClickHost {
                VStack(spacing: 0) {
                    ListenZoomHeader(controller: controller, docked: false, onDock: { dismissWindow(id: ListenScene.windowID) })
                    ListenZoomDisplay(controller: controller)
                }
            }
            // A colour background ignores the safe area unless told not
            // to, and ran up under the title bar (black over the title's
            // end). Keep it, and anything drawn in the zoom, to the column.
            .background(Color.black, ignoresSafeAreaEdges: [])
            .clipped()
        }
        // The title bar runs the window's width: say what is being heard
        // there instead of leaving it blank.
        .navigationTitle(title)
        .onAppear { controller.listenZoom.poppedOut = true }
        .onDisappear { controller.listenZoom.poppedOut = false }
    }

    /// "Listen: 103.500 MHz USB · filter 3.0 kHz · span 250 kHz", with the
    /// tuner when there are two.
    private var title: String {
        let demod = controller.audio.demod
        var parts = [FrequencyFormatting.string(hertz: demod.vfoFrequency, decimals: 3) + " " + controller.audio.mode.name,
                     "filter " + FrequencyFormatting.compact(hertz: demod.bandwidth)]
        let rate = controller.captureRate > 0 ? controller.captureRate : 2_000_000
        _ = controller.listenZoom.span
        let span = controller.listenZoom.feed.span(for: demod, sampleRate: rate)
        parts.append("span " + FrequencyFormatting.compact(hertz: span))
        if controller.channelSettings.count > 1 { parts.append("Tuner \(controller.displayedChannel + 1)") }
        return "Listen: " + parts.joined(separator: " · ")
    }
}

#if os(macOS)
/// Hosts SwiftUI content in a view that takes the first click in an
/// inactive window, as AppKit controls in tool windows do: SwiftUI's own
/// host uses that click only to bring the window forward. The window's
/// environment actions (open or dismiss a window) do not reach inside, so
/// pass those in as closures.
struct FirstClickHost<Content: View>: NSViewRepresentable {
    @ViewBuilder let content: () -> Content

    func makeNSView(context: Context) -> FirstClickHostingView<Content> {
        let view = FirstClickHostingView(rootView: content())
        // Fill the space SwiftUI gives, rather than size to the content.
        view.sizingOptions = []
        return view
    }

    func updateNSView(_ view: FirstClickHostingView<Content>, context: Context) {
        view.rootView = content()
    }
}

final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
#else
/// Elsewhere there is no first-click problem: the content as it is.
struct FirstClickHost<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View { content() }
}
#endif
#endif

// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(SwiftUI) && canImport(CoreGraphics)
import CoreGraphics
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
    @State private var heightAtDragStart: Double?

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
        Divider()
            .frame(height: 5)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        guard !state.folded else { return }
                        if heightAtDragStart == nil { heightAtDragStart = state.dockedHeight }
                        let base = heightAtDragStart ?? state.dockedHeight
                        state.dockedHeight = min(max(base - Double(value.translation.height), ListenZoomState.minimumHeight),
                                                 ListenZoomState.maximumHeight)
                    }
                    .onEnded { _ in heightAtDragStart = nil }
            )
            #if os(macOS)
            .onHover { inside in
                if inside { NSCursor.resizeUpDown.push() } else { NSCursor.pop() }
            }
            #endif
            .help("Drag to make the listening zoom taller or shorter.")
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

    private var state: ListenZoomState { controller.listenZoom }
    private var demod: DemodSettings { controller.audio.demod }

    var body: some View {
        HStack(spacing: 10) {
            if docked {
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) { state.folded.toggle() }
                } label: {
                    Image(systemName: state.folded ? "chevron.right" : "chevron.down").font(.caption.bold())
                }
                .buttonStyle(.borderless)
                .help(state.folded ? "Show the listening zoom." : "Fold the listening zoom to this line.")
            }
            Text("Listen Zoom").font(.headline)
            Text(FrequencyFormatting.string(hertz: demod.vfoFrequency, decimals: 3) + " " + demod.mode.name)
                .font(.callout.monospacedDigit())
                .foregroundStyle(.orange)
            Text("filter " + FrequencyFormatting.string(hertz: demod.bandwidth, decimals: 1))
                .font(.callout.monospacedDigit())
                .foregroundStyle(.cyan)
            Spacer(minLength: 8)
            fineTuning
            spanMenu
            Toggle("Snap", isOn: Binding(get: { state.snapClicks }, set: { state.snapClicks = $0 }))
                #if os(macOS)
                .toggleStyle(.checkbox)
                #endif
                .help("Clicks put the VFO on the nearest strong signal within a few points (AM, CW, NFM, WFM). SSB clicks land where they fall, since its carrier is suppressed.")
            Button {
                controller.toggleZoomToVFO()
            } label: {
                Image(systemName: controller.isZoomedOnVFO ? "arrow.down.right.and.arrow.up.left" : "scope")
            }
            .help(controller.isZoomedOnVFO
                  ? "Zoom the main display back out (⌥⌘Z)."
                  : "Zoom the main display in around the listening frequency (⌥⌘Z).")
            #if os(macOS)
            if docked {
                Button {
                    openWindow(id: ListenScene.windowID)
                } label: {
                    Image(systemName: "macwindow.on.rectangle")
                }
                .help("Open the zoom and the Listen controls in their own window, for a second screen.")
            } else {
                Button {
                    dismissWindow(id: ListenScene.windowID)
                } label: {
                    Label("Dock", systemImage: "rectangle.bottomhalf.inset.filled")
                }
                .help("Close this window and put the zoom and the Listen controls back in the main window.")
            }
            #endif
        }
        .controlSize(.small)
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(.bar)
    }

    private var fineTuning: some View {
        HStack(spacing: 2) {
            Button { controller.stepVFO(by: -1) } label: { Image(systemName: "chevron.left") }
                .help("Tune down one step (← with the zoom selected, or ⌥⌘←; with ⇧, ten steps).")
            Text(Self.stepText(controller.vfoStep))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(minWidth: 44)
                .help("The fine-tuning step for this mode.")
            Button { controller.stepVFO(by: 1) } label: { Image(systemName: "chevron.right") }
                .help("Tune up one step (→ with the zoom selected, or ⌥⌘→; with ⇧, ten steps).")
            Divider().frame(height: 14).padding(.horizontal, 4)
            Button { controller.stepFilter(by: -1) } label: { Image(systemName: "minus") }
                .help("Narrower filter (↓ with the zoom selected, or ⌥⌘↓).")
            Button { controller.stepFilter(by: 1) } label: { Image(systemName: "plus") }
                .help("Wider filter (↑ with the zoom selected, or ⌥⌘↑).")
            Button { controller.snapVFOToSignal() } label: { Image(systemName: "dot.scope") }
                .help("Put the VFO on the strongest signal within one filter width (⌥⌘J).")
        }
        .buttonStyle(.borderless)
    }

    private var spanMenu: some View {
        Menu {
            Button("Auto (4 filter widths)") { state.span = nil }
            Divider()
            ForEach(VFOZoomAnalyzer.spans, id: \.self) { span in
                Button(FrequencyFormatting.string(hertz: span, decimals: 1)) { state.span = span }
            }
        } label: {
            Text(spanLabel).monospacedDigit()
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .fixedSize()
        .help("How much the zoom shows around the listening frequency.")
    }

    /// "10 Hz", "100 Hz", "1 kHz", "2.5 kHz", "50 kHz".
    static func stepText(_ hertz: Double) -> String {
        hertz < 1_000 ? String(format: "%.0f Hz", hertz) : String(format: "%g kHz", hertz / 1_000)
    }

    private var spanLabel: String {
        let rate = controller.captureRate > 0 ? controller.captureRate : 2_000_000
        let span = controller.listenZoom.feed.span(for: demod, sampleRate: rate)
        return (state.span == nil ? "Auto " : "") + FrequencyFormatting.string(hertz: span, decimals: 1)
    }
}

// MARK: Display

/// The zoom's spectrum and waterfall, centered on the VFO, with the
/// passband in cyan, the VFO and its mode in orange and the analysis band
/// in yellow, as on the main display.
///
/// Mouse: click moves the VFO (snapping to a signal when Snap is on); drag
/// across empty spectrum to set a new passband; drag inside the passband to
/// move it; drag an edge to change the filter width. Scroll tunes by steps,
/// ⌥-scroll changes the filter width, ⇧ makes either ten times coarser.
/// With the display selected (click it), the arrow keys do the same.
struct ListenZoomDisplay: View {
    @Bindable var controller: StationController
    @State private var cache = ZoomPicture()
    @State private var drag: DragKind?
    @State private var dragStartVFO: Double?
    @State private var dragStartAxis: (center: Double, span: Double)?
    @State private var newPassband: (Double, Double)?
    @FocusState private var focused: Bool

    private enum DragKind { case edge, move, draw }

    /// Share of the height given to the spectrum.
    private static let spectrumShare: CGFloat = 0.4
    /// Points within which a filter edge is grabbed.
    private static let edgeReach: CGFloat = 8

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            TimelineView(.animation(minimumInterval: 1.0 / 30)) { _ in
                Canvas { context, canvasSize in
                    draw(context, size: canvasSize)
                }
            }
            .contentShape(Rectangle())
            .gesture(dragGesture(width: size.width))
            .onTapGesture { location in
                focused = true
                let axis = currentAxis()
                let hzPerPoint = axis.span / Double(max(size.width, 1))
                let row = controller.listenZoom.feed.snapshot().rows.last
                let range = row.map { ($0.centerFrequency - $0.span / 2) ... ($0.centerFrequency + $0.span / 2) }
                controller.clickVFO(at: frequency(atX: location.x, width: size.width, axis: axis),
                                    tolerance: Double(Self.edgeReach) * hzPerPoint,
                                    spectrum: row?.powerDB, span: range)
            }
            #if os(macOS)
            .background(ZoomScrollCatcher { steps, option in
                if option { controller.stepFilter(by: steps) } else { controller.stepVFO(by: steps) }
            })
            #endif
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
                case nil:
                    break
                }
            }
            .onEnded { _ in
                if drag == .draw, let dragged = newPassband, abs(dragged.1 - dragged.0) > 0 {
                    controller.setPassband(from: dragged.0, to: dragged.1)
                }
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
        if abs(x - lowX) <= Self.edgeReach || abs(x - highX) <= Self.edgeReach { return .edge }
        if x > min(lowX, highX), x < max(lowX, highX) { return .move }
        return .draw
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

    private func draw(_ context: GraphicsContext, size: CGSize) {
        let axis = currentAxis()
        let split = (size.height * Self.spectrumShare).rounded()
        let snapshot = controller.listenZoom.feed.snapshot()
        let picture = cache.update(rows: snapshot.rows, generation: snapshot.generation, center: axis.center,
                                   colorMap: controller.waterfall.colorMap)

        // Waterfall.
        if let image = picture.image {
            let rows = CGFloat(max(picture.rows, 1))
            let lineHeight = max((size.height - split) / CGFloat(VFOZoomFeed.depth), 1)
            let height = min(rows * lineHeight, size.height - split)
            let frame = CGRect(x: 0, y: split, width: size.width, height: height)
            context.draw(Image(decorative: image, scale: 1).interpolation(.none), in: frame)
        }

        // Spectrum.
        drawGrid(context, size: size, split: split, axis: axis)
        if let line = picture.spectrum, line.count > 1 {
            var path = Path()
            for (index, db) in line.enumerated() {
                let px = CGFloat(index) / CGFloat(line.count - 1) * size.width
                let py = split - CGFloat(picture.scale.level(db)) * (split - 14)
                if index == 0 { path.move(to: CGPoint(x: px, y: py)) } else { path.addLine(to: CGPoint(x: px, y: py)) }
            }
            context.stroke(path, with: .color(Color(red: 0.35, green: 0.85, blue: 1)), lineWidth: 1)
        }

        drawAnalysisBand(context, size: size, axis: axis)
        drawPassband(context, size: size, axis: axis)
        if let dragged = newPassband {
            let (a, b) = dragged
            let x0 = x(of: a, width: size.width, axis: axis)
            let x1 = x(of: b, width: size.width, axis: axis)
            let box = CGRect(x: min(x0, x1), y: 0, width: abs(x1 - x0), height: size.height)
            context.fill(Path(box), with: .color(Color.cyan.opacity(0.12)))
            context.stroke(Path(box), with: .color(Color.cyan), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
        }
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
        let label = FrequencyFormatting.string(hertz: demod.vfoFrequency, decimals: 3) + " " + demod.mode.name
        context.draw(Text(label).font(.caption.monospacedDigit()).foregroundColor(.orange),
                     at: CGPoint(x: xv + 6, y: 14), anchor: .topLeading)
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

/// The zoom waterfall as an image, rebuilt only when a line arrives or the
/// VFO moves. Each line is shifted by how far the VFO has moved since it
/// was made, so a signal stays put on screen while you tune past it.
@MainActor
final class ZoomPicture {
    struct Result {
        var image: CGImage?
        var rows: Int
        var spectrum: [Float]?
        var scale: DisplayScale
    }

    private var generation = -1
    private var center = 0.0
    private var colorMap: ColorMap?
    private var table: [UInt8] = []
    private var result = Result(image: nil, rows: 0, spectrum: nil, scale: .default)
    private var scale: DisplayScale?

    /// Widest image built, in columns; wider lines are reduced keeping each
    /// group's strongest bin.
    static let maximumColumns = 1_024

    func update(rows: [VFOZoomRow], generation: Int, center: Double, colorMap: ColorMap) -> Result {
        if colorMap != self.colorMap {
            self.colorMap = colorMap
            table = colorMap.rgbaTable(size: 256)
            self.generation = -1
        }
        guard generation != self.generation || center != self.center else { return result }
        let newLine = generation != self.generation
        self.generation = generation
        self.center = center
        guard let latest = rows.last, latest.powerDB.count > 1 else {
            result = Result(image: nil, rows: 0, spectrum: nil, scale: scale ?? .default)
            return result
        }

        let bins = latest.powerDB.count
        let binWidth = latest.binWidth
        let group = max(1, Int((Double(bins) / Double(Self.maximumColumns)).rounded(.up)))
        let columns = bins / group

        // Shifted, reduced copies of each line, newest first.
        func reduced(_ row: VFOZoomRow) -> [Float] {
            let shift = Int(((center - row.centerFrequency) / binWidth).rounded())
            var out = [Float](repeating: -300, count: columns)
            for column in 0 ..< columns {
                var best: Float = -300
                for k in 0 ..< group {
                    let source = column * group + k + shift
                    if source >= 0, source < row.powerDB.count, row.powerDB[source] > best { best = row.powerDB[source] }
                }
                out[column] = best
            }
            return out
        }

        let spectrum = reduced(latest)
        if newLine, let fitted = DisplayScale.fitted(to: spectrum.filter { $0 > -299 }) {
            scale = scale.map { $0.easing(towards: fitted, fraction: 0.05) } ?? fitted
        }
        let scale = self.scale ?? .default

        let lines = Array(rows.suffix(VFOZoomFeed.depth).reversed())
        var pixels = [UInt8](repeating: 0, count: 4 * columns * lines.count)
        for (y, row) in lines.enumerated() {
            guard row.powerDB.count == bins else { continue }
            let values = y == 0 ? spectrum : reduced(row)
            let base = 4 * columns * y
            for column in 0 ..< columns {
                let level = values[column] <= -299 ? 0 : Int(scale.level(values[column]) * 255)
                let entry = 4 * min(max(level, 0), 255)
                pixels[base + 4 * column] = table[entry]
                pixels[base + 4 * column + 1] = table[entry + 1]
                pixels[base + 4 * column + 2] = table[entry + 2]
                pixels[base + 4 * column + 3] = 255
            }
        }
        var image: CGImage?
        if let provider = CGDataProvider(data: Data(pixels) as CFData) {
            image = CGImage(width: columns, height: lines.count, bitsPerComponent: 8, bitsPerPixel: 32,
                            bytesPerRow: 4 * columns, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        }
        result = Result(image: image, rows: lines.count, spectrum: spectrum, scale: scale)
        return result
    }
}

// MARK: Scroll wheel

#if os(macOS)
/// Turns scrolling over the zoom into whole tuning steps: one per mouse
/// wheel notch, or per 12 points of trackpad travel. Reports whether ⌥ was
/// held (filter width instead of tuning); ⇧ multiplies by ten. Takes no
/// clicks.
private struct ZoomScrollCatcher: NSViewRepresentable {
    let onSteps: @MainActor (Int, Bool) -> Void

    func makeNSView(context: Context) -> CatcherView {
        let view = CatcherView()
        view.onSteps = onSteps
        return view
    }

    func updateNSView(_ view: CatcherView, context: Context) {
        view.onSteps = onSteps
    }

    final class CatcherView: NSView {
        var onSteps: (@MainActor (Int, Bool) -> Void)?
        private var monitor: Any?
        private var pending: CGFloat = 0

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                // Local monitors run on the main thread.
                let consumed = MainActor.assumeIsolated { () -> Bool in
                    guard let self, event.window === self.window else { return false }
                    let point = self.convert(event.locationInWindow, from: nil)
                    guard self.bounds.contains(point) else { return false }
                    // Shift turns a mouse wheel's scroll sideways: take either axis.
                    let raw = abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX) ? event.scrollingDeltaY : event.scrollingDeltaX
                    let coarse = event.modifierFlags.contains(.shift) ? 10 : 1
                    let option = event.modifierFlags.contains(.option)
                    var steps = 0
                    if event.hasPreciseScrollingDeltas {
                        self.pending += raw
                        steps = Int((self.pending / 12).rounded(.towardZero))
                        self.pending -= CGFloat(steps) * 12
                    } else if raw != 0 {
                        steps = raw > 0 ? 1 : -1
                    }
                    // Scrolling up (or right) tunes up.
                    if steps != 0 { self.onSteps?(steps * coarse, option) }
                    return true
                }
                return consumed ? nil : event
            }
        }

        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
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
                .frame(minWidth: 760, minHeight: 360)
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

    var body: some View {
        HStack(spacing: 0) {
            ScrollView {
                ListenControls(controller: controller)
                    .padding(12)
                    .frame(width: 300, alignment: .leading)
            }
            .frame(width: 300)
            Divider()
            VStack(spacing: 0) {
                ListenZoomHeader(controller: controller, docked: false)
                ListenZoomDisplay(controller: controller)
            }
            .background(Color.black)
        }
        .onAppear { controller.listenZoom.poppedOut = true }
        .onDisappear { controller.listenZoom.poppedOut = false }
    }
}
#endif

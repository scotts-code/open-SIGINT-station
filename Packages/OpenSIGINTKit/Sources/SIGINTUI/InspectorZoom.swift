// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTDetect
import SIGINTDisplay

/// The part of an inspector's box that its waterfall shows, as parts of the
/// box's width (0 left, 1 right) and of its time (0 oldest, 1 newest). It is
/// only a view: what is measured, heard and saved stays the box.
public struct PictureZoom: Sendable, Equatable {
    public var frequency: ClosedRange<Double>
    public var time: ClosedRange<Double>

    public init(frequency: ClosedRange<Double> = 0 ... 1, time: ClosedRange<Double> = 0 ... 1) {
        self.frequency = frequency
        self.time = time
    }

    public static let whole = PictureZoom()
    public var isWhole: Bool { self == .whole }

    /// A picture `hertz` wide and `seconds` tall can show no more than about
    /// hertz times seconds separate patches, whatever the FFT. Closer in than
    /// this there is nothing left to see.
    static let fewestPatches = 25.0

    /// Zooms in (factors above 1) or out about a point of the box.
    /// `patches` is the box's width in hertz times its length in seconds.
    func zoomed(frequency frequencyFactor: Double, time timeFactor: Double, around x: Double, _ t: Double, patches: Double) -> PictureZoom {
        guard frequencyFactor > 0, timeFactor > 0, frequencyFactor.isFinite, timeFactor.isFinite else { return self }
        let oldWidth = frequency.upperBound - frequency.lowerBound, oldHeight = time.upperBound - time.lowerBound
        var width = min(oldWidth / frequencyFactor, 1), height = min(oldHeight / timeFactor, 1)
        let least = patches > 0 ? min(Self.fewestPatches / patches, 1) : 1
        if width * height < least {
            // Only what is zooming in gives way, and never past where it was.
            let excess = least / (width * height)
            if frequencyFactor > 1, timeFactor > 1 {
                width = min(width * excess.squareRoot(), oldWidth)
                height = min(height * excess.squareRoot(), oldHeight)
            } else if frequencyFactor > 1 {
                width = min(width * excess, oldWidth)
            } else if timeFactor > 1 {
                height = min(height * excess, oldHeight)
            }
        }
        /// The point stays where it is on the picture.
        func range(_ old: ClosedRange<Double>, _ span: Double, _ point: Double) -> ClosedRange<Double> {
            let place = (point - old.lowerBound) / (old.upperBound - old.lowerBound)
            return Self.range(from: point - place * span, span)
        }
        return PictureZoom(frequency: range(frequency, width, x), time: range(time, height, t))
    }

    /// Slides by parts of what is shown, up to the box's edges.
    func moved(frequency dx: Double, time dt: Double) -> PictureZoom {
        let width = frequency.upperBound - frequency.lowerBound, height = time.upperBound - time.lowerBound
        return PictureZoom(frequency: Self.range(from: frequency.lowerBound + dx * width, width),
                           time: Self.range(from: time.lowerBound + dt * height, height))
    }

    private static func range(from start: Double, _ span: Double) -> ClosedRange<Double> {
        guard span < 1 - 1e-9 else { return 0 ... 1 }
        let low = min(max(start, 0), 1 - span)
        return low ... min(low + span, 1)
    }

    // Between places on the picture (x from the left, y from the top) and
    // places in the box, in the waterfall slice's terms (y 0 is the newest).

    func boxX(_ x: Double) -> Double { frequency.lowerBound + x * (frequency.upperBound - frequency.lowerBound) }
    func boxY(_ y: Double) -> Double { 1 - time.upperBound + y * (time.upperBound - time.lowerBound) }
    func pictureX(_ x: Double) -> Double { (x - frequency.lowerBound) / (frequency.upperBound - frequency.lowerBound) }
    func pictureY(_ y: Double) -> Double { (y - 1 + time.upperBound) / (time.upperBound - time.lowerBound) }

    /// A slice in the box's places as places on the picture, which can lie
    /// outside it.
    func onPicture(_ slice: WaterfallSlice) -> WaterfallSlice {
        var out = slice
        (out.x0, out.x1, out.y0, out.y1) = (pictureX(slice.x0), pictureX(slice.x1), pictureY(slice.y0), pictureY(slice.y1))
        return out
    }

    func holds(_ slice: WaterfallSlice) -> Bool {
        let s = onPicture(slice)
        return [s.x0, s.x1, s.y0, s.y1].allSatisfy { $0 >= -1e-9 && $0 <= 1 + 1e-9 }
    }

    /// A smaller box drawn on the picture, as a part of the whole box.
    func inBox(_ part: BoxPart) -> BoxPart {
        var out = part
        let height = time.upperBound - time.lowerBound
        out.frequency = boxX(part.frequency.lowerBound) ... boxX(part.frequency.upperBound)
        out.time = (time.lowerBound + part.time.lowerBound * height) ... (time.lowerBound + part.time.upperBound * height)
        return out
    }
}

/// What the scales beside and below an inspector's waterfall count from.
public enum PictureScales: String, CaseIterable, Identifiable, Sendable {
    /// Time of day and frequency.
    case actual
    /// Time since the box starts and distance from its center.
    case fromOrigin

    public var id: String { rawValue }

    public var name: String {
        switch self {
        case .actual: return "Actual"
        case .fromOrigin: return "From start and center"
        }
    }
}

/// A mark on the frequency scale.
struct InspectorFrequencyTick: Equatable {
    /// From the left of the picture (0) to its right (1).
    var place: Double
    /// Nil for a lighter grid line between two labels.
    var label: String?
}

extension InspectorMath {
    /// Marks at round frequencies across `band`. With `center`, they are
    /// round distances from it, with a sign.
    static func frequencyTicks(band: ClosedRange<Double>, center: Double? = nil, maximumLabels: Int) -> [InspectorFrequencyTick] {
        let span = band.upperBound - band.lowerBound, origin = center ?? 0
        guard span > 0 else { return [] }
        let ticks = FrequencyTicks(visible: (band.lowerBound - origin) ... (band.upperBound - origin), maximumLabels: maximumLabels).ticks
        return ticks.map { tick in
            let place = min(max((tick.frequency + origin - band.lowerBound) / span, 0), 1)
            guard let label = tick.label, center != nil else { return InspectorFrequencyTick(place: place, label: tick.label) }
            return InspectorFrequencyTick(place: place, label: tick.frequency > 0 ? "+" + label : label)
        }
    }

    /// The FFT size, at the sample rate `rate`, that suits a picture of
    /// `hertz` by `seconds` drawn `ratio` times as wide as tall: its patches
    /// come out as wide as they are tall, so neither time nor frequency is
    /// blurred more than it must be.
    static func detailFFT(hertz: Double, seconds: Double, ratio: Double, rate: Double, count: Int) -> Int {
        let length = (max(seconds, 0) / max(hertz, 1e-9) * min(max(ratio, 0.05), 20)).squareRoot() * rate
        var size = 16
        while Double(size) * 1.4142 < length, 2 * size <= min(count, maximumDetailFFT) { size *= 2 }
        return size
    }

    static let maximumDetailFFT = 1 << 18

    /// Spectrum lines of a part of a signal, dBFS, oldest first and lowest
    /// frequency first. Each line is centered on its own moment and each
    /// value on its own frequency, and both are closer together than the FFT
    /// tells apart, so a close view is smooth rather than blocky. Like
    /// `spectrogram`, it skips no samples.
    static func detail(samples: [Float], sampleRate: Double, bandwidth: Double, zoom: PictureZoom, fftSize: Int, maximumLines: Int) -> [[Float]] {
        let count = samples.count / 2
        guard fftSize > 1, count >= fftSize, sampleRate > 0, maximumLines > 0 else { return [] }
        let from = zoom.time.lowerBound * Double(count), length = (zoom.time.upperBound - zoom.time.lowerBound) * Double(count)
        let rows = min(maximumLines, max(Int((8 * length / Double(fftSize)).rounded(.up)), 2))
        let own = length / Double(rows)
        let span = min(max(Int(own.rounded(.up)), fftSize), count)
        let frames = span > fftSize ? Int((Double(span) / Double(fftSize / 2)).rounded(.up)) : 1
        let hop = frames > 1 ? max((span - fftSize) / (frames - 1), 1) : fftSize

        let width = (zoom.frequency.upperBound - zoom.frequency.lowerBound) * bandwidth
        let lowest = (zoom.frequency.lowerBound - 0.5) * bandwidth, bin = sampleRate / Double(fftSize)
        let columns = max(Int((width / bin).rounded(.up)), 512)
        // Where each column falls among the bins (0 Hz at fftSize / 2).
        let places = (0 ..< columns).map { column -> (bin: Int, part: Float) in
            let place = Double(fftSize / 2) + (lowest + (Double(column) + 0.5) / Double(columns) * width) / bin
            let low = min(max(Int(place.rounded(.down)), 0), fftSize - 2)
            return (low, Float(min(max(place - Double(low), 0), 1)))
        }
        var lines: [[Float]] = []
        lines.reserveCapacity(rows)
        for row in 0 ..< rows {
            let middle = from + (Double(row) + 0.5) * own
            let first = min(max(Int((middle - Double(span) / 2).rounded()), 0), count - span)
            guard let spectra = Spectrogram(samples: Array(samples[(2 * first) ..< (2 * (first + span))]), sampleRate: sampleRate,
                                            fftSize: fftSize, hop: hop) else { return [] }
            var line = [Float](repeating: 0, count: columns)
            for frame in 0 ..< spectra.frames {
                let start = frame * fftSize
                for (i, place) in places.enumerated() {
                    line[i] += spectra.power[start + place.bin] * (1 - place.part) + spectra.power[start + place.bin + 1] * place.part
                }
            }
            let scale = 1 / Float(spectra.frames)
            lines.append(line.map { $0 > 0 ? 10 * log10($0 * scale) : -300 })
        }
        return lines
    }
}

#if canImport(SwiftUI) && canImport(CoreGraphics)
import SwiftUI
#if os(macOS)
import AppKit
#endif

/// Zoom, Grid and Scales, right above the inspector's waterfall.
struct InspectorZoomControls: View {
    @Bindable var inspector: InspectorController

    var body: some View {
        HStack(spacing: 14) {
            HStack(spacing: 4) {
                Text("Zoom")
                Button { inspector.zoomPicture(by: 1 / 1.5) } label: { sign("minus") }
                    .disabled(inspector.zoom.isWhole)
                    .accessibilityLabel("Zoom out")
                    .help("Zoom out\nShows more of the box.")
                Button { inspector.zoomPicture(by: 1.5) } label: { sign("plus") }
                    .accessibilityLabel("Zoom in")
                    .help("Zoom in\nShows the middle closer, worked out again from the raw signal. Pinch to zoom at the pointer. Scroll with ⌘ held to zoom in frequency only, or with ⌥⌘ held in time only. Zoom changes only the view: to measure, hear or save a part, ⇧-drag a box.")
                Button("Whole Box") { inspector.setZoom(.whole) }
                    .disabled(inspector.zoom.isWhole)
                    .help("Shows the whole box again (Esc).")
            }
            .buttonStyle(.bordered)
            Toggle("Grid", isOn: $inspector.look.showsGrid)
                .help("Lays lines at round times and frequencies over the waterfall.")
            Picker("Scales", selection: $inspector.look.scales) {
                ForEach(PictureScales.allCases) { Text($0.name).tag($0) }
            }
            .frame(width: 220)
            .help("Actual: time of day and frequency. From start and center: time since the box starts, and distance from the center of the signal picked in the list, or else of the box.")
            if let text = inspector.zoomText {
                Text(text).font(.caption).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .controlSize(.small)
    }

    private func sign(_ name: String) -> some View {
        Image(systemName: name).font(.body.weight(.bold)).frame(minWidth: 14)
    }
}

/// The frequency scale below the inspector's waterfall.
struct InspectorFrequencyAxis: View {
    static let height: CGFloat = 20
    let band: ClosedRange<Double>
    let center: Double?

    static func maximumLabels(width: CGFloat) -> Int { max(Int(width / 100), 1) }

    var body: some View {
        Canvas { context, size in
            for tick in InspectorMath.frequencyTicks(band: band, center: center, maximumLabels: Self.maximumLabels(width: size.width)) {
                let x = min(max(CGFloat(tick.place) * size.width, 0.5), size.width - 0.5)
                var mark = Path()
                mark.move(to: CGPoint(x: x, y: 0))
                mark.addLine(to: CGPoint(x: x, y: tick.label == nil ? 3 : 5))
                context.stroke(mark, with: .color(.secondary), lineWidth: 1)
                guard let label = tick.label else { continue }
                let text = context.resolve(Text(label).font(.caption2).monospacedDigit().foregroundColor(.secondary))
                let half = text.measure(in: size).width / 2
                context.draw(text, at: CGPoint(x: min(max(x, half), max(size.width - half, half)), y: 7), anchor: .top)
            }
        }
        .help(center == nil ? "Frequency." : "Distance from the center frequency.")
    }
}

/// The grid over the inspector's waterfall.
enum InspectorGrid {
    static func draw(_ context: GraphicsContext, size: CGSize, times: [InspectorTimeTick], frequencies: [InspectorFrequencyTick],
                     increasedContrast: Bool) {
        // Every dark edge first, so that no edge cuts through a crossing line.
        var labeled = Path(), between = Path()
        // On the middle of a point, for sharp lines.
        func snapped(_ value: CGFloat, _ limit: CGFloat) -> CGFloat { min(max(value.rounded(.down) + 0.5, 0.5), max(limit - 0.5, 0.5)) }
        func add(_ a: CGPoint, _ b: CGPoint, labeled isLabeled: Bool) {
            var path = Path()
            path.move(to: a)
            path.addLine(to: b)
            if isLabeled { labeled.addPath(path) } else { between.addPath(path) }
        }
        for tick in frequencies {
            let x = snapped(CGFloat(tick.place) * size.width, size.width)
            add(CGPoint(x: x, y: 0), CGPoint(x: x, y: size.height), labeled: tick.label != nil)
        }
        for tick in times {
            let y = snapped(CGFloat(tick.place) * size.height, size.height)
            add(CGPoint(x: 0, y: y), CGPoint(x: size.width, y: y), labeled: true)
        }
        let lines = [(between, GridLineStyle.style(labeled: false, increasedContrast: increasedContrast)),
                     (labeled, GridLineStyle.style(labeled: true, increasedContrast: increasedContrast))]
        for (path, style) in lines {
            context.stroke(path, with: .color(.black.opacity(style.edgeOpacity)),
                           style: StrokeStyle(lineWidth: style.edgeWidth, dash: style.dash.map { CGFloat($0) }))
        }
        for (path, style) in lines {
            context.stroke(path, with: .color(.white.opacity(style.coreOpacity)),
                           style: StrokeStyle(lineWidth: style.coreWidth, dash: style.dash.map { CGFloat($0) }))
        }
    }
}

#if os(macOS)
/// Scrolling over the inspector's waterfall, with the main waterfall's keys:
/// ⌘ zooms in frequency, ⌥⌘ in time, and a plain scroll moves a zoomed view.
/// With nowhere to move, the scroll goes on to the window. Takes no clicks.
struct InspectorScrollCatcher: NSViewRepresentable {
    /// Frequency factor, time factor, and the pointer's place (from the left and the top).
    let onZoom: @MainActor (Double, Double, CGPoint) -> Void
    /// Parts of the picture the content moves right and down. Returns
    /// whether the view could move.
    let onMove: @MainActor (Double, Double) -> Bool
    /// Returns whether there was a zoom to leave.
    let onEscape: @MainActor () -> Bool

    func makeNSView(context: Context) -> CatcherView {
        let view = CatcherView()
        update(view)
        return view
    }

    func updateNSView(_ view: CatcherView, context: Context) { update(view) }

    private func update(_ view: CatcherView) {
        view.onZoom = onZoom
        view.onMove = onMove
        view.onEscape = onEscape
    }

    final class CatcherView: NSView {
        var onZoom: (@MainActor (Double, Double, CGPoint) -> Void)?
        var onMove: (@MainActor (Double, Double) -> Bool)?
        var onEscape: (@MainActor () -> Bool)?
        private var monitors: [Any] = []
        /// Whether this scroll, from its first event on, moves the picture.
        private var moving = false

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            for monitor in monitors { NSEvent.removeMonitor(monitor) }
            monitors = []
            guard window != nil else { return }
            // Local monitors run on the main thread.
            let scroll = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                let consumed = MainActor.assumeIsolated { () -> Bool in self?.scrolled(event) ?? false }
                return consumed ? nil : event
            }
            let escape = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                let consumed = MainActor.assumeIsolated { () -> Bool in
                    guard event.keyCode == 53, let self, let window = self.window, event.window === window, window.attachedSheet == nil,
                          !(window.firstResponder is NSText), NSEvent.pressedMouseButtons == 0 else { return false }
                    return self.onEscape?() ?? false
                }
                return consumed ? nil : event
            }
            if let scroll { monitors.append(scroll) }
            if let escape { monitors.append(escape) }
        }

        private func scrolled(_ event: NSEvent) -> Bool {
            guard event.window === window, bounds.width > 0, bounds.height > 0 else { return false }
            let point = convert(event.locationInWindow, from: nil)
            guard visibleRect.contains(point) else { return false }
            let held = event.modifierFlags.intersection([.command, .option])
            let precise = event.hasPreciseScrollingDeltas
            let dx = event.scrollingDeltaX * (precise ? 1 : 12), dy = event.scrollingDeltaY * (precise ? 1 : 12)
            if held.contains(.command) {
                let step = precise ? Double(dy) * 0.01 : (dy == 0 ? 0 : dy > 0 ? 0.2 : -0.2)
                guard step != 0 else { return true }
                let place = CGPoint(x: point.x / bounds.width, y: isFlipped ? point.y / bounds.height : 1 - point.y / bounds.height)
                onZoom?(held.contains(.option) ? 1 : exp(step), held.contains(.option) ? exp(step) : 1, place)
                return true
            }
            guard held.isEmpty else { return false }
            // A trackpad scroll that began by moving the picture stays with
            // it to the end, so the page doesn't run away at the box's edge.
            let goesOn = precise && event.phase != .began && event.phase != .mayBegin && (!event.phase.isEmpty || !event.momentumPhase.isEmpty)
            if !goesOn { moving = false }
            if goesOn, !moving { return false }
            if onMove?(Double(dx / bounds.width), Double(dy / bounds.height)) ?? false { moving = true }
            return moving
        }
    }
}
#endif
#endif

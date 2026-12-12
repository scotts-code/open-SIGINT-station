// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(MetalKit) && canImport(SwiftUI)
import SIGINTCore
import SIGINTDisplay
import SIGINTSources
import SwiftUI
#if os(macOS)
import AppKit
#endif

// MARK: Formatting

enum HistoryFormat {
    private static let clockFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    /// Local time of day of a history time (seconds since 2001-01-01).
    static func clock(_ time: Double) -> String {
        clockFormatter.string(from: Date(timeIntervalSinceReferenceDate: time))
    }

    /// "2 min 14 s ago", "8 s ago".
    static func ago(_ seconds: Double) -> String {
        let s = Int(max(seconds, 0).rounded())
        if s < 60 { return "\(s) s ago" }
        if s < 3_600 { return "\(s / 60) min \(s % 60) s ago" }
        return "\(s / 3_600) h \((s % 3_600) / 60) min ago"
    }

    static func seconds(_ value: Double) -> String {
        if value >= 60 { return String(format: "%.0f min", value / 60) }
        if value >= 10 { return String(format: "%.0f s", value) }
        if value >= 1 { return String(format: "%.1f s", value) }
        return String(format: "%.0f ms", value * 1_000)
    }

    static func eventDetail(_ event: SpectrumEvent) -> String {
        let width = FrequencyFormatting.string(hertz: event.bandwidth)
        let excess = String(format: "+%.0f dB", event.peakExcessDB)
        switch event.kind {
        case .impulse:
            return "\(width) wide, \(seconds(event.duration)), \(excess)"
        case .newCarrier:
            return "\(FrequencyFormatting.string(hertz: event.centerFrequency, decimals: 3)), \(width), \(excess)"
        }
    }
}

extension SpectrumEventKind {
    var color: Color { self == .impulse ? Color.orange : Color.cyan }
}

// MARK: Sidebar: history

/// Mouse mode, how far back the waterfall and the raw signal reach,
/// auto-save, and the intensity trace.
struct HistorySection: View {
    @Bindable var controller: StationController
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("History").font(.headline)
            Picker("Mouse", selection: $controller.mouseMode) {
                ForEach(MouseMode.allCases) { mode in Text(mode.name).tag(mode) }
            }
            .pickerStyle(.segmented)
            .help("Analyze: drag a box on the waterfall to select time and frequency.")
            liveRow
            depthRows
            iqRows
            autoSaveRows
            traceRows
        }
    }

    @ViewBuilder private var liveRow: some View {
        if let anchor = controller.historyAnchor, let time = controller.time(ofLine: anchor) {
            HStack {
                Text("Paused at \(HistoryFormat.clock(time))")
                    .font(.caption)
                    .foregroundStyle(.orange)
                Spacer()
                Button("Live") { controller.goLive() }
                    .keyboardShortcut(.end, modifiers: [])
            }
        } else {
            Text("Live. Scroll up over the waterfall to go back.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var depthRows: some View {
        let rate = controller.waterfall.rowsPerSecond
        let bytes = DisplayHistory.estimatedBytes(seconds: controller.historySettings.depth.seconds, linesPerSecond: rate)
        return VStack(alignment: .leading, spacing: 2) {
            Picker("Waterfall depth", selection: $controller.historySettings.depth) {
                ForEach(HistoryDepth.allCases) { depth in Text(depth.name).tag(depth) }
            }
            Text("About \(formattedBytes(bytes)) at \(Int(rate)) lines/s, display data only")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var iqRows: some View {
        let rate = controller.captureRate
        let seconds = controller.historySettings.iqSeconds
        let bytes = RollingIQBuffer.estimatedBytes(seconds: seconds, sampleRate: rate)
        let reach = controller.iqReach
        return VStack(alignment: .leading, spacing: 2) {
            Picker("Raw IQ buffer", selection: $controller.historySettings.iqSeconds) {
                ForEach(HistorySettings.iqChoices, id: \.self) { value in Text(HistoryFormat.seconds(value)).tag(value) }
            }
            if rate > 0 {
                Text("About \(formattedBytes(bytes)) at \(FrequencyFormatting.sampleRate(rate)) (\(formattedBytes(Int(4 * rate))) per second)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if reach < seconds - 0.5 {
                    Text("Capped by the memory limit at \(HistoryFormat.seconds(reach)).")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
        }
    }

    private var autoSaveRows: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle("Auto-save raw signal around events", isOn: $controller.historySettings.autoSave)
            if controller.historySettings.autoSave {
                Stepper("Before: \(HistoryFormat.seconds(controller.historySettings.autoSaveBefore))",
                        value: $controller.historySettings.autoSaveBefore, in: 0.5 ... 10, step: 0.5)
                Stepper("After: \(HistoryFormat.seconds(controller.historySettings.autoSaveAfter))",
                        value: $controller.historySettings.autoSaveAfter, in: 0.5 ... 10, step: 0.5)
                Toggle("Impulses", isOn: kindBinding(.impulse, in: \.autoSaveKinds))
                Toggle("New carriers", isOn: kindBinding(.newCarrier, in: \.autoSaveKinds))
                Text(autoSaveNote).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var autoSaveNote: String {
        let seconds = controller.historySettings.autoSaveBefore + controller.historySettings.autoSaveAfter
        let bytes = Int(seconds * controller.captureRate * 8)
        var text = "About \(formattedBytes(bytes)) per event, at most \(HistorySettings.maximumAutoSavesPerHour) an hour."
        if let url = controller.lastAutoSave {
            text += " Saved \(controller.autoSaveCount), last: \(url.lastPathComponent)"
        }
        return text
    }

    private var traceRows: some View {
        VStack(alignment: .leading, spacing: 4) {
            Picker("Intensity trace", selection: $controller.historySettings.traceSide) {
                ForEach(TraceSide.allCases) { side in Text(side.name).tag(side) }
            }
            if controller.historySettings.traceSide != .off {
                Picker("Shows", selection: $controller.historySettings.traceMetric) {
                    ForEach(IntensityMetric.allCases) { metric in Text(metric.name).tag(metric) }
                }
                if controller.historySettings.traceMetric == .occupancy {
                    Stepper(String(format: "Above baseline by %.1f dB", controller.historySettings.occupancyThresholdDB),
                            value: $controller.historySettings.occupancyThresholdDB, in: 0.5 ... 20, step: 0.5)
                }
                Text(periodicityText).font(.caption).foregroundStyle(.secondary)
                Button("Inspect Band Live") {
                    openWindow(id: InspectorScene.windowID, value: controller.openLiveInspector())
                }
                .help("Opens a window with a zoomed live view of the analysis band, its modulation spectrum and measurements.")
            }
        }
    }

    private var periodicityText: String {
        guard let estimate = controller.periodicity, estimate.strength >= 0.15, estimate.cycles >= 3 else {
            return "No clear repetition in the lines on screen."
        }
        return String(format: "Repeats about every %@ (strength %.2f, %.0f cycles on screen).",
                      HistoryFormat.seconds(estimate.period), estimate.strength, estimate.cycles)
    }

    private func kindBinding(_ kind: SpectrumEventKind,
                             in path: WritableKeyPath<HistorySettings, Set<SpectrumEventKind>>) -> Binding<Bool> {
        Binding(
            get: { controller.historySettings[keyPath: path].contains(kind) },
            set: { on in
                if on { controller.historySettings[keyPath: path].insert(kind) } else { controller.historySettings[keyPath: path].remove(kind) }
            }
        )
    }
}

// MARK: Sidebar: events

/// The marked events, newest first, with buttons to step through them.
struct EventsSection: View {
    @Bindable var controller: StationController

    var body: some View {
        let events = Array(controller.shownEvents.suffix(60).reversed())
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Events").font(.headline)
                Text("(\(controller.shownEvents.count))").foregroundStyle(.secondary)
                Spacer()
                Button { controller.stepEvent(forward: false) } label: { Image(systemName: "chevron.up") }
                    .help("Previous (older) event")
                    .accessibilityLabel("Previous event")
                Button { controller.stepEvent(forward: true) } label: { Image(systemName: "chevron.down") }
                    .help("Next (newer) event")
                    .accessibilityLabel("Next event")
            }
            HStack {
                Toggle("Impulses", isOn: shownBinding(.impulse))
                Toggle("New carriers", isOn: shownBinding(.newCarrier))
            }
            .font(.caption)
            if let summary = controller.repetition(of: .impulse) {
                Text(repetitionText(summary)).font(.caption).foregroundStyle(.secondary)
            }
            if events.isEmpty {
                Text("Nothing marked yet.").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(events) { event in
                EventRow(event: event, selected: event.id == controller.selectedEventID,
                         iq: controller.iqState(of: event)) {
                    controller.show(event)
                }
            }
        }
    }

    private func repetitionText(_ summary: RepetitionSummary) -> String {
        String(format: "Impulses: %d, every %@ (spread %@), %@ to %@ long.", summary.count,
               HistoryFormat.seconds(summary.medianInterval), HistoryFormat.seconds(summary.spread),
               HistoryFormat.seconds(summary.shortestDuration), HistoryFormat.seconds(summary.longestDuration))
    }

    private func shownBinding(_ kind: SpectrumEventKind) -> Binding<Bool> {
        Binding(
            get: { controller.historySettings.shownKinds.contains(kind) },
            set: { on in
                if on { controller.historySettings.shownKinds.insert(kind) } else { controller.historySettings.shownKinds.remove(kind) }
            }
        )
    }
}

private struct EventRow: View {
    let event: SpectrumEvent
    let selected: Bool
    let iq: IQCoverage.State
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 6) {
                Circle().fill(event.kind.color).frame(width: 8, height: 8).padding(.top, 4)
                VStack(alignment: .leading, spacing: 1) {
                    HStack {
                        Text(HistoryFormat.clock(event.startTime)).monospacedDigit()
                        Text(event.kind.name)
                        if event.isOpen { Text("now").foregroundStyle(.orange) }
                    }
                    .font(.caption)
                    Text(HistoryFormat.eventDetail(event)).font(.caption2).foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                Text(badge).font(.caption2).foregroundStyle(iq == .displayOnly ? Color.secondary : Color.green)
            }
            .padding(4)
            .background(selected ? Color.accentColor.opacity(0.15) : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var badge: String {
        switch iq {
        case .full: return "IQ"
        case .partial: return "part IQ"
        case .displayOnly: return "display"
        }
    }
}

// MARK: Beside the waterfall

/// The intensity trace, drawn row by row beside the waterfall.
struct IntensityTraceStrip: View {
    let controller: StationController
    static let width: CGFloat = 70

    var body: some View {
        GeometryReader { geometry in
            Canvas { context, size in
                draw(context, size: size)
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .frame(width: Self.width)
        .background(Color(white: 0.07))
    }

    private func draw(_ context: GraphicsContext, size: CGSize) {
        let split = size.height * WaterfallRenderer.spectrumFraction
        let metric = controller.historySettings.traceMetric
        let header = metric == .occupancy ? "Occupancy" : (metric == .median ? "Median" : "Total")
        context.draw(Text(header).font(.caption2).foregroundColor(.white.opacity(0.8)),
                     at: CGPoint(x: 4, y: 4), anchor: .topLeading)
        guard let trace = controller.intensityTrace, !trace.values.isEmpty else { return }
        let range = max(trace.highest - trace.lowest, metric == .occupancy ? 5 : 1)
        let unit = metric.unit
        let top = String(format: "%+.1f %@", trace.lowest + range, unit)
        context.draw(Text(top).font(.caption2.monospacedDigit()).foregroundColor(.white.opacity(0.6)),
                     at: CGPoint(x: 4, y: split - 4), anchor: .bottomLeading)
        let rows = CGFloat(max(controller.linesOnScreen, 1))
        let height = size.height - split
        var path = Path()
        var started = false
        for (i, value) in trace.values.enumerated() where value.isFinite {
            let x = 4 + CGFloat((value - trace.baseline - trace.lowest) / range) * (size.width - 8)
            let y = split + (CGFloat(i) + 0.5) / rows * height
            if started { path.addLine(to: CGPoint(x: x, y: y)) } else { path.move(to: CGPoint(x: x, y: y)); started = true }
        }
        context.stroke(path, with: .color(Color(red: 1, green: 0.8, blue: 0.3)), lineWidth: 1)
    }
}

/// The whole history as a thin bar: where the view is, and where events are.
/// Drag or click to move through time.
struct HistoryBar: View {
    let controller: StationController
    static let width: CGFloat = 16

    var body: some View {
        GeometryReader { geometry in
            let split = geometry.size.height * WaterfallRenderer.spectrumFraction
            let height = max(geometry.size.height - split, 1)
            ZStack(alignment: .topLeading) {
                Canvas { context, size in draw(context, size: size, split: split) }
                Color.clear
                    .contentShape(Rectangle())
                    .frame(height: height)
                    .offset(y: split)
                    .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                        move(toFraction: Double(value.location.y / height))
                    })
            }
        }
        .frame(width: Self.width)
        .background(Color(white: 0.1))
        .help("Whole history. Drag to move back in time; the box is what the waterfall shows.")
    }

    private func move(toFraction fraction: Double) {
        let history = controller.displayHistory
        guard let oldest = history.oldestNumber, let newest = history.newestNumber else { return }
        let f = min(max(fraction, 0), 1)
        // Newest at the top, oldest at the bottom; the grabbed point becomes
        // the middle of the view.
        let line = newest - Int(f * Double(newest - oldest))
        controller.showHistory(topLine: line + controller.linesOnScreen / 2)
    }

    private func draw(_ context: GraphicsContext, size: CGSize, split: CGFloat) {
        let history = controller.displayHistory
        guard let oldest = history.oldestNumber, let newest = history.newestNumber, newest > oldest,
              let top = controller.topLineNumber else { return }
        let height = size.height - split
        let span = CGFloat(newest - oldest)
        func y(_ line: Int) -> CGFloat { split + CGFloat(newest - line) / span * height }
        for event in controller.shownEvents {
            let mark = Path(CGRect(x: 3, y: y(event.lastLine) - 1, width: size.width - 6, height: 2))
            context.fill(mark, with: .color(event.kind.color.opacity(event.id == controller.selectedEventID ? 1 : 0.7)))
        }
        let bottom = top - controller.linesOnScreen
        let box = CGRect(x: 1, y: y(top), width: size.width - 2, height: max(y(bottom) - y(top), 3))
        context.stroke(Path(roundedRect: box, cornerRadius: 2), with: .color(.white), lineWidth: 1)
    }
}

// MARK: Scroll wheel (macOS)

#if os(macOS)
/// Catches vertical scrolling over its area (horizontal scrolling is left
/// for tuning) and reports it in points; positive scrolls back in time.
struct VerticalScrollCatcher: NSViewRepresentable {
    let onScroll: (_ points: CGFloat, _ precise: Bool) -> Void

    func makeNSView(context: Context) -> CatcherView {
        let view = CatcherView()
        view.onScroll = onScroll
        return view
    }

    func updateNSView(_ view: CatcherView, context: Context) {
        view.onScroll = onScroll
    }

    final class CatcherView: NSView {
        var onScroll: ((CGFloat, Bool) -> Void)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self, let window = self.window, event.window === window else { return event }
                // ⌘-scroll belongs to zoom at the pointer; leave it for that monitor.
                guard !event.modifierFlags.contains(.command) else { return event }
                let point = self.convert(event.locationInWindow, from: nil)
                guard self.bounds.contains(point), abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX) else { return event }
                // Swiping up (content moving up) shows older lines.
                self.onScroll?(-event.scrollingDeltaY, event.hasPreciseScrollingDeltas)
                return nil
            }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
#endif
#endif

// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(SwiftUI) && canImport(CoreGraphics)
import CoreGraphics
import SIGINTCore
import SwiftUI
#if os(macOS)
import AppKit
#endif

/// One colour per measured signal, shared by the table's swatches and the
/// marks on the spectrum and waterfall. Bright enough to read over the
/// waterfall's colours; marks also get a dark outline underneath.
enum SignalPalette {
    static let colors: [Color] = [
        Color(red: 1.00, green: 0.30, blue: 0.85), // magenta
        Color(red: 0.55, green: 1.00, blue: 0.30), // lime
        Color(red: 1.00, green: 0.92, blue: 0.25), // yellow
        Color(red: 0.40, green: 0.75, blue: 1.00), // sky
        Color(red: 1.00, green: 0.60, blue: 0.20), // orange
        Color(red: 0.75, green: 0.55, blue: 1.00), // violet
        Color(red: 0.30, green: 1.00, blue: 0.80), // mint
        Color(red: 1.00, green: 0.55, blue: 0.60), // pink
    ]

    static func color(for id: Int) -> Color {
        colors[((id - 1) % colors.count + colors.count) % colors.count]
    }
}

/// A small filled circle in a signal's colour.
struct SignalSwatch: View {
    let id: Int

    var body: some View {
        Circle()
            .fill(SignalPalette.color(for: id))
            .overlay(Circle().stroke(Color.black.opacity(0.4), lineWidth: 0.5))
            .frame(width: 10, height: 10)
    }
}

// MARK: Marks on the plots

/// Draws the measured signals over the spectrum (as shaded frequency
/// bands) or the waterfall (as boxes, or one box per pulse).
enum SignalMarks {
    /// x of a frequency in a plot `width` wide spanning `band`.
    static func x(_ frequency: Double, band: ClosedRange<Double>, width: CGFloat) -> CGFloat {
        let span = max(band.upperBound - band.lowerBound, 1e-9)
        return CGFloat((frequency - band.lowerBound) / span) * width
    }

    /// Horizontal extent of a signal, at least 3 points wide.
    static func columns(_ signal: MeasuredSignal, band: ClosedRange<Double>, width: CGFloat) -> (CGFloat, CGFloat) {
        var a = x(signal.frequency.lowerBound, band: band, width: width)
        var b = x(signal.frequency.upperBound, band: band, width: width)
        if b - a < 3 {
            let middle = (a + b) / 2
            a = middle - 1.5
            b = middle + 1.5
        }
        return (a, b)
    }

    static func opacity(for id: Int, highlighted: Int?) -> Double {
        guard let highlighted else { return 1 }
        return highlighted == id ? 1 : 0.3
    }

    static func drawSpectrum(_ context: GraphicsContext, size: CGSize, signals: [MeasuredSignal], band: ClosedRange<Double>,
                             highlighted: Int?) {
        for signal in signals {
            let (a, b) = columns(signal, band: band, width: size.width)
            let color = SignalPalette.color(for: signal.id)
            let on = highlighted == signal.id
            let fade = opacity(for: signal.id, highlighted: highlighted)
            context.fill(Path(CGRect(x: a, y: 0, width: b - a, height: size.height)),
                         with: .color(color.opacity((on ? 0.28 : 0.12) * fade)))
            context.fill(Path(CGRect(x: a, y: 0, width: b - a, height: on ? 6 : 4)), with: .color(color.opacity(fade)))
            context.draw(Text("\(signal.id)").font(.caption2.bold()).foregroundColor(color.opacity(fade)),
                         at: CGPoint(x: (a + b) / 2, y: 8), anchor: .top)
        }
    }

    /// - Parameter time: the picture's times, seconds from the box's start;
    ///   the latest is at the top.
    static func drawWaterfall(_ context: GraphicsContext, size: CGSize, signals: [MeasuredSignal], band: ClosedRange<Double>,
                              time: ClosedRange<Double>, highlighted: Int?) {
        let span = time.upperBound - time.lowerBound
        guard span > 0 else { return }
        func y(_ t: Double) -> CGFloat { CGFloat((time.upperBound - t) / span) * size.height }
        for signal in signals {
            let (a, b) = columns(signal, band: band, width: size.width)
            let color = SignalPalette.color(for: signal.id)
            let on = highlighted == signal.id
            let fade = opacity(for: signal.id, highlighted: highlighted)
            let top = y(signal.time.upperBound), bottom = y(signal.time.lowerBound)
            let box = CGRect(x: a, y: top, width: b - a, height: max(bottom - top, 2))
            // Each pulse, when there are not so many they merge into a smear.
            if !signal.pulses.isEmpty && signal.pulses.count <= 400 {
                for pulse in signal.pulses {
                    let pt = y(pulse.upperBound), pb = y(pulse.lowerBound)
                    let rect = CGRect(x: a, y: pt, width: b - a, height: max(pb - pt, 2))
                    context.fill(Path(rect), with: .color(color.opacity((on ? 0.55 : 0.3) * fade)))
                }
                context.stroke(Path(box), with: .color(color.opacity(0.6 * fade)), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            } else {
                if on { context.fill(Path(box), with: .color(color.opacity(0.22))) }
                context.stroke(Path(box), with: .color(.black.opacity(0.6 * fade)), lineWidth: on ? 4 : 3)
                context.stroke(Path(box), with: .color(color.opacity(fade)), lineWidth: on ? 2.5 : 1.5)
            }
            context.draw(Text("\(signal.id)").font(.caption2.bold()).foregroundColor(color.opacity(fade)),
                         at: CGPoint(x: a + 2, y: max(top, 0) + 2), anchor: .topLeading)
        }
    }

    static func drawSlice(_ context: GraphicsContext, size: CGSize, slice: WaterfallSlice, rows: Int) {
        let color = Color.white
        if slice.isPoint {
            let p = CGPoint(x: slice.x0 * size.width, y: slice.y0 * size.height)
            var cross = Path()
            cross.move(to: CGPoint(x: 0, y: p.y))
            cross.addLine(to: CGPoint(x: size.width, y: p.y))
            cross.move(to: CGPoint(x: p.x, y: 0))
            cross.addLine(to: CGPoint(x: p.x, y: size.height))
            context.stroke(cross, with: .color(.black.opacity(0.6)), lineWidth: 3)
            context.stroke(cross, with: .color(color.opacity(0.9)), style: StrokeStyle(lineWidth: 1, dash: [5, 3]))
            return
        }
        let a = CGPoint(x: slice.x0 * size.width, y: slice.y0 * size.height)
        let b = CGPoint(x: slice.x1 * size.width, y: slice.y1 * size.height)
        var line = Path()
        line.move(to: a)
        line.addLine(to: b)
        // The averaged width, drawn as a band around the line.
        if slice.width > 1, rows > 0 {
            let dx = b.x - a.x, dy = b.y - a.y
            let length = max((dx * dx + dy * dy).squareRoot(), 1)
            // Half the width in points, taking a cell as the picture's row height
            // or column width, whichever the line crosses.
            let cell = max(size.height / CGFloat(rows), 1)
            let half = CGFloat(slice.width) * cell / 2
            let nx = -dy / length * half, ny = dx / length * half
            var band = Path()
            band.move(to: CGPoint(x: a.x + nx, y: a.y + ny))
            band.addLine(to: CGPoint(x: b.x + nx, y: b.y + ny))
            band.addLine(to: CGPoint(x: b.x - nx, y: b.y - ny))
            band.addLine(to: CGPoint(x: a.x - nx, y: a.y - ny))
            band.closeSubpath()
            context.fill(band, with: .color(color.opacity(0.12)))
            context.stroke(band, with: .color(color.opacity(0.5)), lineWidth: 0.7)
        }
        context.stroke(line, with: .color(.black.opacity(0.6)), lineWidth: 3)
        context.stroke(line, with: .color(color), lineWidth: 1.2)
        for point in [a, b] {
            context.fill(Path(ellipseIn: CGRect(x: point.x - 3, y: point.y - 3, width: 6, height: 6)), with: .color(color))
        }
    }
}

// MARK: Signal list

/// The measured signals in their own scrolling pane, one line each,
/// strongest first. A line opens to its measurements and likely matches,
/// and picks the signal on the plots; pointing at it highlights it there.
struct MeasurementPane: View {
    @Bindable var inspector: InspectorController

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Text("Signals").font(.headline)
                if inspector.isMeasuring {
                    ProgressView().controlSize(.small)
                    Text(inspector.hasMeasured ? "Measuring again…" : "Measuring…").font(.caption).foregroundStyle(.secondary)
                } else {
                    Text(countText).font(.caption).foregroundStyle(.secondary)
                }
                if inspector.listOrder != nil {
                    Button("Strongest First") { inspector.listOrder = nil }
                        .buttonStyle(.borderless)
                        .controlSize(.small)
                }
                Spacer()
                sensitivity
                Button(inspector.openItems.isEmpty ? "Open All" : "Close All") {
                    if inspector.openItems.isEmpty { inspector.openAll() } else { inspector.closeAll() }
                }
                .controlSize(.small)
                .disabled(inspector.signalList.isEmpty)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    // The headings scroll with the list as a pinned header,
                    // so a scroll bar shifts both alike.
                    LazyVStack(alignment: .leading, spacing: 0, pinnedViews: .sectionHeaders) {
                        Section {
                            ForEach(inspector.sortedSignals) { item in
                                itemView(item).id(item.id)
                            }
                            if inspector.signalList.isEmpty { emptyText }
                        } header: {
                            headings
                        }
                    }
                    .opacity(inspector.isMeasuring && !inspector.signalList.isEmpty ? 0.5 : 1)
                }
                .onChange(of: inspector.selectedSignalID) { _, selected in
                    // A signal picked on the plots may be out of view.
                    guard let selected, let item = inspector.signalList.first(where: { $0.signalID == selected }) else { return }
                    withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(item.id) }
                }
            }
        }
    }

    private var emptyText: some View {
        Text(inspector.isMeasuring ? "Finding and measuring the signals in this box…"
             : "Nothing stood out from the noise. More sensitivity may find weaker pulses.")
            .font(.callout)
            .foregroundStyle(.secondary)
            .padding(.vertical, 8)
    }

    private var headings: some View {
        VStack(spacing: 4) {
            HStack(spacing: Self.spacing) {
                heading(.signal, alignment: .leading).padding(.leading, 34).frame(maxWidth: .infinity, alignment: .leading)
                heading(.frequency, alignment: .trailing).frame(width: Self.frequencyWidth, alignment: .trailing)
                heading(.width, alignment: .trailing).frame(width: Self.numberWidth, alignment: .trailing)
                heading(.power, alignment: .trailing).frame(width: Self.numberWidth, alignment: .trailing)
                heading(.snr, alignment: .trailing).frame(width: Self.snrWidth, alignment: .trailing)
            }
            .padding(.horizontal, 4)
            Divider()
        }
        .padding(.top, 2)
        .background(.background)
    }

    private func heading(_ column: SignalListColumn, alignment: HorizontalAlignment) -> some View {
        let order = inspector.listOrder?.column == column ? inspector.listOrder : nil
        return Button {
            inspector.listOrder = .clicking(column, from: inspector.listOrder)
        } label: {
            // The arrow goes on the inner side, so the text stays over the
            // edge that its column is aligned to.
            HStack(spacing: 3) {
                if alignment == .trailing, let order { arrow(order) }
                Text(column.title).lineLimit(1)
                if alignment == .leading, let order { arrow(order) }
            }
            .font(.caption.weight(order == nil ? .regular : .semibold))
            .foregroundStyle(order == nil ? .secondary : .primary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Sorts by \(column.title.lowercased()). Click again to turn the order round.")
        .accessibilityValue(order.map { $0.ascending ? "sorted, low to high" : "sorted, high to low" } ?? "")
    }

    private func arrow(_ order: SignalListOrder) -> some View {
        Image(systemName: order.ascending ? "chevron.up" : "chevron.down").font(.system(size: 8, weight: .bold))
    }

    private static let spacing: CGFloat = 12
    private static let frequencyWidth: CGFloat = 125
    private static let numberWidth: CGFloat = 90
    private static let snrWidth: CGFloat = 60
    private static let nameWidth: CGFloat = 170
    private static let valueWidth: CGFloat = 130
    private static let uncertaintyWidth: CGFloat = 110

    private var countText: String {
        let signals = inspector.signalList.filter { $0.signalID != nil }.count
        return signals == 0 ? "" : counted(signals, "signal") + (inspector.listOrder == nil ? ", strongest first" : "")
    }

    private var sensitivity: some View {
        HStack(spacing: 6) {
            Text("Sensitivity")
            Slider(value: Binding(get: { PulseSensitivity.slider(thresholdDB: inspector.pulseThresholdDB) },
                                  set: { inspector.pulseThresholdDB = PulseSensitivity.thresholdDB(slider: $0) }))
                .labelsHidden()
                .frame(width: 120)
                .accessibilityLabel("Sensitivity")
                .accessibilityValue(String(format: "pulses %.0f dB above the noise", inspector.pulseThresholdDB))
            Text(String(format: "%.0f dB", inspector.pulseThresholdDB)).monospacedDigit().foregroundStyle(.secondary)
                .frame(width: 38, alignment: .trailing)
            Button("Reset") { inspector.pulseThresholdDB = PulseSensitivity.standardDB }
                .buttonStyle(.borderless)
                .disabled(inspector.pulseThresholdDB == PulseSensitivity.standardDB)
        }
        .font(.caption)
        .controlSize(.small)
        .help("How far a pulse must rise above the noise to be listed. Right: weaker pulses, and more false ones. Steady signals are found either way.")
    }

    @ViewBuilder
    private func itemView(_ item: SignalListItem) -> some View {
        let open = inspector.openItems.contains(item.id)
        let selected = item.signalID != nil && item.signalID == inspector.selectedSignalID
        let hovered = item.signalID != nil && item.signalID == inspector.hoveredSignalID
        let tint = item.signalID.map { SignalPalette.color(for: $0) } ?? Color.gray
        VStack(alignment: .leading, spacing: 4) {
            Button { inspector.toggle(item) } label: { line(item, open: open) }
                .buttonStyle(.plain)
                .accessibilityHint(open ? "Closes the details" : "Opens the details")
            if open { details(item).padding(.leading, 34).padding(.bottom, 4) }
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 4)
        .background(RoundedRectangle(cornerRadius: 5).fill(tint.opacity(selected ? 0.18 : hovered ? 0.1 : 0)))
        .onHover { inside in
            guard let id = item.signalID else { return }
            if inside {
                inspector.hoveredSignalID = id
            } else if inspector.hoveredSignalID == id {
                inspector.hoveredSignalID = nil
            }
        }
    }

    private func line(_ item: SignalListItem, open: Bool) -> some View {
        HStack(spacing: Self.spacing) {
            HStack(spacing: 6) {
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(open ? 90 : 0))
                    .frame(width: 12)
                if let id = item.signalID { SignalSwatch(id: id) } else { Color.clear.frame(width: 10, height: 10) }
                Text(item.label).fontWeight(.semibold).lineLimit(1)
                if let matches = item.signalID.flatMap({ inspector.matches[$0] }) {
                    Text(matches.headline).lineLimit(1).truncationMode(.tail)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(item.frequency).frame(width: Self.frequencyWidth, alignment: .trailing)
            Text(item.width).frame(width: Self.numberWidth, alignment: .trailing).help(item.widthNote ?? "")
            Text(item.power).frame(width: Self.numberWidth, alignment: .trailing)
            Text(item.snr).frame(width: Self.snrWidth, alignment: .trailing)
        }
        .font(.callout)
        .monospacedDigit()
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func details(_ item: SignalListItem) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(item.rows) { row in
                HStack(alignment: .firstTextBaseline, spacing: Self.spacing) {
                    Text(row.name).frame(width: Self.nameWidth, alignment: .leading)
                    Text(row.value).monospacedDigit().frame(width: Self.valueWidth, alignment: .leading)
                    Text(row.uncertainty.isEmpty ? "" : "± " + row.uncertainty).monospacedDigit()
                        .frame(width: Self.uncertaintyWidth, alignment: .leading)
                        .help("One standard deviation")
                    Text(row.note).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .font(.caption)
            }
            if let id = item.signalID, let matches = inspector.matches[id] {
                SignalMatchesView(matches: matches, signalID: id, inspector: inspector)
                    .padding(.top, 4)
                OTHRRankingView(report: matches.identification.report)
            }
        }
    }
}

// MARK: Slice

/// The profiles of the waterfall slice: two straight cuts for a point,
/// the levels along the line for a drag.
struct SlicePanel: View {
    @Bindable var inspector: InspectorController
    let slice: WaterfallSlice

    var body: some View {
        let (lines, band, time, slice) = inspector.picture(for: self.slice)
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Slice").font(.headline)
                Text(readout(slice, band: band, time: time, lines: lines)).font(.caption).monospacedDigit()
                    .foregroundStyle(.secondary)
                Spacer()
                if !slice.isPoint {
                    Stepper("Width \(counted(slice.width, "cell"))", value: widthBinding, in: 1 ... 63, step: 2)
                        .controlSize(.small)
                        .help("Averages this many cells across the line, for a steadier profile of a noisy or swept signal.")
                }
                Button("Clear Slice") { inspector.slice = nil }
                    .controlSize(.small)
            }
            if slice.isPoint {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Across the band at " + timeText(slice.y0, time)).font(.caption)
                        SliceProfilePlot(values: InspectorMath.across(lines, y: slice.y0),
                                         leading: FrequencyFormatting.string(hertz: band.lowerBound, decimals: 4),
                                         trailing: FrequencyFormatting.string(hertz: band.upperBound, decimals: 4),
                                         mark: slice.x0)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Over time at " + frequencyText(slice.x0, band: band)).font(.caption)
                        SliceProfilePlot(values: InspectorMath.down(lines, x: slice.x0),
                                         leading: timeText(1, time), trailing: timeText(0, time),
                                         mark: 1 - slice.y0)
                    }
                }
                .frame(height: 120)
            } else {
                SliceProfilePlot(values: InspectorMath.along(lines, slice: slice, width: slice.width),
                                 leading: "start", trailing: "end", mark: nil)
                    .frame(height: 120)
            }
        }
    }

    private var widthBinding: Binding<Int> {
        let inspector = inspector
        return Binding(
            get: { inspector.slice?.width ?? 1 },
            set: { width in inspector.slice?.width = max(1, width) }
        )
    }

    private func frequencyText(_ x: Double, band: ClosedRange<Double>) -> String {
        FrequencyFormatting.string(hertz: band.lowerBound + x * (band.upperBound - band.lowerBound), decimals: 4)
    }

    private func timeText(_ y: Double, _ time: ClosedRange<Double>) -> String {
        // Finer when the picture spans less.
        let span = time.upperBound - time.lowerBound
        return String(format: span < 0.1 ? "%.6f s" : "%.3f s", time.upperBound - y * span)
    }

    private func readout(_ slice: WaterfallSlice, band: ClosedRange<Double>, time: ClosedRange<Double>, lines: [[Float]]) -> String {
        if slice.isPoint {
            let row = InspectorMath.across(lines, y: slice.y0)
            var text = frequencyText(slice.x0, band: band) + " at " + timeText(slice.y0, time)
            if !row.isEmpty {
                let column = min(max(Int(slice.x0 * Double(row.count)), 0), row.count - 1)
                text += String(format: ": %.1f dBFS", row[column])
            }
            return text
        }
        let f0 = band.lowerBound + slice.x0 * (band.upperBound - band.lowerBound)
        let f1 = band.lowerBound + slice.x1 * (band.upperBound - band.lowerBound)
        let span = time.upperBound - time.lowerBound
        let t0 = time.upperBound - slice.y0 * span, t1 = time.upperBound - slice.y1 * span
        let from = frequencyText(slice.x0, band: band), fromTime = timeText(slice.y0, time)
        let to = frequencyText(slice.x1, band: band), toTime = timeText(slice.y1, time)
        var text = "\(from) at \(fromTime) to \(to) at \(toTime)"
        if abs(t1 - t0) > 1e-9, abs(f1 - f0) > 0 {
            text += " · " + RegionMeasurement.format((f1 - f0) / (t1 - t0), .hertzPerSecond)
        }
        let values = InspectorMath.along(lines, slice: slice, width: slice.width).filter { $0 > -299 }
        if let peak = values.max(), !values.isEmpty {
            var sum = 0.0
            for value in values { sum += pow(10, Double(value) / 10) }
            let mean = 10 * log10(sum / Double(values.count))
            text += String(format: " · peak %.1f, mean %.1f dBFS", peak, mean)
        }
        return text
    }
}

/// One slice profile: a line on black with its range and end labels.
struct SliceProfilePlot: View {
    let values: [Float]
    let leading: String
    let trailing: String
    /// Fraction along the plot to mark (the slice point), if any.
    let mark: Double?

    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black))
            let finite = values.filter { $0 > -299 && $0.isFinite }
            guard values.count > 1, let low = finite.min(), let high = finite.max() else { return }
            let range = max(high - low, 1)
            var path = Path()
            var started = false
            for (i, value) in values.enumerated() where value > -299 {
                let x = CGFloat(i) / CGFloat(values.count - 1) * size.width
                let y = size.height - CGFloat((value - low) / range) * (size.height - 16) - 4
                if started { path.addLine(to: CGPoint(x: x, y: y)) } else { path.move(to: CGPoint(x: x, y: y)); started = true }
            }
            context.stroke(path, with: .color(.white), lineWidth: 1)
            if let mark {
                var line = Path()
                let x = CGFloat(mark) * size.width
                line.move(to: CGPoint(x: x, y: 0))
                line.addLine(to: CGPoint(x: x, y: size.height))
                context.stroke(line, with: .color(.yellow.opacity(0.7)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            }
            let label = String(format: "%.0f to %.0f dBFS", low, high)
            context.draw(Text(label).font(.caption2).foregroundColor(.white.opacity(0.7)), at: CGPoint(x: 4, y: 2), anchor: .topLeading)
            context.draw(Text(leading).font(.caption2).foregroundColor(.white.opacity(0.7)), at: CGPoint(x: 4, y: size.height - 2),
                         anchor: .bottomLeading)
            context.draw(Text(trailing).font(.caption2).foregroundColor(.white.opacity(0.7)),
                         at: CGPoint(x: size.width - 4, y: size.height - 2), anchor: .bottomTrailing)
        }
    }
}

/// Whether Option is held (snaps a slice flat or upright).
@MainActor
func optionIsDown() -> Bool {
    #if os(macOS)
    return NSEvent.modifierFlags.contains(.option)
    #else
    return false
    #endif
}

/// Whether Shift is held (draws a box).
@MainActor
func shiftIsDown() -> Bool {
    #if os(macOS)
    return NSEvent.modifierFlags.contains(.shift)
    #else
    return false
    #endif
}
#endif

// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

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

    /// - Parameter duration: seconds the picture spans, top (end) to bottom (start).
    static func drawWaterfall(_ context: GraphicsContext, size: CGSize, signals: [MeasuredSignal], band: ClosedRange<Double>,
                              duration: Double, highlighted: Int?) {
        guard duration > 0 else { return }
        func y(_ t: Double) -> CGFloat { CGFloat(1 - t / duration) * size.height }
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

// MARK: Measurement table

/// The measurements in their own scrolling pane, grouped by signal with a
/// colour swatch. Clicking a signal picks it (its rows move to the top and
/// the plots highlight it); pointing at it highlights it on the plots.
struct MeasurementPane: View {
    @Bindable var inspector: InspectorController

    private struct Group: Identifiable {
        var id: String
        var signalID: Int?
        var label: String
        var rows: [MeasurementRow]
    }

    private var groups: [Group] {
        var groups: [Group] = []
        for row in inspector.orderedMeasurements {
            if let last = groups.last, last.label == row.signal {
                groups[groups.count - 1].rows.append(row)
            } else {
                groups.append(Group(id: row.signal, signalID: row.signalID, label: row.signal, rows: [row]))
            }
        }
        return groups
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Measurements").font(.headline)
                Text(countText).font(.caption).foregroundStyle(.secondary)
                Spacer()
                if inspector.selectedSignalID != nil {
                    Button("Show All in Order") { inspector.selectedSignalID = nil }
                        .controlSize(.small)
                }
            }
            HStack(spacing: 12) {
                Text("Parameter").frame(width: Self.nameWidth, alignment: .leading)
                Text("Value").frame(width: Self.valueWidth, alignment: .leading)
                Text("± (1 σ)").frame(width: Self.uncertaintyWidth, alignment: .leading)
                Text("Note")
                Spacer(minLength: 0)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.leading, 22)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        Color.clear.frame(height: 0).id(Self.topID)
                        ForEach(groups) { group in
                            groupView(group)
                        }
                    }
                }
                .onChange(of: inspector.selectedSignalID) { _, _ in
                    withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(Self.topID, anchor: .top) }
                }
            }
        }
    }

    private static let topID = "measurements-top"
    private static let nameWidth: CGFloat = 170
    private static let valueWidth: CGFloat = 130
    private static let uncertaintyWidth: CGFloat = 110

    private var countText: String {
        let signals = Set(inspector.measurements.compactMap(\.signalID)).count
        return signals == 0 ? "" : counted(signals, "signal") + "; click one to pick it"
    }

    @ViewBuilder
    private func groupView(_ group: Group) -> some View {
        let selected = group.signalID != nil && group.signalID == inspector.selectedSignalID
        let hovered = group.signalID != nil && group.signalID == inspector.hoveredSignalID
        let tint = group.signalID.map { SignalPalette.color(for: $0) } ?? Color.gray
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                if let id = group.signalID { SignalSwatch(id: id) } else { Color.clear.frame(width: 10, height: 10) }
                Text(group.label).font(.callout.weight(.semibold))
                if let matches = group.signalID.flatMap({ inspector.matches[$0] }) {
                    Text(matches.headline).font(.callout).lineLimit(1).truncationMode(.tail)
                }
                if selected { Text("picked").font(.caption2).foregroundStyle(.secondary) }
                Spacer(minLength: 0)
            }
            ForEach(group.rows) { row in
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(row.name).frame(width: Self.nameWidth, alignment: .leading)
                    Text(row.value).monospacedDigit().frame(width: Self.valueWidth, alignment: .leading)
                    Text(row.uncertainty).monospacedDigit().frame(width: Self.uncertaintyWidth, alignment: .leading)
                    Text(row.note).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .font(.caption)
                .padding(.leading, 18)
            }
            if let id = group.signalID, let matches = inspector.matches[id] {
                SignalMatchesView(matches: matches, signalID: id, inspector: inspector)
                    .padding(.leading, 18)
                    .padding(.top, 4)
            }
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 4)
        .background(RoundedRectangle(cornerRadius: 5).fill(tint.opacity(selected ? 0.18 : hovered ? 0.1 : 0)))
        .contentShape(Rectangle())
        .onTapGesture {
            guard let id = group.signalID else { return }
            inspector.selectedSignalID = inspector.selectedSignalID == id ? nil : id
        }
        .onHover { inside in
            guard let id = group.signalID else { return }
            if inside {
                inspector.hoveredSignalID = id
            } else if inspector.hoveredSignalID == id {
                inspector.hoveredSignalID = nil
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
        let lines = inspector.lines
        let band = inspector.shownBand
        let duration = inspector.extract?.duration ?? 0
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Slice").font(.headline)
                Text(readout(band: band, duration: duration, lines: lines)).font(.caption).monospacedDigit()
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
                        Text("Across the band at " + timeText(slice.y0, duration: duration)).font(.caption)
                        SliceProfilePlot(values: InspectorMath.across(lines, y: slice.y0),
                                         leading: FrequencyFormatting.string(hertz: band.lowerBound, decimals: 4),
                                         trailing: FrequencyFormatting.string(hertz: band.upperBound, decimals: 4),
                                         mark: slice.x0)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Over time at " + frequencyText(slice.x0, band: band)).font(.caption)
                        SliceProfilePlot(values: InspectorMath.down(lines, x: slice.x0),
                                         leading: "0 s", trailing: HistoryFormat.seconds(duration),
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

    private func timeText(_ y: Double, duration: Double) -> String {
        String(format: "%.3f s", (1 - y) * duration)
    }

    private func readout(band: ClosedRange<Double>, duration: Double, lines: [[Float]]) -> String {
        if slice.isPoint {
            let row = InspectorMath.across(lines, y: slice.y0)
            var text = frequencyText(slice.x0, band: band) + " at " + timeText(slice.y0, duration: duration)
            if !row.isEmpty {
                let column = min(max(Int(slice.x0 * Double(row.count)), 0), row.count - 1)
                text += String(format: ": %.1f dBFS", row[column])
            }
            return text
        }
        let f0 = band.lowerBound + slice.x0 * (band.upperBound - band.lowerBound)
        let f1 = band.lowerBound + slice.x1 * (band.upperBound - band.lowerBound)
        let t0 = (1 - slice.y0) * duration, t1 = (1 - slice.y1) * duration
        let from = frequencyText(slice.x0, band: band), fromTime = timeText(slice.y0, duration: duration)
        let to = frequencyText(slice.x1, band: band), toTime = timeText(slice.y1, duration: duration)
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

/// Whether Shift is held (snaps a slice flat or upright).
@MainActor
func shiftIsDown() -> Bool {
    #if os(macOS)
    return NSEvent.modifierFlags.contains(.shift)
    #else
    return false
    #endif
}
#endif

// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

enum NotchFormat {
    /// "120 Hz" or "2.5 kHz".
    static func width(_ hertz: Double) -> String {
        hertz < 1_000 ? String(format: "%.0f Hz", hertz) : String(format: "%.1f kHz", hertz / 1_000)
    }

    static func frequency(_ hertz: Double) -> String { String(format: "%.6f MHz", hertz / 1e6) }

    static func hidden(_ count: Int) -> String { count == 1 ? "1 notch hidden" : "\(count) notches hidden" }

    static func receiverLines(_ count: Int) -> String {
        switch count {
        case 0: return "None saved for this receiver at this tuning"
        case 1: return "1 saved for this receiver at this tuning"
        default: return "\(count) saved for this receiver at this tuning"
        }
    }
}

#if canImport(SwiftUI) && canImport(MetalKit)
import SIGINTAudio
import SwiftUI

/// One notch on a display, between two places across it, in points.
struct NotchDrawing {
    enum Part { case edge, middle }

    static let color = Color(red: 1, green: 0.36, blue: 0.54)

    let low: CGFloat
    let high: CGFloat
    let isHidden: Bool

    /// What a drag that starts `distance` points from the middle takes hold
    /// of: a narrow notch can still be moved by its middle.
    static func part(distance: CGFloat, half: CGFloat) -> Part? {
        if distance <= max(half - 5, 2.5) { return .middle }
        return distance <= half + 6 ? .edge : nil
    }

    private var middle: CGFloat { (low + high) / 2 }

    /// The notched stretch, tinted; or covered by a gray gap, so that what
    /// is missing is never taken for quiet spectrum.
    func draw(_ context: GraphicsContext, from top: CGFloat, to bottom: CGFloat) {
        guard bottom > top else { return }
        let width = max(high - low, isHidden ? 5 : 2)
        let box = CGRect(x: middle - width / 2, y: top, width: width, height: bottom - top)
        guard isHidden else {
            context.fill(Path(box), with: .color(Self.color.opacity(0.25)))
            return
        }
        context.fill(Path(box), with: .color(Color(white: 0.3)))
        var inside = context
        inside.clip(to: Path(box))
        var lines = Path()
        var y = box.minY - width
        while y < box.maxY {
            lines.move(to: CGPoint(x: box.minX, y: y + width))
            lines.addLine(to: CGPoint(x: box.maxX, y: y))
            y += 8
        }
        inside.stroke(lines, with: .color(Color(white: 0.55)), lineWidth: 1)
    }

    func drawEdges(_ context: GraphicsContext, height: CGFloat) {
        for x in [low, high] {
            var line = Path()
            line.move(to: CGPoint(x: x, y: 0))
            line.addLine(to: CGPoint(x: x, y: height))
            context.stroke(line, with: .color(Self.color.opacity(0.9)), lineWidth: 1)
        }
    }

    /// A small triangle at the top, seen even where the notch is narrower
    /// than a dot.
    func drawMark(_ context: GraphicsContext) {
        var mark = Path()
        mark.move(to: CGPoint(x: middle - 5, y: 0))
        mark.addLine(to: CGPoint(x: middle + 5, y: 0))
        mark.addLine(to: CGPoint(x: middle, y: 9))
        mark.closeSubpath()
        context.fill(mark, with: .color(Self.color))
    }
}

/// The notch commands of a display's context menu. What they act on is found
/// once, at the right-click, so that the menu doesn't change while it is open.
struct NotchMenuItems: View {
    let controller: StationController
    let target: NotchController.Target
    let fromZoom: Bool

    var body: some View {
        let notches = controller.notches
        switch target {
        case .existing(let notch):
            let title: String = notch.isOn ? "Turn Notch Off" : "Turn Notch On"
            Button(title) { notches.setOn(notch.id, !notch.isOn) }
            Button("Remove Notch") { notches.remove(notch.id) }
        case .spike(let peak):
            Button("Notch This Spike") { notches.add(at: peak, width: notches.startingWidth(fromZoom: fromZoom)) }
        case .place(let here):
            Button("Notch Here") { notches.add(at: here, width: notches.startingWidth(fromZoom: fromZoom)) }
        }
    }
}

/// Says that the display covers part of the signal.
struct HiddenNotchesChip: View {
    let controller: StationController

    var body: some View {
        let count = controller.notches.hiddenBands.count
        if count > 0 {
            HStack(spacing: 6) {
                Text(NotchFormat.hidden(count))
                Button("Show") { controller.audio.placedNotches.hidden = false }
                    .buttonStyle(.borderless)
            }
            .font(.caption)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Color.yellow.opacity(0.35), in: Capsule())
            .background(.regularMaterial, in: Capsule())
            .help("The gray gaps cover what your notches take out. Recordings and measurements still have the full signal.")
        }
    }
}

/// My Notches in the Listen section: the list, and how the notches are used.
struct MyNotchesRows: View {
    @Bindable var controller: StationController
    @State private var nothingFound = false

    private static let help: String = """
        My Notches
        Takes out what lies inside each notch, before the sound is made. Right-click a spike in Listen Zoom or on the main display \
        and choose Notch This Spike. A notch stays on its radio frequency when you retune, and is kept for this receiver. \
        It also removes any real signal inside its width.
        """

    var body: some View {
        Toggle("My Notches", isOn: $controller.audio.placedNotches.isOn).help(Self.help)
        if controller.audio.placedNotches.isOn {
            VStack(alignment: .leading, spacing: 6) {
                list
                addRow
                receiverLines
                uses
            }
            .padding(.leading, 20)
        }
    }

    @ViewBuilder private var list: some View {
        let notches = controller.notches.notches
        if notches.isEmpty {
            note("None yet. Right-click a spike and choose Notch This Spike.")
        }
        ForEach(notches) { (notch: PlacedNotch) in
            NotchRow(controller: controller, notch: notch)
        }
    }

    private var addRow: some View {
        VStack(alignment: .leading, spacing: 2) {
            Button("Notch Strongest in Filter") { nothingFound = !controller.notches.addStrongestInFilter() }
                .controlSize(.small)
                .help("Puts a notch on the strongest spike that the Listen filter lets through and that has none yet.")
            if nothingFound { note("No spike stands out in the filter.") }
        }
        .onChange(of: controller.audio.demod) { nothingFound = false }
    }

    private var receiverLines: some View {
        VStack(alignment: .leading, spacing: 2) {
            Toggle("Receiver's own lines", isOn: $controller.audio.placedNotches.receiverLines)
                .help("Puts a 200 Hz notch on each line saved as made by this receiver: with Check Signal, the birdie hunt or the site noise survey.")
            note(NotchFormat.receiverLines(controller.notches.receiverBands.count))
        }
    }

    private var uses: some View {
        VStack(alignment: .leading, spacing: 2) {
            Toggle("Use for live decoders too", isOn: $controller.audio.placedNotches.decoders)
                .help("Live decoders also get the signal without the notched parts. Decoding a box or a recording file always uses the full signal.")
            Toggle("Hide on the display", isOn: $controller.audio.placedNotches.hidden)
                .help("Covers the notched parts of the spectrum and waterfall with a gray gap. Recordings and measurements still have the full signal.")
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct NotchRow: View {
    let controller: StationController
    let notch: PlacedNotch

    private var isOn: Binding<Bool> {
        Binding(get: { notch.isOn }, set: { (on: Bool) in controller.notches.setOn(notch.id, on) })
    }

    private var width: Binding<Double> {
        Binding(get: { notch.width }, set: { (new: Double) in
            controller.notches.selected = notch.id
            controller.notches.setWidth(notch.id, new)
        })
    }

    private var effect: String {
        if !notch.isOn { return "Off" }
        return controller.notches.isHeard(notch) ? "Taken out of what you hear" : "Outside your filter: you would not hear it anyway"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Toggle(NotchFormat.frequency(notch.frequency), isOn: isOn)
                    .monospacedDigit()
                Spacer(minLength: 4)
                Button("Remove") { controller.notches.remove(notch.id) }
                    .controlSize(.small)
            }
            HStack(spacing: 6) {
                Text("Width")
                TextField("Width", value: width, format: .number.precision(.fractionLength(0)))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    .frame(width: 70)
                    .help("10 to 20,000 Hz. You can also drag the notch's edges in Listen Zoom.")
                Text("Hz")
            }
            Text(effect)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(6)
        .background(Color.secondary.opacity(controller.notches.selected == notch.id ? 0.22 : 0.1), in: RoundedRectangle(cornerRadius: 6))
    }
}
#endif

// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore
import SIGINTMeasure

// MARK: Words

/// What the pointer's tags say on an inspector's waterfall.
enum PointerText {
    /// A time for a picture that spans `span` seconds: finer when it spans
    /// less.
    static func time(_ seconds: Double, span: Double) -> String { String(format: "%.\(decimals(span))f s", seconds) }

    /// The same as a time of day, for a box that began at `start`. `clock`
    /// writes whole seconds.
    static func time(_ seconds: Double, span: Double, start: Double, clock: (Double) -> String) -> String {
        let decimals = decimals(span)
        // Rounded first, so 59.9996 s does not read 59 with a fraction of 1.000.
        let units = pow(10, Double(decimals)), all = ((start + seconds) * units).rounded()
        let whole = (all / units).rounded(.down)
        return clock(whole) + String(format: ".%0\(decimals)d", Int(all - whole * units))
    }

    private static func decimals(_ span: Double) -> Int { span < 0.1 ? 6 : 3 }

    /// A frequency, or with `center` the distance from it.
    static func frequency(_ hertz: Double, width: Double, center: Double? = nil) -> String {
        guard let center else { return FrequencyFormatting.string(hertz: hertz, decimals: width < 50_000 ? 5 : 4) }
        return signed(hertz - center)
    }

    /// From one end of a line to the other: the change in frequency, the
    /// change in time and, where the line is neither flat nor upright, how
    /// fast the frequency changes. The slope is the same whichever end was
    /// drawn first.
    static func change(frequency: Double, time: Double) -> String {
        let (size, sign) = (abs(time), time < 0 ? "−" : "+")
        let seconds = size >= 1 ? String(format: "%.3f s", size) : size >= 1e-3 ? String(format: "%.1f ms", size * 1e3) : String(format: "%.1f µs", size * 1e6)
        var parts = ["Δf " + signed(frequency), "Δt " + sign + seconds]
        if let slope = slope(frequency: frequency, time: time) { parts.append("slope " + slope) }
        return parts.joined(separator: " · ")
    }

    static func slope(frequency: Double, time: Double) -> String? {
        guard abs(time) > 1e-9, abs(frequency) > 0 else { return nil }
        let rate = frequency / time
        return (rate < 0 ? "−" : "+") + RegionMeasurement.format(abs(rate), .hertzPerSecond)
    }

    /// Where a tag of `size` goes beside a point: on the side away from
    /// `other`, the line's far end, so it doesn't cover the line; on another
    /// side where that one has no room; and inside `bounds` in any case.
    static func tagPlace(beside point: CGPoint, size: CGSize, awayFrom other: CGPoint?, bounds: CGRect, avoiding taken: [CGRect]) -> CGRect {
        let gap: CGFloat = 10
        let right = point.x + gap, left = point.x - gap - size.width, below = point.y + gap, above = point.y - gap - size.height
        let toRight = other.map { point.x >= $0.x } ?? true, toBottom = other.map { point.y >= $0.y } ?? true
        let (x, otherX) = toRight ? (right, left) : (left, right)
        let (y, otherY) = toBottom ? (below, above) : (above, below)
        let places = [CGPoint(x: x, y: y), CGPoint(x: otherX, y: y), CGPoint(x: x, y: otherY), CGPoint(x: otherX, y: otherY)]
            .map { CGRect(origin: $0, size: size) }
        if let free = AnnotationLayout.firstFree(places, in: bounds, avoiding: taken) { return free }
        return CGRect(x: max(min(x, bounds.maxX - size.width), bounds.minX), y: max(min(y, bounds.maxY - size.height), bounds.minY),
                      width: size.width, height: size.height)
    }

    private static func signed(_ hertz: Double) -> String {
        (hertz < 0 ? "−" : "+") + FrequencyFormatting.string(hertz: abs(hertz), decimals: abs(hertz) < 1_000 ? 1 : 3)
    }
}

#if canImport(Observation)
import Observation

extension InspectorController {
    /// The time and frequency at a place on the whole box, as the scales
    /// beside the waterfall count them. `clock` writes a time of day.
    func placeText(x: Double, y: Double, clock: (Double) -> String) -> String {
        let (frequency, time) = place(x: x, y: y)
        let span = pictureTime.upperBound - pictureTime.lowerBound, width = pictureBand.upperBound - pictureBand.lowerBound
        let when = look.scales == .actual ? PointerText.time(time, span: span, start: extract?.startTime ?? 0, clock: clock)
            : PointerText.time(time, span: span)
        return when + "  " + PointerText.frequency(frequency, width: width, center: scaleCenter?.frequency)
    }

    /// The level of the cell there, or nil where the picture has none yet.
    func levelText(x: Double, y: Double) -> String? {
        let (lines, _, _, point) = picture(for: WaterfallSlice(x: x, y: y))
        let row = InspectorMath.across(lines, y: point.y0)
        guard !row.isEmpty else { return nil }
        let value = row[min(max(Int(point.x0 * Double(row.count)), 0), row.count - 1)]
        return value > -299 ? String(format: "%.1f dBFS", value) : nil
    }

    /// Between the ends of a line: "Δf +12.300 kHz · Δt +150.0 ms · slope +82.000 kHz/s".
    func changeText(_ line: WaterfallSlice) -> String {
        let a = place(x: line.x0, y: line.y0), b = place(x: line.x1, y: line.y1)
        return PointerText.change(frequency: b.frequency - a.frequency, time: b.time - a.time)
    }

    /// Radio frequency, and seconds from the box's start.
    private func place(x: Double, y: Double) -> (frequency: Double, time: Double) {
        let band = shownBand
        return (band.lowerBound + x * (band.upperBound - band.lowerBound), (1 - y) * (extract?.duration ?? 0))
    }
}

/// Where the pointer is on an inspector's waterfall. Kept apart from the
/// picture, so moving the pointer redraws only its tags.
@MainActor
@Observable
final class InspectorPointer {
    /// In points from the picture's top left. Nil when it is elsewhere.
    var location: CGPoint?
    /// The slice line being drawn, as places on the whole box.
    var line: WaterfallSlice?
}
#endif

#if canImport(SwiftUI) && canImport(Observation)
import SwiftUI

/// The pointer's crosshair and tags, as on the main waterfall. While a
/// slice line is drawn its first point keeps a tag of its own, and the
/// pointer's adds the change since then.
struct InspectorPointerView: View {
    let inspector: InspectorController
    let pointer: InspectorPointer
    /// The picture's, in points.
    let size: CGSize

    var body: some View {
        // Read here, so the tags follow when any of it changes.
        let shown = content
        Canvas { context, size in
            guard let shown else { return }
            if shown.start == nil {
                var cross = Path()
                cross.move(to: CGPoint(x: shown.end.x, y: 0))
                cross.addLine(to: CGPoint(x: shown.end.x, y: size.height))
                cross.move(to: CGPoint(x: 0, y: shown.end.y))
                cross.addLine(to: CGPoint(x: size.width, y: shown.end.y))
                context.stroke(cross, with: .color(Color.white.opacity(0.35)), lineWidth: 1)
            }
            var taken: [CGRect] = []
            if let start = shown.start {
                taken.append(Self.tag(context, shown.startText, beside: start, awayFrom: shown.end, size: size, avoiding: []))
            }
            _ = Self.tag(context, shown.endText, beside: shown.end, awayFrom: shown.start, size: size, avoiding: taken)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private struct Shown {
        /// The line's first point, while one is drawn.
        var start: CGPoint?
        var startText = ""
        var end: CGPoint
        var endText: String
    }

    private var content: Shown? {
        guard let location = pointer.location, size.width > 0, size.height > 0, inspector.extract != nil else { return nil }
        let zoom = inspector.zoom
        if let line = pointer.line {
            let drawn = zoom.onPicture(line)
            return Shown(start: CGPoint(x: drawn.x0 * size.width, y: drawn.y0 * size.height),
                         startText: inspector.placeText(x: line.x0, y: line.y0, clock: HistoryFormat.clock),
                         end: CGPoint(x: drawn.x1 * size.width, y: drawn.y1 * size.height),
                         endText: inspector.placeText(x: line.x1, y: line.y1, clock: HistoryFormat.clock) + "\n" + inspector.changeText(line))
        }
        let x = Double(location.x / size.width), y = Double(location.y / size.height)
        guard (0 ... 1).contains(x), (0 ... 1).contains(y) else { return nil }
        let place = inspector.placeText(x: zoom.boxX(x), y: zoom.boxY(y), clock: HistoryFormat.clock)
        let level = inspector.levelText(x: zoom.boxX(x), y: zoom.boxY(y))
        return Shown(end: location, endText: level.map { place + "  " + $0 } ?? place)
    }

    /// Draws a tag in the main waterfall's style and returns its place.
    private static func tag(_ context: GraphicsContext, _ string: String, beside point: CGPoint, awayFrom other: CGPoint?, size: CGSize,
                            avoiding taken: [CGRect]) -> CGRect {
        let text = context.resolve(Text(string).font(.caption2.monospacedDigit()).foregroundColor(.white))
        let measured = text.measure(in: CGSize(width: 400, height: 60))
        let box = PointerText.tagPlace(beside: point, size: CGSize(width: measured.width + 6, height: measured.height + 2), awayFrom: other,
                                       bounds: CGRect(origin: .zero, size: size), avoiding: taken)
        context.fill(Path(roundedRect: box, cornerRadius: 3), with: .color(Color.black.opacity(0.65)))
        context.draw(text, in: box.insetBy(dx: 3, dy: 1))
        return box
    }
}
#endif

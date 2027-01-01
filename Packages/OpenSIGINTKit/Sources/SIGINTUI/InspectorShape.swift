// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTDisplay

/// The width against the height an inspector's waterfall is drawn with.
public enum PictureShape: String, CaseIterable, Identifiable, Sendable {
    /// As the box looks on the main waterfall, larger.
    case asOnWaterfall
    /// As wide as the window, whatever the box's shape.
    case fillWindow

    public var id: String { rawValue }

    public var name: String {
        switch self {
        case .asOnWaterfall: return "As on waterfall"
        case .fillWindow: return "Fill window"
        }
    }
}

/// The size of the inspector's waterfall, in points.
struct PictureSize: Equatable {
    var width: Double
    var height: Double
    /// How many times wider (or taller) than its own shape the picture is
    /// drawn, because the box is too narrow (or too short) to use otherwise.
    /// 1 is its own shape.
    var widened = 1.0
    var heightened = 1.0

    static let fillHeight = 260.0
    static let maximumHeight = 600.0
    /// Narrower or lower than this, a signal can hardly be seen or clicked.
    static let minimumWidth = 200.0
    static let minimumHeight = 80.0

    /// The largest picture with `aspect` (width over height) that fits.
    /// Nil fills the width.
    static func fitting(aspect: Double?, width available: Double) -> PictureSize {
        let available = max(available, minimumWidth)
        guard let aspect, aspect.isFinite, aspect > 0 else { return PictureSize(width: available, height: fillHeight) }
        var size = PictureSize(width: available, height: available / aspect)
        if size.height > maximumHeight { size = PictureSize(width: maximumHeight * aspect, height: maximumHeight) }
        if size.width < minimumWidth {
            size.widened = minimumWidth / size.width
            size.width = minimumWidth
        }
        if size.height < minimumHeight {
            size.heightened = minimumHeight / size.height
            size.height = minimumHeight
        }
        return size
    }

    /// Says how the picture differs from the box's shape, if it does enough
    /// to see.
    var note: String? {
        if widened >= 1.05 { return String(format: "This box is very narrow, so it is drawn %.1f times wider than its shape on the main waterfall.", widened) }
        if heightened >= 1.05 { return String(format: "This box is very short in time, so it is drawn %.1f times taller than its shape on the main waterfall.", heightened) }
        return nil
    }
}

/// The marks of the inspector's time scale.
struct InspectorTimeTick: Equatable {
    /// From the top of the picture (0, newest) to its foot (1).
    var place: Double
    var label: String
}

extension InspectorMath {
    /// Marks at round times for a box `duration` seconds long that began at
    /// `start`, at least `spacing` points apart on a picture `height` points
    /// tall. A second or more apart they are clock times; closer together,
    /// time since the box starts, which is easier to read than parts of a
    /// second on a clock. `clock` writes a time of day.
    static func timeTicks(start: Double, duration: Double, height: Double, spacing: Double = 44, clock: (Double) -> String) -> [InspectorTimeTick] {
        guard duration > 0, duration.isFinite, height > 0 else { return [] }
        let wanted = spacing * duration / height
        if wanted > 0.5 || duration >= 5 {
            let interval = TimeTicks.interval(pointsPerSecond: height / duration, minimumSpacing: spacing)
            var ticks: [InspectorTimeTick] = []
            var time = (start / interval).rounded(.up) * interval
            while time <= start + duration {
                ticks.append(InspectorTimeTick(place: 1 - (time - start) / duration, label: clock(time)))
                time += interval
            }
            return ticks
        }
        let power = pow(10, log10(wanted).rounded(.down))
        let interval = [1, 2, 5, 10].map { $0 * power }.first { $0 >= wanted * 0.999 } ?? 10 * power
        let (unit, factor) = duration >= 1 ? ("s", 1.0) : duration >= 1e-3 ? ("ms", 1e3) : ("µs", 1e6)
        let decimals = min(max(Int((-log10(interval * factor) - 1e-9).rounded(.up)), 0), 6)
        return (0 ... Int(duration / interval + 1e-6)).map { i in
            let time = Double(i) * interval
            return InspectorTimeTick(place: max(1 - time / duration, 0), label: String(format: "%.\(decimals)f ", time * factor) + unit)
        }
    }
}

#if canImport(Observation)
extension StationController {
    /// How a box looks on the main waterfall now: its width over its height,
    /// both on screen. Nil when that isn't known.
    func shapeOnWaterfall(_ region: WaterfallRegion) -> Double? {
        let size = mainDisplaySize
        let waterfall = size.height - barGeometry(height: size.height).waterfallTop
        let fractions = viewport.fraction(of: region.frequency.upperBound) - viewport.fraction(of: region.frequency.lowerBound)
        let width = fractions * size.width
        let height = Double(region.lines.count) * waterfall / Double(max(linesOnScreen, 1))
        guard width > 0, height > 0, width.isFinite else { return nil }
        return width / height
    }
}

extension InspectorController {
    /// The width over the height of the picture, nil to fill the window. A
    /// smaller part of the box keeps the box's scale: hertz to the point
    /// and seconds to the point.
    var pictureAspect: Double? {
        guard source == .region, look.shape == .asOnWaterfall, let secondsPerHertz, let extract, extract.duration > 0 else { return nil }
        return extract.bandwidth / extract.duration * secondsPerHertz
    }
}
#endif

#if canImport(SwiftUI) && canImport(CoreGraphics)
import SwiftUI

/// The time scale left of the inspector's waterfall, newest at the top.
struct InspectorTimeAxis: View {
    static let width: CGFloat = 60
    let start: Double
    let duration: Double

    var body: some View {
        Canvas { context, size in
            for tick in InspectorMath.timeTicks(start: start, duration: duration, height: size.height, clock: HistoryFormat.clock) {
                let y = min(max(CGFloat(tick.place) * size.height, 0.5), size.height - 0.5)
                var mark = Path()
                mark.move(to: CGPoint(x: size.width - 5, y: y))
                mark.addLine(to: CGPoint(x: size.width, y: y))
                context.stroke(mark, with: .color(.secondary), lineWidth: 1)
                context.draw(Text(tick.label).font(.caption2).monospacedDigit().foregroundColor(.secondary),
                             at: CGPoint(x: size.width - 8, y: min(max(y, 7), size.height - 7)), anchor: .trailing)
            }
        }
        .help("Time of day, or time since the box starts when the marks are less than a second apart.")
    }
}
#endif

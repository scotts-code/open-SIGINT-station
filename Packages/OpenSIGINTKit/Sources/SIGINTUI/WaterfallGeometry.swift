// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation

/// The label of a box while it is drawn: how much it covers.
struct BoxLabel: Equatable {
    /// The box, in the whole view's space.
    var box: CGRect
    var text: String

    /// Where a label of `size` goes: above the box, else below it, else
    /// inside it, clear of `obstacle`. Always in `area` (the waterfall).
    func place(size: CGSize, area: CGRect, avoiding obstacle: CGRect?) -> CGRect {
        let x = max(min(box.minX, area.maxX - size.width - 6), area.minX + 6)
        let ys = [box.minY - size.height - 5, box.maxY + 5, max(box.minY, area.minY) + 4]
        let places = ys.map { CGRect(x: x, y: $0, width: size.width, height: size.height) }
        let fitting = places.filter { $0.minY >= area.minY + 2 && $0.maxY <= area.maxY - 2 }
        return fitting.first { place in obstacle.map { !$0.intersects(place) } ?? true } ?? fitting.first ?? places[2]
    }
}

/// Where things are on the station's waterfall view: the spectrum on top
/// (`split` points tall), the waterfall below it, newest line at the top.
/// Gestures and drawing both go through these, so a box lands under the
/// pointer.
public enum WaterfallGeometry {
    /// A point in the whole view's space, relative to the top of the waterfall.
    public static func waterfallPoint(_ point: CGPoint, split: CGFloat) -> CGPoint {
        CGPoint(x: point.x, y: point.y - split)
    }

    /// Height in the waterfall as a fraction: 0 is its top (newest), 1 its bottom.
    public static func fraction(ofWaterfallY y: CGFloat, height: CGFloat) -> Double {
        Double(min(max(y / max(height, 1), 0), 1))
    }

    /// Whether a drag is large enough to be a box. A twitch while clicking is
    /// not, and would leave a box nobody asked for; a thin box is fine.
    public static func isBox(from start: CGPoint, to end: CGPoint) -> Bool {
        let width = abs(end.x - start.x), height = abs(end.y - start.y)
        return min(width, height) >= 3 && max(width, height) >= 10
    }

    /// The view's y of a waterfall fraction (inverse of the two above).
    public static func viewY(ofFraction fraction: Double, split: CGFloat, height: CGFloat) -> CGFloat {
        split + CGFloat(fraction) * height
    }
}

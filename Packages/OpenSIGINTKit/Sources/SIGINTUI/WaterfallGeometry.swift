// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation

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

    /// The view's y of a waterfall fraction (inverse of the two above).
    public static func viewY(ofFraction fraction: Double, split: CGFloat, height: CGFloat) -> CGFloat {
        split + CGFloat(fraction) * height
    }
}

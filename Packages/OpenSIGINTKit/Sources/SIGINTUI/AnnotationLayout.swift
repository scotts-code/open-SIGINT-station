// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Where a recording's annotation boxes lie on the waterfall: which one the
/// pointer is on, what to gray out around it, and where the labels go.
struct AnnotationLayout {
    struct Box: Equatable {
        /// Index into the shown annotations.
        var item: Int
        /// Where the box lies; its sides can run past the waterfall.
        var rect: CGRect
    }

    var boxes: [Box]
    /// The waterfall.
    var area: CGRect

    /// The box the pointer is on (within 3 points). Boxes overlap, and a
    /// wide one can enclose several others: the smallest wins.
    func box(at point: CGPoint) -> Box? {
        guard area.contains(point) else { return nil }
        return boxes.filter { $0.rect.insetBy(dx: -3, dy: -3).contains(point) }
            .min { Self.size($0) < Self.size($1) }
    }

    /// What to gray out so that `box` stands out: everything around it, and
    /// the smaller boxes of other signals that lie over it.
    func shade(around box: Box) -> [CGRect] {
        let lit = box.rect.intersection(area)
        guard !lit.isNull, !lit.isEmpty else { return [] }
        let sides = [
            CGRect(x: area.minX, y: area.minY, width: area.width, height: lit.minY - area.minY),
            CGRect(x: area.minX, y: lit.maxY, width: area.width, height: area.maxY - lit.maxY),
            CGRect(x: area.minX, y: lit.minY, width: lit.minX - area.minX, height: lit.height),
            CGRect(x: lit.maxX, y: lit.minY, width: area.maxX - lit.maxX, height: lit.height),
        ]
        let others = boxes.filter { $0 != box && Self.size($0) < Self.size(box) }.map { $0.rect.intersection(lit) }
        return (sides + others).filter { !$0.isNull && $0.width > 0 && $0.height > 0 }
    }

    /// Places a label of `size` at the top of a box, over its middle (where
    /// the signal is) as far as that is on screen, and lower down when other
    /// labels are in the way. Nil when there is no room.
    func labelPlace(for box: Box, size: CGSize, taken: [CGRect]) -> CGRect? {
        let seen = box.rect.intersection(area)
        guard !seen.isNull, seen.height >= size.height + 2, size.width <= area.width else { return nil }
        let x = min(max(box.rect.midX - size.width / 2, area.minX), area.maxX - size.width)
        for row in 0 ..< 5 {
            let y = seen.minY + 2 + CGFloat(row) * (size.height + 2)
            let place = CGRect(x: x, y: y, width: size.width, height: size.height)
            guard place.maxY <= seen.maxY else { return nil }
            if !taken.contains(where: { $0.intersects(place) }) { return place }
        }
        return nil
    }

    private static func size(_ box: Box) -> CGFloat { box.rect.width * box.rect.height }
}

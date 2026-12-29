// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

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

    /// Places the hover tag of `size` below and to the right of the pointer,
    /// or on its other side where it would run past the edge.
    func tagPlace(at point: CGPoint, size: CGSize) -> CGRect {
        let gap: CGFloat = 10
        var x = point.x + gap, y = point.y + gap
        if x + size.width > area.maxX { x = point.x - gap - size.width }
        if y + size.height > area.maxY { y = point.y - gap - size.height }
        x = min(max(x, area.minX), max(area.maxX - size.width, area.minX))
        y = min(max(y, area.minY), max(area.maxY - size.height, area.minY))
        return CGRect(origin: CGPoint(x: x, y: y), size: size)
    }

    /// Places the pointer's own readout of `size` where it does not cover
    /// the hover tag: on the other side of the pointer, or else next to the
    /// tag's top or bottom.
    static func readoutPlace(at point: CGPoint, size: CGSize, tag: CGRect, bounds: CGRect) -> CGRect {
        let gap: CGFloat = 10
        let x = min(max(tag.minX, bounds.minX), max(bounds.maxX - size.width, bounds.minX))
        let above = min(point.y - gap, tag.minY - 2) - size.height
        if above >= bounds.minY { return CGRect(origin: CGPoint(x: x, y: above), size: size) }
        return CGRect(origin: CGPoint(x: x, y: max(point.y + gap, tag.maxY + 2)), size: size)
    }

    /// Places something of `size` beside the pointer, clear of `obstacles`:
    /// on the first side of the pointer that is free, or else just below or
    /// above an obstacle. Nil when nowhere is.
    static func clearPlace(at point: CGPoint, size: CGSize, bounds: CGRect, avoiding obstacles: [CGRect]) -> CGRect? {
        let gap: CGFloat = 10
        let right = point.x + gap, left = point.x - gap - size.width
        let below = point.y + gap, above = point.y - gap - size.height
        var origins = [CGPoint(x: right, y: below), CGPoint(x: left, y: below), CGPoint(x: right, y: above), CGPoint(x: left, y: above)]
        for obstacle in obstacles {
            for x in [right, left] {
                origins.append(CGPoint(x: x, y: max(obstacle.maxY + 2, below)))
                origins.append(CGPoint(x: x, y: min(obstacle.minY - 2 - size.height, above)))
            }
        }
        return firstFree(origins.map { CGRect(origin: $0, size: size) }, in: bounds, avoiding: obstacles)
    }

    /// The first of `places` that lies in `bounds` and on none of `obstacles`.
    static func firstFree(_ places: [CGRect], in bounds: CGRect, avoiding obstacles: [CGRect]) -> CGRect? {
        places.first { place in bounds.contains(place) && !obstacles.contains { $0.intersects(place) } }
    }

    /// Where a selected box's tool bar of `size` goes, and whether its
    /// content sits at the top of that place (or at the bottom, against a
    /// box below it). It goes under the box and its `labels`, else above
    /// them (no higher than `top`), else at the bottom of the view, and never
    /// on the Live button.
    static func barPlace(size: CGSize, box: CGRect, labels: [CGRect], live: CGRect?, view: CGSize, top: CGFloat = 0) -> (frame: CGRect, atTop: Bool) {
        let all = labels.reduce(box) { $0.union($1) }
        let x = min(max(box.minX, 4), max(view.width - size.width - 4, 0))
        var below = CGRect(origin: CGPoint(x: x, y: all.maxY + 8), size: size)
        if let live, live.intersects(below) { below.origin.y = live.maxY + 4 }
        if below.maxY < view.height { return (below, true) }
        let above = CGRect(origin: CGPoint(x: x, y: all.minY - 8 - size.height), size: size)
        if above.minY >= top, live?.intersects(above) != true { return (above, false) }
        return (CGRect(origin: CGPoint(x: x, y: max(view.height - 4 - size.height, 0)), size: size), false)
    }

    private static func size(_ box: Box) -> CGFloat { box.rect.width * box.rect.height }
}

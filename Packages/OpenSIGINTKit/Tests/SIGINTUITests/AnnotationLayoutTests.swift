// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
@testable import SIGINTUI
import XCTest

final class AnnotationLayoutTests: XCTestCase {
    /// As in the radar scene: a wide box off the right edge lies over two
    /// narrow ones, and a third stands apart.
    private let layout = AnnotationLayout(boxes: [
        .init(item: 0, rect: CGRect(x: 350, y: 100, width: 100, height: 400)),
        .init(item: 1, rect: CGRect(x: 700, y: 100, width: 200, height: 400)),
        .init(item: 2, rect: CGRect(x: 1_100, y: 100, width: 200, height: 400)),
        .init(item: 3, rect: CGRect(x: 600, y: 100, width: 2_000, height: 400)),
    ], area: CGRect(x: 0, y: 100, width: 2_000, height: 400))

    private func isShaded(_ x: CGFloat, for box: AnnotationLayout.Box) -> Bool {
        layout.shade(around: box).contains { $0.contains(CGPoint(x: x, y: 300)) }
    }

    func testTheSmallestBoxUnderThePointerIsMeant() {
        XCTAssertEqual(layout.box(at: CGPoint(x: 800, y: 300))?.item, 1)
        XCTAssertEqual(layout.box(at: CGPoint(x: 1_600, y: 300))?.item, 3)
        XCTAssertNil(layout.box(at: CGPoint(x: 100, y: 300)))
        XCTAssertNil(layout.box(at: CGPoint(x: 800, y: 50)), "over the spectrum")
    }

    func testOnlyTheMeantSignalKeepsItsColors() throws {
        let narrow = layout.boxes[1], wide = layout.boxes[3]
        XCTAssertFalse(isShaded(800, for: narrow))
        for x in [400, 650, 1_200, 1_600] as [CGFloat] { XCTAssertTrue(isShaded(x, for: narrow), "\(x)") }
        XCTAssertFalse(isShaded(1_600, for: wide))
        XCTAssertFalse(isShaded(650, for: wide))
        for x in [400, 800, 1_200] as [CGFloat] { XCTAssertTrue(isShaded(x, for: wide), "\(x)") }
    }

    func testTheReadoutNeverCoversTheHoverTag() {
        let tag = CGSize(width: 180, height: 50), readout = CGSize(width: 190, height: 15)
        let bounds = CGRect(x: 0, y: 0, width: 2_000, height: 500)
        for x in stride(from: 1, to: 2_000, by: 37) as StrideTo<CGFloat> {
            for y in stride(from: 101, to: 500, by: 7) as StrideTo<CGFloat> {
                let point = CGPoint(x: x, y: y)
                let place = layout.tagPlace(at: point, size: tag)
                XCTAssertTrue(layout.area.contains(place), "\(point)")
                XCTAssertFalse(place.contains(point), "\(point)")
                let line = AnnotationLayout.readoutPlace(at: point, size: readout, tag: place, bounds: bounds)
                XCTAssertFalse(line.intersects(place), "\(point)")
                XCTAssertTrue(bounds.contains(line), "\(point)")
            }
        }
    }

    func testThePointersLabelStaysClearOfOtherLabels() throws {
        let bounds = CGRect(x: 0, y: 0, width: 1_000, height: 500)
        let size = CGSize(width: 190, height: 15)
        let name = CGRect(x: 300, y: 203, width: 150, height: 18), details = CGRect(x: 300, y: 180, width: 280, height: 16)
        XCTAssertEqual(AnnotationLayout.clearPlace(at: CGPoint(x: 600, y: 400), size: size, bounds: bounds, avoiding: [name, details]),
                       CGRect(x: 610, y: 410, width: 190, height: 15), "below and to the right when that is free")
        for x in stride(from: 1, to: 1_000, by: 23) as StrideTo<CGFloat> {
            for y in stride(from: 1, to: 500, by: 7) as StrideTo<CGFloat> {
                let point = CGPoint(x: x, y: y)
                let place = try XCTUnwrap(AnnotationLayout.clearPlace(at: point, size: size, bounds: bounds, avoiding: [name, details]), "\(point)")
                XCTAssertTrue(bounds.contains(place), "\(point)")
                XCTAssertFalse(place.intersects(name) || place.intersects(details) || place.contains(point), "\(point)")
            }
        }
        XCTAssertNil(AnnotationLayout.clearPlace(at: CGPoint(x: 5, y: 5), size: size, bounds: bounds, avoiding: [bounds]))
    }

    func testTheToolBarStaysOffTheLiveButtonAndTheBoxsLabels() throws {
        let view = CGSize(width: 1_000, height: 800), bar = CGSize(width: 680, height: 104)
        let live = CGRect(x: 700, y: 400, width: 260, height: 40)
        for top in stride(from: 400, to: 800, by: 9) as StrideTo<CGFloat> {
            for height in [2, 40, 200, 380] as [CGFloat] {
                let box = CGRect(x: 350, y: top, width: 300, height: height)
                let name = CGRect(x: 350, y: top + 3, width: 234, height: 18)
                let place = AnnotationLayout.barPlace(size: bar, box: box, labels: [name], live: live, view: view)
                XCTAssertFalse(place.frame.intersects(live), "\(box)")
                XCTAssertTrue(CGRect(origin: .zero, size: view).contains(place.frame), "\(box)")
                // Only a box that fills the waterfall has the bar inside it.
                if height < 200 { XCTAssertFalse(place.frame.intersects(name), "\(box)") }
            }
        }
        let short = CGRect(x: 350, y: 500, width: 300, height: 10)
        let place = AnnotationLayout.barPlace(size: bar, box: short, labels: [], live: nil, view: view)
        XCTAssertEqual(place.frame.minY, 518)
        XCTAssertTrue(place.atTop)

        // Kept off the spectrum when that has something at its foot.
        let tall = CGRect(x: 350, y: 430, width: 300, height: 365)
        XCTAssertEqual(AnnotationLayout.barPlace(size: bar, box: tall, labels: [], live: nil, view: view).frame.minY, 318)
        XCTAssertEqual(AnnotationLayout.barPlace(size: bar, box: tall, labels: [], live: nil, view: view, top: 400).frame.minY, 692)
    }

    func testLabelsSitOverTheirSignalAndNotOnEachOther() throws {
        let size = CGSize(width: 300, height: 14)
        var taken: [CGRect] = []
        for box in layout.boxes {
            let place = try XCTUnwrap(layout.labelPlace(for: box, size: size, taken: taken))
            XCTAssertEqual(place.midX, box.rect.midX, accuracy: 0.5)
            XCTAssertFalse(taken.contains { $0.intersects(place) })
            XCTAssertTrue(layout.area.contains(place))
            taken.append(place)
        }
        let crowd = [CGRect](repeating: layout.area, count: 1)
        XCTAssertNil(layout.labelPlace(for: layout.boxes[0], size: size, taken: crowd))
    }
}
#endif

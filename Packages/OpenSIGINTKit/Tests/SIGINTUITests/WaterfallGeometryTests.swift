// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation
@testable import SIGINTUI
import XCTest

final class WaterfallGeometryTests: XCTestCase {
    func testPointerAndDrawingAgree() {
        let split: CGFloat = 200, height: CGFloat = 600
        // The pointer 150 points into the waterfall, in the whole view's space.
        let pointer = CGPoint(x: 40, y: split + 150)
        let local = WaterfallGeometry.waterfallPoint(pointer, split: split)
        XCTAssertEqual(local, CGPoint(x: 40, y: 150))
        let fraction = WaterfallGeometry.fraction(ofWaterfallY: local.y, height: height)
        XCTAssertEqual(fraction, 0.25, accuracy: 1e-12)
        // Drawn back where the pointer is.
        XCTAssertEqual(WaterfallGeometry.viewY(ofFraction: fraction, split: split, height: height), pointer.y)
        XCTAssertEqual(WaterfallGeometry.fraction(ofWaterfallY: -5, height: height), 0)
        XCTAssertEqual(WaterfallGeometry.fraction(ofWaterfallY: 900, height: height), 1)
    }

    func testATwitchIsNotABox() async {
        let start = CGPoint(x: 50, y: 50)
        XCTAssertFalse(WaterfallGeometry.isBox(from: start, to: CGPoint(x: 54, y: 53)))
        XCTAssertFalse(WaterfallGeometry.isBox(from: start, to: CGPoint(x: 80, y: 51)))
        XCTAssertTrue(WaterfallGeometry.isBox(from: start, to: CGPoint(x: 20, y: 46)))
        XCTAssertTrue(WaterfallGeometry.isBox(from: start, to: CGPoint(x: 54, y: 90)))
    }

    func testBoxLabelStaysInSightAndClearOfTheLiveButton() async {
        let area = CGRect(x: 0, y: 200, width: 800, height: 400)
        let live = CGRect(x: 500, y: 200, width: 260, height: 44)
        let size = CGSize(width: 220, height: 20)
        func place(_ box: CGRect) -> CGRect { BoxLabel(box: box, text: "").place(size: size, area: area, avoiding: live) }
        XCTAssertEqual(place(CGRect(x: 100, y: 300, width: 200, height: 50)).maxY, 295, "above the box")
        XCTAssertEqual(place(CGRect(x: 100, y: 205, width: 200, height: 50)).minY, 260, "below when there is no room above")
        XCTAssertEqual(place(CGRect(x: 600, y: 240, width: 100, height: 60)).minY, 305, "below when the button is above")
        let whole = place(CGRect(x: 100, y: 200, width: 690, height: 400))
        XCTAssertTrue(area.contains(whole))
        XCTAssertFalse(whole.intersects(live))
        XCTAssertTrue(area.contains(place(CGRect(x: 780, y: 300, width: 15, height: 50))), "kept off the right edge")
    }
}


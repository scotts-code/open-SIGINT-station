// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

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
}

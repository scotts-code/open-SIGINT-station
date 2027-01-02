// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTDisplay
@testable import SIGINTUI
import XCTest

final class GridLineStyleTests: XCTestCase {
    /// Relative luminance of an sRGB color, and the contrast ratio of two (WCAG 2).
    private func luminance(_ c: [Double]) -> Double {
        let l = c.map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
        return 0.2126 * l[0] + 0.7152 * l[1] + 0.0722 * l[2]
    }

    /// The light line against its dark edge, over every color of every scheme.
    func testLinesShowOnEveryColorOfEveryScheme() {
        for map in ColorMap.allCases {
            let table = map.rgbaTable()
            for increased in [false, true] {
                for labeled in [false, true] {
                    let style = GridLineStyle.style(labeled: labeled, increasedContrast: increased)
                    let least = stride(from: 0, to: table.count, by: 4).map { i -> Double in
                        let below = table[i ..< i + 3].map { Double($0) / 255 }
                        let edge = below.map { $0 * (1 - style.edgeOpacity) }
                        let core = edge.map { $0 * (1 - style.coreOpacity) + style.coreOpacity }
                        return (luminance(core) + 0.05) / (luminance(edge) + 0.05)
                    }.min() ?? 0
                    XCTAssertGreaterThan(least, increased ? (labeled ? 7 : 4.5) : (labeled ? 3 : 2), "\(map), labeled \(labeled), increased \(increased)")
                    XCTAssertGreaterThan(style.edgeWidth, style.coreWidth)
                }
            }
        }
        // Told apart by more than brightness.
        XCTAssertNotEqual(GridLineStyle.style(labeled: true, increasedContrast: false).dash, GridLineStyle.style(labeled: false, increasedContrast: false).dash)
    }
}

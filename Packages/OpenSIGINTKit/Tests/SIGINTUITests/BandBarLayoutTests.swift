// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import SIGINTCore
import SIGINTIdentify
@testable import SIGINTUI
import XCTest

/// The band plan bars' contents, labels and place between the spectrum and
/// the waterfall.
final class BandBarLayoutTests: XCTestCase {
    private let plan = BandBarPlan.us

    private func layout(_ lowMHz: Double, _ highMHz: Double, width: Double = 1240) -> BandBarLayout {
        BandBarLayout(plan: plan, lowHz: lowMHz * 1e6, highHz: highMHz * 1e6, width: width) { Double($0.count) * 6 }
    }

    func testBarsTakeNoRoomWhenOff() async {
        var geometry = BandBarGeometry(split: 200, showsBands: false, showsModes: false)
        XCTAssertEqual(geometry.waterfallTop, 200)
        XCTAssertNil(geometry.bar(at: 200))
        geometry.showsModes = true
        XCTAssertEqual(geometry.waterfallTop, 217)
        XCTAssertEqual(geometry.modesTop, 200)
        XCTAssertEqual(geometry.bar(at: 200), .modes)
        geometry.showsBands = true
        XCTAssertEqual(geometry.waterfallTop, 234)
        XCTAssertEqual(geometry.bar(at: 216), .bands)
        XCTAssertEqual(geometry.bar(at: 217), .modes)
        XCTAssertNil(geometry.bar(at: 234))
        XCTAssertNil(geometry.bar(at: 199))
    }

    func testPrivateBandsTakeThePolicysLimits() async throws {
        let blocked = try XCTUnwrap(PrivacyPolicy.usDefault.blockedBands.first { $0.name == "800 MHz cellular downlink" })
        let entry = try XCTUnwrap(layout(872, 890).entry(at: 688, in: .bands))
        XCTAssertEqual(entry.lowerHz, blocked.lowerHz)
        XCTAssertEqual(entry.upperHz, blocked.upperHz)
        XCTAssertEqual(entry.role, .band(kind: "private"))
        XCTAssertEqual(BandBarDetails(entry, plan: plan).basis, "Private band: no recording or listening")
        XCTAssertEqual(layout(872, 890).modes.first?.label?.text, "LTE, 5G")
        let names = Set(plan.bands.filter { $0.role == .band(kind: "private") }.map(\.lowerHz))
        XCTAssertEqual(names, Set(PrivacyPolicy.usDefault.blockedBands.map(\.lowerHz)), "every private band is named")
    }

    func testLabelsShortenThenDisappear() async throws {
        func label(_ width: Double) -> String? {
            layout(144, 148, width: width).bands.first?.label?.text
        }
        XCTAssertEqual(label(1240), "2 meter amateur")
        let short = try XCTUnwrap(BandPlan.table.bands.first { $0.name == "2 meter amateur" }).short
        XCTAssertEqual(label(48 + 10 + Double(short.count) * 6), short)
        XCTAssertNil(label(60))
    }

    func testBandEdge() async {
        let bands = layout(143.84, 144.56).bands
        XCTAssertEqual(bands.count, 2)
        XCTAssertEqual(bands[0].upper, 0.16 / 0.72 * 1240, accuracy: 0.01)
        XCTAssertEqual(bands[1].entry.name, "2 meter amateur")
    }

    func testNarrowUsesJoinWhenZoomedOut() async {
        let wide = layout(142.5, 162.6).modes
        XCTAssertTrue(wide.contains { $0.count > 1 })
        for block in wide where block.count > 1 {
            if let text = block.label?.text { XCTAssertTrue(text.hasPrefix("\(block.count) uses"), text) }
        }
        XCTAssertFalse(layout(144.3, 144.45).modes.contains { $0.count > 1 })
    }

    func testChannelsAreMarkedWhereTheirSignalsAre() async throws {
        let data = layout(14.064, 14.105)
        let wspr = try XCTUnwrap(data.marks.first { $0.entry.name == "WSPR" })
        XCTAssertEqual((wspr.lower + wspr.upper) / 2, (14.0971 - 14.064) / 0.041 * 1240, accuracy: 0.5)
        let x = (14.0755 - 14.064) / 0.041 * 1240
        let ft8 = try XCTUnwrap(data.entry(at: x, in: .modes))
        XCTAssertEqual(ft8.name, "FT8")
        let details = BandBarDetails(ft8, plan: plan)
        XCTAssertEqual(details.range, "14.074 MHz")
        XCTAssertEqual(details.basis, "Custom or voluntary plan, not a rule")
        XCTAssertEqual(details.rule, "Rules allow amateurs: CW, RTTY, data")
        XCTAssertTrue(ft8.zoomRange.contains(14.0755e6))
    }

    func testCloseChannelsShareALabelInWords() async {
        let texts = layout(13.96, 14.39).markLabels.map(\.label.text)
        XCTAssertTrue(texts.contains { $0.hasSuffix(" more") }, "\(texts)")
        XCTAssertFalse(texts.contains { $0.contains("+") })
    }

    /// At every zoom, on every band: labels stay inside the view, clear of
    /// the tags, and never overlap.
    func testLabelsNeverOverlap() async {
        for band in plan.bands {
            for zoom in [0.05, 0.3, 1.2, 8.0] {
                let half = band.widthHz * zoom / 2, middle = (band.lowerHz + band.upperHz) / 2
                let layout = BandBarLayout(plan: plan, lowHz: middle - half, highHz: middle + half, width: 900) { Double($0.count) * 6 }
                for labels in [layout.bands.compactMap(\.label), layout.modes.compactMap(\.label) + layout.markLabels.map(\.label)] {
                    let sorted = labels.sorted { $0.x < $1.x }
                    for label in sorted {
                        XCTAssertGreaterThanOrEqual(label.x - label.width / 2, BandBarLayout.tagWidth, "\(band.name) \(label)")
                        XCTAssertLessThanOrEqual(label.x + label.width / 2, 900, "\(band.name) \(label)")
                    }
                    for (a, b) in zip(sorted, sorted.dropFirst()) {
                        XCTAssertLessThanOrEqual(a.x + a.width / 2, b.x - b.width / 2 + 0.01, "\(band.name): \(a.text) and \(b.text)")
                    }
                }
            }
        }
    }

    func testBlocksNeverOverlapAtFullRange() async {
        for blocks in [layout(0, 6000).bands, layout(0, 6000).modes] {
            for (a, b) in zip(blocks, blocks.dropFirst()) { XCTAssertLessThanOrEqual(a.upper, b.lower) }
        }
    }

    func testLetterBandsAreOnlyInTheDetails() async throws {
        let gps = try XCTUnwrap(plan.channels.first { $0.name == "GPS L1" })
        XCTAssertEqual(BandBarDetails(gps, plan: plan).letterBand, "L band (1 to 2 GHz)")
        XCTAssertNil(BandBarDetails.letterBand(at: 146e6))
        XCTAssertFalse(plan.bands.contains { $0.name.contains("L band") })
    }

    func testEmptyViewIsSafe() async {
        XCTAssertTrue(layout(10, 10).bands.isEmpty)
        XCTAssertTrue(layout(10, 11, width: 0).modes.isEmpty)
    }
}

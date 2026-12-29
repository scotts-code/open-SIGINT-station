// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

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
        var geometry = BandBarGeometry(split: 200, showsBands: false, showsModes: false, showsChannels: false)
        XCTAssertEqual(geometry.waterfallTop, 200)
        XCTAssertNil(geometry.bar(at: 200))
        geometry.showsChannels = true
        XCTAssertEqual(geometry.waterfallTop, 217)
        XCTAssertEqual(geometry.top(of: .channels), 200)
        XCTAssertEqual(geometry.bar(at: 200), .channels)
        geometry.showsBands = true
        geometry.showsModes = true
        XCTAssertEqual(geometry.waterfallTop, 251)
        XCTAssertEqual(geometry.bar(at: 216), .bands)
        XCTAssertEqual(geometry.bar(at: 217), .modes)
        XCTAssertEqual(geometry.bar(at: 250.9), .channels)
        XCTAssertNil(geometry.bar(at: 251))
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
        XCTAssertEqual(label(BandBarLayout.tagWidth + 2 + 10 + Double(short.count) * 6), short)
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
        let wspr = try XCTUnwrap(data.channels.first { $0.entry.name == "WSPR" })
        XCTAssertEqual((wspr.lower + wspr.upper) / 2, (14.0971 - 14.064) / 0.041 * 1240, accuracy: 0.5)
        let x = (14.0755 - 14.064) / 0.041 * 1240
        let ft8 = try XCTUnwrap(data.entry(at: x, in: .channels))
        XCTAssertEqual(ft8.name, "FT8")
        XCTAssertEqual(data.entry(at: x, in: .modes)?.family, .data, "the modes bar keeps its own entry there")
        let details = BandBarDetails(ft8, plan: plan)
        XCTAssertEqual(details.range, "14.074 MHz")
        XCTAssertEqual(details.basis, "Custom or voluntary plan, not a rule")
        XCTAssertEqual(details.rule, "Rules allow amateurs: CW, RTTY, data")
        XCTAssertTrue(ft8.zoomRange.contains(14.0755e6))
    }

    /// Two calling frequencies 1 kHz apart: one named to the left, the other
    /// to the right.
    func testCloseChannelsAreNamedOnBothSides() async throws {
        let phone = layout(14.144, 14.366)
        func name(_ text: String) throws -> (mark: BandBarLayout.Mark, label: BandBarLayout.Label) {
            let mark = try XCTUnwrap(phone.channels.first { $0.entry.name == text }, text)
            return (mark, try XCTUnwrap(mark.name, text))
        }
        let qrp = try name("QRP SSB calling"), am = try name("AM calling")
        XCTAssertLessThan(qrp.label.x, qrp.mark.lower)
        XCTAssertGreaterThan(am.label.x, am.mark.upper)
        XCTAssertEqual(try name("Digital voice").label.text, "Digital voice")
        XCTAssertTrue(BandBarDetails(qrp.mark.entry, plan: plan).note?.contains("10 W peak") ?? false)
    }

    func testChannelNumbersAppearTogetherWhenTheyFit() async throws {
        let near = layout(26.93, 27.44)
        let numbers = near.channels.compactMap { $0.number?.text }
        XCTAssertEqual(numbers.count, 40)
        // CB's numbers are not in frequency order.
        XCTAssertEqual(Array(numbers[21 ... 25]), ["22", "24", "25", "23", "26"])
        let far = layout(26.4, 28.0)
        XCTAssertTrue(far.channels.allSatisfy { $0.number == nil })
        let names = far.channels.compactMap { $0.name?.text }
        XCTAssertTrue(names.contains("Highway calling, ch. 19"), "\(names)")
        XCTAssertTrue(names.contains("Emergency, ch. 9"), "\(names)")
        let four = try XCTUnwrap(near.channels.first { $0.number?.text == "4" })
        XCTAssertNil(four.name)
        XCTAssertEqual(BandBarDetails(four.entry, plan: plan).title, "CB channel 4")
        XCTAssertEqual(BandBarDetails(four.entry, plan: plan).range, "27.005 MHz, 8 kHz wide")
    }

    /// GMRS channels are wider than their spacing; their marks must not run
    /// into each other, and each can be pointed at.
    func testOverlappingChannelsStayApart() async throws {
        let gmrs = layout(462.52, 462.755)
        XCTAssertEqual(gmrs.channels.compactMap { $0.number?.text },
                       ["15", "1", "16", "2", "17", "3", "18", "4", "19", "5", "20", "6", "21", "7", "22"])
        for (a, b) in zip(gmrs.channels, gmrs.channels.dropFirst()) { XCTAssertLessThan(a.upper, b.lower) }
        for mark in gmrs.channels {
            XCTAssertEqual(gmrs.entry(at: (mark.lower + mark.upper) / 2, in: .channels), mark.entry)
        }
    }

    /// FRS and GMRS share 22 channels; only GMRS has the eight repeater inputs.
    func testChannelsOnlyGMRSHasAreBoxed() async throws {
        XCTAssertFalse(layout(462.52, 462.755).channels.contains { $0.entry.isBoxed })
        let inputs = layout(467.52, 467.755)
        XCTAssertEqual(inputs.channels.filter(\.entry.isBoxed).compactMap { $0.number?.text },
                       (15 ... 22).map { "\($0)R" })
        XCTAssertEqual(inputs.channels.filter { !$0.entry.isBoxed }.compactMap { $0.number?.text }, (8 ... 14).map(String.init))
        let first = try XCTUnwrap(inputs.channels.first { $0.entry.number == "15R" })
        XCTAssertEqual(BandBarDetails(first.entry, plan: plan).title, "GMRS channel 15R")
        XCTAssertEqual(plan.channels.filter { $0.isBoxed }.count, 8)
    }

    /// ADS-B is what most people look for between 960 and 1164 MHz.
    func testADSBLeadsOnItsFrequencies() async throws {
        for megahertz in [978.0, 1090.0] {
            let near = layout(megahertz - 3, megahertz + 3)
            for bar in [BandBarGeometry.Bar.bands, .modes, .channels] {
                let entry = try XCTUnwrap(near.entry(at: 620, in: bar), "\(megahertz)")
                XCTAssertTrue(entry.name.hasPrefix("ADS-B"), entry.name)
            }
        }
        let names = layout(955, 1170).channels.compactMap { $0.name?.text }
        XCTAssertTrue(names.contains("ADS-B") && names.contains("ADS-B (UAT)"), "\(names)")
    }

    /// SSB and FM sit side by side on 10 and 2 meters.
    func testFMAndOtherVoiceDiffer() async {
        let entries = BandPlan.table.segments.map { ($0.label, $0.family, $0.mode) } + BandPlan.table.channels.map { ($0.label, $0.family, $0.mode) }
        for (label, family, mode) in entries where family == .voice || family == .fm {
            XCTAssertEqual(family == .voice, ["am", "usb", "lsb"].contains(mode), label)
        }
    }

    func testChannelBarIsOnlyThereForChannels() async {
        XCTAssertTrue(plan.hasChannels(in: 14.0e6 ... 14.3e6))
        XCTAssertFalse(plan.hasChannels(in: 98e6 ... 100e6))
    }

    private func planWithMine(_ edits: [BandPlanEdit]) -> BandBarPlan {
        BandBarPlan(table: BandPlan.table.applying(edits), allocations: BandBarPlan.allocations, policy: .usDefault)
    }

    func testAddedEntriesHaveTheirOwnBar() async throws {
        var changed = BandPlanEdit(kind: .channel, name: "My FT8", megahertz: 14.074)
        changed.id = try XCTUnwrap(plan.channels.first { $0.name == "FT8" && $0.channelHertz == 14.074e6 }).id
        let mine = planWithMine([BandPlanEdit(kind: .band, name: "Club band", lowerMHz: 14, upperMHz: 14.35),
                                 BandPlanEdit(kind: .use, name: "Net", lowerMHz: 14.28, upperMHz: 14.32),
                                 BandPlanEdit(kind: .channel, name: "Beacon", megahertz: 14.15), changed])
        XCTAssertEqual(Set(mine.mine.map(\.name)), ["Club band", "Net", "Beacon"])
        XCTAssertEqual(mine.bands, plan.bands, "the built-in plan is untouched")
        XCTAssertEqual(mine.modes, plan.modes)
        XCTAssertTrue(mine.channels.contains { $0.name == "My FT8" && $0.isOwn }, "a change stays where the entry was")
        XCTAssertEqual(mine.channels.count, plan.channels.count)
        XCTAssertTrue(mine.hasMine(in: 14.1e6 ... 14.2e6))
        XCTAssertFalse(mine.hasMine(in: 7e6 ... 7.3e6))
        XCTAssertFalse(plan.hasMine(in: 0 ... 6e9))

        let layout = BandBarLayout(plan: mine, lowHz: 13.9e6, highHz: 14.4e6, width: 1000) { Double($0.count) * 6 }
        XCTAssertEqual(layout.entry(at: 500, in: .mine)?.name, "Beacon")
        XCTAssertEqual(layout.entry(at: 800, in: .mine)?.name, "Net")
        XCTAssertEqual(layout.entry(at: 300, in: .mine)?.name, "Club band")
        XCTAssertNil(layout.entry(at: 950, in: .mine))
        XCTAssertEqual(layout.mineChannels.first?.name?.text, "Beacon")
        let spans = (layout.mineBlocks.compactMap(\.label) + layout.mineChannels.compactMap(\.name)).sorted { $0.x < $1.x }
        XCTAssertEqual(Set(spans.map(\.text)), ["Club band", "Net", "Beacon"])
        for (a, b) in zip(spans, spans.dropFirst()) { XCTAssertLessThanOrEqual(a.x + a.width / 2, b.x - b.width / 2) }
        let builtIn = BandBarLayout(plan: plan, lowHz: 13.9e6, highHz: 14.4e6, width: 1000) { Double($0.count) * 6 }
        XCTAssertEqual(layout.bands, builtIn.bands)
        XCTAssertEqual(layout.modes, builtIn.modes)
    }

    func testEverySchemeColorsEveryKind() async {
        XCTAssertEqual(Set(BandPlanColors.families), Set(BandPlanTable.Family.allCases))
        for scheme in BandPlanColors.allCases {
            for band in plan.bands {
                XCTAssertNotNil(scheme.swatch(kind: band.bandKind ?? ""), "\(scheme) \(band.name)")
            }
            var swatches: [BandBarSwatch] = BandPlanColors.kinds.compactMap { scheme.swatch(kind: $0.kind) }
            for family in BandPlanColors.families { swatches.append(scheme.swatch(family)) }
            XCTAssertEqual(swatches.count, 18)
            XCTAssertEqual(Set(swatches.map(\.hex)).count, 18, "\(scheme) uses a color twice")
            for swatch in swatches {
                XCTAssertGreaterThan(BandBarSwatch.contrast(swatch, swatch.ink), 4.4, "\(scheme) \(String(swatch.hex, radix: 16))")
            }
        }
    }

    /// At every zoom, on every band: labels stay inside the view, clear of
    /// the tags, and never overlap.
    /// With 1 MHz in view FT8 and JS8 are a few points apart, and FT8 has no
    /// room on its left.
    func testFT8KeepsItsNameBesideJS8() async {
        let layout = BandBarLayout(plan: plan, lowHz: 6.82e6, highHz: 7.96e6, width: 950) { Double($0.count) * 7 }
        let names = layout.channels.compactMap { $0.name?.text }
        XCTAssertTrue(names.contains("FT8, JS8"), "\(names)")
        XCTAssertFalse(names.contains("JS8"))
    }

    func testLabelsNeverOverlap() async {
        for band in plan.bands {
            for zoom in [0.05, 0.3, 1.2, 8.0] {
                let half = band.widthHz * zoom / 2, middle = (band.lowerHz + band.upperHz) / 2
                let layout = BandBarLayout(plan: plan, lowHz: middle - half, highHz: middle + half, width: 900) { Double($0.count) * 6 }
                for labels in [layout.bands.compactMap(\.label), layout.modes.compactMap(\.label),
                               layout.channels.compactMap(\.number) + layout.channels.compactMap(\.name)] {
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

    func testEveryTVChannelIsNumbered() throws {
        let tv = plan.channels.filter { $0.service == "TV channel" }
        XCTAssertEqual(tv.compactMap { $0.number.flatMap(Int.init) }.sorted(), Array(2...36))
        for band in plan.bands where band.name.hasPrefix("TV channels") {
            let inside = tv.filter { $0.lowerHz >= band.lowerHz && $0.upperHz <= band.upperHz }.sorted { $0.lowerHz < $1.lowerHz }
            XCTAssertEqual(inside.first?.lowerHz, band.lowerHz, band.name)
            XCTAssertEqual(inside.last?.upperHz, band.upperHz, band.name)
            for (a, b) in zip(inside, inside.dropFirst()) { XCTAssertEqual(a.upperHz, b.lowerHz, band.name) }
        }
        let seven = BandBarDetails(try XCTUnwrap(tv.first { $0.number == "7" }), plan: plan)
        XCTAssertEqual(seven.title, "TV channel 7")
        XCTAssertEqual(seven.range, "174 to 180 MHz")
        XCTAssertTrue(try XCTUnwrap(seven.note).contains("174.309 MHz"))
        let layout = BandBarLayout(plan: plan, lowHz: 174e6, highHz: 216e6, width: 900) { Double($0.count) * 6 }
        XCTAssertEqual(layout.channels.compactMap { $0.number?.text }, ["7", "8", "9", "10", "11", "12", "13"])
    }
}

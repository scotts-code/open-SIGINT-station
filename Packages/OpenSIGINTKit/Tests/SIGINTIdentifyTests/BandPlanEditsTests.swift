// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
@testable import SIGINTIdentify
import XCTest

final class BandPlanEditsTests: XCTestCase {
    func testKeysAreUnique() throws {
        let plan = try BandPlanTable.bundledUS()
        let keys = plan.bands.map(\.key) + plan.segments.map(\.key) + plan.channels.map(\.key)
        XCTAssertEqual(Set(keys).count, keys.count, "\(Dictionary(grouping: keys) { $0 }.filter { $1.count > 1 }.keys)")
    }

    func testAChangeReplacesItsEntryAndKeepsTheRest() throws {
        let plan = try BandPlanTable.bundledUS()
        let band = try XCTUnwrap(plan.bands.first { $0.name == "20 meter amateur" })
        let nine = try XCTUnwrap(plan.channels.first { $0.service == "CB channel" && $0.number == "6" })
        let changed = plan.applying([
            BandPlanEdit(id: band.key, kind: .band, name: "My 20", lowerMHz: 14, upperMHz: 14.35, use: "amateur", mode: "cw", tags: ["DX"]),
            BandPlanEdit(id: nine.key, kind: .channel, name: "Trucker talk", megahertz: nine.megahertz, widthkHz: 8, family: .voice, mode: "am"),
        ])
        XCTAssertEqual(changed.bands.count, plan.bands.count)
        XCTAssertEqual(changed.channels.count, plan.channels.count)
        let mine = try XCTUnwrap(changed.bands.first { $0.key == band.key })
        XCTAssertEqual(mine.name, "My 20")
        XCTAssertEqual(mine.short, "My 20")
        XCTAssertEqual(mine.menu, band.menu)
        let six = try XCTUnwrap(changed.channels.first { $0.key == nine.key })
        XCTAssertEqual(six.fullLabel, "Trucker talk, ch. 6", "A name the user gave is shown")
        XCTAssertEqual(changed.usualMode(at: 14.02e6)?.mode, "cw")
        XCTAssertEqual(plan.applying([]), plan)
    }

    func testAddedAndOrphanedEntriesAreAdded() throws {
        let plan = try BandPlanTable.bundledUS()
        let changed = plan.applying([
            BandPlanEdit(kind: .channel, name: "Club net", megahertz: 146.55, widthkHz: 16, family: .fm, mode: "nfm"),
            BandPlanEdit(id: "use/1.0-2.0/Long gone", kind: .use, name: "Long gone", lowerMHz: 1, upperMHz: 2, family: .data),
        ])
        XCTAssertEqual(changed.channels.count, plan.channels.count + 1)
        XCTAssertEqual(changed.segments.count, plan.segments.count + 1)
        XCTAssertEqual(changed.usualMode(at: 146.55e6)?.entry, "Club net")
        XCTAssertEqual(changed.channels.map(\.megahertz), changed.channels.map(\.megahertz).sorted())
    }

    func testPrivateBandsTakeNoEdits() throws {
        let plan = try BandPlanTable.bundledUS()
        let pcs = try XCTUnwrap(plan.bands.first { $0.privateBand == "PCS" })
        let changed = plan.applying([BandPlanEdit(id: pcs.key, kind: .band, name: "Open", lowerMHz: 1, upperMHz: 2, use: "land")])
        XCTAssertEqual(changed.bands, plan.bands)
    }

    func testProblemsAndFiles() throws {
        XCTAssertEqual(BandPlanEdit(kind: .band, name: " ", lowerMHz: 1, upperMHz: 2).problem, "Give it a name.")
        XCTAssertNotNil(BandPlanEdit(kind: .band, name: "A", lowerMHz: 2, upperMHz: 1).problem)
        XCTAssertNotNil(BandPlanEdit(kind: .use, name: "A", lowerMHz: 2).problem)
        XCTAssertNotNil(BandPlanEdit(kind: .channel, name: "A", megahertz: 7_000).problem)
        XCTAssertNotNil(BandPlanEdit(kind: .channel, name: "A", megahertz: 7, widthkHz: -1).problem)
        let good = BandPlanEdit(kind: .channel, name: "A", megahertz: 7, widthkHz: 0, tags: ["B"])
        XCTAssertNil(good.problem)
        XCTAssertEqual(try BandPlanEdits.load(from: BandPlanEdits(entries: [good]).data()).entries, [good])
        XCTAssertThrowsError(try BandPlanEdits.load(from: BandPlanEdits(entries: [good, good]).data()))
        var newer = BandPlanEdits(entries: [good])
        newer.version = 99
        XCTAssertThrowsError(try BandPlanEdits.load(from: newer.data()))
        var other = newer
        other.format = "oss-band-plan"
        XCTAssertThrowsError(try BandPlanEdits.load(from: other.data()))
    }
}

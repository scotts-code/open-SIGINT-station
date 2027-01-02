// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
@testable import SIGINTIdentify
import XCTest

final class BandPlanTableTests: XCTestCase {
    func testBundledPlanIsValidAndUsesEverySource() throws {
        let plan = try BandPlanTable.bundledUS()
        XCTAssertEqual(plan.region, "US")
        XCTAssertEqual(plan.validate(), [])
        // Every listed source backs an entry; WSJT-X also backs the FT8 and
        // WSPR channels added from the decoders.
        var used = Set(plan.bands.map(\.source))
        used.formUnion(plan.rules.map(\.source))
        used.formUnion(plan.segments.map(\.source))
        used.formUnion(plan.channels.map(\.source))
        XCTAssertEqual(used, Set(plan.sources.keys))
    }

    /// The plan and the allocation table both hold amateur band edges. They
    /// must agree.
    func testAmateurEdgesAgreeWithTheAllocationTable() throws {
        let plan = try BandPlanTable.bundledUS()
        let allocations = try AllocationTable.bundledUS()
        for band in plan.bands where band.kind == "amateur" {
            let lower = try XCTUnwrap(band.lowerHz), upper = try XCTUnwrap(band.upperHz)
            let amateur = allocations.entries.filter { entry in
                entry.services.contains { $0.name == "Amateur" } && entry.overlaps(lower + 1, upper - 1)
            }
            guard let first = amateur.map(\.lowerHz).min(), let last = amateur.map(\.upperHz).max() else { continue }
            XCTAssertEqual(first, lower, accuracy: 200, band.name)
            XCTAssertEqual(last, upper, accuracy: 200, band.name)
        }
    }

    /// Amateur segments never cross the edge between CW/data and phone.
    func testVoiceSegmentsFollowTheRules() throws {
        let plan = try BandPlanTable.bundledUS()
        for segment in plan.segments where segment.source != "fcc-97" && ["lsb", "usb"].contains(segment.mode ?? "") {
            guard segment.family == .voice, segment.tags?.contains("Amateur") == true else { continue }
            for rule in plan.rules where !rule.allowsPhone {
                XCTAssertFalse(segment.lowerMHz < rule.upperMHz && segment.upperMHz > rule.lowerMHz, "\(segment.label) \(segment.lowerMHz)")
            }
        }
    }

    func testBadFilesAreRefused() throws {
        var plan = try BandPlanTable.bundledUS()
        plan.segments[0].upperMHz = plan.segments[0].lowerMHz
        plan.channels[0].source = "nowhere"
        XCTAssertEqual(plan.validate().count, 2)
        XCTAssertThrowsError(try BandPlanTable.load(from: JSONEncoder().encode(plan)))
        plan = try BandPlanTable.bundledUS()
        plan.version = 99
        XCTAssertThrowsError(try BandPlanTable.load(from: JSONEncoder().encode(plan)))
    }

    func testChannelSpans() throws {
        let plan = try BandPlanTable.bundledUS()
        let ft4 = try XCTUnwrap(plan.channels.first { $0.label == "FT4" && $0.megahertz == 14.08 })
        XCTAssertEqual(ft4.spanHz.lowerBound, 14_080_000, accuracy: 0.01)
        XCTAssertEqual(ft4.spanHz.upperBound, 14_083_000, accuracy: 0.01)
        let sixty = try XCTUnwrap(plan.channels.first { $0.megahertz == 5.332 })
        XCTAssertEqual(sixty.spanHz.lowerBound, 5_330_600, accuracy: 0.01)
    }

    func testEveryEntryHasTagsAndEveryTagIsUsed() throws {
        let plan = try BandPlanTable.bundledUS()
        let tags = plan.bands.map(\.tags) + plan.segments.map(\.tags) + plan.channels.map(\.tags)
        XCTAssertFalse(tags.contains { ($0 ?? []).isEmpty })
        XCTAssertEqual(Set(tags.flatMap { $0 ?? [] }), Set(try XCTUnwrap(plan.tags).keys))
        var misspelled = plan
        misspelled.channels[0].tags = ["Trians"]
        XCTAssertEqual(misspelled.validate().count, 1)
    }

    /// On HF a stretch names its mode wherever there is a convention.
    func testHFNamesTheMode() throws {
        let plan = try BandPlanTable.bundledUS()
        let expected: [(Double, String, String)] = [
            (1.9, "lsb", "LSB"), (3.7, "lsb", "LSB"), (5.36, "usb", "USB, data"), (7.2, "lsb", "LSB"), (14.3, "usb", "USB"), (28.4, "usb", "USB"),
            (6.1, "am", "AM"), (9.65, "am", "AM"), (10.0, "am", "AM"), (8.85, "usb", "USB, SELCAL"), (8.25, "usb", "USB"), (11.2, "usb", "USB"),
        ]
        for (megahertz, mode, short) in expected {
            let here = plan.segments.filter { $0.lowerMHz <= megahertz && megahertz < $0.upperMHz }
            XCTAssertEqual(here.map(\.short), [short], "\(megahertz)")
            XCTAssertEqual(here.first?.mode, mode, "\(megahertz)")
        }
        // By custom, voice is LSB below 10 MHz and USB above.
        for segment in plan.segments where segment.lowerMHz < 30 && segment.source != "fcc-97" && segment.family == .voice && segment.tags == ["Amateur"] {
            guard segment.mode != "am" else { continue }
            XCTAssertEqual(segment.mode, segment.upperMHz < 10 ? "lsb" : "usb", "\(segment.lowerMHz)")
        }
    }

    /// The oceanic frequencies of 47 CFR 87.263(d), each inside a band that
    /// expects SELCAL.
    func testOceanicRouteFrequencies() throws {
        let plan = try BandPlanTable.bundledUS()
        let routes = plan.channels.filter { $0.label.hasSuffix("air routes") }
        XCTAssertEqual(routes.count, 68)
        for channel in routes {
            let segment = plan.segments.first { $0.lowerMHz <= channel.megahertz && channel.megahertz < $0.upperMHz }
            XCTAssertEqual(segment?.label.contains("SELCAL"), true, "\(channel.megahertz)")
        }
        XCTAssertEqual(plan.usualMode(at: 8_846_000)?.entry, "Caribbean air routes")
        XCTAssertEqual(routes.first { $0.megahertz == 13.3 }?.label, "Pacific air routes")
    }

    func testSignalsOfInterestAreListed() throws {
        let plan = try BandPlanTable.bundledUS()
        func tagged(_ tag: String) -> [Double] { plan.channels.filter { $0.tags?.contains(tag) == true }.map(\.megahertz) }
        XCTAssertEqual(Set(tagged("Trains")), [452.9375, 457.9375])
        XCTAssertTrue(Set(tagged("Science project")).isSuperset(of: [0.024, 20.1]))
        XCTAssertEqual(Set(tagged("MARS")), [4.007, 4.457, 4.49, 4.6235, 4.802, 5.205, 5.332, 5.3995, 5.76, 7.6335, 11.407, 13.927])
        XCTAssertEqual(plan.usualMode(at: 13_927_000)?.mode, "usb")
        XCTAssertTrue(plan.channels.filter { $0.basis == .log }.allSatisfy { $0.note?.contains("not an official list") == true })
        XCTAssertEqual(plan.usualMode(at: 11_175_000)?.mode, "usb")
        XCTAssertEqual(plan.usualMode(at: 7_268_000)?.mode, "lsb")
        XCTAssertEqual(plan.usualMode(at: 160_800_000)?.mode, "nfm")
    }
}

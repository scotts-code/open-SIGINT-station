// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

@testable import SIGINTDisplay
import XCTest

final class CarrierTrackerTests: XCTestCase {
    private struct Scene {
        var tracker = CarrierTracker()
        var state: UInt64 = 99
        var time = 0.0
        var appeared: [TrackedCarrier] = []
        var ended: [TrackedCarrier] = []
        let rate = 10.0 // lines per second

        mutating func noise() -> Float {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Float(Double(state >> 11) / Double(1 << 53)) * 6 - 3
        }

        /// One line of 2,048 bins over 2 MHz centered on 10 MHz; each carrier
        /// is (first bin, bins wide, level above the -100 dB floor).
        mutating func step(_ carriers: [(Int, Int, Float)], center: Double = 10e6) {
            var line = [Float](repeating: 0, count: 2_048)
            for i in 0 ..< line.count { line[i] = -100 + noise() }
            for (first, width, level) in carriers {
                for i in first ..< first + width { line[i] = -100 + level + noise() * 0.3 }
            }
            for change in tracker.process(line, time: time, centerFrequency: center, sampleRate: 2e6) {
                switch change {
                case .appeared(let c): appeared.append(c)
                case .ended(let c): ended.append(c)
                }
            }
            time += 1 / rate
        }

        mutating func run(seconds: Double, _ carriers: [(Int, Int, Float)], center: Double = 10e6) {
            for _ in 0 ..< Int(seconds * rate) { step(carriers, center: center) }
        }
    }

    func testListsEveryCarrierOnNowWithFrequencyAndWidth() throws {
        var scene = Scene()
        scene.run(seconds: 3, [(400, 4, 20), (1_200, 20, 15)])
        XCTAssertEqual(scene.tracker.current.count, 2)
        let narrow = try XCTUnwrap(scene.tracker.current.first { $0.bandwidth < 10e3 })
        // Bins 400-403 of 2,048 across 9-11 MHz.
        XCTAssertEqual(narrow.centerFrequency, 9e6 + 402 * 2e6 / 2_048, accuracy: 3e3)
        let wide = try XCTUnwrap(scene.tracker.current.first { $0.bandwidth > 10e3 })
        XCTAssertEqual(wide.bandwidth, 20 * 2e6 / 2_048, accuracy: 6e3)
        XCTAssertGreaterThan(wide.snrDB, 10)
        XCTAssertTrue(scene.tracker.current.allSatisfy { $0.status == .new })
        // Nothing else is listed from the noise.
        XCTAssertEqual(scene.appeared.count, 2)
    }

    func testBriefBlipsAreNotListedAndShortGapsDoNotSplit() {
        var scene = Scene()
        scene.run(seconds: 2, [])
        scene.run(seconds: 0.5, [(600, 4, 20)])
        scene.run(seconds: 2, [])
        XCTAssertTrue(scene.appeared.isEmpty)
        scene.run(seconds: 3, [(600, 4, 20)])
        scene.run(seconds: 1, [])
        scene.run(seconds: 3, [(600, 4, 20)])
        XCTAssertEqual(scene.appeared.count, 1)
        XCTAssertTrue(scene.ended.isEmpty)
        scene.run(seconds: 4, [])
        XCTAssertEqual(scene.ended.count, 1)
        XCTAssertGreaterThan(scene.ended[0].duration, 6)
    }

    func testABeaconIsReturningWithItsPeriodAndForgottenLater() throws {
        var scene = Scene()
        scene.tracker.settings.forgetAfterSeconds = 120
        for _ in 0 ..< 5 {
            scene.run(seconds: 2, [(900, 3, 18)])
            scene.run(seconds: 18, [])
        }
        XCTAssertEqual(scene.appeared.map(\.status), [.new, .returning, .returning, .returning, .returning])
        XCTAssertEqual(Set(scene.appeared.map(\.slotID)).count, 1)
        let slot = try XCTUnwrap(scene.tracker.slots[scene.appeared[0].slotID])
        XCTAssertEqual(try XCTUnwrap(slot.period), 20, accuracy: 0.5)
        XCTAssertLessThan(try XCTUnwrap(slot.irregularity), 0.05)
        XCTAssertFalse(slot.isOverdue(at: scene.time))
        XCTAssertTrue(slot.isOverdue(at: scene.time + 30))
        // Silent past the forget time: new again.
        scene.run(seconds: 130, [])
        scene.run(seconds: 2, [(900, 3, 18)])
        XCTAssertEqual(scene.appeared.last?.status, .new)
    }

    func testAWiderSignalInTheSameSlotIsChanged() {
        var scene = Scene()
        scene.run(seconds: 2, [(1_000, 3, 18)])
        scene.run(seconds: 5, [])
        scene.run(seconds: 2, [(990, 24, 18)])
        XCTAssertEqual(scene.appeared.map(\.status), [.new, .changed])
    }

    func testRetuneEndsTheCarriersButKeepsSlots() {
        var scene = Scene()
        scene.run(seconds: 2, [(500, 3, 18)])
        XCTAssertEqual(scene.tracker.current.count, 1)
        scene.step([(500, 3, 18)], center: 10.5e6)
        XCTAssertEqual(scene.ended.count, 1)
        XCTAssertTrue(scene.tracker.current.isEmpty)
        XCTAssertEqual(scene.tracker.slots.count, 1)
    }

    func testRestoredSlotsMakeACarrierReturningAndKeepTheirIDs() throws {
        var first = Scene()
        first.run(seconds: 2, [(700, 3, 18)])
        first.run(seconds: 1, [(700, 3, 18)])
        // Saved while the carrier is still on: the slot was last seen now.
        let saved = first.tracker.slotsForSaving()
        XCTAssertEqual(saved.count, 1)
        XCTAssertEqual(saved[0].lastSeen, first.time - 0.1, accuracy: 0.11)
        let nextID = first.tracker.nextSlotID

        var second = Scene()
        second.time = first.time + 600
        second.tracker.restore(slots: saved, nextSlotID: nextID, time: second.time)
        second.run(seconds: 2, [(700, 3, 18), (1_300, 3, 18)])
        let statuses = Dictionary(uniqueKeysWithValues: second.appeared.map { ($0.slotID, $0.status) })
        XCTAssertEqual(statuses[saved[0].id], .returning)
        let newSlot = try XCTUnwrap(second.appeared.first { $0.slotID != saved[0].id })
        XCTAssertEqual(newSlot.status, .new)
        XCTAssertGreaterThanOrEqual(newSlot.slotID, nextID)
        XCTAssertEqual(second.tracker.slots[saved[0].id]?.appearances, 2)
    }

    func testRestoringDropsSlotsPastTheForgetTimeUnlessNever() {
        var scene = Scene()
        scene.run(seconds: 2, [(700, 3, 18)])
        _ = scene.tracker.endAll(time: scene.time)
        let saved = scene.tracker.slotsForSaving()
        var tracker = CarrierTracker()
        tracker.settings.forgetAfterSeconds = 3_600
        tracker.restore(slots: saved, time: scene.time + 7_200)
        XCTAssertTrue(tracker.slots.isEmpty)
        tracker.settings.forgetAfterSeconds = 0
        tracker.restore(slots: saved, time: scene.time + 7_200)
        XCTAssertEqual(tracker.slots.count, 1)
        tracker.forgetSlots()
        XCTAssertTrue(tracker.slots.isEmpty)
    }
}

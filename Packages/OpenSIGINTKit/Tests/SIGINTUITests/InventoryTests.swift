// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import SIGINTDetect
@testable import SIGINTDisplay
import SIGINTSources
@testable import SIGINTUI
import XCTest

@MainActor
final class InventoryTests: XCTestCase {
    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func makeController() -> StationController {
        StationController(drivers: [SimulatedReceiverDriver()],
                          profileDirectory: directory.appendingPathComponent("Profiles"),
                          recordingsDirectory: directory.appendingPathComponent("Recordings"),
                          historyRows: 64,
                          sessionURL: directory.appendingPathComponent("session.json"))
    }

    private func wait(_ timeout: Double = 10, until condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else { return XCTFail("timed out") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    func testLiveCarriersAreListedMeasuredLoggedAndSaved() async throws {
        let controller = makeController()
        var rule = CarrierSaveRule()
        rule.name = "carriers"
        rule.modulations = [.carrier]
        controller.historySettings.carrierSaveRules = [rule]
        controller.scanReceivers()
        let device = try XCTUnwrap(controller.catalog.first?.devices.first)
        controller.open(device)
        defer { controller.close() }
        // The simulated 10 MHz standard-frequency carrier.
        func standard() -> TrackedCarrier? { controller.carriers.first { abs($0.centerFrequency - 10e6) < 5e3 } }
        try await wait { standard() != nil }
        let carrier = try XCTUnwrap(standard())
        try await wait { controller.carrierInfo[carrier.id]?.estimate != nil }
        let info = try XCTUnwrap(controller.carrierInfo[carrier.id])
        XCTAssertEqual(info.estimate?.modulation, .carrier, info.estimate?.reason ?? "")
        XCTAssertEqual(info.user, "A")
        XCTAssertEqual(info.fingerprint?.frequency?.value ?? 0, 10e6, accuracy: 50)
        XCTAssertTrue(controller.recentCarrierRecords.contains { $0.kind == .on && $0.transmission == info.transmission })
        // The rule saves its data: narrowed IQ and a picture.
        try await wait(15) { controller.carrierInfo[carrier.id]?.saved != nil }
        let base = try XCTUnwrap(controller.carrierInfo[carrier.id]?.saved)
        XCTAssertTrue(FileManager.default.fileExists(atPath: base.appendingPathExtension("png").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: base.path + ".sigmf-data"))
        // Stopping ends the carriers and logs their ends.
        controller.close()
        XCTAssertTrue(controller.carriers.isEmpty)
        XCTAssertTrue(controller.recentCarrierRecords.contains { $0.kind == .off && $0.transmission == info.transmission })
        let counts = controller.carrierCounts(query: CarrierQuery(modulations: [.carrier]), span: 600, window: 600)
        XCTAssertGreaterThanOrEqual(counts.last?.active ?? 0, 1)
    }

    /// The Mac CI runner is much slower than Linux here: two simulated
    /// receivers start one after the other, and the second launch took more
    /// than 10 s to list its first carrier there.
    private static let relaunchTimeout = 40.0

    func testSlotsAndRenamedUsersAreRememberedAcrossLaunches() async throws {
        func standard(_ controller: StationController) -> TrackedCarrier? {
            controller.carriers.first { abs($0.centerFrequency - 10e6) < 5e3 }
        }
        let first = makeController()
        first.scanReceivers()
        first.open(try XCTUnwrap(first.catalog.first?.devices.first))
        try await wait(Self.relaunchTimeout) { standard(first) != nil }
        let carrier = try XCTUnwrap(standard(first))
        XCTAssertEqual(carrier.status, .new)
        try await wait(Self.relaunchTimeout) { first.carrierInfo[carrier.id]?.user != nil }
        let user = try XCTUnwrap(first.slotUsers[carrier.slotID]?.first)
        first.renameUser(slot: carrier.slotID, user: user.id, to: "Standard")
        first.close()
        first.saveSession()
        XCTAssertNotNil(first.carrierMemory.load(key: try XCTUnwrap(first.carrierMemoryKey)))

        // Next launch: the same slot, Returning, and the name kept.
        let second = makeController()
        second.scanReceivers()
        second.open(try XCTUnwrap(second.catalog.first?.devices.first))
        defer { second.close() }
        try await wait(Self.relaunchTimeout) { standard(second) != nil }
        let again = try XCTUnwrap(standard(second))
        XCTAssertEqual(again.slotID, carrier.slotID)
        XCTAssertEqual(again.status, .returning)
        try await wait(Self.relaunchTimeout) { second.carrierInfo[again.id]?.user != nil }
        XCTAssertEqual(second.carrierInfo[again.id]?.user, "Standard")

        // Forget All starts the receiver's memory over (the carrier on now keeps its slot).
        second.forgetCarrierMemory()
        XCTAssertEqual(second.rememberedSlotCount, second.carriers.count)
    }

    func testCarrierMemoryRoundTripsAndDropsUsersOfMissingSlots() throws {
        let store = CarrierMemoryStore(directory: directory)
        let slot = CarrierSlot(id: 3, centerFrequency: 7.04e6, bandwidth: 500, firstSeen: 1_000, lastSeen: 2_000,
                               starts: [1_000, 1_600], appearances: 2)
        let print = CarrierFingerprint(modulation: .fsk, order: 2)
        let user = CarrierUser(id: 1, name: "Beacon", fingerprint: print, transmissions: 2, firstSeen: 1_000, lastSeen: 2_000)
        let memory = CarrierMemory(savedAt: 2_100, nextSlotID: 9, slots: [slot], users: [3: [user], 4: [user]])
        XCTAssertEqual(memory.users.map(\.slot), [3])
        try store.save(memory, key: "sdrplay/rsp duo")
        XCTAssertEqual(store.url(for: "sdrplay/rsp duo")?.lastPathComponent, "sdrplay_rsp_duo.json")
        let loaded = try XCTUnwrap(store.load(key: "sdrplay/rsp duo"))
        XCTAssertEqual(loaded, memory)
        XCTAssertEqual(loaded.usersBySlot(keeping: [3])[3]?.first?.name, "Beacon")
        XCTAssertNil(store.load(key: "other"))
    }

    func testInventorySettingsAreSaved() async throws {
        var settings = HistorySettings()
        settings.carrierSettings.forgetAfterSeconds = 86_400
        settings.inventoryEnabled = false
        var rule = CarrierSaveRule()
        rule.modulations = [.psk]
        rule.lowerFrequencyHz = 7e6
        settings.carrierSaveRules = [rule]
        settings.eventListMode = .carriers
        let loaded = try JSONDecoder().decode(HistorySettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(loaded, settings)
    }

    func testPNGIsValid() async throws {
        let png = WaterfallPicture.png(width: 2, height: 1, rgb: [255, 0, 0, 0, 255, 0])
        XCTAssertEqual(Array(png.prefix(8)), [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        XCTAssertEqual(WaterfallPicture.crc32(Data("IEND".utf8)), 0xAE42_6082)
        XCTAssertEqual(WaterfallPicture.adler32(Data("Wikipedia".utf8)), 0x11E6_0398)
        XCTAssertEqual(Array(png.suffix(8)), [0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82])
    }
}

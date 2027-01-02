// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTDetect
import SIGINTMeasure
@testable import SIGINTDisplay
import SIGINTOperations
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

    func testStoppingARecordingLeavesASavedNote() async throws {
        let controller = makeController()
        controller.scanReceivers()
        let device = try XCTUnwrap(controller.catalog.first?.devices.first)
        controller.open(device)
        defer { controller.close() }
        try await wait { controller.sideRefresh >= 1 }
        controller.recordFromBuffer(seconds: 1)
        XCTAssertTrue(controller.isRecording)
        XCTAssertNil(controller.savedRecording)
        try await Task.sleep(for: .milliseconds(200))
        controller.stopRecording()
        // The note comes once the buffered second is written out, which a
        // busy machine may still be doing.
        try await wait { controller.savedRecording != nil }
        let saved = try XCTUnwrap(controller.savedRecording)
        XCTAssertEqual(saved, controller.lastRecording)
        for file in StationController.recordingFiles(saved) {
            XCTAssertTrue(FileManager.default.fileExists(atPath: file.path), file.lastPathComponent)
        }
        // A new name needs a new second (names go by the second).
        try await Task.sleep(for: .milliseconds(1_100))
        controller.startRecording()
        XCTAssertNil(controller.savedRecording)
        controller.stopRecording()
    }

    func testFirstLinesRefreshTheSideStrips() async throws {
        let controller = makeController()
        controller.scanReceivers()
        let device = try XCTUnwrap(controller.catalog.first?.devices.first)
        XCTAssertEqual(controller.sideRefresh, 0)
        controller.open(device)
        defer { controller.close() }
        try await wait { controller.sideRefresh >= 1 }
        try await wait { controller.sideRefresh >= 2 }
        let settled = controller.sideRefresh
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(controller.sideRefresh, settled)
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
        // The carrier has to stay up a while before it is listed: about 9 s
        // on the hosted Mac runner with a debug build, so 10 s was too close.
        try await wait(30) { standard() != nil }
        let carrier = try XCTUnwrap(standard())
        try await wait { controller.carrierInfo[carrier.id]?.estimate != nil }
        let info = try XCTUnwrap(controller.carrierInfo[carrier.id])
        XCTAssertEqual(info.estimate?.modulation, .carrier, info.estimate?.reason ?? "")
        XCTAssertEqual(info.user, "A")
        XCTAssertEqual(info.fingerprint?.frequency?.value ?? 0, 10e6, accuracy: 50)
        XCTAssertTrue(controller.detections.recentRecords.contains { $0.kind == .on && $0.transmission == info.transmission })
        // The rule saves its data: narrowed IQ and a picture.
        try await wait(15) { controller.carrierInfo[carrier.id]?.saved != nil }
        let base = try XCTUnwrap(controller.carrierInfo[carrier.id]?.saved)
        XCTAssertTrue(FileManager.default.fileExists(atPath: base.appendingPathExtension("png").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: base.path + ".sigmf-data"))
        // Stopping ends the carriers and logs their ends.
        controller.close()
        XCTAssertTrue(controller.carriers.isEmpty)
        XCTAssertTrue(controller.detections.recentRecords.contains { $0.kind == .off && $0.transmission == info.transmission })
        let counts = controller.carrierCounts(query: CarrierQuery(modulations: [.carrier]), span: 600, window: 600)
        XCTAssertGreaterThanOrEqual(counts.last?.active ?? 0, 1)
    }

    /// Feeds the inventory display lines without a receiver: 2,048 bins over
    /// 2 MHz centered on 10 MHz, with a carrier 20 dB up at 10 MHz when `on`.
    /// Deterministic and independent of how fast the machine is.
    private func feed(_ controller: StationController, seconds: Double, from start: Double, on: Bool) -> Double {
        var state: UInt64 = 7
        var time = start
        for _ in 0 ..< Int(seconds * 10) {
            var line = [Float](repeating: -100, count: 2_048)
            for i in line.indices {
                state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                line[i] += Float(Double(state >> 11) / Double(1 << 53)) * 6 - 3
            }
            if on { for i in 1_023 ... 1_025 { line[i] = -80 } }
            controller.updateCarriers(line, time: time, centerFrequency: 10e6, sampleRate: 2e6)
            time += 0.1
        }
        return time
    }

    /// What the classifier would report for the carrier (it needs raw
    /// signal, which this test does not have).
    private func measureStandard(_ controller: StationController, _ carrier: TrackedCarrier) {
        let print = CarrierFingerprint(modulation: .carrier, frequency: MeasuredValue(10e6, uncertainty: 1, unit: .hertz),
                                       bandwidth: MeasuredValue(carrier.bandwidth, uncertainty: 2_000, unit: .hertz))
        controller.detections.measured(carrier, estimate: ModulationEstimate(modulation: .carrier, reason: "test"), fingerprint: print)
    }

    func testSlotsAndRenamedUsersAreRememberedAcrossLaunches() async throws {
        func standard(_ controller: StationController) -> TrackedCarrier? {
            controller.carriers.first { abs($0.centerFrequency - 10e6) < 5e3 }
        }
        let now = Date().timeIntervalSinceReferenceDate
        let first = makeController()
        first.detections.switchMemory(to: "simulated")
        var time = feed(first, seconds: 3, from: now - 60, on: true)
        let carrier = try XCTUnwrap(standard(first))
        XCTAssertEqual(carrier.status, .new)
        measureStandard(first, carrier)
        XCTAssertEqual(first.carrierInfo[carrier.id]?.user, "A")
        let user = try XCTUnwrap(first.detections.slotUsers[carrier.slotID]?.first)
        first.detections.renameUser(slot: carrier.slotID, user: user.id, to: "Standard")
        time = feed(first, seconds: 5, from: time, on: false)
        XCTAssertNil(standard(first))
        first.saveSession()
        XCTAssertNotNil(first.detections.memory.load(key: "simulated"))

        // Next launch: the same slot, Returning, and the name kept.
        let second = makeController()
        second.detections.switchMemory(to: "simulated")
        XCTAssertEqual(second.detections.slots.count, 1)
        _ = feed(second, seconds: 3, from: time + 10, on: true)
        let again = try XCTUnwrap(standard(second))
        XCTAssertEqual(again.slotID, carrier.slotID)
        XCTAssertEqual(again.status, .returning)
        measureStandard(second, again)
        XCTAssertEqual(second.carrierInfo[again.id]?.user, "Standard")

        // A recording starts with an empty memory and does not overwrite the receiver's.
        second.detections.switchMemory(to: nil)
        XCTAssertEqual(second.detections.slots.count, 0)
        second.detections.switchMemory(to: "simulated")
        XCTAssertEqual(second.detections.slots.count, 1)
        XCTAssertEqual(second.detections.slotUsers[carrier.slotID]?.first?.name, "Standard")

        // Forget All starts the receiver's memory over.
        second.detections.forgetMemory()
        XCTAssertEqual(second.detections.slots.count, second.carriers.count)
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

    /// The defaults are written twice: for the settings file, and for the
    /// part that runs without a window.
    func testDetectionDefaultsMatchTheSettings() async throws {
        XCTAssertEqual(HistorySettings().detections, DetectionSettings())
    }

    func testPNGIsValid() async throws {
        let png = WaterfallPicture.png(width: 2, height: 1, rgb: [255, 0, 0, 0, 255, 0])
        XCTAssertEqual(Array(png.prefix(8)), [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        XCTAssertEqual(WaterfallPicture.crc32(Data("IEND".utf8)), 0xAE42_6082)
        XCTAssertEqual(WaterfallPicture.adler32(Data("Wikipedia".utf8)), 0x11E6_0398)
        XCTAssertEqual(Array(png.suffix(8)), [0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82])
    }
}

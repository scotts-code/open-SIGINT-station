// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(Observation)
import Foundation
import SIGINTDisplay
import SIGINTProfiles
import SIGINTSources
@testable import SIGINTUI
import XCTest

/// The sample pipeline keeps going while the main thread is busy (as when
/// scrolling the waterfall or dragging the tuner).
@MainActor
final class ScrollingPipelineTests: XCTestCase {
    func testMailboxHandsOverLinesInOrderAndSkipsOnlyBeyondCapacity() {
        let mailbox = RowMailbox(capacity: 3)
        func row(_ index: Int) -> WaterfallRow {
            WaterfallRow(powerDB: [0], centerFrequency: 1, sampleRate: 1, sampleIndex: index)
        }
        XCTAssertTrue(mailbox.post(row(1)))
        XCTAssertFalse(mailbox.post(row(2)), "a drain is already pending")
        XCTAssertEqual(mailbox.take().map(\.sampleIndex), [1, 2])
        XCTAssertTrue(mailbox.post(row(3)))
        for i in 4 ... 6 { _ = mailbox.post(row(i)) }
        XCTAssertEqual(mailbox.take().map(\.sampleIndex), [4, 5, 6])
        XCTAssertEqual(mailbox.skippedLines, 1)
    }

    func testPlainRetuneIsToldApartFromOtherChanges() {
        let a = ReceiverSettings(sampleRate: 2e6, centerFrequencyHz: 10e6)
        var b = a
        b.centerFrequencyHz = 11e6
        var c = b
        c.sampleRate = 1e6
        XCTAssertTrue(StationController.differOnlyInFrequency([a], [b]))
        XCTAssertFalse(StationController.differOnlyInFrequency([a], [c]))
        XCTAssertFalse(StationController.differOnlyInFrequency([a], [a]))
        XCTAssertFalse(StationController.differOnlyInFrequency([a], [b, b]))
    }

    func testABusyMainThreadDropsNoSamples() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let controller = StationController(drivers: [SimulatedReceiverDriver()],
                                           profileDirectory: directory.appendingPathComponent("Profiles"),
                                           recordingsDirectory: directory.appendingPathComponent("Recordings"),
                                           historyRows: 64,
                                           sessionURL: directory.appendingPathComponent("session.json"))
        controller.scanReceivers()
        let device = try XCTUnwrap(controller.catalog.first?.devices.first)
        controller.open(device)
        defer { controller.close() }
        let deadline = Date().addingTimeInterval(8)
        while controller.displayHistory.count < 5 {
            guard Date() < deadline else { return XCTFail("no lines") }
            try await Task.sleep(for: .milliseconds(20))
        }
        let before = try XCTUnwrap(controller.bufferedSamples?.upperBound)
        // Hold the main thread for 2 s: longer than the receiver's stream
        // buffer (64 blocks of 20 ms). The processing task used to wait for
        // the main actor on every line, so its stream overflowed.
        holdMainThread(seconds: 2)
        let after = try XCTUnwrap(controller.bufferedSamples?.upperBound)
        XCTAssertGreaterThan(after - before, 1_000_000, "samples kept flowing while the main thread was held")
        XCTAssertEqual(controller.capture.status().dropped, 0)
        // The lines that arrived meanwhile are delivered once it is free.
        let lines = controller.displayHistory.count
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertGreaterThan(controller.displayHistory.count, lines)
    }

    private func holdMainThread(seconds: Double) {
        Thread.sleep(forTimeInterval: seconds)
    }
}
#endif

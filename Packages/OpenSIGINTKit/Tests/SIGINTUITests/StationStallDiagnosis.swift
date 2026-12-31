// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import SIGINTAudio
import SIGINTSources
@testable import SIGINTUI
import XCTest

/// TEMPORARY: measures why the sound falls behind on GitHub's Macs while the
/// display is held up. Prints only; removed before this branch merges.
@MainActor
final class StationStallDiagnosisTests: XCTestCase {
    func testANoStall() async throws { try await run("no stall", nil) }
    func testBStall() async throws { try await run("0.4 s stall", { Thread.sleep(forTimeInterval: 0.4) }) }
    func testCShortStall() async throws { try await run("0.05 s stall", { Thread.sleep(forTimeInterval: 0.05) }) }

    /// The display runs freely; something else holds one thread of Swift's pool.
    func testDPoolThreadHeld() async throws {
        let holder = Task.detached(priority: .userInitiated) {
            while !Task.isCancelled {
                Thread.sleep(forTimeInterval: 0.4)
                await Task.yield()
            }
        }
        defer { holder.cancel() }
        try await run("pool thread held", nil)
    }

    private func run(_ name: String, _ stall: (@Sendable () -> Void)?) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        var mark = Date(), cpu = clock()
        func phase(_ what: String) {
            let wall = Date().timeIntervalSince(mark), used = Double(clock() - cpu) / Double(CLOCKS_PER_SEC)
            print("STALL \(name) | \(what): \(String(format: "%.2f s, %.2f cores", wall, used / max(wall, 0.001)))")
            fflush(stdout)
            mark = Date()
            cpu = clock()
        }
        let controller = StationController(drivers: [SimulatedReceiverDriver()], profileDirectory: directory.appendingPathComponent("P"),
                                           recordingsDirectory: directory.appendingPathComponent("R"), historyRows: 64,
                                           sessionURL: directory.appendingPathComponent("s.json"))
        controller.beforeDisplayBlock = stall
        controller.scanReceivers()
        controller.open(try XCTUnwrap(controller.catalog.first?.devices.first))
        phase("open")
        while controller.capture.sampleRange(channel: 0) == nil { try await Task.sleep(for: .milliseconds(20)) }
        phase("first samples")
        controller.audio.output = .fileOnly
        controller.setAudioEnabled(true)
        while controller.audioTotals.received == 0 { try await Task.sleep(for: .milliseconds(20)) }
        phase("first sound")
        let rate = try XCTUnwrap(controller.displayedSettings?.sampleRate)
        for _ in 0 ..< 8 {
            let heard = controller.audioTotals.received, passed = controller.skippedSoundSamples
            let end = try XCTUnwrap(controller.capture.sampleRange(channel: 0)?.upperBound)
            try await Task.sleep(for: .seconds(1))
            let stream = Double(try XCTUnwrap(controller.capture.sampleRange(channel: 0)?.upperBound) - end) / rate
            phase(String(format: "1 s wait (stream %.2f, sound %.2f, skipped %.2f)", stream,
                         Double(controller.audioTotals.received - heard) / 48_000, Double(controller.skippedSoundSamples - passed) / rate))
        }
        controller.close()
        phase("close")
    }
}
#endif

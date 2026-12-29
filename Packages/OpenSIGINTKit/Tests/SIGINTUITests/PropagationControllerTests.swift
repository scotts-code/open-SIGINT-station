// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import SIGINTPropagation
@testable import SIGINTUI
import XCTest

/// Answers every feed with an empty list and counts requests.
private final class CountingTransport: FeedTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var requests: Int { lock.withLock { count } }

    func get(_ url: URL, ifModifiedSince: String?) async throws -> FeedResponse {
        lock.withLock { count += 1 }
        let body = url.absoluteString.contains("stations")
            ? #"[{"station":{"name":"Test Station","code":"TT000"},"time":"2026-12-12T22:10:05","fof2":7.5,"mufd":24.0}]"#
            : "[]"
        return FeedResponse(status: 200, data: Data(body.utf8))
    }
}

@MainActor
final class PropagationControllerTests: XCTestCase {
    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("oss-propctl-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func wait(_ timeout: Double = 5, until condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else { return XCTFail("timed out") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    func testOffByDefaultThenFetchesAndRemembersSettings() async throws {
        let transport = CountingTransport()
        let controller = PropagationController(directory: directory, transport: transport)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertFalse(controller.settings.enabled)
        XCTAssertEqual(transport.requests, 0, "nothing is downloaded until turned on")

        controller.settings.enabled = true
        try await wait { controller.archive.stations.count == 1 }
        XCTAssertEqual(transport.requests, PropagationFeed.allCases.count)
        controller.settings.station = "TT000"
        try await wait { controller.archive.ionosonde.count == 1 }
        XCTAssertEqual(controller.stationName, "Test Station")

        let reopened = PropagationController(directory: directory, transport: transport)
        XCTAssertTrue(reopened.settings.enabled)
        XCTAssertEqual(reopened.settings.station, "TT000")
        try await wait { reopened.archive.stations.count == 1 }
        reopened.settings.enabled = false
        controller.settings.enabled = false
    }

    func testStationControllerKeepsPropagationOff() async throws {
        let station = StationController(drivers: [], profileDirectory: directory.appendingPathComponent("Profiles"),
                                        recordingsDirectory: directory.appendingPathComponent("Recordings"),
                                        historyRows: 16, sessionURL: directory.appendingPathComponent("session.json"))
        XCTAssertFalse(station.propagation.settings.enabled)
        XCTAssertTrue(station.propagation.notes(at: Date()).isEmpty)
    }
}
#endif

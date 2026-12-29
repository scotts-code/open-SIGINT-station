// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import SIGINTMeasure
import SIGINTSources
@testable import SIGINTUI
import XCTest

@MainActor
final class AnalysisSessionTests: XCTestCase {
    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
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

    private func setUpAnalysis(_ controller: StationController) {
        let a = controller.placeMarker(MeasureMarker(frequency: 7.074e6))
        controller.renameMarker(id: a.id, to: "FT8")
        controller.setMarkerLocked(id: a.id, true)
        _ = controller.placeMarker(MeasureMarker(frequency: 7.0475e6))
        controller.analysisBand.mode = .manual(lower: 7.07e6, upper: 7.08e6)
        controller.addBackgroundZone(7.01e6 ... 7.02e6)
    }

    func testSaveAndOpenRestoresAnalysisButLaunchDoesNot() async throws {
        let first = makeController()
        setUpAnalysis(first)
        XCTAssertTrue(first.hasAnalysisWorthSaving)
        XCTAssertEqual(first.availableAnalysisElements.intersection([.markers, .analysisBand, .backgroundZones]),
                       [.markers, .analysisBand, .backgroundZones])
        let url = try first.saveAnalysis(name: "40 m FT8", elements: Set(AnalysisElement.allCases), notes: "Busy evening")
        XCTAssertEqual(url.lastPathComponent, "40 m FT8.analysis.json")
        first.saveSession()

        // The global session file holds none of it.
        let session = try String(contentsOf: directory.appendingPathComponent("session.json"), encoding: .utf8)
        XCTAssertFalse(session.contains("7010000"), session)
        XCTAssertFalse(session.contains("analysisBand"), session)
        XCTAssertTrue(session.contains("lastAnalysis"))

        let second = makeController()
        XCTAssertTrue(second.markers.isEmpty)
        XCTAssertEqual(second.analysisBand.mode, .auto)
        XCTAssertTrue(second.historySettings.backgroundZones.isEmpty)
        XCTAssertEqual(second.continueAnalysisOffer?.name, "40 m FT8")
        XCTAssertEqual(second.lastAnalysisFile, "40 m FT8.analysis.json")

        second.restoreLastAnalysis()
        XCTAssertEqual(second.markers.map(\.name), ["FT8", "A"])
        XCTAssertEqual(second.markers.map(\.locked), [true, false])
        XCTAssertEqual(second.markers.first?.frequency, 7.074e6)
        XCTAssertEqual(second.analysisBand.mode, .manual(lower: 7.07e6, upper: 7.08e6))
        XCTAssertEqual(second.historySettings.backgroundZones, [7.01e6 ... 7.02e6])
        XCTAssertEqual(second.currentAnalysisName, "40 m FT8")
        XCTAssertEqual(second.currentAnalysisNotes, "Busy evening")
        XCTAssertNil(second.continueAnalysisOffer)
    }

    func testOnlyChosenElementsAreSavedAndRestored() async throws {
        let controller = makeController()
        setUpAnalysis(controller)
        let url = try controller.saveAnalysis(name: "Markers only", elements: [.markers])
        let saved = try AnalysisLibrary(directory: url.deletingLastPathComponent()).load(url)
        XCTAssertEqual(saved.elements, [.markers])
        XCTAssertNil(saved.analysisBand)

        let other = makeController()
        try other.openAnalysis(url: url, elements: [])
        XCTAssertTrue(other.markers.isEmpty)
        try other.openAnalysis(url: url)
        XCTAssertEqual(other.markers.count, 2)
        XCTAssertEqual(other.analysisBand.mode, .auto)
    }

    func testQuitSnapshotIsKeptUnlessSavedFromThePanel() async throws {
        let controller = makeController()
        setUpAnalysis(controller)
        controller.saveQuitSnapshot()
        controller.refreshAnalyses()
        XCTAssertEqual(controller.analyses.map(\.automatic), [true])
        XCTAssertEqual(controller.analyses.first?.name, AnalysisLibrary.automaticName)

        // A named save at quit makes the snapshot unnecessary.
        let other = makeController()
        XCTAssertEqual(other.continueAnalysisOffer?.automatic, true)
        try other.openAnalysis(url: try XCTUnwrap(other.analysisToContinue?.url))
        XCTAssertEqual(other.markers.count, 2)
        XCTAssertNil(other.currentAnalysisName, "the snapshot is not a named analysis")
        try other.saveAnalysis(name: "Named", elements: [.markers])
        XCTAssertFalse(other.quitSnapshotNeeded)
        let before = try Data(contentsOf: AnalysisLibrary(directory: directory.appendingPathComponent("Analyses")).automaticURL)
        other.markers = []
        other.saveQuitSnapshot()
        let after = try Data(contentsOf: AnalysisLibrary(directory: directory.appendingPathComponent("Analyses")).automaticURL)
        XCTAssertEqual(before, after)
    }

    func testDeclinedAnalysisIsNotOfferedAgainUntilSavedAgain() async throws {
        let first = makeController()
        setUpAnalysis(first)
        try first.saveAnalysis(name: "Older", elements: [.markers])
        let url = try first.saveAnalysis(name: "Declined", elements: [.markers])
        let library = AnalysisLibrary(directory: url.deletingLastPathComponent())
        var saved = try library.load(url)
        saved.modified = Date(timeIntervalSinceNow: 60)
        try library.save(saved)

        let second = makeController()
        XCTAssertEqual(second.continueAnalysisOffer?.name, "Declined")
        second.declineContinueAnalysis()
        XCTAssertNil(second.continueAnalysisOffer)
        second.saveSession()

        // Not offered at the next launch, nor is the older one, but the menu still has it.
        let third = makeController()
        XCTAssertNil(third.continueAnalysisOffer)
        XCTAssertEqual(third.analysisToContinue?.name, "Declined")
        third.saveSession()
        XCTAssertNil(makeController().continueAnalysisOffer)

        // A newer save of it is new work, so it is offered.
        saved.modified = Date(timeIntervalSinceNow: 120)
        try library.save(saved)
        XCTAssertEqual(makeController().continueAnalysisOffer?.name, "Declined")
    }

    func testDeleteRemovesTheFileAndTheOffer() async throws {
        let controller = makeController()
        setUpAnalysis(controller)
        try controller.saveAnalysis(name: "Gone", elements: [.markers])
        let summary = try XCTUnwrap(controller.analyses.first)
        controller.continueAnalysisOffer = summary
        controller.deleteAnalysis(summary)
        XCTAssertTrue(controller.analyses.isEmpty)
        XCTAssertNil(controller.continueAnalysisOffer)
        XCTAssertNil(controller.lastAnalysisFile)
        XCTAssertFalse(FileManager.default.fileExists(atPath: summary.url.path))
    }

    func testFormatIsVersionedAndToleratesUnknownOrBrokenParts() async throws {
        var session = AnalysisSession(name: "Test", created: Date(timeIntervalSince1970: 1_800_000_000))
        session.markers = [.init(name: "A", frequencyHz: 10e6, locked: false)]
        let data = try AnalysisSession.encoder().encode(session)
        let text = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertTrue(text.contains("\"format\" : \"open-SIGINT-station analysis\""))
        XCTAssertTrue(text.contains("\"version\" : 1"))
        XCTAssertTrue(text.contains("2027-01-15T08:00:00Z"))

        let newer = """
        {"format": "open-SIGINT-station analysis", "version": 9, "name": "Future",
         "markers": [{"name": "A", "frequencyHz": 1e6, "pinned": true}],
         "analysisBand": {"mode": 3}, "somethingNew": {"x": 1}}
        """
        let decoded = try AnalysisSession.decoder().decode(AnalysisSession.self, from: Data(newer.utf8))
        XCTAssertTrue(decoded.isNewerFormat)
        XCTAssertEqual(decoded.markers?.count, 1)
        XCTAssertNil(decoded.analysisBand, "a part written differently is skipped")
        XCTAssertEqual(decoded.elements, [.markers])

        let foreign = #"{"format": "something else", "name": "X"}"#
        XCTAssertThrowsError(try AnalysisSession.decoder().decode(AnalysisSession.self, from: Data(foreign.utf8)))
    }

    func testRecordingPathHidesTheHomeFolder() async {
        let home = URL(fileURLWithPath: "/Users/example")
        let inside = AnalysisSession.Recording(url: URL(fileURLWithPath: "/Users/example/Recordings/wwv.sigmf-meta"), home: home)
        XCTAssertEqual(inside.path, "~/Recordings/wwv.sigmf-meta")
        XCTAssertEqual(inside.url(home: home).path, "/Users/example/Recordings/wwv.sigmf-meta")
        XCTAssertEqual(inside.fileName, "wwv.sigmf-meta")
        let outside = AnalysisSession.Recording(url: URL(fileURLWithPath: "/Volumes/Data/x.sigmf-meta"), home: home)
        XCTAssertEqual(outside.path, "/Volumes/Data/x.sigmf-meta")
        let lookalike = AnalysisSession.Recording(url: URL(fileURLWithPath: "/Users/username/x.sigmf-meta"), home: home)
        XCTAssertEqual(lookalike.path, "/Users/username/x.sigmf-meta")
    }

    func testFileNamesStayInTheFolder() async {
        XCTAssertEqual(AnalysisLibrary.fileName(for: "../../etc/passwd"), "______etc_passwd.analysis.json")
        XCTAssertEqual(AnalysisLibrary.fileName(for: "  "), "Untitled.analysis.json")
        XCTAssertEqual(AnalysisLibrary.fileName(for: "last-session"), "Untitled.analysis.json")
        XCTAssertEqual(AnalysisLibrary.fileName(for: "20 m WSPR"), "20 m WSPR.analysis.json")
    }

    func testZoomWaitsForACaptureThatCoversIt() async throws {
        let controller = makeController()
        var session = AnalysisSession(name: "Zoom")
        session.view = .init(lowerHz: 9.9e6, upperHz: 10.1e6)
        controller.apply(session, elements: [.view])
        XCTAssertNotNil(controller.pendingAnalysisView, "no capture yet")
        guard let device = controller.catalog.flatMap(\.devices).first ?? {
            controller.scanReceivers()
            return controller.catalog.flatMap(\.devices).first
        }() else { return XCTFail("no simulated receiver") }
        controller.open(device)
        defer { controller.close() }
        let deadline = Date().addingTimeInterval(10)
        while controller.captureRate == 0, Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        let center = try XCTUnwrap(controller.captureCenter)
        if (9.9e6 ... 10.1e6).contains(center) {
            XCTAssertNil(controller.pendingAnalysisView)
            XCTAssertEqual(controller.viewport.visible.lowerBound, 9.9e6, accuracy: 1)
            XCTAssertEqual(controller.viewport.visible.upperBound, 10.1e6, accuracy: 1)
        }
    }
}
#endif

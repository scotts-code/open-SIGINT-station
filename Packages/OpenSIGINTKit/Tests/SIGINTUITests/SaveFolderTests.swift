// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
@testable import SIGINTOperations
import SIGINTSources
@testable import SIGINTUI
import XCTest

@MainActor
final class SaveFolderTests: XCTestCase {
    private var directory: URL!
    private var home: URL { directory.appendingPathComponent("home", isDirectory: true) }
    private var library: URL { directory.appendingPathComponent("Library/Recordings", isDirectory: true) }
    private var record: URL { directory.appendingPathComponent("save-folder.json") }

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func inspector(ubiquitous: String? = nil) -> SaveFolderInspector {
        SaveFolderInspector(home: home, isUbiquitous: { $0.lastPathComponent == ubiquitous })
    }

    private func makeFolder(ubiquitous: String? = nil) -> SaveFolder {
        SaveFolder(libraryRecordings: library, fileURL: record, inspector: inspector(ubiquitous: ubiquitous))
    }

    private func makeController() -> StationController {
        StationController(drivers: [SimulatedReceiverDriver()],
                          profileDirectory: directory.appendingPathComponent("Profiles"),
                          recordingsDirectory: library, historyRows: 64,
                          sessionURL: directory.appendingPathComponent("Session/session.json"))
    }

    private func write(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    // MARK: Recognizing folders

    func testSyncServicesAreRecognized() async throws {
        let check = inspector()
        func service(_ path: String) -> String? { check.syncService(for: home.appendingPathComponent(path)) }
        XCTAssertEqual(service("Library/Mobile Documents/com~apple~CloudDocs/SIGINT"), "iCloud Drive")
        XCTAssertEqual(service("Library/CloudStorage/GoogleDrive-someone/My Drive"), "Google Drive")
        XCTAssertEqual(service("Library/CloudStorage/OneDrive-Personal"), "OneDrive")
        XCTAssertEqual(service("Library/CloudStorage/NewService-x"), "NewService")
        XCTAssertEqual(service("Dropbox/SIGINT"), "Dropbox")
        XCTAssertEqual(service("Dropbox (Personal)/SIGINT"), "Dropbox")
        XCTAssertNil(service("Boxes"))
        XCTAssertNil(service("SIGINT Station"))
        XCTAssertNil(service("Documents/SIGINT"))
    }

    func testDocumentsCountsAsSyncedOnlyWhenICloudHasIt() async throws {
        try FileManager.default.createDirectory(at: home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs/Documents"),
                                                withIntermediateDirectories: true)
        XCTAssertEqual(inspector().syncService(for: home.appendingPathComponent("Documents/SIGINT")), "iCloud Drive")
        XCTAssertNil(inspector().syncService(for: home.appendingPathComponent("Desktop/SIGINT")))
        // iCloud's own mark on a folder further up.
        XCTAssertEqual(inspector(ubiquitous: "Shared").syncService(for: home.appendingPathComponent("Shared/a/b")), "iCloud Drive")
    }

    func testGitRepositoryIsAConcern() async throws {
        let inside = home.appendingPathComponent("clone/Recordings")
        try FileManager.default.createDirectory(at: home.appendingPathComponent("clone/.git"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: inside, withIntermediateDirectories: true)
        XCTAssertEqual(makeFolder().concerns(for: inside), [.gitRepository("clone")])
        XCTAssertEqual(makeFolder().concerns(for: makeFolder().suggestion), [])
    }

    // MARK: Choosing and falling back

    func testUnansweredUsesLibraryAndChoiceIsRemembered() async throws {
        let folder = makeFolder()
        XCTAssertFalse(folder.isDecided)
        XCTAssertEqual(folder.recordingsDirectory, library)
        XCTAssertNil(folder.analysesDirectory)
        try folder.choose(folder.suggestion)
        XCTAssertEqual(folder.recordingsDirectory.path, home.appendingPathComponent("SIGINT Station/Recordings").path)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.suggestion.path), [], "the write test left a file")

        let again = makeFolder()
        XCTAssertEqual(again.recordingsDirectory.path, folder.recordingsDirectory.path)
        again.keepLibrary()
        XCTAssertEqual(again.recordingsDirectory, library)
        XCTAssertTrue(makeFolder().isDecided)
    }

    func testMissingFolderFallsBackAndIsNotMadeAgain() async throws {
        let folder = makeFolder()
        let chosen = home.appendingPathComponent("Files", isDirectory: true)
        try folder.choose(chosen)
        // Deleted, not renamed: a bookmark would follow a rename.
        try FileManager.default.removeItem(at: chosen)
        folder.refresh()
        XCTAssertEqual(folder.problem, .missing(disk: nil))
        XCTAssertEqual(folder.recordingsDirectory, library)
        XCTAssertFalse(exists(chosen))
        XCTAssertNotNil(folder.problemMessage)
        try FileManager.default.createDirectory(at: chosen, withIntermediateDirectories: true)
        folder.refresh()
        XCTAssertNil(folder.problem)
        XCTAssertEqual(folder.recordingsDirectory.path, chosen.appendingPathComponent("Recordings").path)
    }

    func testMissingDiskIsNamed() async throws {
        let saved = SaveFolderRecord(choice: .folder, path: "/Volumes/No Such Disk/SIGINT")
        try JSONEncoder().encode(saved).write(to: record)
        let folder = makeFolder()
        XCTAssertEqual(folder.problem, .missing(disk: "No Such Disk"))
        XCTAssertEqual(folder.recordingsDirectory, library)
    }

    func testFolderThatBecomesSyncedIsNotUsedUntilAccepted() async throws {
        let chosen = home.appendingPathComponent("Shared", isDirectory: true)
        try makeFolder().choose(chosen)
        let synced = makeFolder(ubiquitous: "Shared")
        XCTAssertEqual(synced.problem, .nowSynced(service: "iCloud Drive"))
        XCTAssertEqual(synced.recordingsDirectory, library)
        // Choosing it again, after the warning, accepts it.
        try synced.choose(chosen)
        XCTAssertNil(synced.problem)
        XCTAssertNil(makeFolder(ubiquitous: "Shared").problem)
    }

    // MARK: Moving

    func testMovesAreAllOrNothingAndNeverOverwrite() async throws {
        let a = library.appendingPathComponent("a"), b = library.appendingPathComponent("b")
        let out = home.appendingPathComponent("out")
        try write("a", to: a)
        try write("b", to: b)
        try write("other", to: out.appendingPathComponent("b"))
        let moves = [SaveFolder.Move(from: a, to: out.appendingPathComponent("a")), SaveFolder.Move(from: b, to: out.appendingPathComponent("b"))]
        XCTAssertThrowsError(try SaveFolder.perform(moves))
        XCTAssertTrue(exists(a) && exists(b))
        XCTAssertEqual(try String(contentsOf: out.appendingPathComponent("b"), encoding: .utf8), "other")
        // The second source is gone: the first goes back.
        try FileManager.default.removeItem(at: b)
        try FileManager.default.removeItem(at: out.appendingPathComponent("b"))
        XCTAssertThrowsError(try SaveFolder.perform(moves))
        XCTAssertTrue(exists(a))
        XCTAssertFalse(exists(out.appendingPathComponent("a")))
    }

    // MARK: In the station

    func testFirstSaveAsksThenMovesOnlyThatFile() async throws {
        let controller = makeController()
        let older = library.appendingPathComponent("rec_old_100kHz.sigmf-meta")
        try write("old", to: older)
        let base = library.appendingPathComponent("rec_new_100.5kHz")
        for file in StationController.recordingFiles(base) { try write("new", to: file) }

        // Without a window nothing asks.
        controller.savedRecording = base
        XCTAssertFalse(controller.showingSaveFolder)

        controller.saveFolder.asksAtFirstSave = true
        controller.savedRecording = base
        XCTAssertTrue(controller.showingSaveFolder)
        XCTAssertEqual(controller.saveFolder.justSaved, [base])

        let chosen = home.appendingPathComponent("Files", isDirectory: true)
        let landed = try await controller.chooseSaveFolder(chosen)
        let moved = try XCTUnwrap(controller.savedRecording)
        XCTAssertEqual(landed, [moved])
        XCTAssertEqual(StationController.fileToReveal(moved), StationController.recordingFiles(moved)[0])
        XCTAssertEqual(moved.path, chosen.appendingPathComponent("Recordings/rec_new_100.5kHz").path)
        for file in StationController.recordingFiles(moved) { XCTAssertTrue(exists(file)) }
        for file in StationController.recordingFiles(base) { XCTAssertFalse(exists(file)) }
        XCTAssertTrue(exists(older), "files from before stay")

        // Answered: no more questions.
        controller.showingSaveFolder = false
        controller.savedRecording = moved
        XCTAssertFalse(controller.showingSaveFolder)
        XCTAssertEqual(try controller.newRecordingURL().deletingLastPathComponent().path, chosen.appendingPathComponent("Recordings").path)
    }

    func testRadarResultsMoveTogether() async throws {
        let controller = makeController()
        controller.saveFolder.asksAtFirstSave = true
        let names = ["radar_1_10450kHz.csv", "radar_1_10450kHz.json", "radar_1_10450kHz.observations.json"]
        for name in names + ["radar_0_10450kHz.csv"] { try write(name, to: library.appendingPathComponent(name)) }
        let csv = library.appendingPathComponent(names[0])
        controller.radar.lastExport = csv
        controller.offerSaveFolder(for: csv)
        let chosen = home.appendingPathComponent("Files", isDirectory: true)
        try await controller.chooseSaveFolder(chosen)
        let recordings = chosen.appendingPathComponent("Recordings")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: recordings.path).sorted(), names)
        XCTAssertEqual(controller.radar.lastExport?.path, recordings.appendingPathComponent(names[0]).path)
        XCTAssertTrue(exists(library.appendingPathComponent("radar_0_10450kHz.csv")))
    }

    func testResetToDefaultsLeavesTheSaveFolderAlone() async throws {
        let controller = makeController()
        let chosen = home.appendingPathComponent("Files", isDirectory: true)
        try await controller.chooseSaveFolder(chosen)
        controller.historySettings.carrierStorageLimitMB = 500
        for area in SettingArea.allCases { controller.resetToDefaults(area) }
        XCTAssertEqual(controller.saveFolder.chosen?.path, chosen.path)
        XCTAssertEqual(controller.recordingsDirectory.path, chosen.appendingPathComponent("Recordings").path)
    }

    func testAFileThatCannotMoveIsReportedWhereItIs() async throws {
        let controller = makeController()
        controller.saveFolder.asksAtFirstSave = true
        let csv = library.appendingPathComponent("radar_1.csv")
        let chosen = home.appendingPathComponent("Files", isDirectory: true)
        try write("new", to: csv)
        try write("other", to: chosen.appendingPathComponent("Recordings/radar_1.csv"))
        controller.offerSaveFolder(for: csv)
        let landed = try await controller.chooseSaveFolder(chosen)
        XCTAssertEqual(landed, [csv])
        XCTAssertTrue(exists(csv))
        XCTAssertNotNil(controller.errorMessage)
        XCTAssertEqual(StationController.fileToReveal(csv), csv)
    }

    func testRecordingsAreCountedOnceEvenAfterMoving() async throws {
        let controller = makeController()
        controller.saveFolder.asksAtFirstSave = true
        XCTAssertNil(controller.sessionRecordings.summary)
        let base = library.appendingPathComponent("rec_1")
        for file in StationController.recordingFiles(base) { try write(String(repeating: "x", count: 32_000), to: file) }
        controller.savedRecording = base
        try await controller.chooseSaveFolder(home.appendingPathComponent("Files", isDirectory: true))
        XCTAssertNotEqual(controller.savedRecording, base)
        XCTAssertEqual(controller.sessionRecordings.summary, "1 this session · 32 KB")
        let night = library.appendingPathComponent("rec_night")
        controller.saveFolder.unattended.insert(night)
        controller.savedRecording = night
        XCTAssertEqual(controller.sessionRecordings.summary, "1 this session + 1 scheduled · 32 KB")
        XCTAssertEqual(SessionRecordings.size(1_234_000_000), "1.2 GB")
        XCTAssertEqual(SessionRecordings.size(207_700_000), "208 MB")
    }

    func testScheduledRecordingNeverAsks() async throws {
        let controller = makeController()
        controller.saveFolder.asksAtFirstSave = true
        let base = library.appendingPathComponent("rec_night")
        controller.saveFolder.unattended.insert(base)
        controller.savedRecording = base
        XCTAssertFalse(controller.showingSaveFolder)
        XCTAssertTrue(controller.saveFolder.justSaved.isEmpty)
    }

    func testAnalysesInBothFoldersAreListedAndReplacedInPlace() async throws {
        let controller = makeController()
        let old = try controller.saveAnalysis(name: "Old", elements: [.notes], notes: "1")
        let chosen = home.appendingPathComponent("Files", isDirectory: true)
        try await controller.chooseSaveFolder(chosen)
        XCTAssertTrue(exists(old), "not offered, so not moved")
        let new = try controller.saveAnalysis(name: "New", elements: [.notes], notes: "2")
        XCTAssertEqual(new.deletingLastPathComponent().path, chosen.appendingPathComponent("Analyses").path)
        XCTAssertEqual(try controller.saveAnalysis(name: "Old", elements: [.notes], notes: "3").path, old.path)
        XCTAssertEqual(Set(controller.analyses.map(\.name)), ["Old", "New"])
    }

    func testAnalysisSavedFromThePanelMovesAfterThePanelCloses() async throws {
        let controller = makeController()
        controller.saveFolder.asksAtFirstSave = true
        controller.showingSaveAnalysis = true
        let url = try controller.saveAnalysis(name: "First", elements: [.notes], notes: "1")
        XCTAssertFalse(controller.showingSaveFolder, "one sheet at a time")
        controller.showingSaveAnalysis = false
        controller.askWaitingSaveFolderQuestion()
        XCTAssertTrue(controller.showingSaveFolder)
        let chosen = home.appendingPathComponent("Files", isDirectory: true)
        try await controller.chooseSaveFolder(chosen)
        XCTAssertFalse(exists(url))
        // A folder listing on the Mac says /private/var for /var.
        XCTAssertEqual(controller.analyses.map { $0.url.resolvingSymlinksInPath().path },
                       [chosen.appendingPathComponent("Analyses/First.analysis.json").resolvingSymlinksInPath().path])
    }

    func testRecordingGoesToLibraryWhileTheFolderIsAway() async throws {
        let controller = makeController()
        let chosen = home.appendingPathComponent("Files", isDirectory: true)
        try await controller.chooseSaveFolder(chosen)
        try FileManager.default.removeItem(at: chosen)
        XCTAssertEqual(try controller.newRecordingURL().deletingLastPathComponent().path, library.path)
        XCTAssertTrue(controller.errorMessage?.contains("Library") == true)
        // Said once, not at every save.
        controller.errorMessage = nil
        _ = try controller.newRecordingURL()
        XCTAssertNil(controller.errorMessage)
    }

    func testCarrierCleanupLeavesOtherFilesAlone() async throws {
        let controller = makeController()
        try write(String(repeating: "x", count: 4_096), to: controller.carrierDataDirectory.appendingPathComponent("my notes.txt"))
        try write(String(repeating: "x", count: 4_096), to: controller.carrierDataDirectory.appendingPathComponent("carrier_1_100.000kHz.png"))
        controller.historySettings.carrierStorageLimitMB = 0
        controller.detections.enforceStorageLimit(in: controller.carrierDataDirectory)
        let left = try FileManager.default.contentsOfDirectory(atPath: controller.carrierDataDirectory.path)
        XCTAssertEqual(left, ["my notes.txt"])
    }
}

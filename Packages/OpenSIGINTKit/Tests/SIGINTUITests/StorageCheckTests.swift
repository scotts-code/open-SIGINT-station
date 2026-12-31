// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTOperations
import SIGINTSources
@testable import SIGINTUI
import XCTest

@MainActor
final class StorageCheckTests: XCTestCase {
    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testAHardDiskIsRatedByTheSampleRate() async {
        XCTAssertEqual(StorageCheck.rating(measured: 120e6, sampleRate: 2e6), .ok)
        XCTAssertEqual(StorageCheck.rating(measured: 120e6, sampleRate: 10e6), .tight)
        XCTAssertEqual(StorageCheck.rating(measured: 120e6, sampleRate: 20e6), .tooSlow)
    }

    func testWords() async {
        XCTAssertEqual(StorageCheck.speed(StorageCheck.streamRate(sampleRate: 2e6)), "16 MB/s")
        XCTAssertEqual(StorageCheck.speed(5.04e9), "5,040 MB/s")
        XCTAssertEqual(StorageCheck.speed(1e6), "1.0 MB/s")
        XCTAssertEqual(StorageCheck.length(30), "under a minute")
        XCTAssertEqual(StorageCheck.length(268), "about 4 min")
        XCTAssertEqual(StorageCheck.length(95 * 60), "about 1 h 35 min")
        XCTAssertEqual(StorageCheck.length(12.7 * 3_600), "about 12 h")
        // 225 GB free, 5 GB of it kept.
        let home = DriveSpace(free: 225e9, total: 1e12, isHomeDrive: true)
        XCTAssertEqual(StorageCheck.length(home.recordingTime(sampleRate: 2e6).seconds), "about 3 h 49 min")
        XCTAssertEqual(home.reserveText, "5 GB")
        XCTAssertEqual(DriveSpace(free: 1, total: 8e9, isHomeDrive: false).reserveText, "0.8 GB")
    }

    func testTheClockKeepsItsWidth() async {
        XCTAssertEqual(RecordingLabel.clock(0), "0:00:00")
        XCTAssertEqual(RecordingLabel.clock(59.9), "0:00:59")
        XCTAssertEqual(RecordingLabel.clock(3_723), "1:02:03")
    }

    func testTimeAndSizeWhileRecording() async {
        XCTAssertEqual(RecordingLabel.progress(seconds: 12, bytesPerSecond: 16e6), "0:00:12 · 192 MB")
        XCTAssertEqual(RecordingLabel.progress(seconds: 90, bytesPerSecond: RecordingLabel.audioBytesPerSecond), "0:01:30 · 9 MB")
        XCTAssertNil(RecordingLabel.indicator(iq: false, audio: false))
        XCTAssertEqual(RecordingLabel.indicator(iq: true, audio: true)?.text, "Recording")
        XCTAssertEqual(RecordingLabel.indicator(iq: false, audio: true)?.text, "Recording audio")
    }

    func testRecordingTimeKeepsAReserveAndMindsTheFormat() async {
        var drive = DriveSpace(free: 5e9 + 57.6e9, total: 500e9, isHomeDrive: true)
        XCTAssertEqual(drive.recordingTime(sampleRate: 2e6).seconds, 3_600, accuracy: 1)
        drive.free = 1e9
        XCTAssertEqual(drive.recordingTime(sampleRate: 2e6).seconds, 0)
        let stick = DriveSpace(free: 60e9, total: 64e9, isHomeDrive: false, fileLimit: 4_294_967_295)
        XCTAssertTrue(stick.recordingTime(sampleRate: 2e6).limitedByFormat)
        XCTAssertEqual(stick.recordingTime(sampleRate: 2e6).seconds, 268, accuracy: 1)
        XCTAssertEqual(stick.reserve, 2e9)
        XCTAssertEqual(DriveSpace(free: 1, total: 8e9, isHomeDrive: false).reserve, 0.8e9)
    }

    func testMeasuringLeavesNothingBehind() async throws {
        let speed = try StorageCheck.measureWriteSpeed(in: directory, seconds: 0.1, maximumBytes: 16 << 20)
        XCTAssertGreaterThan(speed, 0)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [])
        // A folder still to be made is on its parent's drive.
        XCTAssertGreaterThan(try XCTUnwrap(DriveSpace.read(at: directory.appendingPathComponent("a/b"))).total, 0)
    }

    func testRecordingStopsBeforeTheDriveIsFull() async throws {
        let controller = StationController(drivers: [SimulatedReceiverDriver()],
                                           profileDirectory: directory.appendingPathComponent("Profiles"),
                                           recordingsDirectory: directory.appendingPathComponent("Recordings"), historyRows: 16,
                                           sessionURL: directory.appendingPathComponent("Session/session.json"))
        controller.scanReceivers()
        controller.open(try XCTUnwrap(controller.catalog.first?.devices.first))
        defer { controller.close() }
        controller.startRecording()
        XCTAssertTrue(controller.isRecording)
        controller.stopRecordingIfFull(DriveSpace(free: 100e9, total: 500e9, isHomeDrive: true))
        XCTAssertTrue(controller.isRecording)
        controller.stopRecordingIfFull(DriveSpace(free: 5.01e9, total: 500e9, isHomeDrive: true))
        XCTAssertFalse(controller.isRecording)
        XCTAssertTrue(controller.errorMessage?.contains("almost full") == true)
        let saved = try XCTUnwrap(controller.lastRecording)
        for file in StationController.recordingFiles(saved) { XCTAssertTrue(FileManager.default.fileExists(atPath: file.path)) }
    }

    /// Nobody is there to start another recording: at a FAT32 drive's limit a
    /// session goes on in a new file, and on a full drive it ends for good.
    func testAScheduledRecordingGoesOnInANewFileButNotOnAFullDrive() async throws {
        let controller = StationController(drivers: [SimulatedReceiverDriver()],
                                           profileDirectory: directory.appendingPathComponent("Profiles"),
                                           recordingsDirectory: directory.appendingPathComponent("Recordings"), historyRows: 16,
                                           sessionURL: directory.appendingPathComponent("Session/session.json"))
        controller.scanReceivers()
        controller.open(try XCTUnwrap(controller.catalog.first?.devices.first))
        defer { controller.close() }
        for _ in 0 ..< 200 where controller.displayHistory.newest == nil { try await Task.sleep(for: .milliseconds(50)) }
        controller.monitorSettings.enabled = true
        defer { controller.monitorSettings.enabled = false }
        var schedule = MonitorSchedule()
        schedule.action = .record
        schedule.summaryAtEnd = false
        controller.monitoring.runScheduleNow(schedule)
        let first = try XCTUnwrap(controller.monitorSessions.first?.recording)

        controller.stopRecordingIfFull(DriveSpace(free: 60e9, total: 64e9, isHomeDrive: false, fileLimit: 1))
        XCTAssertTrue(controller.isRecording)
        let second = try XCTUnwrap(controller.monitorSessions.first?.recording)
        XCTAssertNotEqual(first, second)
        controller.stopRecordingIfFull(DriveSpace(free: 0, total: 64e9, isHomeDrive: false))
        XCTAssertFalse(controller.isRecording)
        controller.monitoring.tick(now: Date())
        XCTAssertFalse(controller.isRecording)
        XCTAssertTrue(controller.monitorSessions.first?.notes.contains { $0.contains("almost full") } == true)
        controller.finishRecordingsBeforeQuitting()
        for file in [first, second].flatMap(StationController.recordingFiles) {
            XCTAssertTrue(FileManager.default.fileExists(atPath: file.path), file.lastPathComponent)
        }
    }

    func testTheMeasuredSpeedIsKeptWithTheFolder() async throws {
        let record = directory.appendingPathComponent("save-folder.json")
        func make() -> SaveFolder { SaveFolder(libraryRecordings: directory.appendingPathComponent("Library"), fileURL: record) }
        let folder = make()
        try folder.choose(directory.appendingPathComponent("A", isDirectory: true))
        folder.noteWriteSpeed(120e6)
        XCTAssertEqual(make().writeSpeed, 120e6)
        try folder.choose(directory.appendingPathComponent("B", isDirectory: true))
        XCTAssertNil(folder.writeSpeed)
    }
}

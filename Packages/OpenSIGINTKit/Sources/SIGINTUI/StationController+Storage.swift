// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import SIGINTStation

/// Whether the save folder's drive can take a recording: its speed, its
/// room, and stopping before it is full.
extension StationController {
    /// How often the drive's room is read: often while recording, since at
    /// 20 MS/s a gigabyte lasts six seconds.
    static let recordingSpaceCheckSeconds = 5.0
    static let idleSpaceCheckSeconds = 60.0

    /// "16 MB/s · room for about 4 h", for the Raw Signal section.
    var recordingRoomText: String? {
        guard let rate = displayedSettings?.sampleRate, rate > 0 else { return nil }
        let speed = StorageCheck.speed(StorageCheck.streamRate(sampleRate: rate))
        guard let drive = saveFolder.drive else { return speed }
        return speed + " · room for " + StorageCheck.length(drive.recordingTime(sampleRate: rate).seconds)
    }

    /// What to know before recording to this drive, or nil. Never stops
    /// anyone from recording.
    var recordingDriveWarning: String? {
        guard let rate = displayedSettings?.sampleRate, rate > 0 else { return nil }
        if let measured = saveFolder.writeSpeed, StorageCheck.rating(measured: measured, sampleRate: rate) == .tooSlow {
            return "The save folder's drive may be too slow. Recording needs \(StorageCheck.speed(StorageCheck.streamRate(sampleRate: rate))); it wrote \(StorageCheck.speed(measured))."
        }
        if let drive = saveFolder.drive, drive.recordingTime(sampleRate: rate).limitedByFormat {
            return "The save folder's drive is FAT32, which holds files up to 4 GB: \(StorageCheck.length(drive.recordingTime(sampleRate: rate).seconds)) at this sample rate."
        }
        return nil
    }

    /// Reads the drive's room off the main thread; a sleeping disk can take
    /// seconds to answer. While recording it looks at the drive that
    /// recording is on, and stops it in time.
    func checkDriveSpace(now: ContinuousClock.Instant = .now) {
        let every = isRecording ? Self.recordingSpaceCheckSeconds : Self.idleSpaceCheckSeconds
        if let last = lastSpaceCheck, now - last < .seconds(every) { return }
        guard !isCheckingSpace else { return }
        lastSpaceCheck = now
        isCheckingSpace = true
        let recording = isRecording ? lastRecording : nil
        let folder = recording?.deletingLastPathComponent() ?? recordingsDirectory
        let known = recording == nil ? nil : saveFolder.drive?.purgeable
        Task { [weak self] in
            let drive = await onDiskThread { DriveSpace.read(at: folder, purgeable: known) }
            guard let self else { return }
            self.isCheckingSpace = false
            if self.saveFolder.drive != drive { self.saveFolder.drive = drive }
            if let drive, let recording, self.isRecording, self.lastRecording == recording { self.stopRecordingIfFull(drive) }
        }
    }

    /// Ends the recording while there is still room to close it properly.
    func stopRecordingIfFull(_ drive: DriveSpace) {
        guard isRecording, let rate = displayedSettings?.sampleRate else { return }
        let perSecond = StorageCheck.streamRate(sampleRate: rate)
        // Room for what arrives before the next look, and what is waiting.
        let margin = perSecond * 2 * Self.recordingSpaceCheckSeconds
        let session = monitorSessions.firstIndex { $0.recording != nil && $0.recording == lastRecording }
        if drive.free - margin <= drive.reserve {
            let message = "Recording stopped because the drive is almost full (\(SessionRecordings.size(Int64(max(drive.free, 0)))) left). What was recorded is saved."
            stopRecording()
            recordingFailed(message, ended: true)
            if let session {
                monitorSessions[session].wantsRecording = false
                monitorSessions[session].notes.append(message)
            }
        } else if let limit = drive.fileLimit, recordingSeconds * perSecond + margin >= limit {
            let message = "Recording stopped at the 4 GB that a FAT32 drive allows in one file."
            stopRecording()
            if let session {
                log(message)
                // Nobody is there to start another: go on in a new file.
                monitorSessions[session].notes.append(message + " It goes on in a new file.")
                monitorSessions[session].recording = nil
                startPendingRecordings()
            } else {
                recordingFailed(message + " What was recorded is saved.", ended: true)
            }
        }
    }

    /// A scheduled session's report says when its recording has gaps.
    func noteRecordingGaps() {
        let message = "The recording has gaps: the drive can't keep up."
        log(message)
        guard let session = monitorSessions.firstIndex(where: { $0.recording != nil && $0.recording == lastRecording }) else { return }
        monitorSessions[session].notes.append(message)
    }

    /// Quitting: gives a slow disk time to take the end of a recording.
    /// Without it the file would have no metadata.
    public func finishRecordingsBeforeQuitting() {
        if !capture.waitForEndedRecordings(seconds: 30) { log("Quit before the drive had written the whole recording") }
    }

    /// Whether the save folder's speed may be measured. A sync service
    /// would upload the test file.
    var canMeasureSaveFolder: Bool {
        !isRecording && !saveFolder.isMeasuring
            && saveFolder.inspector.syncService(for: saveFolder.active ?? saveFolder.libraryRecordings) == nil
    }

    /// False, with the reason in `recordingProblem`, when `url`'s drive has no
    /// room for `seconds` of what is already in memory and a little more.
    func hasRoomToRecord(at url: URL, bufferedSeconds seconds: Double = 0) -> Bool {
        guard let drive = DriveSpace.read(at: url.deletingLastPathComponent(), purgeable: saveFolder.drive?.purgeable ?? 0), let rate = displayedSettings?.sampleRate else { return true }
        saveFolder.drive = drive
        let needed = StorageCheck.streamRate(sampleRate: rate) * (seconds + 2 * Self.recordingSpaceCheckSeconds)
        guard drive.free - needed <= drive.reserve else { return true }
        recordingFailed("Not enough room to record: \(SessionRecordings.size(Int64(drive.free))) left on the drive, and the app keeps \(SessionRecordings.size(Int64(drive.reserve))) free. Choose another folder in Settings > Files.")
        return false
    }

    /// Times a short write to the folder in use. Not during a recording,
    /// which it would slow down.
    func measureSaveFolderSpeed() async {
        guard canMeasureSaveFolder else { return }
        saveFolder.isMeasuring = true
        defer { saveFolder.isMeasuring = false }
        let folder = saveFolder.active ?? saveFolder.libraryRecordings
        let result = await onDiskThread { () -> Double? in
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            guard let drive = DriveSpace.read(at: folder), drive.free > drive.reserve + 1.1e9 else { return nil }
            return try? StorageCheck.measureWriteSpeed(in: folder)
        }
        // The folder may have been changed meanwhile.
        guard (saveFolder.active ?? saveFolder.libraryRecordings) == folder else { return }
        saveFolder.noteWriteSpeed(result)
        if let result { log("Save folder drive: writes \(StorageCheck.speed(result))") }
    }
}
#endif

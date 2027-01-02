// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation

/// The save folder: asking for it at the first save, falling back to the
/// Library folder when it is away, and moving what was just saved.
extension StationController {
    /// Where recordings and reports go now.
    public var recordingsDirectory: URL { saveFolder.recordingsDirectory }

    /// The Analyses folders; nil when nothing is saved to disk (tests
    /// without a session file).
    var analysisLibrary: AnalysisLibrary? {
        sessionURL.map {
            AnalysisLibrary(directory: $0.deletingLastPathComponent().appendingPathComponent("Analyses", isDirectory: true),
                            userDirectory: saveFolder.analysesDirectory)
        }
    }

    /// Checks the save folder before a save, and says so when it goes away
    /// or comes back.
    package func checkSaveFolder() {
        let before = saveFolder.problem
        saveFolder.refresh()
        guard saveFolder.problem != before || (before != nil && !saveFolderProblemReported) else { return }
        if let message = saveFolder.problemMessage {
            saveFolderProblemReported = true
            let text = message + " Until that changes, files go to the app's folder in Library (see Settings > Files)."
            errorMessage = text
            log(text)
        } else if before != nil {
            saveFolderProblemReported = false
            log("The save folder is available again. Files saved while it was away are still in Library.")
        }
    }

    /// The recordings folder, after looking again whether the save folder is there.
    func checkedRecordingsDirectory() -> URL {
        checkSaveFolder()
        return recordingsDirectory
    }

    /// Counts a finished recording, by its base name, in this session's.
    func noteSessionRecording(_ base: URL) {
        let size = (try? FileManager.default.attributesOfItem(atPath: Self.recordingFiles(base)[1].path))?[.size] as? NSNumber
        sessionRecordings.note(name: base.lastPathComponent, bytes: size?.int64Value ?? 0,
                               scheduled: saveFolder.unattended.contains(base))
    }

    /// Asks where files should go, once something the user asked for has
    /// been saved. `file` is a file, or a recording's base name.
    func offerSaveFolder(for file: URL) {
        guard saveFolder.asksAtFirstSave, !saveFolder.isDecided, !saveFolder.unattended.contains(file) else { return }
        if !saveFolder.justSaved.contains(file) { saveFolder.justSaved.append(file) }
        // One sheet at a time: the question comes after the save panel closes.
        if !showingSaveAnalysis { showingSaveFolder = true }
    }

    /// Shows the question that waited for another sheet to close.
    func askWaitingSaveFolderQuestion() {
        if !saveFolder.justSaved.isEmpty { showingSaveFolder = true }
    }

    /// Uses `folder` from now on and moves what was just saved into it.
    /// Returns where those files are now: still in Library if a move failed.
    @discardableResult
    func chooseSaveFolder(_ folder: URL) async throws -> [URL] {
        try saveFolder.choose(folder)
        log("Save folder: \(folder.lastPathComponent)")
        let waiting = saveFolder.justSaved
        saveFolder.justSaved = []
        var landed: [URL] = []
        for file in waiting { landed.append(await moveToSaveFolder(file)) }
        refreshAnalyses()
        lastSpaceCheck = nil
        Task { await measureSaveFolderSpeed() }
        return landed
    }

    /// Keeps saving in Library, and stops asking.
    func keepSavingInLibrary() {
        saveFolder.keepLibrary()
        saveFolder.justSaved = []
        log("Save folder: the app's folder in Library")
        lastSpaceCheck = nil
        refreshAnalyses()
    }

    /// Closes the question; the next save asks again.
    func decideSaveFolderLater() {
        saveFolder.justSaved = []
    }

    /// Returns where the file is afterwards.
    private func moveToSaveFolder(_ file: URL) async -> URL {
        guard let root = saveFolder.active else { return file }
        let library = saveFolder.libraryRecordings
        let target: URL?
        if let inRecordings = SaveFolder.destination(of: file, from: library, to: saveFolder.recordingsDirectory) {
            target = inRecordings
        } else {
            target = analysisLibrary.flatMap {
                SaveFolder.destination(of: file, from: $0.directory, to: root.appendingPathComponent("Analyses", isDirectory: true))
            }
        }
        guard let target, target.standardizedFileURL != file.standardizedFileURL else { return file }
        // A recording's pair, or a report's files, which share a name.
        let folder = file.deletingLastPathComponent()
        let stem = Self.sharedStem(of: file)
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
            .filter { Self.sharedStem(of: folder.appendingPathComponent($0)) == stem }
        let moves = names.map {
            SaveFolder.Move(from: folder.appendingPathComponent($0), to: target.deletingLastPathComponent().appendingPathComponent($0))
        }
        guard !moves.isEmpty, !moves.contains(where: { $0.from.standardizedFileURL == openRecordingURL }) else { return file }
        // To another disk this copies, which takes a while for a long recording.
        let failure = await Task.detached(priority: .userInitiated) { () -> Error? in
            do {
                try SaveFolder.perform(moves)
                return nil
            } catch {
                return error
            }
        }.value
        if let failure {
            errorMessage = "Could not move \(file.lastPathComponent) to the save folder, so it is still in Library: "
                + failure.localizedDescription
            return file
        }
        if lastRecording == file { lastRecording = target }
        if savedRecording == file { savedRecording = target }
        savedSignals.moved(file, to: target)
        if lastAudioRecording == file { lastAudioRecording = target }
        if monitoring.lastSummaryURL == file { monitoring.lastSummaryURL = target }
        if radar.lastExport == file { radar.lastExport = target }
        if radar.lastClip == file { radar.lastClip = target }
        log("Moved \(file.lastPathComponent) to the save folder")
        return target
    }

    /// The file to select in Finder for a saved file, or for a recording's
    /// base name, which is not a file itself.
    static func fileToReveal(_ saved: URL) -> URL {
        FileManager.default.fileExists(atPath: saved.path) ? saved : recordingFiles(saved)[0]
    }

    private var openRecordingURL: URL? { fileSource?.recording.metadataURL.standardizedFileURL }

    /// A file's name without the endings the app gives it. Names carry
    /// frequencies with decimals, so cutting at the first dot won't do.
    static func sharedStem(of file: URL) -> String {
        var name = file.lastPathComponent
        for ending in [".sigmf-meta", ".sigmf-data", ".observations.json", AnalysisLibrary.suffix, ".json", ".csv", ".wav", ".md"]
        where name.hasSuffix(ending) {
            name.removeLast(ending.count)
            break
        }
        return name
    }
}
#endif

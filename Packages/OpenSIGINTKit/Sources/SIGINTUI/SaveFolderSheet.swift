// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if os(macOS) && canImport(SwiftUI)
import AppKit
import SIGINTCore
import SwiftUI

/// Settings > Files > Change…, and the question after the first save.
struct SaveFolderSheet: View {
    let controller: StationController
    @Environment(\.dismiss) private var dismiss

    /// A folder the user picked that needs a second look first.
    @State private var candidate: URL?
    @State private var concerns: [SaveFolderConcern] = []
    @State private var failure: String?
    /// Where the file the question was about is, once it is answered.
    @State private var landed: URL?
    @State private var isMoving = false

    private var saveFolder: SaveFolder { controller.saveFolder }
    /// Opened by a first save, not from the menu.
    private var isQuestion: Bool { !saveFolder.justSaved.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(landed != nil ? "Your file is saved" : isQuestion || isMoving ? "Where should your files go?" : "Save Folder")
                .font(.headline)
            if let landed {
                confirmation(landed)
            } else if isMoving {
                ProgressView("Moving your file…")
            } else if let candidate {
                warning(about: candidate)
            } else {
                explanation
                if saveFolder.isDecided { current }
                if let failure {
                    Label(failure, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
                choices
            }
        }
        .padding(20)
        .frame(width: 480)
        .onAppear {
            controller.checkSaveFolder()
            controller.lastSpaceCheck = nil
            controller.checkDriveSpace()
        }
    }

    /// Says where the file is, so nobody has to look for it.
    private func confirmation(_ file: URL) -> some View {
        let inLibrary = SaveFolder.destination(of: file, from: Self.libraryRoot(saveFolder), to: file) != nil
        return VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(file.lastPathComponent).lineLimit(1).truncationMode(.middle)
                Label((file.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath, systemImage: "folder")
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(file.deletingLastPathComponent().path)
            }
            .textSelection(.enabled)
            if let failure {
                Label(failure, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
            }
            Text(inLibrary
                 ? "Finder hides the Library folder. To open it later, choose File > Show Recordings in Finder."
                 : "Later files go in the same folder. To open it, choose File > Show Recordings in Finder; to change it, Settings > Files.")
                .font(.callout)
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([StationController.fileToReveal(file)])
                    dismiss()
                }
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    /// The app's folder in Library, which holds recordings and analyses.
    private static func libraryRoot(_ saveFolder: SaveFolder) -> URL { saveFolder.libraryRecordings.deletingLastPathComponent() }

    private var explanation: some View {
        VStack(alignment: .leading, spacing: 8) {
            if isQuestion {
                Text("Your file is saved, for now in the app's folder in Library, which Finder hides. Pick a folder and it moves there, and later files follow.")
            }
            Text("Recordings, audio, reports, radar results and saved analyses go in this folder. Settings, receiver and antenna profiles, calibrations and logs stay in Library.")
                .font(isQuestion ? .callout : .body)
                .foregroundStyle(isQuestion ? .secondary : .primary)
            if !isQuestion {
                Text("Changing the folder doesn't move files already saved.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var current: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Image(systemName: "folder")
                Text(saveFolder.chosen.map { ($0.path as NSString).abbreviatingWithTildeInPath } ?? "The app's folder in Library")
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(saveFolder.chosen?.path ?? saveFolder.libraryRecordings.path)
                Spacer()
                Button("Show in Finder") { MonitorWindow.reveal(controller.recordingsDirectory) }
            }
            if let problem = saveFolder.problemMessage {
                Label(problem + " Files go to Library until that changes.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                driveRatings
            }
            if saveFolder.chosen != nil {
                Button("Show Older Files in Library") { MonitorWindow.reveal(saveFolder.libraryRecordings) }
                    .buttonStyle(.link)
                    .font(.callout)
            }
        }
    }

    /// What the drive can do: stream a recording, and save anything else.
    private var driveRatings: some View {
        let rate = controller.displayedSettings?.sampleRate ?? 2e6
        let need = StorageCheck.speed(StorageCheck.streamRate(sampleRate: rate))
        let drive = saveFolder.drive
        return VStack(alignment: .leading, spacing: 6) {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 4) {
                GridRow {
                    Text("Recording")
                    Text(recordingRating(rate: rate)).fontWeight(.semibold)
                    Text("Needs \(need) at \(FrequencyFormatting.sampleRate(rate))").foregroundStyle(.secondary)
                }
                GridRow {
                    Text("Other files")
                    Text(StorageCheck.Rating.ok.name).fontWeight(.semibold)
                    Text("Any drive works").foregroundStyle(.secondary)
                }
                GridRow {
                    Text("Drive speed")
                    Text(saveFolder.writeSpeed.map(StorageCheck.speed) ?? "Not measured").fontWeight(.semibold)
                    HStack(spacing: 6) {
                        Button("Measure") { Task { await controller.measureSaveFolderSpeed() } }
                            .buttonStyle(.link)
                            .disabled(!controller.canMeasureSaveFolder)
                            .help("Writes a temporary file for about two seconds. Not available while recording, or in a folder that syncs to the internet.")
                        if saveFolder.isMeasuring { ProgressView().controlSize(.small) }
                    }
                }
                if let drive {
                    GridRow {
                        Text("Free space")
                        Text(SessionRecordings.size(Int64(max(drive.free, 0)))).fontWeight(.semibold)
                        let room = drive.recordingTime(sampleRate: rate)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Room for \(StorageCheck.length(room.seconds)) of recording")
                            if !room.limitedByFormat {
                                Text("Recording stops with \(drive.reserveText) left").font(.caption)
                            }
                        }
                        .foregroundStyle(.secondary)
                    }
                }
            }
            if drive?.fileLimit != nil {
                Label("This drive is FAT32, which holds files up to 4 GB. Longer recordings need another format, such as APFS or exFAT.",
                      systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.callout)
        .padding(.top, 4)
    }

    private func recordingRating(rate: Double) -> String {
        guard let speed = saveFolder.writeSpeed else { return "Unknown" }
        return StorageCheck.rating(measured: speed, sampleRate: rate).name
    }

    private var choices: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 8) {
                if saveFolder.chosen?.standardizedFileURL != saveFolder.suggestion.standardizedFileURL {
                    Button("Use \"\(saveFolder.suggestion.lastPathComponent)\" in Your Home Folder") { consider(saveFolder.suggestion) }
                        .help(saveFolder.suggestion.path)
                }
                Button("Choose Another Folder…") { pick() }
                if saveFolder.chosen != nil || !saveFolder.isDecided {
                    Button("Keep Files in Library") {
                        let file = saveFolder.justSaved.last
                        controller.keepSavingInLibrary()
                        finish(file)
                    }
                    .help("Keep using the app's folder in Library, and don't ask again.")
                }
            }
            HStack {
                Spacer()
                Button(isQuestion ? "Decide Later" : "Done") { finish(saveFolder.justSaved.last) }
                    .keyboardShortcut(.cancelAction)
                    .help(isQuestion ? "Leave this file in Library. The next save asks again." : "")
            }
        }
    }

    private func warning(about folder: URL) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text((folder.path as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle)
            ForEach(concerns, id: \.message) { concern in
                Label(concern.message, systemImage: "exclamationmark.triangle")
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                if concerns.allSatisfy(\.canBeAccepted) {
                    Button("Use It Anyway") { use(folder) }
                }
                Button("Choose a Different Folder") { candidate = nil }
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    private func pick() {
        let panel = NSOpenPanel()
        panel.title = "Save Folder"
        panel.message = "Choose a folder for recordings, reports and saved analyses."
        panel.prompt = "Use This Folder"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = saveFolder.chosen?.deletingLastPathComponent()
            ?? FileManager.default.homeDirectoryForCurrentUser
        guard panel.runModal() == .OK, let url = panel.url else { return }
        consider(url)
    }

    private func consider(_ folder: URL) {
        failure = nil
        concerns = saveFolder.concerns(for: folder)
        if concerns.isEmpty { use(folder) } else { candidate = folder }
    }

    /// Shows where the file is, or closes when the sheet wasn't about one.
    private func finish(_ file: URL?) {
        if let file { landed = file } else { dismiss() }
    }

    private func use(_ folder: URL) {
        candidate = nil
        let asked = saveFolder.justSaved
        isMoving = !asked.isEmpty
        Task {
            defer { isMoving = false }
            do {
                let files = try await controller.chooseSaveFolder(folder)
                if let last = files.last, last == asked.last { failure = controller.errorMessage }
                finish(files.last)
            } catch {
                failure = "Could not use this folder: \(error.localizedDescription)"
            }
        }
    }
}
#endif

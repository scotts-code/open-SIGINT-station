// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

#if os(macOS) && canImport(SwiftUI)
import AppKit
import SwiftUI

/// File > Save Folder…, and the question after the first save.
struct SaveFolderSheet: View {
    let controller: StationController
    @Environment(\.dismiss) private var dismiss

    /// A folder the user picked that needs a second look first.
    @State private var candidate: URL?
    @State private var concerns: [SaveFolderConcern] = []
    @State private var failure: String?

    private var saveFolder: SaveFolder { controller.saveFolder }
    /// Opened by a first save, not from the menu.
    private var isQuestion: Bool { !saveFolder.justSaved.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(isQuestion ? "Where should your files go?" : "Save Folder")
                .font(.headline)
            if let candidate {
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
        .onAppear { controller.checkSaveFolder() }
    }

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
            } else if let free = Self.freeSpace(at: saveFolder.chosen ?? saveFolder.libraryRecordings.deletingLastPathComponent()) {
                Text("\(free) free on this disk").font(.callout).foregroundStyle(.secondary)
            }
            if saveFolder.chosen != nil {
                Button("Show Older Files in Library") { MonitorWindow.reveal(saveFolder.libraryRecordings) }
                    .buttonStyle(.link)
                    .font(.callout)
            }
        }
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
                        controller.keepSavingInLibrary()
                        dismiss()
                    }
                    .help("Keep using the app's folder in Library, and don't ask again.")
                }
            }
            HStack {
                Spacer()
                Button(isQuestion ? "Decide Later" : "Done") { dismiss() }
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

    private func use(_ folder: URL) {
        candidate = nil
        Task {
            do {
                try await controller.chooseSaveFolder(folder)
                dismiss()
            } catch {
                failure = "Could not use this folder: \(error.localizedDescription)"
            }
        }
    }

    private static func freeSpace(at url: URL) -> String? {
        guard let bytes = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage, bytes > 0 else { return nil }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
#endif

// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// Which boxes' raw signal has been saved, and in which file, so the same I/Q
/// isn't saved twice from different windows.
struct SavedSignals {
    private struct Entry {
        var region: WaterfallRegion
        /// The recording's path without extension.
        var file: URL
        /// How much signal it holds: less than the region when part of that
        /// had left the raw signal buffer.
        var seconds: Double
    }

    private var entries: [Entry] = []

    /// The file with exactly this region's signal, if it holds at least
    /// `seconds` of it.
    func file(for region: WaterfallRegion, atLeast seconds: Double) -> URL? {
        guard let entry = entries.last(where: { Self.sameSignal($0.region, region) }), entry.seconds >= 0.999 * seconds - 0.002 else { return nil }
        return entry.file
    }

    mutating func note(_ saved: ExtractedRegion, in file: URL) {
        entries.removeAll { Self.sameSignal($0.region, saved.region) }
        entries.append(Entry(region: saved.region, file: file, seconds: saved.duration))
    }

    mutating func moved(_ file: URL, to target: URL) {
        for i in entries.indices where entries[i].file == file { entries[i].file = target }
    }

    /// Forgets the files that are no longer there, whole. Returns whether
    /// there were any.
    mutating func forgetMissing() -> Bool {
        let before = entries.count
        entries.removeAll { !Self.isThere($0.file) }
        return entries.count != before
    }

    static func isThere(_ file: URL) -> Bool {
        ["sigmf-meta", "sigmf-data"].allSatisfy { FileManager.default.fileExists(atPath: file.path + "." + $0) }
    }

    /// The line numbers don't count: they can be looked up in two ways.
    private static func sameSignal(_ a: WaterfallRegion, _ b: WaterfallRegion) -> Bool {
        a.channel == b.channel && a.frequency == b.frequency && a.samples == b.samples && a.time == b.time
    }
}

#if canImport(Observation)
extension StationController {
    /// The recording that already holds a region's raw signal, if it was
    /// saved in this session. Nil when more of the signal is at hand than
    /// the file holds.
    public func savedFile(of region: WaterfallRegion) -> URL? {
        savedSignals.file(for: region, atLeast: coverage(of: region).availableSeconds)
    }

    /// Notices recordings that were deleted or moved outside the app.
    public func checkSavedSignals() {
        var checked = savedSignals
        if checked.forgetMissing() { savedSignals = checked }
    }
}
#endif

#if canImport(SwiftUI) && canImport(Observation)
import SwiftUI
#if canImport(AppKit)
import AppKit
#endif

/// Save I/Q, or "Saved" once this very signal is in a file, with a way to it.
struct SaveSignalButton: View {
    let controller: StationController
    /// The box whose signal it saves; nil for a signal that isn't cut out yet.
    let region: WaterfallRegion?
    let help: String
    let save: () async -> Void
    @State private var isSaving = false

    var body: some View {
        if let file = region.flatMap({ controller.savedFile(of: $0) }) {
            HStack(spacing: 4) {
                Button("Saved") {}
                    .disabled(true)
                    .help("This I/Q is already saved as \(file.lastPathComponent). Change the box to save another part.")
                #if os(macOS)
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([StationController.fileToReveal(file)])
                } label: {
                    Image(systemName: "folder")
                }
                .accessibilityLabel("Show in Finder")
                .help("Shows \(file.lastPathComponent) in Finder.")
                #endif
            }
        } else {
            Button("Save I/Q") {
                isSaving = true
                Task {
                    await save()
                    isSaving = false
                }
            }
            .disabled(isSaving)
            .help(help)
        }
    }
}
#endif

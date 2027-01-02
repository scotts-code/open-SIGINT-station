// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import Observation

/// The user's answer to "where should recordings go?", kept in
/// `Session/save-folder.json` in Application Support.
struct SaveFolderRecord: Codable, Equatable {
    enum Choice: String, Codable {
        /// The folder at `path`.
        case folder
        /// The app's own folder in Library, chosen on purpose.
        case library
    }

    var version = 1
    var choice: Choice
    var path: String?
    /// Finds the folder again after it is renamed or moved (macOS).
    var bookmark: Data?
    /// The user was told a sync service copies this folder, and chose it anyway.
    var acceptedSync: Bool?
    /// Bytes a second, when measured.
    var writeSpeed: Double?
}

/// Something to tell the user before a folder is used.
public enum SaveFolderConcern: Equatable, Sendable {
    /// A sync service copies the folder to the internet.
    case synced(service: String)
    /// The folder is inside a Git working copy, given by its name.
    case gitRepository(String)
    /// Nothing can be written there.
    case notWritable

    public var message: String {
        switch self {
        case .synced(let service):
            return "\(service) copies this folder to the internet. Everything saved here would be uploaded, and recordings are large: "
                + "about 16 MB for each second at 2 MS/s."
        case .gitRepository(let name):
            return "This folder is inside the Git repository \"\(name)\". Recordings could be committed and published by mistake."
        case .notWritable:
            return "The app can't write in this folder."
        }
    }

    /// Whether the user can go ahead after reading it.
    public var canBeAccepted: Bool { self != .notWritable }
}

/// Why the chosen folder can't be used now.
public enum SaveFolderProblem: Equatable, Sendable {
    case missing(disk: String?)
    case notWritable
    /// A sync service has started copying the folder since it was chosen.
    case nowSynced(service: String)

    func message(folder: String) -> String {
        switch self {
        case .missing(let disk?): return "The save folder \"\(folder)\" isn't available: the disk \"\(disk)\" isn't connected."
        case .missing: return "The save folder \"\(folder)\" can't be found."
        case .notWritable: return "The app can't write in the save folder \"\(folder)\"."
        case .nowSynced(let service): return "\(service) now copies the save folder \"\(folder)\" to the internet."
        }
    }
}

/// Recognizes folders that a sync service copies to the internet, and
/// folders inside a Git repository. It knows the common services by where
/// they keep their folders; it can't know every one.
struct SaveFolderInspector {
    var home: URL
    /// Whether iCloud says it keeps this item.
    var isUbiquitous: (URL) -> Bool

    static let live = SaveFolderInspector(
        home: URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true),
        isUbiquitous: { url in
            #if canImport(Darwin)
            return FileManager.default.isUbiquitousItem(at: url)
            #else
            return false
            #endif
        })

    /// Folder names in the home folder (or on /Volumes), and their services.
    private static let services = [("Dropbox", "Dropbox"), ("Google Drive", "Google Drive"), ("GoogleDrive", "Google Drive"),
                                   ("OneDrive", "OneDrive"), ("Box Sync", "Box"), ("Box", "Box"), ("MEGA", "MEGA"),
                                   ("Nextcloud", "Nextcloud"), ("ownCloud", "ownCloud"), ("pCloud Drive", "pCloud"),
                                   ("Creative Cloud Files", "Creative Cloud")]

    func syncService(for folder: URL) -> String? {
        let path = folder.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        let base = home.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        if path.starts(with: base) {
            let inside = Array(path.dropFirst(base.count))
            if inside.starts(with: ["Library", "Mobile Documents"]) { return "iCloud Drive" }
            if inside.starts(with: ["Library", "CloudStorage"]) {
                // "GoogleDrive-someone@example.com": the part before the dash.
                let provider = inside.count > 2 ? String(inside[2].prefix { $0 != "-" }) : ""
                return Self.service(named: provider) ?? (provider.isEmpty ? "A cloud service" : provider)
            }
            if let first = inside.first {
                if let service = Self.service(named: first) { return service }
                // System Settings > iCloud > Desktop & Documents Folders.
                if first == "Desktop" || first == "Documents" {
                    let mirror = home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs").appendingPathComponent(first)
                    if FileManager.default.fileExists(atPath: mirror.path) { return "iCloud Drive" }
                }
            }
        } else if path.count > 2, path[1] == "Volumes", let service = Self.service(named: path[2]) {
            return service
        }
        // iCloud marks the folder itself or one it is in.
        var url = folder.standardizedFileURL
        while url.pathComponents.count > 1 {
            if isUbiquitous(url) { return "iCloud Drive" }
            url.deleteLastPathComponent()
        }
        return nil
    }

    private static func service(named name: String) -> String? {
        // "Dropbox (Personal)" and "OneDrive - Example" count; "Boxes" does not.
        services.first { name == $0.0 || name.hasPrefix($0.0 + " ") }?.1
    }

    /// The name of the Git working copy the folder is in, if any.
    func gitRepository(containing folder: URL) -> String? {
        var url = folder.resolvingSymlinksInPath().standardizedFileURL
        while url.pathComponents.count > 1 {
            if FileManager.default.fileExists(atPath: url.appendingPathComponent(".git").path) { return url.lastPathComponent }
            url.deleteLastPathComponent()
        }
        return nil
    }
}

/// Where the user's own files go: recordings, reports and saved analyses.
///
/// Until a folder is chosen, and whenever the chosen one can't be used,
/// files go to the app's folder in Library, so a save never waits for an
/// answer and a recording is never lost for want of a disk. Settings,
/// profiles and logs stay in Library always.
@MainActor
@Observable
public final class SaveFolder {
    /// The app's own recordings folder in Library.
    @ObservationIgnored let libraryRecordings: URL
    @ObservationIgnored private let fileURL: URL?
    @ObservationIgnored let inspector: SaveFolderInspector

    private(set) var record: SaveFolderRecord?
    /// Why the chosen folder isn't in use. Nil when it is, or none is chosen.
    public private(set) var problem: SaveFolderProblem?

    /// Ask at the first save. The station window turns it on; tests and
    /// tools without a window never ask.
    @ObservationIgnored public var asksAtFirstSave = false
    /// What was just saved, to move once a folder is chosen: a recording's
    /// base name stands for its two files.
    public internal(set) var justSaved: [URL] = []
    /// Recordings a schedule started. Nobody may be there to answer.
    @ObservationIgnored var unattended: Set<URL> = []

    init(libraryRecordings: URL, fileURL: URL?, inspector: SaveFolderInspector = .live) {
        self.libraryRecordings = libraryRecordings
        self.fileURL = fileURL
        self.inspector = inspector
        if let fileURL, let data = try? Data(contentsOf: fileURL) {
            record = try? JSONDecoder().decode(SaveFolderRecord.self, from: data)
        }
        refresh()
    }

    // MARK: The drive

    /// Room on the drive in use, as last read.
    var drive: DriveSpace?
    var isMeasuring = false
    /// Measured for the Library folder while no choice is stored.
    private var unsavedSpeed: Double?

    /// How fast the drive in use writes, in bytes a second; nil when not
    /// measured, or when the folder is away and files go elsewhere.
    var writeSpeed: Double? { problem == nil ? record?.writeSpeed ?? unsavedSpeed : nil }

    func noteWriteSpeed(_ speed: Double?) {
        unsavedSpeed = speed
        guard record != nil, problem == nil else { return }
        record?.writeSpeed = speed
        save()
    }

    // MARK: Where files go

    /// The folder the user chose, available or not.
    public var chosen: URL? {
        guard record?.choice == .folder, let path = record?.path else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    /// The chosen folder, when it can be used.
    var active: URL? { problem == nil ? chosen : nil }

    /// Whether the user has answered the question.
    public var isDecided: Bool { record != nil }

    /// As of the last `refresh`, so views can read it freely.
    public var recordingsDirectory: URL {
        active?.appendingPathComponent("Recordings", isDirectory: true) ?? libraryRecordings
    }

    /// For saved analyses; nil: with the app's own files.
    var analysesDirectory: URL? { active?.appendingPathComponent("Analyses", isDirectory: true) }

    /// For the user's own catalog pages: the one in use first, then the
    /// app's own, which may hold pages from before a folder was chosen.
    var signalCatalogDirectories: [URL] {
        let library = libraryRecordings.deletingLastPathComponent()
        return [active, library].compactMap { $0?.appendingPathComponent("Signal Catalog", isDirectory: true) }
    }

    public var problemMessage: String? {
        guard let problem, let chosen else { return nil }
        return problem.message(folder: chosen.lastPathComponent)
    }

    /// Looks for the chosen folder again. Called before each save, so a disk
    /// that comes back is used from the next save on.
    func refresh() {
        let found = findProblem()
        if problem != found { problem = found }
    }

    private func findProblem() -> SaveFolderProblem? {
        guard let folder = chosen else { return nil }
        var url = folder
        if !Self.isFolder(url) || Self.isInTrash(url) {
            // Never made again by itself: on an unplugged disk's mount point
            // that would fill the startup disk under the disk's name.
            guard let moved = resolveBookmark() else { return .missing(disk: Self.missingDisk(for: folder)) }
            url = moved
            record?.path = moved.path
            save()
        }
        if record?.acceptedSync != true, let service = inspector.syncService(for: url) { return .nowSynced(service: service) }
        return Self.canWrite(in: url) ? nil : .notWritable
    }

    // MARK: Choosing

    /// `SIGINT Station` in the home folder: easy to find, and not one of the
    /// folders iCloud can sync (Desktop and Documents).
    public var suggestion: URL { inspector.home.appendingPathComponent("SIGINT Station", isDirectory: true) }

    public func concerns(for folder: URL) -> [SaveFolderConcern] {
        var found: [SaveFolderConcern] = []
        if let service = inspector.syncService(for: folder) { found.append(.synced(service: service)) }
        if let name = inspector.gitRepository(containing: folder) { found.append(.gitRepository(name)) }
        if FileManager.default.fileExists(atPath: folder.path), !Self.canWrite(in: folder) { found.append(.notWritable) }
        return found
    }

    /// Uses `folder` from the next save on, after the user has seen its
    /// `concerns`. Files already saved stay where they are.
    func choose(_ folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard Self.canWrite(in: folder) else { throw CocoaError(.fileWriteNoPermission) }
        let synced = inspector.syncService(for: folder) != nil
        record = SaveFolderRecord(choice: .folder, path: folder.path, bookmark: Self.bookmark(for: folder),
                                  acceptedSync: synced ? true : nil)
        unsavedSpeed = nil
        drive = nil
        save()
        refresh()
    }

    /// Keeps using the app's folder in Library, without asking again.
    func keepLibrary() {
        record = SaveFolderRecord(choice: .library)
        unsavedSpeed = nil
        drive = nil
        save()
        refresh()
    }

    private func save() {
        guard let fileURL, let record else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? encoder.encode(record).write(to: fileURL, options: .atomic)
    }

    // MARK: Moving what was just saved

    struct Move: Equatable, Sendable {
        var from: URL
        var to: URL
    }

    /// Moves files, all or none. Never writes over a file.
    nonisolated static func perform(_ moves: [Move]) throws {
        let files = FileManager.default
        for move in moves where files.fileExists(atPath: move.to.path) { throw CocoaError(.fileWriteFileExists) }
        var done: [Move] = []
        do {
            for move in moves {
                try files.createDirectory(at: move.to.deletingLastPathComponent(), withIntermediateDirectories: true)
                do {
                    try files.moveItem(at: move.from, to: move.to)
                } catch {
                    // To another disk it is a copy: drop an unfinished one.
                    if files.fileExists(atPath: move.from.path) { try? files.removeItem(at: move.to) }
                    throw error
                }
                done.append(move)
            }
        } catch {
            for move in done.reversed() { try? files.moveItem(at: move.to, to: move.from) }
            throw error
        }
    }

    /// Where `file`, saved under `root`, goes under `newRoot`; nil when it
    /// isn't under `root`.
    nonisolated static func destination(of file: URL, from root: URL, to newRoot: URL) -> URL? {
        let base = root.standardizedFileURL.pathComponents
        let path = file.standardizedFileURL.pathComponents
        guard path.count > base.count, path.starts(with: base) else { return nil }
        return path.dropFirst(base.count).reduce(newRoot) { $0.appendingPathComponent($1) }
    }

    // MARK: File system

    private static func isFolder(_ url: URL) -> Bool {
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &directory) && directory.boolValue
    }

    private static func isInTrash(_ url: URL) -> Bool {
        url.pathComponents.contains { $0 == ".Trash" || $0 == ".Trashes" }
    }

    /// Writes and removes a small file. Permission bits alone don't show a
    /// read-only disk or a folder macOS keeps the app out of.
    private static func canWrite(in folder: URL) -> Bool {
        let probe = folder.appendingPathComponent(".sigint-write-test-\(UUID().uuidString)")
        do {
            try Data([0]).write(to: probe)
            try? FileManager.default.removeItem(at: probe)
            return true
        } catch {
            return false
        }
    }

    /// The name of the external disk a path is on, when it isn't connected.
    private static func missingDisk(for folder: URL) -> String? {
        let parts = folder.pathComponents
        guard parts.count > 2, parts[1] == "Volumes",
              !FileManager.default.fileExists(atPath: "/Volumes/" + parts[2]) else { return nil }
        return parts[2]
    }

    private static func bookmark(for folder: URL) -> Data? {
        #if os(macOS)
        return try? folder.bookmarkData()
        #else
        return nil
        #endif
    }

    private func resolveBookmark() -> URL? {
        #if os(macOS)
        guard let data = record?.bookmark else { return nil }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: [.withoutUI, .withoutMounting], bookmarkDataIsStale: &stale),
              Self.isFolder(url), !Self.isInTrash(url) else { return nil }
        if stale { record?.bookmark = Self.bookmark(for: url) }
        return url
        #else
        return nil
        #endif
    }
}
#endif

// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// The elapsed-time counters the status bar can show.
public enum StationTimer: String, CaseIterable, Identifiable, Sendable, Codable {
    /// Since the app started.
    case session
    /// Since the current stream started; restarts after Stop, a restart or a stall.
    case stream
    /// Since the last tuning or setting change.
    case sinceChange
    /// Length of the recording being made, or position in the recording playing.
    case recording
    /// Since the analysis band was last set.
    case bandDwell

    public var id: String { rawValue }

    public var name: String {
        switch self {
        case .session: return "Session"
        case .stream: return "Stream"
        case .sinceChange: return "Since change"
        case .recording: return "Recording"
        case .bandDwell: return "Band dwell"
        }
    }

    public var help: String {
        switch self {
        case .session: return "Time since the app started."
        case .stream: return "Time since samples started flowing from the current source. Resets after Stop, a restart or a stall."
        case .sinceChange: return "Time since the last change of frequency, input, gain, display or audio settings."
        case .recording: return "Length of the IQ or audio recording being made, or the position in the recording playing."
        case .bandDwell: return "Time since the analysis band was last set or moved."
        }
    }

    /// Shown in the status bar unless the user picks others.
    public static let defaultVisible: Set<StationTimer> = [.stream, .sinceChange]

    /// "1:02:03" or "02:03".
    public static func format(_ seconds: Double) -> String {
        let total = max(0, Int(seconds))
        let h = total / 3_600, m = (total / 60) % 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m, s)
    }
}

/// A timestamped record of what happened during a run (stalls, restarts,
/// setting changes), kept in memory and appended to a file as it happens,
/// so it survives a freeze or a crash.
public final class EventLog: @unchecked Sendable {
    public struct Entry: Identifiable, Sendable, Equatable {
        public let id: Int
        public let date: Date
        public let text: String
    }

    public let fileURL: URL?
    private let lock = NSLock()
    private var stored: [Entry] = []
    private var nextID = 0
    private var handle: FileHandle?
    private let limit: Int

    public init(fileURL: URL?, limit: Int = 5_000) {
        self.fileURL = fileURL
        self.limit = limit
        if let fileURL {
            try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            if !FileManager.default.fileExists(atPath: fileURL.path) {
                FileManager.default.createFile(atPath: fileURL.path, contents: nil)
            }
            handle = try? FileHandle(forWritingTo: fileURL)
            _ = try? handle?.seekToEnd()
        }
    }

    deinit {
        try? handle?.close()
    }

    public var entries: [Entry] { lock.withLock { stored } }

    public func add(_ text: String, at date: Date = Date()) {
        lock.withLock {
            let entry = Entry(id: nextID, date: date, text: text)
            nextID += 1
            stored.append(entry)
            if stored.count > limit { stored.removeFirst(stored.count - limit) }
            if let data = (Self.line(for: entry) + "\n").data(using: .utf8) {
                try? handle?.write(contentsOf: data)
            }
        }
    }

    /// The whole log as text, one line per entry.
    public func text() -> String {
        entries.map(Self.line(for:)).joined(separator: "\n")
    }

    static func line(for entry: Entry) -> String {
        timestampFormatter.string(from: entry.date) + "  " + entry.text
    }

    /// "20261212T181300Z", for file names.
    public static func fileStamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        return formatter.string(from: date)
    }

    /// UTC with milliseconds, so lines from different sources line up.
    static let timestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS'Z'"
        return formatter
    }()
}

// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTScan

/// The parts of the working state an analysis can hold. The save panel shows
/// one tile for each; any of them can be left out of a save or a restore.
public enum AnalysisElement: String, CaseIterable, Codable, Identifiable, Sendable {
    case markers
    case analysisBand
    case backgroundZones
    case view
    case tuning
    case listen
    case inspectors
    case scanPlan
    case recording
    case levelPlane
    case notes

    public var id: String { rawValue }

    public var name: String {
        switch self {
        case .markers: return "Markers"
        case .analysisBand: return "Analysis band"
        case .backgroundZones: return "Background zones"
        case .view: return "Zoom"
        case .tuning: return "Tuning"
        case .listen: return "Listen"
        case .inspectors: return "Inspectors"
        case .scanPlan: return "Scan plan"
        case .recording: return "Recording"
        case .levelPlane: return "Measured levels"
        case .notes: return "Notes"
        }
    }

    /// SF Symbol for the tile.
    public var symbol: String {
        switch self {
        case .markers: return "mappin.and.ellipse"
        case .analysisBand: return "rectangle.split.3x1"
        case .backgroundZones: return "square.dashed"
        case .view: return "plus.magnifyingglass"
        case .tuning: return "dial.medium"
        case .listen: return "headphones"
        case .inspectors: return "waveform.badge.magnifyingglass"
        case .scanPlan: return "list.bullet.rectangle"
        case .recording: return "doc.richtext"
        case .levelPlane: return "antenna.radiowaves.left.and.right"
        case .notes: return "note.text"
        }
    }
}

/// A named, user-saved bundle of analysis state: markers, bands, zoom,
/// tuning and so on. Global preferences (display, receiver, folds) are not
/// part of it; they are in the session file and come back at every launch.
///
/// Stored as a versioned JSON file (see Docs/analysis-sessions.md). It
/// never holds a receiver serial number or a site: tuning is frequencies
/// and rates only, and a recording's path is written relative to the home
/// folder ("~/…").
public struct AnalysisSession: Codable, Equatable, Sendable {
    public static let formatName = "open-SIGINT-station analysis"
    /// Raised when a field changes meaning. New optional fields do not need
    /// a new version: readers skip what they do not know.
    public static let currentVersion = 1

    public struct Marker: Codable, Equatable, Sendable {
        public var name: String
        public var frequencyHz: Double
        /// Can't be moved, changed or cleared until unlocked.
        public var locked: Bool
        /// The receiver's tuning when it was placed; not in older files.
        public var tuning: MarkerTuning?

        /// "pinned" in the file, from when locks were pins, so that older
        /// analyses open and older builds read newer ones.
        private enum CodingKeys: String, CodingKey {
            case name, frequencyHz, tuning
            case locked = "pinned"
        }

        public init(name: String, frequencyHz: Double, locked: Bool, tuning: MarkerTuning? = nil) {
            self.name = name
            self.frequencyHz = frequencyHz
            self.locked = locked
            self.tuning = tuning
        }
    }

    /// A kept measurement bar between two markers, named.
    public struct BarPair: Codable, Equatable, Sendable {
        public var from: String
        public var to: String

        public init(from: String, to: String) {
            self.from = from
            self.to = to
        }
    }

    /// A frequency range in hertz.
    public struct Span: Codable, Equatable, Sendable {
        public var lowerHz: Double
        public var upperHz: Double

        public init(lowerHz: Double, upperHz: Double) {
            self.lowerHz = min(lowerHz, upperHz)
            self.upperHz = max(lowerHz, upperHz)
        }

        public init(_ range: ClosedRange<Double>) { self.init(lowerHz: range.lowerBound, upperHz: range.upperBound) }

        public var range: ClosedRange<Double> { lowerHz ... upperHz }
    }

    /// "auto", or "manual" with a span.
    public struct Band: Codable, Equatable, Sendable {
        public var mode: String
        public var span: Span?

        public static let auto = Band(mode: "auto", span: nil)
        public static func manual(_ span: Span) -> Band { Band(mode: "manual", span: span) }
    }

    /// One tuner's centre frequency and sample rate. Gain, input and the
    /// receiver itself are global settings, not part of an analysis.
    public struct Tuner: Codable, Equatable, Sendable {
        public var centerFrequencyHz: Double
        public var sampleRate: Double

        public init(centerFrequencyHz: Double, sampleRate: Double) {
            self.centerFrequencyHz = centerFrequencyHz
            self.sampleRate = sampleRate
        }
    }

    public struct Tuning: Codable, Equatable, Sendable {
        public var tuners: [Tuner]
        /// Which tuner the waterfall showed.
        public var displayedTuner: Int

        public init(tuners: [Tuner], displayedTuner: Int) {
            self.tuners = tuners
            self.displayedTuner = displayedTuner
        }
    }

    /// The Listen controls that belong to a signal. Volume and output are
    /// global.
    public struct Listen: Codable, Equatable, Sendable {
        /// `ListenMode` id: "am", "nfm", "dstar" and so on.
        public var mode: String
        public var vfoHz: Double
        public var filterHz: Double
        public var squelchDB: Double?
        public var toneSquelchHz: Double?
        /// `AudioAGC` raw value.
        public var agc: String?

        public init(mode: String, vfoHz: Double, filterHz: Double, squelchDB: Double?, agc: String?, toneSquelchHz: Double? = nil) {
            self.mode = mode
            self.vfoHz = vfoHz
            self.filterHz = filterHz
            self.squelchDB = squelchDB
            self.toneSquelchHz = toneSquelchHz
            self.agc = agc
        }
    }

    public struct Inspector: Codable, Equatable, Sendable {
        public var span: Span
        public var followsAnalysisBand: Bool
        public var fftSize: Int
        /// `InspectorTab` raw value.
        public var tab: String
        /// True when it was cut from a region of the IQ buffer. The buffer
        /// is not saved, so it comes back as a live inspector on the band.
        public var wasRegion: Bool

        public init(span: Span, followsAnalysisBand: Bool, fftSize: Int, tab: String, wasRegion: Bool) {
            self.span = span
            self.followsAnalysisBand = followsAnalysisBand
            self.fftSize = fftSize
            self.tab = tab
            self.wasRegion = wasRegion
        }
    }

    public struct Recording: Codable, Equatable, Sendable {
        /// "~/…" when inside the home folder, so no user name is written.
        public var path: String

        public init(path: String) { self.path = path }

        public init(url: URL, home: URL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)) {
            let full = url.standardizedFileURL.path
            let homePath = home.standardizedFileURL.path
            if !homePath.isEmpty, homePath != "/", full.hasPrefix(homePath + "/") {
                path = "~" + full.dropFirst(homePath.count)
            } else {
                path = full
            }
        }

        public func url(home: URL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)) -> URL {
            if path.hasPrefix("~/") { return home.appendingPathComponent(String(path.dropFirst(2))) }
            return URL(fileURLWithPath: path)
        }

        public var fileName: String { (path as NSString).lastPathComponent }
    }

    public var format = AnalysisSession.formatName
    public var version = AnalysisSession.currentVersion
    public var name: String
    public var created: Date
    public var modified: Date
    /// The app version that wrote it, for troubleshooting.
    public var appVersion: String?
    /// True for the snapshot kept automatically at quit (not named by the user).
    public var automatic: Bool?

    public var notes: String?
    public var markers: [Marker]?
    /// Kept measurement bars, by marker name; part of the markers element.
    public var measurementBars: [BarPair]?
    public var analysisBand: Band?
    public var backgroundZones: [Span]?
    public var view: Span?
    public var tuning: Tuning?
    public var listen: Listen?
    public var inspectors: [Inspector]?
    public var scanPlan: ScanPlan?
    public var recording: Recording?
    /// Where levels were referred: a `ReferencePlane` raw value,
    /// "antennaTerminals" or "receiverInput".
    public var levelPlane: String?

    public init(name: String, created: Date = Date(), modified: Date? = nil) {
        self.name = name
        self.created = created
        self.modified = modified ?? created
    }

    /// The elements this file holds.
    public var elements: Set<AnalysisElement> {
        var set: Set<AnalysisElement> = []
        if markers != nil { set.insert(.markers) }
        if analysisBand != nil { set.insert(.analysisBand) }
        if backgroundZones != nil { set.insert(.backgroundZones) }
        if view != nil { set.insert(.view) }
        if tuning != nil { set.insert(.tuning) }
        if listen != nil { set.insert(.listen) }
        if inspectors != nil { set.insert(.inspectors) }
        if scanPlan != nil { set.insert(.scanPlan) }
        if recording != nil { set.insert(.recording) }
        if levelPlane != nil { set.insert(.levelPlane) }
        if let notes, !notes.isEmpty { set.insert(.notes) }
        return set
    }

    /// Keeps only `elements`.
    public func keeping(_ elements: Set<AnalysisElement>) -> AnalysisSession {
        var copy = self
        if !elements.contains(.markers) { copy.markers = nil }
        if !elements.contains(.analysisBand) { copy.analysisBand = nil }
        if !elements.contains(.backgroundZones) { copy.backgroundZones = nil }
        if !elements.contains(.view) { copy.view = nil }
        if !elements.contains(.tuning) { copy.tuning = nil }
        if !elements.contains(.listen) { copy.listen = nil }
        if !elements.contains(.inspectors) { copy.inspectors = nil }
        if !elements.contains(.scanPlan) { copy.scanPlan = nil }
        if !elements.contains(.recording) { copy.recording = nil }
        if !elements.contains(.levelPlane) { copy.levelPlane = nil }
        if !elements.contains(.notes) { copy.notes = nil }
        return copy
    }

    /// True when a newer app wrote it; the parts this version knows are still read.
    public var isNewerFormat: Bool { version > Self.currentVersion }

    enum CodingKeys: String, CodingKey {
        case format, version, name, created, modified, appVersion, automatic, notes, markers, measurementBars, analysisBand,
             backgroundZones, view, tuning, listen, inspectors, scanPlan, recording, levelPlane
    }

    /// Each part is read on its own, so a part another version wrote
    /// differently is skipped instead of losing the whole analysis.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        format = (try? c.decodeIfPresent(String.self, forKey: .format)) ?? Self.formatName
        guard format == Self.formatName else {
            throw DecodingError.dataCorruptedError(forKey: .format, in: c, debugDescription: "Not an open-SIGINT-station analysis")
        }
        version = (try? c.decodeIfPresent(Int.self, forKey: .version)) ?? 1
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? "Untitled"
        created = (try? c.decodeIfPresent(Date.self, forKey: .created)) ?? Date(timeIntervalSince1970: 0)
        modified = (try? c.decodeIfPresent(Date.self, forKey: .modified)) ?? created
        appVersion = try? c.decodeIfPresent(String.self, forKey: .appVersion)
        automatic = try? c.decodeIfPresent(Bool.self, forKey: .automatic)
        notes = try? c.decodeIfPresent(String.self, forKey: .notes)
        markers = try? c.decodeIfPresent([Marker].self, forKey: .markers)
        measurementBars = try? c.decodeIfPresent([BarPair].self, forKey: .measurementBars)
        analysisBand = try? c.decodeIfPresent(Band.self, forKey: .analysisBand)
        backgroundZones = try? c.decodeIfPresent([Span].self, forKey: .backgroundZones)
        view = try? c.decodeIfPresent(Span.self, forKey: .view)
        tuning = try? c.decodeIfPresent(Tuning.self, forKey: .tuning)
        listen = try? c.decodeIfPresent(Listen.self, forKey: .listen)
        inspectors = try? c.decodeIfPresent([Inspector].self, forKey: .inspectors)
        scanPlan = try? c.decodeIfPresent(ScanPlan.self, forKey: .scanPlan)
        recording = try? c.decodeIfPresent(Recording.self, forKey: .recording)
        levelPlane = try? c.decodeIfPresent(String.self, forKey: .levelPlane)
    }

    public static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        encoder.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        return encoder
    }

    public static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        decoder.nonConformingFloatDecodingStrategy = .convertFromString(positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        return decoder
    }
}

/// One saved analysis, as listed in Open Analysis.
public struct AnalysisSummary: Identifiable, Equatable, Sendable {
    public var url: URL
    public var name: String
    public var modified: Date
    public var elements: Set<AnalysisElement>
    public var automatic: Bool

    public var id: URL { url }
}

/// One saved state of an analysis file that the user declined to continue.
struct DeclinedAnalysis: Codable, Equatable, Sendable {
    var file: String
    var modified: Date

    init(_ summary: AnalysisSummary) {
        file = summary.url.lastPathComponent
        modified = summary.modified
    }

    func matches(_ summary: AnalysisSummary) -> Bool {
        self == DeclinedAnalysis(summary)
    }
}

/// The folder of saved analyses: one `<name>.analysis.json` per analysis,
/// plus `last-session.analysis.json`, kept automatically at quit.
public struct AnalysisLibrary: Sendable {
    public static let suffix = ".analysis.json"
    public static let automaticFileName = "last-session" + suffix
    public static let automaticName = "Last session (not saved)"

    /// The app's folder in Library. The automatic file is always here.
    public let directory: URL
    /// The Analyses folder in the user's save folder, when there is one.
    public let userDirectory: URL?

    public init(directory: URL, userDirectory: URL? = nil) {
        self.directory = directory
        self.userDirectory = userDirectory
    }

    /// A file name for `name`: letters, digits, spaces, dashes and
    /// underscores kept, anything else replaced, so a name cannot leave the folder.
    public static func fileName(for name: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " -_"))
        var cleaned = String(name.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" })
        cleaned = cleaned.trimmingCharacters(in: .whitespaces)
        if cleaned.isEmpty || cleaned == "last-session" { cleaned = "Untitled" }
        return String(cleaned.prefix(100)) + suffix
    }

    /// Where an analysis of that name is, or would be saved. One saved in
    /// Library before the save folder was chosen is replaced there, so there
    /// are never two of it.
    public func url(for name: String) -> URL {
        let file = Self.fileName(for: name)
        let library = directory.appendingPathComponent(file)
        guard let user = userDirectory?.appendingPathComponent(file) else { return library }
        let files = FileManager.default
        return !files.fileExists(atPath: user.path) && files.fileExists(atPath: library.path) ? library : user
    }

    public var automaticURL: URL { directory.appendingPathComponent(Self.automaticFileName) }

    /// Writes `session` to its name's file (or the automatic file), replacing it.
    @discardableResult
    public func save(_ session: AnalysisSession) throws -> URL {
        let url = session.automatic == true ? automaticURL : url(for: session.name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try AnalysisSession.encoder().encode(session).write(to: url, options: .atomic)
        return url
    }

    public func load(_ url: URL) throws -> AnalysisSession {
        try AnalysisSession.decoder().decode(AnalysisSession.self, from: Data(contentsOf: url))
    }

    public func delete(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }

    /// Every readable analysis, newest first.
    public func list() -> [AnalysisSummary] {
        let files = [directory, userDirectory].compactMap { $0 }.flatMap {
            (try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)) ?? []
        }
        return files.filter { $0.lastPathComponent.hasSuffix(Self.suffix) }
            .compactMap { url -> AnalysisSummary? in
                guard let session = try? load(url) else { return nil }
                return AnalysisSummary(url: url, name: session.automatic == true ? Self.automaticName : session.name,
                                       modified: session.modified, elements: session.elements,
                                       automatic: session.automatic == true)
            }
            .sorted { $0.modified > $1.modified }
    }
}

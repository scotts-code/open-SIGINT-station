// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTScan

/// What the scan is doing, for the menu, the status line and the scan window.
public struct ScanStatus: Equatable, Sendable {
    public var phase: ScanPhase = .idle
    public var stepIndex = 0
    public var stepCount = 0
    public var pass = 0
    public var passesCompleted = 0
    public var visits = 0
    public var revisits = 0
    public var revisit = false
    public var centerHz: Double = 0
    public var usableLowHz: Double = 0
    public var usableHighHz: Double = 0
    /// Seconds into the current dwell, and candidates still being measured.
    public var dwellSeconds: Double = 0
    public var candidates = 0
    public var holding = 0
    public var hits = 0
    public var started: Date?
    /// Planned time for a pass with no extended dwells, seconds.
    public var plannedPassSeconds: Double = 0
    /// How long the last pass took, seconds.
    public var lastPassSeconds: Double?
    /// Longest gap since a step with signals was visited, seconds.
    public var longestRevisitGap: Double?
    /// Why the last scan stopped, or why one could not start.
    public var message: String?

    public init() {}

    public var isRunning: Bool { phase == .settling || phase == .dwelling || phase == .paused }
    public var isPaused: Bool { phase == .paused }
}

/// Display-ready arrays of a scan, thinned to at most `maximumColumns`.
public struct ScanDisplay: Equatable, Sendable {
    public static let maximumColumns = 1_024

    public var name: String
    public var span: ClosedRange<Double>
    public var frequencies: [Double]
    public var percentile10: [Float]
    public var median: [Float]
    public var percentile90: [Float]
    public var maximum: [Float]
    public var floor: [Float]
    public var occupancy: [Float]
    /// Stitched waterfall: one row per finished pass (newest last), plus
    /// the pass in progress, in stored dBFS levels (no unit offset).
    public var passRows: [[UInt8]]
    public var currentPass: [Float]
    public var bands: [ScanBandSummary]
    public var hits: [ScanHit]
    public var steps: [ScanStep]
    /// "dBFS", or "dBm" when calibrated; added to the levels above.
    public var unit: String
    public var unitOffsetDB: Double
    public var occupancyThresholdDB: Double

    package init(survey: ScanSurvey, bands: [ScanBandSummary], unit: String, unitOffsetDB: Double) {
        let grid = survey.grid
        let step = max(1, Int((Double(grid.columnCount) / Double(Self.maximumColumns)).rounded(.up)))
        let picks = Array(stride(from: 0, to: grid.columnCount, by: step))
        let offset = Float(unitOffsetDB)
        // Thinning keeps the strongest column of each group for the maximum
        // and the percentiles, so narrow carriers stay visible.
        func strongest(_ values: [Float], shift: Bool = true) -> [Float] {
            picks.map { p in
                var best: Float = .nan
                for i in p ..< min(p + step, values.count) where values[i].isFinite {
                    best = best.isFinite ? max(best, values[i]) : values[i]
                }
                return shift && best.isFinite ? best + offset : best
            }
        }
        func lowest(_ values: [Float]) -> [Float] {
            picks.map { p in
                var best: Float = .nan
                for i in p ..< min(p + step, values.count) where values[i].isFinite {
                    best = best.isFinite ? min(best, values[i]) : values[i]
                }
                return best.isFinite ? best + offset : best
            }
        }
        name = survey.name
        span = grid.span
        frequencies = picks.map(grid.frequency(ofColumn:))
        percentile10 = strongest(grid.percentile(0.1))
        median = strongest(grid.percentile(0.5))
        percentile90 = strongest(grid.percentile(0.9))
        maximum = strongest(grid.maxHold)
        floor = lowest(grid.floor)
        occupancy = strongest(grid.occupancy, shift: false)
        passRows = grid.passRows.suffix(240).map { row in picks.map { p in row[p ..< min(p + step, row.count)].max() ?? 0 } }
        // Colors only: the waterfall keeps the stored dBFS levels.
        currentPass = strongest(grid.currentPass, shift: false)
        self.bands = bands
        hits = survey.hits
        steps = survey.steps
        self.unit = unit
        self.unitOffsetDB = unitOffsetDB
        occupancyThresholdDB = survey.plan.occupancyThresholdDB
    }
}

#if canImport(Observation)
import Observation

/// The scan plan (kept between launches) and saved scan results, in
/// Application Support (never in the repository).
@MainActor
@Observable
public final class ScanStore {
    public var plan: ScanPlan {
        didSet { if plan != oldValue { savePlan() } }
    }
    public private(set) var records: [ScanSurveyRecord] = []
    @ObservationIgnored let planURL: URL?
    @ObservationIgnored let recordsDirectory: URL?

    public init(directory: URL?) {
        planURL = directory?.appendingPathComponent("scan-plan.json")
        recordsDirectory = directory?.appendingPathComponent("Scans", isDirectory: true)
        var plan = ScanPlan()
        if let planURL, let data = try? Data(contentsOf: planURL), let saved = try? JSONDecoder().decode(ScanPlan.self, from: data) {
            plan = saved
        }
        if plan.ranges.isEmpty, let hf = ScanPreset.all.first { plan.ranges = hf.ranges }
        self.plan = plan
        loadRecords()
    }

    private func savePlan() {
        guard let planURL else { return }
        try? FileManager.default.createDirectory(at: planURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? encoder.encode(plan).write(to: planURL, options: .atomic)
    }

    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        decoder.nonConformingFloatDecodingStrategy = .convertFromString(positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        return decoder
    }

    static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        return encoder
    }

    private func loadRecords() {
        guard let recordsDirectory,
              let files = try? FileManager.default.contentsOfDirectory(at: recordsDirectory, includingPropertiesForKeys: nil) else { return }
        let decoder = Self.decoder()
        records = files.filter { $0.pathExtension == "json" }
            .compactMap { try? decoder.decode(ScanSurveyRecord.self, from: Data(contentsOf: $0)) }
            .sorted { $0.started < $1.started }
    }

    /// Saves a scan's results; returns the file.
    @discardableResult
    public func save(_ record: ScanSurveyRecord) -> URL? {
        records.removeAll { $0.id == record.id }
        records.append(record)
        guard let recordsDirectory else { return nil }
        try? FileManager.default.createDirectory(at: recordsDirectory, withIntermediateDirectories: true)
        let url = recordsDirectory.appendingPathComponent("scan-\(record.id.uuidString).json")
        do {
            try Self.encoder().encode(record).write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }

    public func remove(id: UUID) {
        records.removeAll { $0.id == id }
        guard let recordsDirectory else { return }
        try? FileManager.default.removeItem(at: recordsDirectory.appendingPathComponent("scan-\(id.uuidString).json"))
    }
}
#endif

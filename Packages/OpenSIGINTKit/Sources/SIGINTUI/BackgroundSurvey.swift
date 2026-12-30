// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTDetect
import SIGINTDisplay
import SIGINTProfiles
import SIGINTSources

/// A saved description of the background at one place and time, for
/// comparing environments (home against field, day against night).
///
/// Holds the receiver and antenna profile names and the gain, never a
/// serial number or a location: surveys are stored in Application Support
/// and the user decides where they go.
public struct BackgroundSurvey: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var name: String
    public var date: Date
    public var centerFrequency: Double
    public var spanLow: Double
    public var spanHigh: Double
    /// Column frequencies, hertz (at most `maximumColumns`).
    public var frequencies: [Double]
    public var median: [Float]
    public var percentile10: [Float]
    public var percentile90: [Float]
    /// Share of time above the occupancy threshold per column, 0...1.
    public var occupancy: [Float]
    public var noiseFloorDB: Float
    public var floorSpreadDB: Float
    public var floorDriftDBPerHour: Float?
    public var occupancyThresholdDB: Float
    public var duration: Double
    public var lineCount: Int
    /// "dBFS", or "dBm" when an amplitude calibration applied.
    public var unit: String
    /// Added to dBFS to get `unit` (0 for dBFS).
    public var unitOffsetDB: Double
    public var receiverModel: String?
    public var antennaName: String?
    public var gain: String?
    public var amplitude: AmplitudeSummary?
    public var notes: String?

    /// Amplitude statistics of the raw signal, when there was one.
    public struct AmplitudeSummary: Codable, Sendable, Equatable {
        public var levelsDB: [Double]
        public var exceedance: [Double]
        public var kurtosis: Double
        public var vdDB: Double
        public var peakToAverageDB: Double
        public var verdict: String
        public var bandLow: Double
        public var bandHigh: Double
        public var seconds: Double

        public init(_ stats: AmplitudeStatistics, band: ClosedRange<Double>, sampleRate: Double) {
            levelsDB = stats.levelsDB
            exceedance = stats.exceedance
            kurtosis = stats.kurtosis
            vdDB = stats.vdDB
            peakToAverageDB = stats.peakToAverageDB
            verdict = stats.verdict.name
            bandLow = band.lowerBound
            bandHigh = band.upperBound
            seconds = sampleRate > 0 ? Double(stats.sampleCount) / sampleRate : 0
        }
    }

    public static let maximumColumns = 512

    public init(name: String, date: Date = Date(), statistics: BackgroundStatistics, unit: String = "dBFS",
                unitOffsetDB: Double = 0, receiverModel: String? = nil, antennaName: String? = nil, gain: String? = nil,
                amplitude: AmplitudeSummary? = nil) {
        id = UUID()
        self.name = name
        self.date = date
        centerFrequency = (statistics.span.lowerBound + statistics.span.upperBound) / 2
        spanLow = statistics.span.lowerBound
        spanHigh = statistics.span.upperBound
        let step = max(1, Int((Double(statistics.frequencies.count) / Double(Self.maximumColumns)).rounded(.up)))
        func thin(_ values: [Float]) -> [Float] { stride(from: 0, to: values.count, by: step).map { values[$0] } }
        frequencies = stride(from: 0, to: statistics.frequencies.count, by: step).map { statistics.frequencies[$0] }
        let offset = Float(unitOffsetDB)
        median = thin(statistics.curve(0.5) ?? []).map { $0 + offset }
        percentile10 = thin(statistics.curve(0.1) ?? []).map { $0 + offset }
        percentile90 = thin(statistics.curve(0.9) ?? []).map { $0 + offset }
        occupancy = thin(statistics.occupancy)
        noiseFloorDB = statistics.noiseFloorDB + offset
        floorSpreadDB = statistics.floorSpreadDB
        floorDriftDBPerHour = statistics.floorDriftDBPerHour
        occupancyThresholdDB = statistics.occupancyThresholdDB
        duration = statistics.duration
        lineCount = statistics.lineCount
        self.unit = unit
        self.unitOffsetDB = unitOffsetDB
        self.receiverModel = receiverModel
        self.antennaName = antennaName
        self.gain = gain
        self.amplitude = amplitude
    }

    /// Median level at a frequency (nearest column), or nil outside the span.
    public func medianLevel(at frequency: Double) -> Float? {
        guard frequency >= spanLow, frequency <= spanHigh, !frequencies.isEmpty else { return nil }
        var best = 0
        var low = 0, high = frequencies.count - 1
        while low <= high {
            let mid = (low + high) / 2
            if frequencies[mid] < frequency { low = mid + 1 } else { high = mid - 1 }
        }
        best = min(max(low, 0), frequencies.count - 1)
        if best > 0, abs(frequencies[best - 1] - frequency) < abs(frequencies[best] - frequency) { best -= 1 }
        return median[best]
    }
}

/// How one survey differs from a reference.
public struct SurveyComparison: Sendable, Equatable {
    /// Frequencies both surveys cover, hertz.
    public var frequencies: [Double]
    /// `survey - reference` median level at each frequency, dB.
    public var deltaDB: [Float]
    /// Median of `deltaDB`: the overall change of the background.
    public var medianDeltaDB: Float
    public var floorDeltaDB: Float
    public var kurtosisDelta: Double?
    /// False when the units differ (one calibrated, one not): the levels
    /// cannot be compared, only the shapes.
    public var sameUnits: Bool

    public init?(survey: BackgroundSurvey, reference: BackgroundSurvey) {
        let low = max(survey.spanLow, reference.spanLow), high = min(survey.spanHigh, reference.spanHigh)
        guard high > low else { return nil }
        var frequencies: [Double] = []
        var delta: [Float] = []
        for (i, f) in survey.frequencies.enumerated() where f >= low && f <= high {
            guard let r = reference.medianLevel(at: f) else { continue }
            frequencies.append(f)
            delta.append(survey.median[i] - r)
        }
        guard !delta.isEmpty else { return nil }
        self.frequencies = frequencies
        deltaDB = delta
        let sorted = delta.sorted()
        medianDeltaDB = sorted[sorted.count / 2]
        floorDeltaDB = survey.noiseFloorDB - reference.noiseFloorDB
        if let a = survey.amplitude, let b = reference.amplitude { kurtosisDelta = a.kurtosis - b.kurtosis }
        sameUnits = survey.unit == reference.unit
    }
}

extension BackgroundSurvey {
    /// dBFS to dBm offset at a frequency from the receiver's amplitude
    /// calibration (nearest point), nil when uncalibrated or the gain is not fixed.
    public static func calibrationOffset(receiver: ReceiverProfile, settings: ReceiverSettings?, at frequency: Double) -> Double? {
        guard let points = receiver.calibration?.fullScaleDBm, !points.isEmpty else { return nil }
        if let settings, !settings.gain.isFixed { return nil }
        return points.min { abs($0.frequencyHz - frequency) < abs($1.frequencyHz - frequency) }?.value
    }
}

#if canImport(Observation)
import Observation

/// Saved background surveys, as JSON in Application Support (never in the repository).
@MainActor
@Observable
public final class BackgroundSurveyStore {
    public private(set) var surveys: [BackgroundSurvey] = []
    @ObservationIgnored let url: URL?

    public init(url: URL?) {
        self.url = url
        if let url, let data = try? Data(contentsOf: url) {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            surveys = (try? decoder.decode([BackgroundSurvey].self, from: data)) ?? []
        }
    }

    public func add(_ survey: BackgroundSurvey) {
        surveys.removeAll { $0.name == survey.name }
        surveys.append(survey)
        persist()
    }

    public func remove(id: UUID) {
        surveys.removeAll { $0.id == id }
        persist()
    }

    public func survey(id: UUID?) -> BackgroundSurvey? { surveys.first { $0.id == id } }

    private func persist() {
        guard let url else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try? encoder.encode(surveys).write(to: url, options: .atomic)
    }
}
#endif

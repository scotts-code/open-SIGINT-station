// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(Observation)
import Foundation
import Observation
import SIGINTCore
import SIGINTDetect
import SIGINTDecode
import SIGINTDisplay
import SIGINTFrames
import SIGINTSources

/// One inspector window: a zoomed look at a slice of the spectrum, either
/// live (the analysis band, as it arrives) or a region cut from the IQ
/// buffer, with its own FFT size and level range, measurement, the
/// modulation spectrum and Save as SigMF.
@MainActor
@Observable
public final class InspectorController: Identifiable {
    public enum Source: String, Sendable { case live, region }

    public let id: Int
    public private(set) var source: Source
    /// Hertz, absolute when the capture center is known.
    public private(set) var band: ClosedRange<Double>
    /// A live inspector follows the analysis band as it moves.
    public var followsAnalysisBand = true
    public var fftSize = 1_024 {
        didSet { if fftSize != oldValue { fftChanged() } }
    }
    public var autoScale = true
    public var scale = DisplayScale.default
    /// A frozen live inspector stops taking new lines.
    public var frozen = false
    /// Spectrum lines, newest first, dBFS, lowest frequency first.
    public private(set) var lines: [[Float]] = []
    /// Seconds between lines.
    public private(set) var lineInterval: Double = 0
    /// The latest (live) or the average (region) spectrum.
    public private(set) var spectrum: [Float] = []
    public private(set) var extract: ExtractedRegion?
    /// Power over time for a region, dBFS.
    public private(set) var envelope: [Float] = []
    public private(set) var envelopeInterval: Double = 0
    public private(set) var measurements: [MeasurementRow] = []
    public private(set) var notes: [String] = []
    public internal(set) var isWorking = false
    public private(set) var lastSaved: URL?
    public private(set) var channelRate: Double = 0
    // Modulation spectrum.
    public var modulationLevel: ModulationSpectrum.Level = .median
    public var modulationSeconds: Double = 20
    public private(set) var modulation: ModulationSpectrum?
    public var referenceName: String?
    // Background characterization.
    /// Seconds of display history the statistics cover (nil: all of it).
    public var backgroundSeconds: Double? = 300
    /// Seconds of raw signal for the amplitude statistics (live).
    public var amplitudeSeconds: Double = 5
    public var occupancyThresholdDB: Float = 6
    public private(set) var background: BackgroundStatistics?
    public private(set) var amplitude: AmplitudeStatistics?
    public private(set) var amplitudeRate: Double = 0
    public var compareSurveyID: UUID?
    // Traces, symbol cursors and bits (see InspectorController+Bits).
    public var tab: InspectorTab = .signal
    public var bitsSettings = BitsSettings()
    /// The line code picked in the Bits tab; turned into the first steps.
    public var lineCode: LineCodeChoice = .none
    public var lsbFirst = false
    public internal(set) var frameAnalysis: FrameAnalysis?
    public internal(set) var constellation: [ConstellationPoint] = []
    /// Amplitude, frequency and phase reduced for drawing (see TraceOverview).
    public internal(set) var traceOverviews: [TraceOverview] = []
    public var cursors: SymbolCursors?

    @ObservationIgnored weak var station: StationController?
    @ObservationIgnored var liveEnd: Int?
    @ObservationIgnored private var region: WaterfallRegion?
    /// Most lines kept.
    public nonisolated static let maximumLines = 400

    init(id: Int, station: StationController, band: ClosedRange<Double>) {
        self.id = id
        self.station = station
        source = .live
        self.band = band
    }

    init(id: Int, station: StationController, region: WaterfallRegion) {
        self.id = id
        self.station = station
        source = .region
        band = region.frequency
        self.region = region
        followsAnalysisBand = false
    }

    public var title: String {
        let center = (band.lowerBound + band.upperBound) / 2
        let width = FrequencyFormatting.string(hertz: band.upperBound - band.lowerBound)
        let kind = source == .live ? (frozen ? "frozen" : "live") : "region"
        return "Inspector \(id): \(FrequencyFormatting.string(hertz: center, decimals: 3)), \(width) (\(kind))"
    }

    public var bandwidth: Double { band.upperBound - band.lowerBound }

    func setBand(_ newBand: ClosedRange<Double>) {
        guard newBand != band, newBand.upperBound > newBand.lowerBound else { return }
        band = newBand
        lines.removeAll()
        liveEnd = nil
    }

    // MARK: Live

    /// Takes a stretch of the newest raw signal: cuts the band out, keeps
    /// the samples from `keepFrom` to `keepTo` (the rest only fed the filter)
    /// and adds spectrum lines for them.
    func process(liveSlice slice: RollingIQBuffer.Slice, keepFrom: Int, keepTo: Int) {
        let band = self.band
        let fftSize = self.fftSize
        isWorking = true
        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) { () -> ([[Float]], Double, Double)? in
                let center = slice.centerFrequency ?? 0
                let middle = (band.lowerBound + band.upperBound) / 2
                guard let channel = Channel(from: slice.samples, sampleRate: slice.sampleRate, offset: middle - center,
                                            bandwidth: band.upperBound - band.lowerBound) else { return nil }
                let first = max((keepFrom - slice.startIndex) / channel.decimation, 0)
                let last = min((keepTo - slice.startIndex) / channel.decimation, channel.count)
                guard last - first >= fftSize else { return nil }
                let kept = Array(channel.samples[(2 * first) ..< (2 * last)])
                let seconds = Double(last - first) / channel.sampleRate
                // About 30 lines a second, at least one frame each.
                let wanted = max(1, min(Int((seconds * 30).rounded()), (last - first) / fftSize))
                let lines = InspectorMath.spectrogram(samples: kept, sampleRate: channel.sampleRate, fftSize: fftSize,
                                                      maximumLines: wanted)
                return (lines, seconds / Double(max(lines.count, 1)), channel.sampleRate)
            }.value
            guard let self else { return }
            self.isWorking = false
            guard let (newLines, interval, rate) = result, !newLines.isEmpty, !self.frozen else { return }
            self.channelRate = rate
            self.lineInterval = interval
            self.lines.insert(contentsOf: newLines.reversed(), at: 0)
            if self.lines.count > Self.maximumLines { self.lines.removeLast(self.lines.count - Self.maximumLines) }
            self.spectrum = newLines[newLines.count - 1]
            self.fitScale()
        }
    }

    /// Turns the last `seconds` of the live view into a region, so it can be
    /// measured and saved.
    public func snapshot(seconds: Double = 5) async {
        guard let station, let newest = station.displayHistory.newestNumber,
              let oldest = station.displayHistory.oldestNumber else { return }
        let lines = max(Int(seconds * station.waterfall.rowsPerSecond), 2)
        guard let region = WaterfallRegion.between(max(newest - lines, oldest), newest, frequencies: band.lowerBound, band.upperBound,
                                                   in: station.displayHistory,
                                                   linesPerSecond: station.waterfall.rowsPerSecond) else { return }
        source = .region
        frozen = true
        followsAnalysisBand = false
        self.region = region
        await loadRegion()
    }

    // MARK: Region

    /// Cuts the region out of the IQ buffer and computes its pictures.
    func loadRegion() async {
        guard let station, let region else { return }
        isWorking = true
        defer { isWorking = false }
        guard let extracted = await station.extract(region) else {
            notes = [station.coverage(of: region).summary]
            return
        }
        extract = extracted
        channelRate = extracted.sampleRate
        frameAnalysis = nil
        constellation = []
        traceOverviews = []
        cursors = nil
        notes = extracted.notes
        measurements = []
        modulation = nil
        await computePictures()
    }

    /// Uses an already extracted region (tests).
    func use(_ extracted: ExtractedRegion) {
        extract = extracted
        channelRate = extracted.sampleRate
        frameAnalysis = nil
        constellation = []
        traceOverviews = []
        cursors = nil
    }

    private func computePictures() async {
        guard let extracted = extract else { return }
        let fftSize = self.fftSize
        let result = await Task.detached(priority: .userInitiated) { () -> ([[Float]], [Float], Double) in
            let lines = InspectorMath.spectrogram(samples: extracted.samples, sampleRate: extracted.sampleRate, fftSize: fftSize,
                                                  maximumLines: InspectorController.maximumLines)
            let envelope = InspectorMath.envelope(samples: extracted.samples, sampleRate: extracted.sampleRate, points: 600)
            return (lines, envelope.values, envelope.interval)
        }.value
        lines = result.0.reversed()
        lineInterval = result.0.isEmpty ? 0 : extracted.duration / Double(result.0.count)
        envelope = result.1
        envelopeInterval = result.2
        spectrum = Self.average(result.0)
        fitScale()
    }

    private func fftChanged() {
        switch source {
        case .live:
            lines.removeAll()
        case .region:
            Task { await computePictures() }
        }
    }

    // MARK: Tools

    /// Runs the measurement pipeline on the region (a live inspector takes
    /// a snapshot first).
    public func measure() async {
        if source == .live { await snapshot() }
        guard let extracted = extract, let station else { return }
        isWorking = true
        let receiver = station.receiver?.profile
        let settings = station.displayedSettings
        let antenna = station.activeAntenna
        let result = await Task.detached(priority: .userInitiated) {
            RegionMeasurement.rows(for: extracted, receiver: receiver, settings: settings, antenna: antenna)
        }.value
        measurements = result.rows
        notes = result.notes
        // The coarse display-data track too, for comparison with the IQ result.
        if let region {
            var lines: [HistoryLine] = []
            for number in region.lines { if let line = station.displayHistory.line(number: number) { lines.append(line) } }
            let band = region.frequency
            let track = await Task.detached(priority: .userInitiated) {
                DisplaySweepTrack.rows(lines: lines, band: band, receiver: receiver, settings: settings, antenna: antenna)
            }.value
            if track.rows.contains(where: { $0.name == "Sweep rate" && $0.value != "not measured" }) {
                measurements += track.rows
                notes += track.notes
            }
        }
        isWorking = false
    }

    /// Computes the modulation spectrum of the band's level over the last
    /// `modulationSeconds` (live) or over the region.
    /// The raw signal of the inspector's band: the extract for a region,
    /// otherwise the newest `seconds` of the IQ buffer cut to the band.
    func bandSamples(seconds: Double) async -> ([Float], Double)? {
        if source == .region {
            guard let extracted = extract else { return nil }
            return (extracted.samples, extracted.sampleRate)
        }
        guard let station, let range = station.capture.sampleRange(channel: station.displayedChannel),
              let newest = station.displayHistory.newest, newest.sampleRate > 0 else { return nil }
        let count = Int(seconds * newest.sampleRate)
        guard let slice = station.capture.slice(channel: station.displayedChannel,
                                                range: max(range.upperBound - count, range.lowerBound) ..< range.upperBound)
        else { return nil }
        let band = self.band
        let cut = await Task.detached(priority: .userInitiated) { () -> Channel? in
            let center = slice.centerFrequency ?? 0
            return Channel(from: slice.samples, sampleRate: slice.sampleRate,
                           offset: (band.lowerBound + band.upperBound) / 2 - center, bandwidth: band.upperBound - band.lowerBound)
        }.value
        guard let cut else { return nil }
        return (cut.samples, cut.sampleRate)
    }

    /// The station's active background zones inside this band, as offsets
    /// from the band's center (empty when none apply).
    var zoneOffsets: [ClosedRange<Double>] {
        guard let station else { return [] }
        let center = (band.lowerBound + band.upperBound) / 2
        return station.activeBackgroundZones.compactMap { zone in
            let low = max(zone.lowerBound, band.lowerBound), high = min(zone.upperBound, band.upperBound)
            return high > low ? (low - center) ... (high - center) : nil
        }
    }

    /// Level statistics of the display history (whole span) and amplitude
    /// statistics of this band's raw signal.
    public func computeBackground() async {
        guard let station else { return }
        isWorking = true
        defer { isWorking = false }
        background = await station.backgroundStatistics(seconds: backgroundSeconds, occupancyThresholdDB: occupancyThresholdDB)
        if let cut = await bandSamples(seconds: amplitudeSeconds), cut.1 > 0 {
            let input = cut.0
            amplitudeRate = cut.1
            amplitude = await Task.detached(priority: .userInitiated) { AmplitudeStatistics(samples: input) }.value
        } else {
            amplitude = nil
            notes = ["No raw signal for this band, so no amplitude statistics: the IQ buffer may not reach back that far."]
        }
    }

    /// Saves the statistics as a named survey; returns it.
    @discardableResult
    public func saveSurvey(name: String) -> BackgroundSurvey? {
        guard let station, let background else { return nil }
        let summary = amplitude.map { BackgroundSurvey.AmplitudeSummary($0, band: band, sampleRate: amplitudeRate) }
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        let survey = station.makeSurvey(name: trimmed.isEmpty ? Self.defaultSurveyName(Date()) : trimmed,
                                        statistics: background, amplitude: summary)
        station.backgroundSurveys.add(survey)
        return survey
    }

    /// "Survey 2026-12-12 14:05" in local time.
    nonisolated static func defaultSurveyName(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return "Survey " + formatter.string(from: date)
    }

    public func computeModulation() async {
        guard station != nil else { return }
        isWorking = true
        defer { isWorking = false }
        guard let cut = await bandSamples(seconds: modulationSeconds), cut.1 > 0 else { return }
        let input = cut.0, rate = cut.1
        let level = modulationLevel
        let zones = zoneOffsets
        modulation = await Task.detached(priority: .userInitiated) {
            ModulationSpectrum(samples: input, sampleRate: rate, level: level, zones: zones)
        }.value
        if modulation == nil {
            notes = ["Too little signal for a modulation spectrum: it needs at least 4 seconds of raw signal."]
        }
    }

    /// Saves the region (a live inspector takes a snapshot first) as SigMF.
    public func save() async {
        if source == .live { await snapshot() }
        guard let extracted = extract, let station else { return }
        lastSaved = station.save(extracted)
    }

    /// Moves the listening frequency and filter to the band and turns audio on.
    public func listen() {
        guard let station else { return }
        station.setAudioEnabled(true)
        station.setVFO((band.lowerBound + band.upperBound) / 2)
        station.setFilterWidth(bandwidth)
    }

    // MARK: Helpers

    private func fitScale() {
        guard autoScale, let fitted = DisplayScale.fitted(to: spectrum) else { return }
        scale = fitted
    }

    static func average(_ lines: [[Float]]) -> [Float] {
        guard let first = lines.first else { return [] }
        var sum = [Double](repeating: 0, count: first.count)
        for line in lines where line.count == first.count {
            for i in line.indices { sum[i] += pow(10, Double(line[i]) / 10) }
        }
        return sum.map { Float(10 * log10(max($0 / Double(lines.count), 1e-30))) }
    }

    /// Frequency of column `index` of `count` across the band.
    public func frequency(ofColumn index: Int, of count: Int) -> Double {
        band.lowerBound + bandwidth * (Double(index) + 0.5) / Double(max(count, 1))
    }
}

/// Modulation spectra kept for comparison, saved as JSON in Application
/// Support (never in the repository).
@MainActor
@Observable
public final class ModulationReferenceStore {
    public private(set) var references: [ModulationReference] = []
    @ObservationIgnored let url: URL?

    public init(url: URL?) {
        self.url = url
        if let url, let data = try? Data(contentsOf: url),
           let saved = try? JSONDecoder().decode([ModulationReference].self, from: data) {
            references = saved
        }
    }

    public func add(_ reference: ModulationReference) {
        references.removeAll { $0.name == reference.name }
        references.append(reference)
        persist()
    }

    public func remove(named name: String) {
        references.removeAll { $0.name == name }
        persist()
    }

    public func reference(named name: String?) -> ModulationReference? {
        references.first { $0.name == name }
    }

    private func persist() {
        guard let url else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(references).write(to: url, options: .atomic)
    }
}
#endif

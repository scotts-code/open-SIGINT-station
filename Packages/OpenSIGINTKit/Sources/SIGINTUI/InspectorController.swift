// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import Observation
import SIGINTAudio
import SIGINTCore
import SIGINTDetect
import SIGINTDecode
import SIGINTDisplay
import SIGINTFrames
import SIGINTMeasure
import SIGINTSources

/// One inspector window: a zoomed look at a slice of the spectrum, either
/// live (the analysis band, as it arrives) or a region cut from the IQ
/// buffer, with its own FFT size and level range, measurement, the
/// modulation spectrum and Save I/Q.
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
        didSet { if fftSize != oldValue, !settingFFT { fftChanged() } }
    }
    /// The colors fit the picture by themselves.
    public var autoScale = true {
        didSet { if autoScale, !oldValue { fitColors() } }
    }
    /// The spectrum's vertical axis, always fitted.
    public private(set) var scale = DisplayScale.default
    /// The levels of the waterfall's darkest and brightest colors.
    public private(set) var colorScale = DisplayScale.default
    /// The levels its sliders run over, nil with nothing to show.
    public private(set) var colorRange: ClosedRange<Double>?
    public var look = WaterfallLook() {
        didSet {
            station?.inspectorLook = look
            if look.smoothing != oldValue.smoothing || look.levelsNoise != oldValue.levelsNoise { smooth() }
        }
    }
    /// Seconds to a point over hertz to a point on the main waterfall when
    /// the inspector opened, nil when not known.
    @ObservationIgnored let secondsPerHertz: Double?
    /// The lines as drawn: `lines`, leveled and smoothed as `look` says.
    public private(set) var shownLines: [[Float]] = []
    @ObservationIgnored private(set) var smoothing: Task<Void, Never>?
    /// A frozen live inspector stops taking new lines.
    public var frozen = false
    /// Spectrum lines, newest first, dBFS, lowest frequency first.
    public private(set) var lines: [[Float]] = []
    /// Counts the pictures shown, so a view can tell a new one.
    @ObservationIgnored private(set) var pictureNumber = 0
    /// How many spectra each line of a box is the mean of.
    @ObservationIgnored private var framesPerLine = 1
    /// The part of the box on the picture. Zooming changes the view only.
    public private(set) var zoom = PictureZoom.whole
    /// The part `lines` were worked out for: a closer view takes a moment.
    public private(set) var linesZoom = PictureZoom.whole
    /// The whole box's picture, kept while a part of it is shown closer.
    @ObservationIgnored private var boxPicture: (lines: [[Float]], framesPerLine: Int)?
    /// The whole box as drawn, which shows until a closer view is ready.
    public private(set) var shownBoxLines: [[Float]] = []
    @ObservationIgnored private(set) var boxPictureNumber = 0
    @ObservationIgnored private(set) var zooming: Task<Void, Never>?
    /// The FFT size of the closer view: chosen to suit it, unless picked.
    public private(set) var zoomFFTSize = 1_024
    @ObservationIgnored private var pickedZoomFFT = false
    /// The picture's width over its height on screen, for that choice.
    @ObservationIgnored var pictureRatio = 2.0
    /// Seconds between lines.
    public private(set) var lineInterval: Double = 0
    /// The latest (live) or the average (region) spectrum.
    public private(set) var spectrum: [Float] = []
    public private(set) var extract: ExtractedRegion? {
        didSet {
            repeats = RepeatSearch()
            decodeNumber += 1
            decodeTask?.cancel()
            decoding = SignalDecode()
        }
    }
    /// What Decode found in `extract` (see SignalDecode).
    public internal(set) var decoding = SignalDecode()
    @ObservationIgnored var decodeTask: Task<SignalDecode, Never>?
    @ObservationIgnored var decodeNumber = 0
    /// What Find Repeats found in `extract` (see InspectorRepeats).
    public internal(set) var repeats = RepeatSearch()
    /// Power over time for a region, dBFS.
    public private(set) var envelope: [Float] = []
    public private(set) var envelopeInterval: Double = 0
    public internal(set) var measurements: [MeasurementRow] = []
    /// The measured signals, one line each, strongest first.
    public internal(set) var signalList: [SignalListItem] = []
    /// Set by clicking a column heading.
    public var listOrder: SignalListOrder?
    /// The list as shown.
    public var sortedSignals: [SignalListItem] { listOrder?.sort(signalList) ?? signalList }
    /// Signals are being looked for and measured.
    public private(set) var isMeasuring = false
    /// Lines of the list that are open.
    public internal(set) var openItems: Set<String> = []
    /// The region has been measured, whether or not anything was found.
    public private(set) var hasMeasured = false
    /// How far a pulse must rise above the noise to count, dB. Changing it
    /// measures again.
    public var pulseThresholdDB = PulseSensitivity.standardDB {
        didSet { if pulseThresholdDB != oldValue, hasMeasured { measureAgainSoon() } }
    }
    @ObservationIgnored private(set) var remeasuring: Task<Void, Never>?
    @ObservationIgnored private var measurementNumber = 0
    @ObservationIgnored private var cancelMeasuring: (() -> Void)?
    /// Where each measured signal sits, for marking it on the plots.
    public internal(set) var signals: [MeasuredSignal] = []
    /// Known signals each measured signal may be, by signal id.
    public internal(set) var matches: [Int: SignalMatches] = [:] {
        didSet {
            // A finished check changes no signal.
            if oldValue.mapValues(\.identification) != matches.mapValues(\.identification) { trials = [:] }
        }
    }
    /// Decoders tried on the measured signals, and those running now.
    var trials: [TrialKey: SignalTrial] = [:]
    var tryingDecoders: Set<TrialKey> = []
    /// The signal picked in the list or on the plots, which highlight it.
    public var selectedSignalID: Int?
    /// The signal whose rows the pointer is over.
    public var hoveredSignalID: Int?
    /// A cut through the waterfall (see WaterfallSlice).
    public var slice: WaterfallSlice?
    /// Seconds the traces show (nil: the whole region).
    public var traceWindow: ClosedRange<Double>?
    public private(set) var notes: [String] = []
    /// The raw signal of the box is missing or covers only its newest part,
    /// in the words of the box's tool bar. Stays after measuring.
    public private(set) var signalWarning: String?
    public internal(set) var isWorking = false
    public private(set) var channelRate: Double = 0
    #if canImport(AVFoundation)
    /// Plays the box's saved signal (Play), beside live listening.
    public let player = CapturedSignalPlayer()
    #endif
    /// The box's signal is being demodulated for Play.
    public private(set) var isPreparingPlay = false
    /// What Play did, or why it didn't play.
    public private(set) var playNote: String?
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
    /// Carrier and symbol lock choices in the Traces tab.
    public var lockSettings = LockSettings()
    public internal(set) var signalLock: SignalLock?
    /// The carrier loop's corrected phase and its frequency, reduced for
    /// drawing (empty when the loop did not run).
    public internal(set) var lockOverviews: [TraceOverview] = []

    @ObservationIgnored weak var station: StationController?
    @ObservationIgnored var liveEnd: Int?
    @ObservationIgnored private var region: WaterfallRegion?
    /// The whole box and its FFT size, while only a part of it is shown.
    private var whole: (extract: ExtractedRegion, fftSize: Int)?
    @ObservationIgnored private var settingFFT = false
    @ObservationIgnored private(set) var refining: Task<Void, Never>?
    /// Measure as soon as the region is cut out (Identify Selection).
    @ObservationIgnored var measuresWhenLoaded = false
    /// The box on the waterfall it was opened on, by number.
    public internal(set) var selectionID: Int?
    /// Most lines kept.
    public nonisolated static let maximumLines = 400
    /// Most lines of a box: about one for each row of pixels of the tallest
    /// picture on a Retina display. A smaller box drawn inside gets as many
    /// again, so it shows finer time.
    public nonisolated static let maximumBoxLines = 1_200

    init(id: Int, station: StationController, band: ClosedRange<Double>) {
        self.id = id
        self.station = station
        source = .live
        self.band = band
        secondsPerHertz = nil
        look = station.inspectorLook
    }

    /// `scale` is `secondsPerHertz`, for a box that isn't on the waterfall
    /// as it is; nil works it out.
    init(id: Int, station: StationController, region: WaterfallRegion, scale: Double? = nil) {
        self.id = id
        let duration = region.time.upperBound - region.time.lowerBound, width = region.frequency.upperBound - region.frequency.lowerBound
        secondsPerHertz = scale ?? (duration > 0 && width > 0 ? station.shapeOnWaterfall(region).map { $0 * duration / width } : nil)
        self.station = station
        source = .region
        band = region.frequency
        self.region = region
        followsAnalysisBand = false
        look = station.inspectorLook
    }

    public var title: String {
        let center = (band.lowerBound + band.upperBound) / 2
        let width = FrequencyFormatting.string(hertz: band.upperBound - band.lowerBound)
        let kind = source == .live ? (frozen ? "frozen" : "live") : "region"
        let owner = selectionID.map { WaterfallSelection.name($0) + ", " } ?? ""
        return "\(owner)Inspector \(id): \(FrequencyFormatting.string(hertz: center, decimals: 3)), \(width) (\(kind))"
    }

    public var bandwidth: Double { band.upperBound - band.lowerBound }

    /// The frequencies the spectrum and waterfall span: the cut-out's
    /// (which a box reaching past the capture trims), else the band.
    public var shownBand: ClosedRange<Double> {
        guard source == .region, let extract, extract.bandwidth > 0 else { return band }
        return (extract.centerFrequency - extract.bandwidth / 2) ... (extract.centerFrequency + extract.bandwidth / 2)
    }

    /// The signal the plots highlight: the one under the pointer in the
    /// table, else the selected one.
    public var highlightedSignalID: Int? { hoveredSignalID ?? selectedSignalID }

    /// Picks the signal at a frequency (and, on the waterfall, a time in
    /// seconds from the region's start): the smallest one that holds the
    /// point, with a little slack so a narrow signal can still be hit.
    /// Picking nothing clears the selection. Returns the picked id.
    @discardableResult
    public func selectSignal(atFrequency frequency: Double, time: Double?, frequencySlack: Double = 0,
                             timeSlack: Double = 0) -> Int? {
        let hits = signals.filter { signal in
            guard frequency >= signal.frequency.lowerBound - frequencySlack,
                  frequency <= signal.frequency.upperBound + frequencySlack else { return false }
            guard let time else { return true }
            return time >= signal.time.lowerBound - timeSlack && time <= signal.time.upperBound + timeSlack
        }
        let picked = hits.min { a, b in
            let wa = a.frequency.upperBound - a.frequency.lowerBound, wb = b.frequency.upperBound - b.frequency.lowerBound
            return wa < wb
        }
        selectedSignalID = picked?.id
        if let picked { openItems.insert(picked.label) }
        return picked?.id
    }

    /// Opens a line of the list and picks its signal, or closes it.
    public func toggle(_ item: SignalListItem) {
        if openItems.remove(item.id) != nil {
            if let id = item.signalID, id == selectedSignalID { selectedSignalID = nil }
        } else {
            openItems.insert(item.id)
            if let id = item.signalID { selectedSignalID = id }
        }
    }

    public func openAll() { openItems = Set(signalList.map(\.id)) }

    public func closeAll() {
        openItems = []
        selectedSignalID = nil
    }

    /// Takes a new measurement. Signals are numbered anew each time, so
    /// open lines and the pick follow the signal at the same place.
    func show(rows: [MeasurementRow], signals new: [MeasuredSignal], reports: [SignalReport]) {
        func successor(_ old: MeasuredSignal) -> MeasuredSignal? {
            let center = (old.frequency.lowerBound + old.frequency.upperBound) / 2
            func distance(_ s: MeasuredSignal) -> Double { abs((s.frequency.lowerBound + s.frequency.upperBound) / 2 - center) }
            let slack = max(old.frequency.upperBound - old.frequency.lowerBound, 0.01 * bandwidth) / 2
            guard let nearest = new.min(by: { distance($0) < distance($1) }), distance(nearest) <= slack else { return nil }
            return nearest
        }
        var open: Set<String> = []
        for old in signals where openItems.contains(old.label) {
            if let next = successor(old) { open.insert(next.label) }
        }
        let picked = signals.first { $0.id == selectedSignalID }.flatMap(successor)
        measurements = rows
        signals = new
        signalList = SignalListItem.items(reports: reports, rows: rows)
        openItems = open
        selectedSignalID = picked?.id
        hoveredSignalID = nil
        hasMeasured = true
    }

    /// Measures again once the slider has rested for a moment.
    private func measureAgainSoon() {
        remeasuring?.cancel()
        // Shown from the first move of the slider, so a slow measurement
        // never looks like a slider that does nothing.
        isMeasuring = true
        remeasuring = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            await self?.measure()
        }
    }

    func setBand(_ newBand: ClosedRange<Double>) {
        guard newBand != band, newBand.upperBound > newBand.lowerBound else { return }
        band = newBand
        clearLines()
        liveEnd = nil
    }

    // MARK: Live

    /// Takes a stretch of the newest raw signal: cuts the band out, keeps
    /// the samples from `keepFrom` to `keepTo` (the rest only fed the filter)
    /// and adds spectrum lines for them.
    /// `cut` takes the samples from the buffer; it runs off the main thread,
    /// since a live stretch at a high rate is a large copy.
    func process(liveSlice cut: @escaping @Sendable () -> RollingIQBuffer.Slice?, keepFrom: Int, keepTo: Int) {
        let band = self.band
        let fftSize = self.fftSize
        isWorking = true
        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) { () -> ([[Float]], Double, Double)? in
                guard let slice = cut() else { return nil }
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
                                                      maximumLines: wanted, bandwidth: band.upperBound - band.lowerBound)
                return (lines, seconds / Double(max(lines.count, 1)), channel.sampleRate)
            }.value
            guard let self else { return }
            self.isWorking = false
            guard let (newLines, interval, rate) = result, !newLines.isEmpty, !self.frozen else { return }
            self.channelRate = rate
            self.lineInterval = interval
            self.framesPerLine = 1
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
            signalWarning = station.coverage(of: region).summary
            return
        }
        whole = nil
        adopt(extracted)
        await computePictures()
        if measuresWhenLoaded {
            measuresWhenLoaded = false
            await measure()
        }
    }

    /// Shows the inspector's signal, already cut out (see `openInspector(for:with:)`).
    func load(_ extracted: ExtractedRegion) async {
        isWorking = true
        defer { isWorking = false }
        fitFFT(to: extracted, from: fftSize, at: extracted.sampleRate)
        adopt(extracted)
        await computePictures()
        if measuresWhenLoaded {
            measuresWhenLoaded = false
            await measure()
        }
    }

    // MARK: Part of the box

    /// The inspector shows and uses only a part of its box.
    public var isRefined: Bool { whole != nil }

    /// Narrows everything the inspector shows and does to a smaller box
    /// inside the one shown. Returns false when that would be too small.
    @discardableResult
    func refine(to part: BoxPart) -> Bool {
        guard source == .region, let shown = extract else { return false }
        guard var smaller = shown.part(part) else {
            notes = ["That part is too small to use: it holds too few samples. Draw it wider or longer."]
            return false
        }
        if let station { smaller.region = station.withItsLines(smaller.region, in: shown.region.lines) }
        if whole == nil { whole = (shown, fftSize) }
        fitFFT(to: smaller, from: fftSize, at: shown.sampleRate)
        replace(with: smaller)
        return true
    }

    /// Goes back to the whole box.
    func showWholeBox() {
        guard let (extracted, size) = whole else { return }
        whole = nil
        settingFFT = true
        fftSize = size
        settingFFT = false
        replace(with: extracted)
    }

    private func replace(with extracted: ExtractedRegion) {
        let again = hasMeasured || isMeasuring
        adopt(extracted)
        isMeasuring = again
        refining?.cancel()
        refining = Task { [weak self] in
            await self?.computePictures()
            if again, !Task.isCancelled { await self?.measure() }
        }
    }

    private func fitFFT(to extracted: ExtractedRegion, from size: Int, at rate: Double) {
        settingFFT = true
        fftSize = extracted.fftSize(like: size, at: rate)
        settingFFT = false
    }

    /// Takes a cut-out signal as the one to show, and forgets what was found
    /// in the one before.
    private func adopt(_ extracted: ExtractedRegion) {
        region = extracted.region
        band = extracted.region.frequency
        zooming?.cancel()
        (zoom, linesZoom, boxPicture, pickedZoomFFT) = (.whole, .whole, nil, false)
        extract = extracted
        signalWarning = extracted.coverage.flatMap { $0.state == .full ? nil : $0.summary }
        channelRate = extracted.sampleRate
        frameAnalysis = nil
        constellation = []
        traceOverviews = []
        cursors = nil
        notes = extracted.notes
        measurements = []
        signalList = []
        openItems = []
        hasMeasured = false
        remeasuring?.cancel()
        cancelMeasuring?()
        isMeasuring = false
        measurementNumber += 1
        signals = []
        matches = [:]
        selectedSignalID = nil
        slice = nil
        traceWindow = nil
        modulation = nil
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
        // Fewer with a very fine FFT, to stay within some 10 million cells.
        let most = min(Self.maximumBoxLines, max(Self.maximumLines, 10_000_000 / InspectorMath.keptBins(
            of: fftSize, sampleRate: extracted.sampleRate, bandwidth: extracted.bandwidth).count))
        let result = await Task.detached(priority: .userInitiated) { () -> ([[Float]], [Float], Double) in
            let lines = InspectorMath.spectrogram(samples: extracted.samples, sampleRate: extracted.sampleRate, fftSize: fftSize,
                                                  maximumLines: most, bandwidth: extracted.bandwidth)
            let envelope = InspectorMath.envelope(samples: extracted.samples, sampleRate: extracted.sampleRate, points: 600)
            return (lines, envelope.values, envelope.interval)
        }.value
        // Another part may have been picked meanwhile.
        guard extract?.region == extracted.region, extract?.startIndex == extracted.startIndex, self.fftSize == fftSize else { return }
        boxPicture = (result.0.reversed(), InspectorMath.framesPerLine(count: extracted.count, fftSize: fftSize, maximumLines: most))
        envelope = result.1
        envelopeInterval = result.2
        // A closer view, if there is one by now, stays.
        if zoom.isWhole { showBoxPicture() } else { smooth() }
    }

    private func showBoxPicture() {
        guard let boxPicture, let extract else { return }
        linesZoom = .whole
        lines = boxPicture.lines
        lineInterval = lines.isEmpty ? 0 : extract.duration / Double(lines.count)
        framesPerLine = boxPicture.framesPerLine
        spectrum = Self.average(lines)
        fitScale()
    }

    // MARK: Zoom

    /// The frequencies on the picture.
    public var pictureBand: ClosedRange<Double> {
        let band = shownBand, width = band.upperBound - band.lowerBound
        return (band.lowerBound + zoom.frequency.lowerBound * width) ... (band.lowerBound + zoom.frequency.upperBound * width)
    }

    /// The frequencies `lines` and `spectrum` span.
    public var linesBand: ClosedRange<Double> {
        let band = shownBand, width = band.upperBound - band.lowerBound
        return (band.lowerBound + linesZoom.frequency.lowerBound * width) ... (band.lowerBound + linesZoom.frequency.upperBound * width)
    }

    /// "1.25 kHz by 0.35 s" while a part of the box shows.
    public var zoomText: String? {
        guard !zoom.isWhole else { return nil }
        let band = pictureBand, time = pictureTime, seconds = time.upperBound - time.lowerBound
        let length = seconds >= 1 ? String(format: "%.1f s", seconds) : String(format: seconds >= 0.01 ? "%.0f ms" : "%.2f ms", seconds * 1_000)
        return "Showing " + FrequencyFormatting.compact(hertz: band.upperBound - band.lowerBound, digits: 3) + " by " + length
    }

    /// The times on the picture, seconds from the box's start.
    public var pictureTime: ClosedRange<Double> {
        let duration = extract?.duration ?? 0
        return (zoom.time.lowerBound * duration) ... (zoom.time.upperBound * duration)
    }

    /// The FFT size behind the picture shown.
    public var shownFFTSize: Int {
        get { zoom.isWhole ? fftSize : zoomFFTSize }
        set {
            guard !zoom.isWhole else { return fftSize = newValue }
            pickedZoomFFT = true
            zoomFFTSize = newValue
            computeCloserView()
        }
    }

    /// Where the offsets on the frequency scale count from, nil for actual
    /// frequencies: the picked signal's center, else the box's.
    var scaleCenter: (frequency: Double, signal: Int?)? {
        guard look.scales == .fromOrigin else { return nil }
        if let picked = signals.first(where: { $0.id == selectedSignalID }) {
            return ((picked.frequency.lowerBound + picked.frequency.upperBound) / 2, picked.id)
        }
        return ((shownBand.lowerBound + shownBand.upperBound) / 2, nil)
    }

    /// Zooms the view in time and frequency about the middle of what shows.
    public func zoomPicture(by factor: Double) { zoomPicture(frequency: factor, time: factor, atX: 0.5, y: 0.5) }

    /// Zooms about a place on the picture, from its left and its top.
    func zoomPicture(frequency: Double, time: Double, atX x: Double, y: Double, from start: PictureZoom? = nil) {
        guard let extract else { return }
        let old = start ?? zoom
        setZoom(old.zoomed(frequency: frequency, time: time, around: old.boxX(x), 1 - old.boxY(y),
                           patches: extract.bandwidth * extract.duration))
    }

    /// Moves a zoomed view with its content, by parts of the picture to the
    /// right and down. Returns whether it could move.
    @discardableResult
    func movePicture(right: Double, down: Double) -> Bool {
        let moved = zoom.moved(frequency: -right, time: down)
        guard moved != zoom else { return false }
        setZoom(moved)
        return true
    }

    public func setZoom(_ new: PictureZoom) {
        guard source == .region, let extract, new != zoom else { return }
        zoom = new
        if new.isWhole {
            zooming?.cancel()
            pickedZoomFFT = false
            showBoxPicture()
            return
        }
        if !pickedZoomFFT {
            zoomFFTSize = InspectorMath.detailFFT(hertz: pictureBand.upperBound - pictureBand.lowerBound,
                                                  seconds: pictureTime.upperBound - pictureTime.lowerBound, ratio: pictureRatio,
                                                  rate: extract.sampleRate, count: extract.count)
        }
        computeCloserView()
    }

    /// Works the shown part out from the raw signal, once the zoom has
    /// rested for a moment.
    private func computeCloserView() {
        zooming?.cancel()
        guard let extracted = extract else { return }
        let zoom = zoom, size = zoomFFTSize
        zooming = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled else { return }
            let found = await Task.detached(priority: .userInitiated) {
                InspectorMath.detail(samples: extracted.samples, sampleRate: extracted.sampleRate, bandwidth: extracted.bandwidth,
                                     zoom: zoom, fftSize: size, maximumLines: Self.maximumBoxLines)
            }.value
            guard !Task.isCancelled, let self, !found.isEmpty else { return }
            self.linesZoom = zoom
            self.lines = found.reversed()
            let seconds = (zoom.time.upperBound - zoom.time.lowerBound) * extracted.duration
            self.lineInterval = seconds / Double(found.count)
            self.framesPerLine = max(Int(self.lineInterval * extracted.sampleRate / Double(max(size / 2, 1))), 1)
            self.spectrum = Self.average(found)
            self.fitScale()
        }
    }

    /// The levels a slice runs through: those of the closer view if it lies
    /// inside it, else the whole box's. The slice comes back as places on
    /// that picture, `time` in seconds from the box's start.
    func picture(for slice: WaterfallSlice) -> (lines: [[Float]], band: ClosedRange<Double>, time: ClosedRange<Double>, slice: WaterfallSlice) {
        let duration = extract?.duration ?? 0, band = shownBand, width = band.upperBound - band.lowerBound
        guard !linesZoom.isWhole, linesZoom.holds(slice) else {
            return (linesZoom.isWhole ? lines : boxPicture?.lines ?? [], band, 0 ... duration, slice)
        }
        let part = linesZoom
        return (lines, (band.lowerBound + part.frequency.lowerBound * width) ... (band.lowerBound + part.frequency.upperBound * width),
                (part.time.lowerBound * duration) ... (part.time.upperBound * duration), part.onPicture(slice))
    }

    private func fftChanged() {
        switch source {
        case .live:
            clearLines()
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
        isMeasuring = true
        // An older measurement would only hold this one up.
        cancelMeasuring?()
        measurementNumber += 1
        let number = measurementNumber
        let threshold = pulseThresholdDB
        // As it was when the box was drawn, if that was noted.
        let reception = extracted.reception
        let receiver = reception == nil ? station.receiver?.profile : reception?.profile
        let settings = reception == nil ? station.displayedSettings : reception?.settings
        let antenna = reception == nil ? station.activeAntenna : reception?.antenna
        let work = Task.detached(priority: .userInitiated) {
            // Measure first; names are only compared with what was measured.
            let measured = RegionMeasurement.measure(extracted, receiver: receiver, settings: settings, antenna: antenna,
                                                     pulseThresholdDB: threshold)
            let matched = Result { try SignalMatching.matches(for: measured.reports, centerKnown: extracted.centerKnown) }
            return (rows: measured.rows, signals: measured.signals, notes: measured.notes, reports: measured.reports, matched: matched)
        }
        cancelMeasuring = { work.cancel() }
        let result = await work.value
        // A later measurement (the slider moved on) replaces this one.
        guard number == measurementNumber else { return }
        show(rows: result.rows, signals: result.signals, reports: result.reports)
        notes = result.notes
        switch result.matched {
        case let .success(found): matches = found
        case let .failure(error):
            matches = [:]
            notes.append("Known signals were not compared: \(error)")
        }
        isMeasuring = false
        // The coarse display-data track too, for comparison with the IQ result.
        if let region {
            var lines: [HistoryLine] = []
            for number in region.lines { if let line = station.displayHistory.line(number: number) { lines.append(line) } }
            let band = region.frequency
            let track = await Task.detached(priority: .userInitiated) {
                DisplaySweepTrack.rows(lines: lines, band: band, receiver: receiver, settings: settings, antenna: antenna)
            }.value
            guard number == measurementNumber else { return }
            if track.rows.contains(where: { $0.name == "Sweep rate" && $0.value != "not measured" }) {
                measurements += track.rows
                signalList = SignalListItem.items(reports: result.reports, rows: measurements)
                notes += track.notes
            }
        }
        isWorking = false
        await checkSignals { number == measurementNumber }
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
        let capture = station.capture, channel = station.displayedChannel
        let wanted = max(range.upperBound - count, range.lowerBound) ..< range.upperBound
        let band = self.band
        let cut = await Task.detached(priority: .userInitiated) { () -> Channel? in
            guard let slice = capture.slice(channel: channel, range: wanted) else { return nil }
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
        station.save(extracted)
    }

    /// Moves the listening frequency to the band and turns audio on, with
    /// the mode and filter that suit the signal (see listenSuggestion); with
    /// nothing known, the filter is the band's width.
    public func listen() {
        guard let station else { return }
        let middle = (band.lowerBound + band.upperBound) / 2
        let suggestion = listenSuggestion()
        station.setAudioEnabled(true)
        station.setVFO(middle)
        station.applyListenSuggestion(suggestion, at: middle)
        if suggestion == nil { station.setFilterWidth(bandwidth) }
    }

    /// The Listen mode and filter for this band: the measured signal at its
    /// middle (or the only one), if Measure matched it to a known type,
    /// else the band plan's usual mode. Nil: nothing known.
    func listenSuggestion() -> ListenSuggestion? {
        guard let station else { return nil }
        let middle = (band.lowerBound + band.upperBound) / 2
        let signal = signals.first { $0.frequency.contains(middle) } ?? (signals.count == 1 ? signals.first : nil)
        let width = signal.map { $0.frequency.upperBound - $0.frequency.lowerBound }
        return StationController.suggestListening(estimate: nil, width: width, at: middle, usual: station.usualListening(at: middle),
                                                  identified: signal.flatMap { matches[$0.id] })
    }

    /// Plays the box's saved signal (the last 5 seconds, for a live
    /// inspector) through the speakers, demodulated with the mode Listen
    /// would pick, while the live receiver keeps running. The privacy rules
    /// apply as they do live.
    public func play() async {
        #if canImport(AVFoundation)
        if player.isPlaying {
            player.stop()
            return
        }
        #endif
        if source == .live { await snapshot() }
        guard let extracted = extract, let station else { return }
        guard extracted.centerKnown else {
            playNote = "Not played: this signal came without its frequency, so the privacy rules can't be checked."
            return
        }
        let middle = (band.lowerBound + band.upperBound) / 2
        let suggestion = listenSuggestion()
        let mode = suggestion?.mode ?? station.audio.demod.mode
        let range = mode.bandwidthRange
        let width = suggestion?.bandwidth ?? min(max(bandwidth, range.lowerBound), range.upperBound)
        let settings = DemodSettings(mode: mode, vfoFrequency: middle, bandwidth: width)
        isPreparingPlay = true
        let clip = await Task.detached(priority: .userInitiated) {
            CapturedAudio.demodulate(samples: extracted.samples, sampleRate: extracted.sampleRate,
                                     centerFrequency: extracted.centerFrequency, settings: settings)
        }.value
        isPreparingPlay = false
        playNote = Self.playNote(clip, mode: mode, width: width)
        #if canImport(AVFoundation)
        player.play(clip, volume: station.audio.volume)
        #endif
    }

    static func playNote(_ clip: CapturedAudio, mode: DemodMode, width: Double) -> String {
        if clip.blocked { return "Not played: listening is blocked in this band by the privacy rules." }
        if clip.audio.isEmpty { return "Nothing to play: the saved signal is too short." }
        var text = String(format: "Played %.1f s of the saved signal as %@, %@", clip.seconds, mode.name,
                          FrequencyFormatting.compact(hertz: width))
        if let tone = clip.tone { text += String(format: " · access tone %.1f Hz", tone) }
        return text
    }

    // MARK: Helpers

    private func clearLines() {
        smoothing?.cancel()
        lines.removeAll()
        shownLines.removeAll()
        shownBoxLines.removeAll()
    }

    private func fitScale() {
        if var fitted = InspectorMath.fittedScale(lines) {
            // A narrow carrier is too few cells to count in the fit.
            if let peak = spectrum.max() { fitted.ceilingDB = max(fitted.ceilingDB, peak + 3) }
            scale = fitted
        }
        smooth()
    }

    /// Redraws the waterfall from `lines`. Leveling comes first, so a steady
    /// line doesn't smear into its neighbors. A full picture takes a moment,
    /// so it runs beside the main thread.
    private func smooth() {
        smoothing?.cancel()
        let smoothingLevel = look.smoothing, levels = look.levelsNoise, lines = lines
        // While zoomed, the whole box is drawn the same way beneath.
        let part = linesZoom, box = part.isWhole ? nil : boxPicture?.lines
        guard smoothingLevel != .off || levels, !lines.isEmpty else {
            smoothing = nil
            show(lines, box: box ?? lines)
            return
        }
        smoothing = Task { [weak self] in
            let (picture, whole) = await Task.detached(priority: .userInitiated) { () -> ([[Float]], [[Float]]) in
                func smoothed(_ lines: [[Float]]) -> [[Float]] { InspectorMath.smoothed(lines, smoothingLevel) }
                guard let box else {
                    let picture = smoothed(levels ? NoiseLeveling.leveled(lines) : lines)
                    return (picture, picture)
                }
                return (smoothed(levels ? NoiseLeveling.leveled(lines, by: box, part: part.frequency) : lines),
                        smoothed(levels ? NoiseLeveling.leveled(box) : box))
            }.value
            guard !Task.isCancelled else { return }
            self?.show(picture, box: whole)
        }
    }

    private func show(_ picture: [[Float]], box: [[Float]]) {
        shownLines = picture
        pictureNumber += 1
        if source == .region {
            shownBoxLines = box
            boxPictureNumber += 1
        }
        colorRange = InspectorMath.sliderRange(picture)
        if autoScale { fitColors() }
    }

    private func fitColors() {
        // The mean of several spectra is as steady as a smoothed picture.
        let fitted = look.smoothing == .off && framesPerLine < 4 ? InspectorMath.fittedScale(shownLines) : InspectorMath.fittedScale(smoothed: shownLines)
        if let fitted { colorScale = fitted }
    }

    /// Sets the darkest or brightest level by hand. The two stay at least
    /// 1 dB apart: one pushes the other along.
    func setColorLimit(_ key: WritableKeyPath<DisplayScale, Float>, to level: Float) {
        autoScale = false
        colorScale.setLimit(key, to: level)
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

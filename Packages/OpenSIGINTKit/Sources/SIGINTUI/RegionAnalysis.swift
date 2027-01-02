// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTAudio
import SIGINTCore
import SIGINTDetect
import SIGINTDisplay
import SIGINTMeasure
import SIGINTProfiles
import SIGINTRadar
import SIGINTSources

/// A box drawn on the waterfall: a stretch of time and a band of frequency.
public struct WaterfallRegion: Sendable, Equatable {
    public var channel: Int
    /// Hertz, absolute when the capture's center is known.
    public var frequency: ClosedRange<Double>
    /// Display history line numbers, oldest to newest.
    public var lines: ClosedRange<Int>
    /// Wall-clock seconds since 2001-01-01, as `HistoryLine.time`.
    public var time: ClosedRange<Double>
    /// The source's sample indices the box covers.
    public var samples: Range<Int>
    public var sampleRate: Double
    /// The source started over inside the box (a recording looped back to
    /// its start, or was moved back by hand): sample indices restart there,
    /// so `samples` and `time` cover only the part after the newest restart.
    public var restarted: Bool

    public init(channel: Int, frequency: ClosedRange<Double>, lines: ClosedRange<Int>, time: ClosedRange<Double>,
                samples: Range<Int>, sampleRate: Double, restarted: Bool = false) {
        self.channel = channel
        self.frequency = frequency
        self.lines = lines
        self.time = time
        self.samples = samples
        self.sampleRate = sampleRate
        self.restarted = restarted
    }

    public var duration: Double { time.upperBound - time.lowerBound }
    public var bandwidth: Double { frequency.upperBound - frequency.lowerBound }

    /// How much time the box covers: "850 ms", "12.4 s", "1 min 5.0 s".
    public var durationText: String { Self.durationText(duration) }

    /// How wide the box is: "1.95 MHz", "12.5 kHz", "800 Hz".
    public var widthText: String {
        if bandwidth >= 999_950 { return String(format: "%.2f MHz", bandwidth / 1e6) }
        if bandwidth >= 999.5 { return String(format: "%.1f kHz", bandwidth / 1e3) }
        return String(format: "%.0f Hz", bandwidth)
    }

    static func durationText(_ seconds: Double) -> String {
        if seconds < 0.9995 { return String(format: "%.0f ms", max(seconds, 0) * 1_000) }
        let tenths = Int((seconds * 10).rounded())
        if tenths < 600 { return String(format: "%.1f s", Double(tenths) / 10) }
        return String(format: "%d min %.1f s", tenths / 600, Double(tenths % 600) / 10)
    }

    /// The region between two history lines (in either order) and two
    /// frequencies, or nil if a line is no longer held.
    public static func between(_ a: Int, _ b: Int, frequencies f0: Double, _ f1: Double, in history: DisplayHistory,
                               linesPerSecond: Double) -> WaterfallRegion? {
        let first = min(a, b), last = max(a, b)
        guard let oldest = history.line(number: first), let newer = history.line(number: last),
              oldest.channel == newer.channel, newer.sampleRate > 0 else { return nil }
        // Sample indices only run forward within one run of the source. A
        // box across a restart (a looping recording) keeps the run the
        // newest line belongs to, as a retune keeps the newest tuning.
        var runStart = last
        var runStartLine = newer
        while runStart > first, let previous = history.line(number: runStart - 1), previous.session == newer.session,
              previous.channel == newer.channel, previous.sampleIndex <= runStartLine.sampleIndex {
            runStart -= 1
            runStartLine = previous
        }
        let older = runStartLine
        guard older.sampleRate > 0 else { return nil }
        // The older line's FFT may have started any time after the line
        // before it: take the box from there, but not from before the run.
        let between = max(Int(older.sampleRate / max(linesPerSecond, 0.1)), older.samplesPerLine, 1)
        let start = max(min(older.sampleIndex - between, newer.sampleIndex - 1), 0)
        // A recording's lines can be drawn all at once: go by its samples.
        let startTime = newer.recorded != nil ? newer.time - Double(newer.sampleIndex - start) / newer.sampleRate
            : older.time - Double(older.sampleIndex - start) / older.sampleRate
        return WaterfallRegion(channel: newer.channel, frequency: min(f0, f1) ... max(f0, f1), lines: first ... last,
                               time: min(startTime, newer.time) ... newer.time, samples: start ..< max(newer.sampleIndex, start),
                               sampleRate: older.sampleRate, restarted: runStart > first)
    }
}

/// How much of a region the raw IQ buffer still holds.
public struct IQCoverage: Sendable, Equatable {
    public enum State: Sendable, Equatable {
        /// All of it.
        case full
        /// Only the newer part.
        case partial
        /// None: only the display data exists.
        case displayOnly
    }

    public var requestedSeconds: Double
    public var availableSeconds: Double

    public init(region: WaterfallRegion, buffered: Range<Int>?) {
        // In samples, so a source running faster or slower than real time
        // (a recording) still compares like with like.
        requestedSeconds = region.sampleRate > 0 ? Double(region.samples.count) / region.sampleRate : 0
        guard let buffered, region.sampleRate > 0 else {
            availableSeconds = 0
            return
        }
        let start = max(region.samples.lowerBound, buffered.lowerBound)
        let end = min(region.samples.upperBound, buffered.upperBound)
        availableSeconds = max(Double(end - start), 0) / region.sampleRate
    }

    public var state: State {
        if availableSeconds <= 0 { return .displayOnly }
        return availableSeconds >= 0.999 * requestedSeconds ? .full : .partial
    }

    /// One line for the selection's tool bar and the inspector.
    public var summary: String {
        switch state {
        case .full:
            return "The raw signal is in memory."
        case .partial:
            return String(format: "The raw signal covers the newest %.1f s of %.1f s. The older part has display data only.",
                          availableSeconds, requestedSeconds)
        case .displayOnly:
            return "This is older than the raw signal buffer: only the display data exists."
        }
    }
}

/// A region's raw signal, cut out of the IQ buffer: shifted so the box's
/// center is at 0 Hz, filtered to the box's width and decimated.
public struct ExtractedRegion: Sendable {
    public var region: WaterfallRegion
    /// Interleaved IQ at `sampleRate`.
    public var samples: [Float]
    public var sampleRate: Double
    /// Radio frequency at 0 Hz in `samples` (relative to the capture center
    /// when that is unknown, with `centerKnown` false).
    public var centerFrequency: Double
    public var centerKnown: Bool
    public var bandwidth: Double
    /// Wall-clock time of the first sample (seconds since 2001-01-01).
    public var startTime: Double
    /// Source sample index of the first sample.
    public var startIndex: Int
    /// The receiver's noise around the box, measured before it was cut out.
    public var noise: NoiseReference?
    /// What the signal was received with, when that was kept with the box
    /// (settings may have changed since).
    var reception: SignalReception?
    /// How much of the box this is, when its start was older than the raw
    /// signal buffer. Nil when the start was still held.
    public var coverage: IQCoverage?
    public var notes: [String]

    public var count: Int { samples.count / 2 }
    public var duration: Double { sampleRate > 0 ? Double(count) / sampleRate : 0 }
    var startDate: Date { Date(timeIntervalSinceReferenceDate: startTime) }
    /// The center frequency, or nil when the signal came without one.
    var knownCenter: Double? { centerKnown ? centerFrequency : nil }

    /// "16:52:30" today, "Dec 29, 2026, 16:52:30" on another day.
    func startText(now: Date = Date(), timeZone: TimeZone = .current) -> String {
        PlaybackClock.dated(startDate, now: now, timeZone: timeZone)
    }

    /// - Parameters:
    ///   - slice: the buffered samples for `region.samples`.
    ///   - savedBand: the band the signal's recording really holds, when it
    ///     is a saved region. The box is trimmed to it.
    ///   - timeOfSample: wall-clock time of a source sample index.
    public init?(region: WaterfallRegion, slice: RollingIQBuffer.Slice, savedBand: ClosedRange<Double>? = nil, timeOfSample: (Int) -> Double) {
        let captureCenter = slice.centerFrequency ?? 0
        let spanLow = max(region.frequency.lowerBound, captureCenter - slice.sampleRate / 2)
        let spanHigh = min(region.frequency.upperBound, captureCenter + slice.sampleRate / 2)
        guard spanHigh > spanLow else { return nil }
        var low = spanLow, high = spanHigh
        // Beside a saved region's band there is only what its filter left.
        let held = savedBand.flatMap { $0.lowerBound < spanHigh && $0.upperBound > spanLow ? $0 : nil }
        if let held { (low, high) = (max(low, held.lowerBound), min(high, held.upperBound)) }
        let middle = (low + high) / 2
        guard let channel = Channel(from: slice.samples, sampleRate: slice.sampleRate, offset: middle - captureCenter,
                                    bandwidth: high - low) else { return nil }
        self.region = region
        samples = channel.samples
        sampleRate = channel.sampleRate
        centerFrequency = middle
        centerKnown = slice.centerFrequency != nil
        bandwidth = high - low
        noise = NoiseReference(samples: slice.samples, sampleRate: slice.sampleRate,
                               band: (low - captureCenter) ... (high - captureCenter),
                               recorded: held.map { ($0.lowerBound - captureCenter) ... ($0.upperBound - captureCenter) })
        startIndex = slice.startIndex
        startTime = timeOfSample(slice.startIndex)
        if slice.tooOldSamples > 0 {
            let held = min(region.samples.lowerBound + slice.tooOldSamples, region.samples.upperBound)
            coverage = IQCoverage(region: region, buffered: held ..< region.samples.upperBound)
        }
        var notes: [String] = []
        if slice.missingSamples > 0 {
            notes.append("\(slice.missingSamples) samples the receiver dropped are zeros.")
        }
        if region.restarted {
            notes.append("The recording started over inside the box: only the part after the restart is used.")
        }
        if slice.retuned { notes.append("The receiver was retuned inside the box: only the part after the retune is used.") }
        if let savedBand, high - low < spanHigh - spanLow - 1 || held == nil {
            let limits = String(format: "%.4f to %.4f MHz", savedBand.lowerBound / 1e6, savedBand.upperBound / 1e6)
            notes.append(held == nil
                ? "This box is outside the band this recording holds, \(limits). Nothing here was received: it is only what the filter left when the recording was saved."
                : "This recording holds only \(limits). The rest of the box is left out: nothing was received there.")
        }
        if spanHigh - spanLow < region.bandwidth - 1 { notes.append("The box reaches past the captured span: it is trimmed to the span.") }
        self.notes = notes
    }

    /// A region from samples already cut to the channel (tests, and
    /// signals that do not come from the IQ buffer).
    init(region: WaterfallRegion, samples: [Float], sampleRate: Double, centerFrequency: Double, centerKnown: Bool,
         bandwidth: Double, startTime: Double = 0, noise: NoiseReference? = nil) {
        self.region = region
        self.samples = samples
        self.sampleRate = sampleRate
        self.centerFrequency = centerFrequency
        self.centerKnown = centerKnown
        self.bandwidth = bandwidth
        self.startTime = startTime
        startIndex = 0
        self.noise = noise
        notes = []
    }

    /// Writes the extracted signal as a SigMF recording.
    @discardableResult
    public func save(baseURL: URL, context: RecordingContext) throws -> SigMFRecording {
        var context = context
        context.settings.sampleRate = sampleRate
        context.settings.centerFrequencyHz = centerFrequency
        let description = String(format: "Region %@ wide around %@, cut from the %@ capture",
                                 FrequencyFormatting.string(hertz: bandwidth), FrequencyFormatting.string(hertz: centerFrequency, decimals: 3),
                                 FrequencyFormatting.sampleRate(region.sampleRate))
        let recorder = try IQRecorder(baseURL: baseURL, context: context, channel: region.channel,
                                      startDate: startDate, description: description,
                                      extraGlobal: centerKnown ? SavedBand.fields((centerFrequency - bandwidth / 2) ... (centerFrequency + bandwidth / 2)) : [:])
        try recorder.append(IQBlock(samples: samples, sampleRate: sampleRate, centerFrequency: centerFrequency,
                                    startIndex: 0, channel: region.channel))
        return try recorder.finish()
    }
}

// MARK: Inspector computations

/// What the inspector draws and measures, computed off the main thread.
public enum InspectorMath {
    /// Spectra that go into each of at most `maximumLines` lines: half
    /// overlapped, enough of them to use every sample.
    public static func framesPerLine(count: Int, fftSize: Int, maximumLines: Int) -> Int {
        max(1, Int((Double(count) / Double(max(fftSize / 2, 1)) / Double(max(maximumLines, 1))).rounded()))
    }

    /// Spectrum lines in dBFS (lowest frequency first), oldest first, at most
    /// `maximumLines`. A signal too long for one spectrum a line gets the
    /// mean power of all the spectra in each line's stretch of time: skipping
    /// samples would throw away a weak signal, and show one that repeats at
    /// the wrong rate, like a wheel that seems to turn backwards in a film.
    /// With `bandwidth`, each line keeps only the bins inside it: the
    /// cut-out is sampled faster than the box is wide, and the filter skirts
    /// beyond the box are not part of what was asked for.
    public static func spectrogram(samples: [Float], sampleRate: Double, fftSize: Int, maximumLines: Int,
                                   bandwidth: Double? = nil) -> [[Float]] {
        let count = samples.count / 2
        guard count >= fftSize, fftSize > 1, maximumLines > 0 else { return [] }
        let rows = max(1, min(maximumLines, count / (fftSize / 2)))
        let kept = bandwidth.map { keptBins(of: fftSize, sampleRate: sampleRate, bandwidth: $0) } ?? 0 ..< fftSize
        var lines: [[Float]] = []
        lines.reserveCapacity(rows)
        for row in 0 ..< rows {
            // The line's own samples, and as many beyond as its last
            // spectrum needs.
            var first = Int(Double(row) / Double(rows) * Double(count)), last = Int(Double(row + 1) / Double(rows) * Double(count))
            let frames = max(1, Int((Double(last - first) / Double(fftSize / 2)).rounded(.up)))
            last = min(max(last, first + fftSize), count)
            first = min(first, last - fftSize)
            let hop = frames > 1 ? max((last - first - fftSize) / (frames - 1), 1) : fftSize
            guard let spectra = Spectrogram(samples: Array(samples[(2 * first) ..< (2 * last)]), sampleRate: sampleRate, fftSize: fftSize, hop: hop)
            else { return [] }
            var sum = [Float](repeating: 0, count: kept.count)
            spectra.power.withUnsafeBufferPointer { power in
                for f in 0 ..< spectra.frames {
                    let start = f * fftSize + kept.lowerBound
                    for k in 0 ..< sum.count { sum[k] += power[start + k] }
                }
            }
            let scale = 1 / Float(spectra.frames)
            lines.append(sum.map { $0 > 0 ? 10 * log10($0 * scale) : -300 })
        }
        return lines
    }

    /// The middle bins of `n` (DC in the middle) that fall inside `bandwidth`.
    static func keptBins(of n: Int, sampleRate: Double, bandwidth: Double) -> Range<Int> {
        guard n > 1, sampleRate > 0, bandwidth > 0, bandwidth < sampleRate else { return 0 ..< n }
        let keep = min(n, max(2, Int((bandwidth / sampleRate * Double(n)).rounded(.up))))
        let start = (n - keep) / 2
        return start ..< (start + keep)
    }

    /// The middle bins of each line (DC in the middle) that fall inside
    /// `bandwidth`.
    public static func crop(_ lines: [[Float]], sampleRate: Double, bandwidth: Double) -> [[Float]] {
        guard let n = lines.first?.count else { return lines }
        let kept = keptBins(of: n, sampleRate: sampleRate, bandwidth: bandwidth)
        return lines.map { $0.count == n ? Array($0[kept]) : $0 }
    }

    /// A colour range fitted to every line, not just their average: the
    /// floor a little under the noise (the 20th percentile of all cells,
    /// so a signal on in most lines of some bins still leaves noise to
    /// find) and the ceiling at the strongest cells (99.7th percentile, so
    /// a few spikes do not squash everything else into the bottom colours).
    public static func fittedScale(_ lines: [[Float]], noiseMarginDB: Float = 3, peakMarginDB: Float = 3,
                                   minimumSpanDB: Float = 25) -> DisplayScale? {
        let total = lines.reduce(0) { $0 + $1.count }
        guard total > 0 else { return nil }
        let stride = max(1, total / 60_000)
        var values: [Float] = []
        values.reserveCapacity(total / stride + 1)
        var i = 0
        for line in lines {
            for v in line {
                if i % stride == 0, v.isFinite, v > -299 { values.append(v) }
                i += 1
            }
        }
        guard values.count >= 2 else { return nil }
        values.sort()
        let noise = values[Int(Double(values.count - 1) * 0.2)]
        let peak = values[Int(Double(values.count - 1) * 0.997)]
        let floor = noise - noiseMarginDB
        return DisplayScale(floorDB: floor, ceilingDB: max(peak + peakMarginDB, floor + minimumSpanDB))
    }

    /// Power over time in dBFS: the mean power of each of `points` equal
    /// pieces of the signal. Returns the values and the seconds per point.
    public static func envelope(samples: [Float], sampleRate: Double, points: Int) -> (values: [Float], interval: Double) {
        let count = samples.count / 2
        guard count > 0, points > 0, sampleRate > 0 else { return ([], 0) }
        let n = min(points, count)
        let per = count / n
        var values = [Float](repeating: -300, count: n)
        samples.withUnsafeBufferPointer { iq in
            for p in 0 ..< n {
                var sum: Float = 0
                let start = p * per
                for i in start ..< (start + per) { sum += iq[2 * i] * iq[2 * i] + iq[2 * i + 1] * iq[2 * i + 1] }
                let mean = sum / Float(per)
                values[p] = mean > 0 ? 10 * log10(mean) : -300
            }
        }
        return (values, Double(per) / sampleRate)
    }
}

/// One line of the inspector's measurement table.
public struct MeasurementRow: Sendable, Equatable, Identifiable {
    public var id: String { signal + name }
    public var signal: String
    public var name: String
    public var value: String
    public var uncertainty: String
    public var note: String
    /// The `MeasuredSignal` the row belongs to (nil for rows such as the
    /// display-data sweep track, which have no place on the plots).
    public var signalID: Int? = nil
}

/// Where one measured signal sits in the inspector's region, so the plots
/// can mark it in its colour.
public struct MeasuredSignal: Sendable, Equatable, Identifiable {
    public var id: Int
    /// "Signal 3 (burst)", as in the rows.
    public var label: String
    /// Hertz, in the same frame as the inspector's band.
    public var frequency: ClosedRange<Double>
    /// Seconds from the start of the region.
    public var time: ClosedRange<Double>
    /// Each pulse or burst, seconds from the start of the region (empty for
    /// signals that are not pulsed).
    public var pulses: [ClosedRange<Double>]

    public init(id: Int, label: String, frequency: ClosedRange<Double>, time: ClosedRange<Double>,
                pulses: [ClosedRange<Double>] = []) {
        self.id = id
        self.label = label
        self.frequency = frequency
        self.time = time
        self.pulses = pulses
    }
}

/// "1 pulse", "3 pulses".
func counted(_ count: Int, _ singular: String, _ plural: String? = nil) -> String {
    "\(count) " + (count == 1 ? singular : (plural ?? singular + "s"))
}

/// Runs the Phase 2 measurement pipeline on an extracted region and turns
/// the reports into rows for the inspector.
public enum RegionMeasurement {
    public static func rows(for region: ExtractedRegion, receiver: ReceiverProfile?, settings: ReceiverSettings?,
                            antenna: AntennaProfile?) -> (rows: [MeasurementRow], notes: [String]) {
        let result = measure(region, receiver: receiver, settings: settings, antenna: antenna)
        return (result.rows, result.notes)
    }

    /// The rows, notes, where each signal sits in the region, and the
    /// reports they come from (for matching against known signals).
    public static func measure(_ region: ExtractedRegion, receiver: ReceiverProfile?, settings: ReceiverSettings?,
                               antenna: AntennaProfile?, pulseThresholdDB: Double = PulseSensitivity.standardDB)
        -> (rows: [MeasurementRow], notes: [String], signals: [MeasuredSignal],
            reports: [SignalReport]) {
        let profile = receiver ?? ReceiverProfile.conservativeDefault(sampleRate: region.sampleRate)
        var used = settings ?? ReceiverSettings(sampleRate: region.sampleRate, centerFrequencyHz: region.centerFrequency)
        used.sampleRate = region.sampleRate
        used.centerFrequencyHz = region.centerFrequency
        let accuracy = ProfileAccuracy(receiver: profile, settings: used, antenna: antenna)
        var analyzer = SignalAnalyzer()
        // The region is a filtered cut-out, whose smoothed tops never sit at
        // full scale: clipping can't be checked here (the Radar Analysis
        // window checks it on the raw samples).
        analyzer.clipLevel = nil
        analyzer.extractor.thresholdDB = pulseThresholdDB
        // The cut-out is sampled faster than the box is wide: measure only
        // inside the box, not the channel filter's skirts, where the deep
        // stopband turned faint leakage into "signals" 40 dB over its floor.
        let half = region.bandwidth / 2
        let noise = region.noise ?? NoiseReference(samples: region.samples, sampleRate: region.sampleRate, band: -half ... half,
                                                   surroundings: false)
        let result = analyzer.analyze(samples: region.samples, sampleRate: region.sampleRate,
                                      centerFrequency: region.centerKnown ? region.centerFrequency : nil,
                                      usableBandwidth: min(region.bandwidth, region.sampleRate), noise: noise, accuracy: accuracy)
        switch result {
        case let .failure(problem):
            return ([], ["Could not measure: \(problem)"], [], [])
        case let .success(output):
            var rows: [MeasurementRow] = []
            var signals: [MeasuredSignal] = []
            // Report frequencies are offsets from the cut-out's 0 Hz when the
            // capture center is unknown; the band is relative to the capture
            // center then, as the cut-out's center is.
            let shift = region.centerKnown ? 0 : region.centerFrequency
            var toneChecks = 0
            for report in output.reports {
                rows += self.rows(report, duration: region.duration)
                if toneChecks < maxToneChecks, let toneRow = accessToneRow(report, in: region, checked: &toneChecks) { rows.append(toneRow) }
                let pulses = (output.emitterPulses[report.id] ?? []).map { $0.timeOfArrival ... ($0.timeOfArrival + max($0.pulseWidth, 0)) }
                if let extent = frequencyExtent(report) {
                    signals.append(MeasuredSignal(id: report.id, label: label(report, duration: region.duration),
                                                  frequency: (extent.lowerBound + shift) ... (extent.upperBound + shift),
                                                  time: min(report.firstSeen, report.lastSeen) ... max(report.firstSeen, report.lastSeen),
                                                  pulses: pulses))
                }
            }
            var notes = region.notes + output.notes
            if output.reports.isEmpty { notes.append("No emission stood out from the noise in this region.") }
            return (rows, notes, signals, output.reports)
        }
    }

    /// Signals in one region read for an access tone, at most.
    static let maxToneChecks = 6
    /// Seconds of a region read for an access tone, at most.
    static let toneSeconds = 20.0

    /// The CTCSS access tone of a narrow signal that lasts long enough to
    /// read one, demodulated as narrow FM as Listen would: a row only when
    /// the reader is sure. Nothing in a band where listening is blocked,
    /// or when the region came without its frequency (the privacy rules
    /// can't be checked then).
    static func accessToneRow(_ report: SignalReport, in region: ExtractedRegion, checked: inout Int) -> MeasurementRow? {
        guard region.centerKnown, let center = report.centerFrequency.value?.value,
              let width = report.bandwidth?.occupied99.value?.value ?? report.bandwidth?.minus3dB.value?.value,
              (3_000 ... 25_000).contains(width), abs(report.lastSeen - report.firstSeen) >= 1.5 else { return nil }
        checked += 1
        let count = min(region.count, Int(toneSeconds * region.sampleRate))
        let range = DemodMode.nfm.bandwidthRange
        let settings = DemodSettings(mode: .nfm, vfoFrequency: center, bandwidth: min(max(width * 1.2, range.lowerBound), range.upperBound))
        let clip = CapturedAudio.demodulate(samples: Array(region.samples.prefix(2 * count)), sampleRate: region.sampleRate,
                                            centerFrequency: region.centerFrequency, settings: settings)
        guard !clip.blocked, let tone = clip.tone else { return nil }
        return MeasurementRow(signal: label(report, duration: region.duration), name: "Access tone (CTCSS)",
                              value: String(format: "%.1f Hz", tone), uncertainty: "",
                              note: "The steady low tone under the audio that opens a repeater, read as narrow FM", signalID: report.id)
    }

    static func label(_ report: SignalReport, duration: Double) -> String { "Signal \(report.id) (\(typeName(report, duration: duration)))" }

    /// What the signal is by its shape, named as in the Radar Analysis
    /// window when that would list it as a radar.
    static func typeName(_ report: SignalReport, duration: Double) -> String {
        if isBursty(report) { return "bursty signal" }
        return RadarAnalyzer.kind(of: report, duration: duration)?.name ?? report.shapeName ?? report.family.rawValue
    }

    /// A run of bursts, not one or two: at least 6 in any 10 seconds on
    /// average, the count from which the Detections list calls it one too.
    static func isBursty(_ report: SignalReport) -> Bool {
        guard report.family == .burst, let count = report.pulses?.pulseCount, count >= 6 else { return false }
        return Double(count) / max(report.lastSeen - report.firstSeen, 10) >= 0.6
    }

    /// The frequencies a report covers: the sweep's start to stop, else the
    /// occupied (or -3 dB) bandwidth around the center, else a sliver at
    /// the center so it can still be marked.
    static func frequencyExtent(_ report: SignalReport) -> ClosedRange<Double>? {
        if let sweep = report.sweep, let a = sweep.start.value?.value, let b = sweep.stop.value?.value {
            return min(a, b) ... max(a, b)
        }
        guard let center = report.centerFrequency.value?.value else { return nil }
        if let drift = report.drift { return drift.lowest ... drift.highest }
        let width = report.bandwidth?.occupied99.value?.value ?? report.bandwidth?.minus3dB.value?.value ?? 0
        let half = max(width / 2, 0)
        return (center - half) ... (center + half)
    }

    static func rows(_ report: SignalReport, duration: Double) -> [MeasurementRow] {
        let signal = label(report, duration: duration)
        var rows: [MeasurementRow] = []
        func add(_ name: String, _ parameter: Parameter, note: String = "") {
            let formatted = format(parameter)
            rows.append(MeasurementRow(signal: signal, name: name, value: formatted.value, uncertainty: formatted.uncertainty,
                                       note: formatted.reason ?? note, signalID: report.id))
        }
        add("Center frequency", report.centerFrequency, note: report.drift == nil ? "" : "mean over the time it was on")
        if let drift = report.drift {
            add("Frequency drift", .measured(MeasuredValue(drift.highest - drift.lowest, uncertainty: 2.0.squareRoot() * drift.standardUncertainty, unit: .hertz)),
                note: "lowest to highest: \(FrequencyFormatting.string(hertz: drift.lowest)) to \(FrequencyFormatting.string(hertz: drift.highest)). "
                    + "It started at \(FrequencyFormatting.string(hertz: drift.start)) and ended at \(FrequencyFormatting.string(hertz: drift.end)).")
        }
        if report.family == .continuous, report.lastSeen - report.firstSeen < 0.98 * duration {
            rows.append(MeasurementRow(signal: signal, name: "On time", value: String(format: "%.1f s", report.lastSeen - report.firstSeen), uncertainty: "",
                                       note: String(format: "from %.1f s to %.1f s after the box starts", report.firstSeen, report.lastSeen), signalID: report.id))
        }
        if let bandwidth = report.bandwidth {
            add("Occupied bandwidth (99%)", bandwidth.occupied99, note: "ITU-R SM.328")
            add("−3 dB bandwidth", bandwidth.minus3dB)
        }
        add("Power", report.power)
        add("SNR", report.snr, note: report.family == .continuous ? "over the noise in the signal's own width" : report.pulses == nil ? "" : "during the pulses only")
        if let pulses = report.pulses {
            add("Pulse width", pulses.pulseWidth, note: counted(pulses.pulseCount, "pulse") + ", 50% points")
            add("Rise time", pulses.riseTime, note: "10 to 90%")
            add("Mean PRI", pulses.pri.meanPRI, note: pulses.pri.pattern.rawValue)
            add("Mean PRF", pulses.pri.meanPRF)
        }
        if let sweep = report.sweep {
            add("Sweep rate", sweep.rate, note: sweep.shape.rawValue)
            add("Sweep start", sweep.start)
            add("Sweep stop", sweep.stop)
            add("Sweep span", sweep.span)
            add("Sweep repeat", sweep.repetitionInterval, note: counted(sweep.sweeps, "sweep"))
        }
        rows.append(MeasurementRow(signal: signal, name: "Shape", value: typeName(report, duration: duration), uncertainty: "",
                                   note: shapeNote(report, duration: duration), signalID: report.id))
        return rows
    }

    /// The classifier's reason, and for a radar how far the name can be trusted.
    private static func shapeNote(_ report: SignalReport, duration: Double) -> String {
        guard RadarAnalyzer.kind(of: report, duration: duration) != nil else { return report.familyReason }
        let caution = "Named by its shape; some other equipment repeats like this too."
        return report.familyReason.isEmpty ? caution : report.familyReason + ". " + caution
    }

    /// Value, uncertainty and the reason a value is missing, as text.
    public static func format(_ parameter: Parameter) -> (value: String, uncertainty: String, reason: String?) {
        guard let v = parameter.value else { return ("not measured", "", parameter.reason) }
        // A time or a rate that is less certain than its own size says nothing.
        if v.unit == .seconds || v.unit == .hertzPerSecond, v.bound == .estimate, !(v.standardUncertainty <= abs(v.value)) {
            return ("not measured", "", "the uncertainty is larger than the value itself")
        }
        let prefix: String
        switch v.bound {
        case .estimate: prefix = ""
        case .atMost: prefix = "≤ "
        case .atLeast: prefix = "≥ "
        }
        // A spread of levels is a ratio, so it has no reference: dB.
        return (prefix + format(v.value, v.unit), formatUncertainty(v.standardUncertainty, v.unit), nil)
    }

    /// An uncertainty, with more digits when it would read as zero.
    static func formatUncertainty(_ value: Double, _ unit: ParameterUnit) -> String {
        let usual = format(value, unit == .dBFS ? .decibels : unit)
        guard value > 0, value.isFinite, !usual.contains(where: { "123456789".contains($0) }) else { return usual }
        let scaled: Double, suffix: String
        switch unit {
        case .hertz: (scaled, suffix) = (value, " Hz")
        case .seconds: (scaled, suffix) = (value * 1e6, " µs")
        case .hertzPerSecond: (scaled, suffix) = (value, " Hz/s")
        case .decibels, .dBFS: (scaled, suffix) = (value, " dB")
        case .percent: (scaled, suffix) = (value, "%")
        case .meters: (scaled, suffix) = (value, " m")
        case .degrees: (scaled, suffix) = (value, "°")
        case .ratio, .count: return usual
        }
        return (scaled < 0.001 ? "<0.001" : String(format: scaled < 0.01 ? "%.3f" : scaled < 0.1 ? "%.2f" : "%.1f", scaled)) + suffix
    }

    /// The PRIs of a stagger, all in the same unit.
    static func staggerRows(_ levels: [MeasuredValue], signal: String) -> [MeasurementRow] {
        let longest = levels.map { abs($0.value) }.max() ?? 0
        return levels.enumerated().map { index, level in
            let value = longest < 0.01 ? String(format: "%.1f µs", level.value * 1e6) : String(format: "%.3f ms", level.value * 1e3)
            return MeasurementRow(signal: signal, name: "Stagger position \(index + 1)", value: value,
                                  uncertainty: formatUncertainty(level.standardUncertainty, .seconds), note: "")
        }
    }

    static func format(_ value: Double, _ unit: ParameterUnit) -> String {
        switch unit {
        case .hertz: return FrequencyFormatting.string(hertz: value)
        case .seconds:
            let a = abs(value)
            if a >= 1 { return String(format: "%.3f s", value) }
            if a >= 1e-3 { return String(format: "%.2f ms", value * 1e3) }
            return String(format: "%.1f µs", value * 1e6)
        case .hertzPerSecond:
            let a = abs(value)
            if a >= 1e6 { return String(format: "%.3f MHz/s", value / 1e6) }
            if a >= 1e3 { return String(format: "%.3f kHz/s", value / 1e3) }
            return String(format: "%.2f Hz/s", value)
        case .decibels: return String(format: "%.1f dB", value)
        case .dBFS: return String(format: "%.1f dBFS", value)
        case .percent: return String(format: "%.1f%%", value)
        case .ratio: return String(format: "%.3g", value)
        case .count: return String(format: "%.0f", value)
        case .meters:
            let a = abs(value)
            if a >= 10_000 { return String(format: "%.0f km", value / 1e3) }
            if a >= 1_000 { return String(format: "%.2f km", value / 1e3) }
            return String(format: "%.0f m", value)
        case .degrees: return String(format: "%.2f°", value)
        }
    }
}

// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import SIGINTCore
import SIGINTDetect
import SIGINTDisplay
import SIGINTMeasure
import SIGINTProfiles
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

    public init(channel: Int, frequency: ClosedRange<Double>, lines: ClosedRange<Int>, time: ClosedRange<Double>,
                samples: Range<Int>, sampleRate: Double) {
        self.channel = channel
        self.frequency = frequency
        self.lines = lines
        self.time = time
        self.samples = samples
        self.sampleRate = sampleRate
    }

    public var duration: Double { time.upperBound - time.lowerBound }
    public var bandwidth: Double { frequency.upperBound - frequency.lowerBound }

    /// The region between two history lines (in either order) and two
    /// frequencies, or nil if a line is no longer held.
    public static func between(_ a: Int, _ b: Int, frequencies f0: Double, _ f1: Double, in history: DisplayHistory,
                               linesPerSecond: Double) -> WaterfallRegion? {
        let first = min(a, b), last = max(a, b)
        guard let older = history.line(number: first), let newer = history.line(number: last),
              older.channel == newer.channel, older.sampleRate > 0 else { return nil }
        // The older line's FFT may have started any time after the line
        // before it: take the box from there.
        let between = max(Int(older.sampleRate / max(linesPerSecond, 0.1)), older.samplesPerLine)
        let start = older.sampleIndex - between
        let startTime = older.time - Double(between) / older.sampleRate
        return WaterfallRegion(channel: older.channel, frequency: min(f0, f1) ... max(f0, f1), lines: first ... last,
                               time: startTime ... newer.time, samples: start ..< newer.sampleIndex, sampleRate: older.sampleRate)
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

    /// One line for the selection's tool bar.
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
    public var notes: [String]

    public var count: Int { samples.count / 2 }
    public var duration: Double { sampleRate > 0 ? Double(count) / sampleRate : 0 }

    /// - Parameters:
    ///   - slice: the buffered samples for `region.samples`.
    ///   - timeOfSample: wall-clock time of a source sample index.
    public init?(region: WaterfallRegion, slice: RollingIQBuffer.Slice, timeOfSample: (Int) -> Double) {
        let captureCenter = slice.centerFrequency ?? 0
        let low = max(region.frequency.lowerBound, captureCenter - slice.sampleRate / 2)
        let high = min(region.frequency.upperBound, captureCenter + slice.sampleRate / 2)
        guard high > low else { return nil }
        let middle = (low + high) / 2
        guard let channel = Channel(from: slice.samples, sampleRate: slice.sampleRate, offset: middle - captureCenter,
                                    bandwidth: high - low) else { return nil }
        self.region = region
        samples = channel.samples
        sampleRate = channel.sampleRate
        centerFrequency = middle
        centerKnown = slice.centerFrequency != nil
        bandwidth = high - low
        startIndex = slice.startIndex
        startTime = timeOfSample(slice.startIndex)
        var notes: [String] = []
        if slice.tooOldSamples > 0 {
            notes.append(String(format: "The first %.1f s of the box is older than the raw signal buffer and is left out.",
                                Double(slice.tooOldSamples) / slice.sampleRate))
        }
        if slice.missingSamples > 0 {
            notes.append("\(slice.missingSamples) samples the receiver dropped are zeros.")
        }
        if slice.retuned { notes.append("The receiver was retuned inside the box: only the part after the retune is used.") }
        if high - low < region.bandwidth - 1 { notes.append("The box reaches past the captured span: it is trimmed to the span.") }
        self.notes = notes
    }

    /// A region from samples already cut to the channel (tests, and
    /// signals that do not come from the IQ buffer).
    init(region: WaterfallRegion, samples: [Float], sampleRate: Double, centerFrequency: Double, centerKnown: Bool,
         bandwidth: Double, startTime: Double = 0) {
        self.region = region
        self.samples = samples
        self.sampleRate = sampleRate
        self.centerFrequency = centerFrequency
        self.centerKnown = centerKnown
        self.bandwidth = bandwidth
        self.startTime = startTime
        startIndex = 0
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
                                      startDate: Date(timeIntervalSinceReferenceDate: startTime), description: description)
        try recorder.append(IQBlock(samples: samples, sampleRate: sampleRate, centerFrequency: centerFrequency,
                                    startIndex: 0, channel: region.channel))
        return try recorder.finish()
    }
}

// MARK: Inspector computations

/// What the inspector draws and measures, computed off the main thread.
public enum InspectorMath {
    /// Spectrum lines in dBFS (lowest frequency first), oldest first, at most
    /// `maximumLines`: frames of `fftSize` samples spaced evenly through the
    /// signal.
    public static func spectrogram(samples: [Float], sampleRate: Double, fftSize: Int, maximumLines: Int) -> [[Float]] {
        let count = samples.count / 2
        guard count >= fftSize, maximumLines > 0 else { return [] }
        let frames = max(1, min(maximumLines, count / max(fftSize / 2, 1)))
        let hop = max((count - fftSize) / max(frames - 1, 1), 1)
        guard let spectrogram = Spectrogram(samples: samples, sampleRate: sampleRate, fftSize: fftSize, hop: hop) else { return [] }
        var lines: [[Float]] = []
        lines.reserveCapacity(spectrogram.frames)
        for f in 0 ..< spectrogram.frames {
            var line = [Float](repeating: -300, count: fftSize)
            for k in 0 ..< fftSize {
                let p = spectrogram[f, k]
                line[k] = p > 0 ? 10 * log10(p) : -300
            }
            lines.append(line)
        }
        return lines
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
}

/// Runs the Phase 2 measurement pipeline on an extracted region and turns
/// the reports into rows for the inspector.
public enum RegionMeasurement {
    public static func rows(for region: ExtractedRegion, receiver: ReceiverProfile?, settings: ReceiverSettings?,
                            antenna: AntennaProfile?) -> (rows: [MeasurementRow], notes: [String]) {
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
        let result = analyzer.analyze(samples: region.samples, sampleRate: region.sampleRate,
                                      centerFrequency: region.centerKnown ? region.centerFrequency : nil, accuracy: accuracy)
        switch result {
        case let .failure(problem):
            return ([], ["Could not measure: \(problem)"])
        case let .success(output):
            var rows: [MeasurementRow] = []
            for report in output.reports {
                rows += self.rows(report)
            }
            var notes = region.notes + output.notes
            if output.reports.isEmpty { notes.append("No emission stood out from the noise in this region.") }
            return (rows, notes)
        }
    }

    static func rows(_ report: SignalReport) -> [MeasurementRow] {
        let signal = "Signal \(report.id) (\(report.family.rawValue))"
        var rows: [MeasurementRow] = []
        func add(_ name: String, _ parameter: Parameter, note: String = "") {
            let formatted = format(parameter)
            rows.append(MeasurementRow(signal: signal, name: name, value: formatted.value, uncertainty: formatted.uncertainty,
                                       note: formatted.reason ?? note))
        }
        add("Center frequency", report.centerFrequency)
        if let bandwidth = report.bandwidth {
            add("Occupied bandwidth (99%)", bandwidth.occupied99, note: "ITU-R SM.328")
            add("−3 dB bandwidth", bandwidth.minus3dB)
        }
        add("Power", report.power)
        add("SNR", report.snr)
        if let pulses = report.pulses {
            add("Pulse width", pulses.pulseWidth, note: "\(pulses.pulseCount) pulses, 50% points")
            add("Rise time", pulses.riseTime, note: "10 to 90%")
            add("Mean PRI", pulses.pri.meanPRI, note: pulses.pri.pattern.rawValue)
            add("Mean PRF", pulses.pri.meanPRF)
        }
        if let sweep = report.sweep {
            add("Sweep rate", sweep.rate, note: sweep.shape.rawValue)
            add("Sweep start", sweep.start)
            add("Sweep stop", sweep.stop)
            add("Sweep span", sweep.span)
            add("Sweep repeat", sweep.repetitionInterval, note: "\(sweep.sweeps) sweeps")
        }
        rows.append(MeasurementRow(signal: signal, name: "Shape", value: report.family.rawValue, uncertainty: "",
                                   note: report.familyReason))
        return rows
    }

    /// Value, uncertainty and the reason a value is missing, as text.
    public static func format(_ parameter: Parameter) -> (value: String, uncertainty: String, reason: String?) {
        guard let v = parameter.value else { return ("not measured", "", parameter.reason) }
        let prefix: String
        switch v.bound {
        case .estimate: prefix = ""
        case .atMost: prefix = "≤ "
        case .atLeast: prefix = "≥ "
        }
        return (prefix + format(v.value, v.unit), format(v.standardUncertainty, v.unit), nil)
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

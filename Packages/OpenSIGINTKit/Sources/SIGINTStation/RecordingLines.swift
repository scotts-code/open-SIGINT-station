// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTAnalysis
import SIGINTCore
import SIGINTDisplay
import SIGINTSources

/// Makes waterfall lines from any part of a recording straight from its
/// file, without playing it: what the screen shows while the playback slider
/// is dragged.
///
/// The recording is divided into lines at fixed places, numbered from 0 at
/// its start, so a line made for one place of the slider serves the next.
/// Safe to use from several threads: each call reads the file by itself.
public struct RecordingLines: Sendable {
    /// One line, at the screen history's resolution.
    public struct Line: Sendable {
        public var number: Int
        /// From every sample of the line, as when playing. Otherwise from
        /// one FFT at its end: quick, and a little rougher.
        public var isSharp: Bool
        public var row: Stored
        /// Every bin, for the spectrum; only where asked for.
        public var full: WaterfallRow?
    }

    /// A line as the history keeps it.
    public struct Stored: Sendable {
        /// Index in the file of the sample after the line's last.
        public var end: Int
        public var bins: Int
        public var centerFrequency: Double?
        public var levels: [UInt8]
        public var detailSpan: ClosedRange<Double>?
        public var detailLevels: [UInt8] = []
    }

    public let recording: SigMFRecording
    public let config: SpectrumLineMaker.Config
    /// The part on screen when zoomed in far enough for finer bins.
    public let visible: ClosedRange<Double>?
    /// Samples from one line to the next (not always a whole number).
    public let samplesPerLine: Double

    public init?(recording: SigMFRecording, config: SpectrumLineMaker.Config, visible: ClosedRange<Double>?) {
        guard recording.sampleRate > 0, recording.sampleCount > 0, config.fftSize > 0,
              SampleConverter.canConvert(recording.datatype) else { return nil }
        self.recording = recording
        var config = config
        config.paceToClock = false
        self.config = config
        self.visible = visible
        samplesPerLine = max(recording.sampleRate / max(config.rowsPerSecond, 1), 1)
    }

    /// Index in the file of the sample after a line's last.
    public func end(ofLine number: Int) -> Int { Int((Double(number + 1) * samplesPerLine).rounded()) }

    /// The first line with enough signal behind it for all its FFTs.
    public var firstLine: Int {
        var number = 0
        while start(ofLine: number) < 0 { number += 1 }
        return number
    }

    /// Where to begin reading so that an FFT ends where the line does, and
    /// one sample earlier, for hops that are not whole numbers.
    private func start(ofLine number: Int) -> Int {
        end(ofLine: number - 1) + Int(SpectrumAnalyzer.framing(samplesPerLine: samplesPerLine, size: config.fftSize).hop) - config.fftSize - 1
    }

    /// The newest line that ends at or before a sample; less than
    /// `firstLine` when there is none.
    public func line(endingBy sample: Int) -> Int {
        var number = Int(Double(min(sample, recording.sampleCount)) / samplesPerLine)
        while number >= 0, end(ofLine: number) > min(sample, recording.sampleCount) { number -= 1 }
        return number
    }

    /// Lines from one FFT each, wherever they lie. `whole` is the line
    /// wanted with every bin.
    public func quick(_ numbers: [Int], whole: Int? = nil) throws -> [Line] {
        let reader = try SigMFSampleReader(recording: recording)
        guard let analyzer = SpectrumAnalyzer(size: config.fftSize, window: config.window) else { return [] }
        analyzer.averaging = 1
        return try numbers.compactMap { number in
            let end = end(ofLine: number), start = end - config.fftSize
            guard start >= 0, end <= recording.sampleCount else { return nil }
            let samples = try read(reader, start ..< end)
            guard samples.count == 2 * config.fftSize else { return nil }
            analyzer.reset()
            analyzer.accumulate(samples)
            guard let levels = analyzer.takeLine() else { return nil }
            let row = WaterfallRow(powerDB: levels, centerFrequency: recording.metadata.centerFrequency(atSample: start),
                                   sampleRate: recording.sampleRate, sampleIndex: end)
            return line(number, row, sharp: false, whole: number == whole)
        }
    }

    /// The lines of a range as playing makes them: every sample, the
    /// averaging over the lines before, and the finer bins when zoomed in.
    public func sharp(_ numbers: Range<Int>, whole: Int? = nil) throws -> [Line] {
        let first = max(numbers.lowerBound, firstLine)
        guard first < numbers.upperBound else { return [] }
        let reader = try SigMFSampleReader(recording: recording)
        let lines = SpectrumLineMaker(config: config), detail = ZoomDetailMaker()
        // Lines made only to fill the averaging and the zoomed-in filter.
        let center = recording.metadata.centerFrequency(atSample: end(ofLine: first)) ?? 0
        let plan = visible.flatMap {
            ZoomDetailPlan(visible: $0, captureCenter: center, sampleRate: recording.sampleRate, baseFFTSize: config.fftSize)
        }
        let filling = plan.map { Int((1.1 * Double($0.equivalentFFTSize) / samplesPerLine).rounded(.up)) } ?? 0
        let lead = max(config.averaging < 1 ? 3 : 0, filling)
        var begin = max(first - lead, 0)
        while begin < first, start(ofLine: begin) < 0 { begin += 1 }
        var at = max(start(ofLine: begin), 0)
        var made: [Line] = []
        for number in begin ..< numbers.upperBound {
            let end = end(ofLine: number)
            guard end <= recording.sampleCount else { break }
            let center = recording.metadata.centerFrequency(atSample: at)
            let samples = try read(reader, at ..< end)
            guard samples.count == 2 * (end - at) else { break }
            let block = IQBlock(samples: samples, sampleRate: recording.sampleRate, centerFrequency: center, startIndex: at)
            at = end
            let rows = detail.addDetail(to: lines.process(block), block: block, visible: visible, config: config)
            if number >= first, var row = rows.last {
                row.sampleIndex = end
                made.append(line(number, row, sharp: true, whole: number == whole))
            }
        }
        return made
    }

    private func read(_ reader: SigMFSampleReader, _ range: Range<Int>) throws -> [Float] {
        try SampleConverter.complexFloats(from: reader.readRaw(at: range.lowerBound, count: range.count), datatype: recording.datatype)
    }

    private func line(_ number: Int, _ row: WaterfallRow, sharp: Bool, whole: Bool) -> Line {
        let stored = Stored(end: row.sampleIndex, bins: row.powerDB.count, centerFrequency: row.centerFrequency,
                            levels: DisplayHistory.quantize(row.powerDB), detailSpan: row.detail?.span,
                            detailLevels: row.detail.map { DisplayHistory.quantize($0.powerDB) } ?? [])
        return Line(number: number, isSharp: sharp, row: stored, full: whole ? row : nil)
    }
}

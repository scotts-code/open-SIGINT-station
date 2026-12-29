// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTAnalysis
import SIGINTCore
import SIGINTDisplay

/// Turns one tuner's blocks into waterfall lines: each line is the mean of
/// the FFT frames that end in it, and lines go by samples, not the clock, so
/// each holds the same number of frames spread evenly over its samples.
/// Used from one thread (the source's processing task).
public final class SpectrumLineMaker {
    /// What shapes the lines.
    public struct Config: Equatable, Sendable {
        public var fftSize: Int
        public var window: SpectrumWindow
        /// Exponential averaging factor in (0, 1]; 1 is off.
        public var averaging: Float
        /// Lines per second.
        public var rowsPerSecond: Double
        /// Hold lines to the clock: for a recording played faster than real
        /// time, so lines don't race by. Off for live sources, where a burst
        /// of blocks after a hiccup must still make one line per stretch of
        /// samples.
        public var paceToClock: Bool

        public init(fftSize: Int = 4_096, window: SpectrumWindow = .blackmanHarris, averaging: Float = 0.5,
                    rowsPerSecond: Double = 30, paceToClock: Bool = false) {
            self.fftSize = fftSize
            self.window = window
            self.averaging = averaging
            self.rowsPerSecond = rowsPerSecond
            self.paceToClock = paceToClock
        }
    }

    public private(set) var config: Config
    private var analyzer: SpectrumAnalyzer?
    private var lastAxis: (Double?, Double) = (nil, 0)
    private var nextIndex: Int?
    private var lastLine: ContinuousClock.Instant?

    public init(config: Config) {
        self.config = config
        analyzer = Self.makeAnalyzer(config)
    }

    /// Takes new settings; a new FFT size or window starts a new analyzer.
    public func update(_ latest: Config) {
        guard latest != config else { return }
        if latest.fftSize != config.fftSize || latest.window != config.window {
            analyzer = Self.makeAnalyzer(latest)
        }
        analyzer?.averaging = latest.averaging
        config = latest
    }

    /// Forgets the frames in progress and the averaging (another tuner shown).
    public func reset() {
        analyzer?.reset()
    }

    /// The lines a block completes. With `paceToClock`, `now` paces a
    /// recording played faster than real time: within half a line's time of
    /// the last line, frames add to the next line instead of making lines
    /// faster.
    public func process(_ block: IQBlock, now: ContinuousClock.Instant = .now) -> [WaterfallRow] {
        if block.centerFrequency != lastAxis.0 || block.sampleRate != lastAxis.1 {
            lastAxis = (block.centerFrequency, block.sampleRate)
            analyzer?.reset()
        }
        // A gap in the sample indices (samples the receiver dropped, a
        // recording looping or moved): no frame spans it.
        if let expected = nextIndex, block.startIndex != expected || block.startsStream { analyzer?.discardPartialFrame() }
        nextIndex = block.startIndex + block.count
        guard let analyzer else { return [] }
        let rowsPerSecond = max(config.rowsPerSecond, 1)
        let framing = SpectrumAnalyzer.framing(samplesPerLine: block.sampleRate / rowsPerSecond, size: analyzer.size)
        analyzer.hop = framing.hop
        if config.paceToClock, let lastLine, now - lastLine < .seconds(0.5 / rowsPerSecond) {
            analyzer.accumulate(block.samples)
            return []
        }
        analyzer.accumulate(block.samples, limit: framing.frames)
        var rows: [WaterfallRow] = []
        while analyzer.framesWaiting >= framing.frames, let result = analyzer.takeLine() {
            lastLine = now
            rows.append(WaterfallRow(powerDB: result, centerFrequency: block.centerFrequency, sampleRate: block.sampleRate,
                                     sampleIndex: block.startIndex + block.count - analyzer.pendingSamples))
            analyzer.accumulate([], limit: framing.frames)
        }
        return rows
    }

    private static func makeAnalyzer(_ config: Config) -> SpectrumAnalyzer? {
        let analyzer = SpectrumAnalyzer(size: config.fftSize, window: config.window)
        analyzer?.averaging = config.averaging
        return analyzer
    }
}

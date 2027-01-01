// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore

/// The noise inside a listening filter, judged from the quiet parts of the
/// spectrum on both sides of it. The filter itself can't tell: a steady
/// carrier fills it all the time.
///
/// It looks at one frame of samples every `interval` seconds, so it costs
/// little at any sample rate. Feed it a stream's blocks in order. Not
/// thread-safe.
public final class ChannelNoise {
    /// Seconds between the frames it looks at.
    static let interval = 0.05
    /// The weight of each new frame in the average.
    static let weight = 0.1
    /// The share of the neighboring bins taken to be noise only. Low, so
    /// stations next door don't count.
    static let quantile = 0.3
    /// Averaged noise power at that quantile is this much under its mean,
    /// dB. For K = (2 - weight) / weight = 19 averages the power follows a
    /// gamma distribution, whose quantile is (1 - 1/9K + z / (3 sqrt K))^3
    /// of the mean (Wilson and Hilferty, 1931), with z = -0.524 at 30%.
    static let quantileCorrectionDB: Double = {
        let k = (2 - weight) / weight
        let root = 1 - 1 / (9 * k) - 0.5244 / (3 * k.squareRoot())
        return -30 * Foundation.log10(root)
    }()

    private struct Setup: Equatable {
        var rate: Double
        var center: Double
        var size: Int
    }

    private var setup: Setup?
    private var analyzer: SpectrumAnalyzer?
    private var frame: [Float] = []
    private var nextIndex: Int?
    private var wait = 0
    private var spectrum: [Float]?

    public init() {}

    /// Adds a block; returns the noise power inside `low ... high` (radio
    /// frequencies, Hz), dBFS, or nil while it can't tell.
    public func process(_ block: IQBlock, low: Double, high: Double) -> Double? {
        guard let center = block.centerFrequency, block.sampleRate > 0, high > low else { return nil }
        let new = Setup(rate: block.sampleRate, center: center, size: Self.size(rate: block.sampleRate, width: high - low))
        if new != setup {
            setup = new
            analyzer = SpectrumAnalyzer(size: new.size, window: .blackmanHarris)
            analyzer?.averaging = Float(Self.weight)
            spectrum = nil
            restart()
        }
        if nextIndex != block.startIndex { restart() }
        nextIndex = block.startIndex + block.count
        take(block)
        return spectrum.flatMap { Self.noise($0, rate: new.rate, center: center, low: low, high: high) }
    }

    private func restart() {
        frame.removeAll(keepingCapacity: true)
        wait = 0
    }

    private func take(_ block: IQBlock) {
        guard let analyzer else { return }
        var at = 0
        let count = block.count
        while at < count {
            if wait > 0 {
                let skip = min(wait, count - at)
                wait -= skip
                at += skip
                continue
            }
            let some = min(analyzer.size - frame.count / 2, count - at)
            frame.append(contentsOf: block.samples[2 * at ..< 2 * (at + some)])
            at += some
            guard frame.count == 2 * analyzer.size else { return }
            if let line = analyzer.process(frame) { spectrum = line }
            frame.removeAll(keepingCapacity: true)
            wait = max(Int(block.sampleRate * Self.interval) - analyzer.size, 0)
        }
    }

    /// Bins fine enough to see between stations, within reason.
    static func size(rate: Double, width: Double) -> Int {
        let wanted = rate / max(width / 4, 100)
        return [1024, 2048, 4096, 8192, 16384, 32768].first { Double($0) >= wanted } ?? 32768
    }

    private static func noise(_ spectrum: [Float], rate: Double, center: Double, low: Double, high: Double) -> Double? {
        let size = spectrum.count, binHz = rate / Double(size), width = high - low
        // The receiver's filter rolls off near the edges of the capture.
        let inner = (center - 0.4 * rate) ... (center + 0.4 * rate)
        let reach = max(5 * width, 25_000)
        func bins(_ from: Double, _ to: Double) -> ArraySlice<Float> {
            let a = max(from, inner.lowerBound), b = min(to, inner.upperBound)
            guard b > a else { return [] }
            let first = min(max(Int(((a - center) / binHz).rounded(.up)) + size / 2, 0), size)
            let last = min(max(Int(((b - center) / binHz).rounded(.down)) + size / 2, 0), size)
            return last > first ? spectrum[first ..< last] : []
        }
        // A little room beside the filter, for the edges of the signal in it.
        let gap = 0.1 * width
        var around = Array(bins(low - reach, low - gap)) + Array(bins(high + gap, high + reach))
        guard around.count >= 32 else { return nil }
        around.sort()
        let level = Double(around[Int(Double(around.count) * quantile)]) + quantileCorrectionDB
        let perHertz = level - 10 * Foundation.log10(binHz * SpectrumWindow.blackmanHarris.enbwBins(size: size))
        return perHertz + 10 * Foundation.log10(width)
    }
}

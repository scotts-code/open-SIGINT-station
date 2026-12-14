// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import SIGINTCore

/// One line of the listening zoom: the power spectrum of a narrow span
/// centered on the VFO.
public struct VFOZoomRow: Equatable, Sendable {
    /// dBFS, lowest frequency first, evenly spread over `span`.
    public var powerDB: [Float]
    /// The frequency in the middle of the row (the VFO when it was made), Hz.
    public var centerFrequency: Double
    /// Width covered by `powerDB`, Hz.
    public var span: Double

    public init(powerDB: [Float], centerFrequency: Double, span: Double) {
        self.powerDB = powerDB
        self.centerFrequency = centerFrequency
        self.span = span
    }

    /// Hz per bin.
    public var binWidth: Double { powerDB.isEmpty ? 0 : span / Double(powerDB.count) }

    /// The frequency in the middle of bin `index`.
    public func frequency(ofBin index: Int) -> Double {
        centerFrequency - span / 2 + (Double(index) + 0.5) * binWidth
    }
}

/// A fine spectrum of the few tens of kilohertz around the listening
/// frequency, however wide the capture.
///
/// The capture is shifted so the VFO sits at 0 Hz, low-pass filtered and
/// decimated to a little more than the span, then run through its own
/// FFT. At 2 MS/s and a 50 kHz span that is a 2048-point FFT at 62.5 kS/s:
/// 30 Hz bins, about 30 lines a second, where the main display's
/// 4096-point FFT has 490 Hz bins.
///
/// Feed it blocks in order. It follows retunes, rate changes, VFO moves and
/// span changes on its own, starting fresh after each. Not thread-safe:
/// use one per task.
public final class VFOZoomAnalyzer {
    /// Spans offered to the user, Hz.
    public static let spans: [Double] = [5_000, 10_000, 25_000, 50_000, 100_000, 250_000, 500_000, 1_000_000]

    /// The span shown when the user leaves it on Auto: the smallest offered
    /// span at least four filter widths across (so the neighbors show too),
    /// and never more than the capture.
    public static func autoSpan(bandwidth: Double, sampleRate: Double) -> Double {
        let wanted = max(4 * bandwidth, 10_000)
        let span = spans.first { $0 >= wanted } ?? spans[spans.count - 1]
        return sampleRate > 0 ? min(span, sampleRate) : span
    }

    /// How much wider than the span the decimated rate is, so the
    /// anti-alias filter's roll-off stays outside what is shown.
    static let margin = 1.25

    private struct Setup: Equatable {
        var sampleRate: Double
        var center: Double
        var vfo: Double
        var span: Double
    }

    private var setup: Setup?
    private var decimation = 1
    private var taps: [Float] = []
    /// Mixed samples, newest last, interleaved IQ: the filter's history.
    private var history: [Float] = []
    private var phase = 0
    private var oscillator = (re: 1.0, im: 0.0)
    private var step = (re: 1.0, im: 0.0)
    private var nextIndex: Int?
    private var analyzer: SpectrumAnalyzer?
    private var decimated: [Float] = []

    public init() {}

    /// The decimation chosen for the current setup (1 when the span is the
    /// whole capture).
    public var currentDecimation: Int { decimation }

    /// The FFT size in use, or nil before the first block.
    public var fftSize: Int? { analyzer?.size }

    /// Adds a block; returns the lines it completed (usually zero or one).
    public func process(_ block: IQBlock, vfo: Double, span: Double) -> [VFOZoomRow] {
        guard block.count > 0, block.sampleRate > 0, span > 0 else { return [] }
        let center = block.centerFrequency ?? 0
        let wanted = Setup(sampleRate: block.sampleRate, center: center, vfo: vfo, span: min(span, block.sampleRate))
        if wanted != setup {
            configure(wanted)
        } else if let nextIndex, block.startIndex != nextIndex {
            // A gap: the filter's history no longer joins up.
            reset()
        }
        nextIndex = block.startIndex + block.count
        guard let setup, let analyzer else { return [] }

        decimated.removeAll(keepingCapacity: true)
        mixAndDecimate(block.samples)
        guard let spectrum = analyzer.process(decimated) else { return [] }

        // Keep the bins inside the span.
        let outputRate = setup.sampleRate / Double(decimation)
        let size = spectrum.count
        let half = min(Int((setup.span / 2 / (outputRate / Double(size))).rounded()), size / 2)
        let low = size / 2 - half
        let high = size / 2 + half
        guard high > low else { return [] }
        let bins = Array(spectrum[low ..< high])
        let shown = Double(bins.count) * outputRate / Double(size)
        return [VFOZoomRow(powerDB: bins, centerFrequency: setup.vfo, span: shown)]
    }

    private func configure(_ new: Setup) {
        setup = new
        decimation = max(1, Int((new.sampleRate / (Self.margin * new.span)).rounded(.down)))
        taps = decimation > 1 ? Self.lowPass(decimation: decimation) : [1]
        let angle = -2 * Double.pi * (new.vfo - new.center) / new.sampleRate
        step = (cos(angle), sin(angle))
        let outputRate = new.sampleRate / Double(decimation)
        let size = Self.fftSize(outputRate: outputRate)
        if analyzer?.size != size {
            analyzer = SpectrumAnalyzer(size: size, window: .blackmanHarris)
        }
        analyzer?.averaging = 0.5
        reset()
    }

    private func reset() {
        history = [Float](repeating: 0, count: 2 * (taps.count - 1))
        phase = 0
        oscillator = (1, 0)
        analyzer?.reset()
    }

    /// The largest power of two that still gives about 25 lines a second,
    /// between 256 and 4096 points.
    static func fftSize(outputRate: Double) -> Int {
        let target = outputRate / 25
        var size = 256
        while size * 2 <= Int(target), size < 4096 { size *= 2 }
        return size
    }

    /// A Blackman-windowed sinc low-pass for decimating by `decimation`:
    /// it passes 40% of the output rate each side of 0 Hz, which covers
    /// the span (at most 1/`margin` = 80% of the output rate), with unity
    /// gain at 0 Hz.
    static func lowPass(decimation: Int) -> [Float] {
        let count = min(8 * decimation, 1_024) | 1
        let cutoff = 0.4 / Double(decimation)
        let middle = Double(count - 1) / 2
        var taps = [Double](repeating: 0, count: count)
        for n in 0 ..< count {
            let x = Double(n) - middle
            let sinc = x == 0 ? 2 * cutoff : sin(2 * Double.pi * cutoff * x) / (Double.pi * x)
            let w = 0.42 - 0.5 * cos(2 * Double.pi * Double(n) / Double(count - 1))
                + 0.08 * cos(4 * Double.pi * Double(n) / Double(count - 1))
            taps[n] = sinc * w
        }
        let sum = taps.reduce(0, +)
        return taps.map { Float($0 / sum) }
    }

    /// Shifts the VFO to 0 Hz and keeps every `decimation`-th filtered
    /// sample, appending to `decimated`.
    private func mixAndDecimate(_ samples: [Float]) {
        let count = samples.count / 2
        let tapCount = taps.count
        let carried = tapCount - 1
        // Work buffer: the history, then this block's mixed samples.
        var work = history
        work.reserveCapacity(history.count + samples.count)
        var re = oscillator.re
        var im = oscillator.im
        let stepRe = step.re
        let stepIm = step.im
        for k in 0 ..< count {
            let i = Double(samples[2 * k])
            let q = Double(samples[2 * k + 1])
            work.append(Float(i * re - q * im))
            work.append(Float(i * im + q * re))
            let nextRe = re * stepRe - im * stepIm
            im = re * stepIm + im * stepRe
            re = nextRe
            if k & 1023 == 1023 {
                // Keep the oscillator on the unit circle.
                let magnitude = (re * re + im * im).squareRoot()
                re /= magnitude
                im /= magnitude
            }
        }
        oscillator = (re, im)

        // Output n uses work samples [n - carried, n] in the block's
        // numbering shifted by the history.
        let total = work.count / 2
        if decimation == 1 {
            decimated.append(contentsOf: work[(2 * carried)...])
        } else {
            var position = carried + phase
            taps.withUnsafeBufferPointer { h in
                work.withUnsafeBufferPointer { x in
                    while position < total {
                        var sumI: Float = 0
                        var sumQ: Float = 0
                        let start = position - carried
                        for t in 0 ..< tapCount {
                            let index = 2 * (start + t)
                            sumI += h[t] * x[index]
                            sumQ += h[t] * x[index + 1]
                        }
                        decimated.append(sumI)
                        decimated.append(sumQ)
                        position += decimation
                    }
                }
            }
            phase = position - total
        }
        history = carried > 0 ? Array(work[(work.count - 2 * carried)...]) : []
    }
}

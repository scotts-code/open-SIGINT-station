// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import CDSPCore
import Foundation
import SIGINTAnalysis
import SIGINTCore
import SIGINTDisplay

/// Adds a finer spectrum of the zoomed-in part to one tuner's waterfall
/// lines (`WaterfallRow.detail`), made from the same samples.
///
/// The lines themselves are untouched. When the view changes enough to need
/// another analysis, the old one keeps going until the new one has the
/// samples for its first line, so the display never waits for it.
/// Used from one thread (the source's processing task).
public final class ZoomDetailMaker {
    /// One analysis: the band moved to 0 Hz and decimated into `samples`.
    private final class Stage {
        let plan: ZoomDetailPlan
        private let zoom: OpaquePointer
        private let analyzer: SpectrumAnalyzer
        /// The newest decimated samples, interleaved IQ, oldest first.
        private var samples: [Float] = []

        init?(plan: ZoomDetailPlan, window: SpectrumWindow) {
            guard let zoom = dsp_zoom_create((plan.center - plan.captureCenter) / plan.sampleRate, Int32(plan.decimation)) else {
                return nil
            }
            guard let analyzer = SpectrumAnalyzer(size: plan.fftSize, window: window) else {
                dsp_zoom_destroy(zoom)
                return nil
            }
            self.plan = plan
            self.zoom = zoom
            self.analyzer = analyzer
        }

        deinit { dsp_zoom_destroy(zoom) }

        var window: SpectrumWindow { analyzer.window }

        func reset() {
            dsp_zoom_reset(zoom)
            analyzer.reset()
            samples.removeAll(keepingCapacity: true)
        }

        /// Takes a block, keeping what the lines ending in it need.
        func take(_ block: IQBlock, linesPerSecond: Double) {
            let kept = 2 * (framesPerLine(linesPerSecond) + 1) * plan.fftSize
            if samples.count > kept { samples.removeFirst(samples.count - kept) }
            let start = samples.count
            samples.append(contentsOf: repeatElement(0, count: 2 * (block.count / plan.decimation + 1)))
            let written = samples.withUnsafeMutableBufferPointer { out in
                block.samples.withUnsafeBufferPointer { input in
                    dsp_zoom_process(zoom, input.baseAddress!, input.count / 2, out.baseAddress! + start)
                }
            }
            samples.removeLast(samples.count - start - 2 * written)
        }

        /// Back-to-back FFTs that fill one line, or one longer than it.
        private func framesPerLine(_ linesPerSecond: Double) -> Int {
            max(Int((plan.outputRate / max(linesPerSecond, 1) / Double(plan.fftSize)).rounded()), 1)
        }

        /// The line ending `samplesBack` capture samples before the end of
        /// the last block, or nil until there are enough samples.
        func line(samplesBack: Int, averaging: Float, linesPerSecond: Double) -> WaterfallDetail? {
            let size = plan.fftSize
            let frames = framesPerLine(linesPerSecond)
            let end = samples.count / 2 - max(samplesBack, 0) / plan.decimation
            guard end >= frames * size else { return nil }
            analyzer.averaging = averaging
            for frame in 0 ..< frames {
                let start = end - (frames - frame) * size
                analyzer.accumulate(Array(samples[(2 * start) ..< (2 * (start + size))]))
            }
            guard let spectrum = analyzer.takeLine() else { return nil }
            // Bin `size / 2` is centered on `plan.center`; keep whole bins
            // inside the span.
            let bin = plan.binWidth
            let zero = plan.center - (Double(size / 2) + 0.5) * bin
            let low = max(Int(((plan.span.lowerBound - zero) / bin - 1e-6).rounded(.up)), 0)
            let high = min(Int(((plan.span.upperBound - zero) / bin + 1e-6).rounded(.down)), size)
            guard high > low else { return nil }
            return WaterfallDetail(powerDB: Array(spectrum[low ..< high]),
                                   span: (zero + Double(low) * bin) ... (zero + Double(high) * bin))
        }
    }

    private var current: Stage?
    /// The analysis taking over once it has enough samples.
    private var next: Stage?
    private var nextIndex: Int?

    public init() {}

    /// The plan the lines are being made with.
    public var plan: ZoomDetailPlan? { current?.plan }

    /// Forgets everything (another tuner shown).
    public func reset() {
        current = nil
        next = nil
        nextIndex = nil
    }

    /// Adds the fine part to `rows`, the lines `SpectrumLineMaker` completed
    /// with `block`. Call it for every block, with or without lines.
    /// `visible` is the part of the capture on screen, nil when not zoomed.
    public func addDetail(to rows: [WaterfallRow], block: IQBlock, visible: ClosedRange<Double>?,
                          config: SpectrumLineMaker.Config) -> [WaterfallRow] {
        guard let visible, block.count > 0, block.sampleRate > 0 else {
            reset()
            return rows
        }
        if let expected = nextIndex, expected != block.startIndex {
            // Dropped samples, or a recording that looped: no FFT spans it.
            current?.reset()
            next?.reset()
        }
        nextIndex = block.startIndex + block.count
        choosePlan(visible: visible, block: block, config: config)
        guard current != nil || next != nil else { return rows }

        let rate = config.rowsPerSecond
        current?.take(block, linesPerSecond: rate)
        next?.take(block, linesPerSecond: rate)
        return rows.map { row in
            let back = block.startIndex + block.count - row.sampleIndex
            var row = row
            if let stage = next, let line = stage.line(samplesBack: back, averaging: config.averaging, linesPerSecond: rate) {
                current = stage
                next = nil
                row.detail = line
            } else {
                row.detail = current?.line(samplesBack: back, averaging: config.averaging, linesPerSecond: rate)
            }
            return row
        }
    }

    private func choosePlan(visible: ClosedRange<Double>, block: IQBlock, config: SpectrumLineMaker.Config) {
        let center = block.centerFrequency ?? 0
        func suits(_ stage: Stage) -> Bool {
            stage.window == config.window && stage.plan.serves(visible: visible, baseFFTSize: config.fftSize)
        }
        func sameCapture(_ stage: Stage) -> Bool {
            stage.plan.captureCenter == center && stage.plan.sampleRate == block.sampleRate
        }
        // Retuned: the band has moved within the capture.
        if let stage = current, !sameCapture(stage) { current = nil }
        if let stage = next, !sameCapture(stage) { next = nil }
        if let stage = current, suits(stage) {
            next = nil
            return
        }
        if let stage = next, suits(stage) { return }
        guard let plan = ZoomDetailPlan(visible: visible, captureCenter: center, sampleRate: block.sampleRate,
                                        baseFFTSize: config.fftSize) else {
            // Zoomed out: the lines' own bins are fine enough.
            current = nil
            next = nil
            return
        }
        next = Stage(plan: plan, window: config.window)
    }
}

// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import CDSPCore
import SIGINTCore

/// Silences short, strong clicks (ignition, electric fences, power line and
/// switching noise) before they reach the demodulator. It works on the whole
/// capture, before the channel filter, where a click is still short; after
/// the filter it would ring through the audio.
///
/// It is for listening only: recordings and measurements use the samples as
/// they came. A pulsed radar is clicks too, and disappears.
///
/// Not thread-safe: use one per task.
public final class NoiseBlanker {
    /// How far above the average a sample must rise to be blanked, dB. Noise
    /// alone passes 10 dB about once in 20,000 samples.
    public static let thresholdRange: ClosedRange<Double> = 8 ... 30
    public static let defaultThreshold = 12.0

    /// Decibels above the average power; lower blanks more.
    public var threshold: Double {
        didSet {
            threshold = Self.clamped(threshold)
            if let handle, threshold != oldValue { dsp_blanker_set_threshold(handle, threshold) }
        }
    }
    /// The share of the last block that was silenced, 0 to 1. Above a few
    /// percent the blanker costs signal too.
    public private(set) var blankedShare = 0.0

    private var handle: OpaquePointer?
    private var rate = 0.0
    private var center: Double?
    private var nextIndex: Int?

    public init(threshold: Double = NoiseBlanker.defaultThreshold) { self.threshold = Self.clamped(threshold) }

    deinit { dsp_blanker_destroy(handle) }

    private static func clamped(_ value: Double) -> Double {
        value.isFinite ? min(max(value, thresholdRange.lowerBound), thresholdRange.upperBound) : defaultThreshold
    }

    /// The block with its clicks silenced. Samples come out 10 microseconds
    /// late, under the same start index.
    public func process(_ block: IQBlock) -> IQBlock {
        guard block.count > 0, block.sampleRate > 0 else { return block }
        if block.sampleRate != rate || handle == nil {
            dsp_blanker_destroy(handle)
            handle = dsp_blanker_create(block.sampleRate, threshold)
            rate = block.sampleRate
        } else if block.centerFrequency != center || block.startIndex != nextIndex {
            // After a gap or a retune the old average means nothing.
            dsp_blanker_reset(handle)
        }
        guard let handle else { return block }
        center = block.centerFrequency
        nextIndex = block.startIndex + block.count
        var out = block
        let count = block.count
        let touched = out.samples.withUnsafeMutableBufferPointer { dsp_blanker_process(handle, $0.baseAddress, count, $0.baseAddress) }
        blankedShare = Double(touched) / Double(count)
        return out
    }
}

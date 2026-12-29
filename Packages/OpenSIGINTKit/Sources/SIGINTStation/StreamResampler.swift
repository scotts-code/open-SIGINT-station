// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import CDSPCore

/// Changes the rate of a stream of pairs (I and Q, or left and right) by
/// any ratio, block after block (`dsp_resample.h`). Not thread-safe.
public final class StreamResampler {
    private let handle: OpaquePointer

    /// - Parameter cutoff: the middle of the low-pass's edge, Hz; its
    ///   transition is a fifth of that.
    public init?(inputRate: Double, outputRate: Double, cutoff: Double) {
        guard let handle = dsp_resampler_create(inputRate, outputRate, cutoff) else { return nil }
        self.handle = handle
    }

    deinit { dsp_resampler_destroy(handle) }

    /// The new output pairs, interleaved like the input.
    public func process(_ pairs: [Float]) -> [Float] {
        let count = pairs.count / 2
        guard count > 0 else { return [] }
        let capacity = dsp_resampler_max_output(handle, count)
        return [Float](unsafeUninitializedCapacity: 2 * capacity) { out, written in
            written = 2 * dsp_resampler_process(handle, pairs, count, out.baseAddress!, capacity)
        }
    }
}

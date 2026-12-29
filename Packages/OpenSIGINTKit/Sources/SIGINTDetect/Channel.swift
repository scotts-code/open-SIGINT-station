// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import CDSPCore
import Foundation
import SIGINTMeasure

/// One band cut out of a wider capture: shifted to 0 Hz, filtered and
/// decimated by the C++ core (`dsp_channelize`). Times on the channel need no
/// correction: the filter's delay is removed.
public struct Channel: Sendable {
    /// Interleaved IQ at `sampleRate`.
    public var samples: [Float]
    public var sampleRate: Double
    /// Offset of the channel's 0 Hz from the source's 0 Hz, hertz.
    public var offset: Double
    /// Requested bandwidth, hertz.
    public var bandwidth: Double
    public var decimation: Int
    /// White noise of density N0 comes out with power N0 times this, hertz.
    public var noiseBandwidth: Double

    public var count: Int { samples.count / 2 }

    /// Cuts a band from `samples`. `decimation` 0 picks the largest one that
    /// keeps the output rate at least 2.5 times the bandwidth. Returns nil
    /// for empty input or a non-positive bandwidth.
    public init?(from samples: [Float], sampleRate: Double, offset: Double, bandwidth: Double, decimation: Int = 0) {
        let count = samples.count / 2
        guard count > 0, bandwidth > 0, sampleRate > 0 else { return nil }
        let d = decimation > 0 ? decimation : Self.decimation(sampleRate: sampleRate, bandwidth: bandwidth)
        var out = [Float](repeating: 0, count: 2 * dsp_channelize_output_count(count, Int32(d)))
        var info = dsp_channel_info()
        let ok = samples.withUnsafeBufferPointer { input in
            out.withUnsafeMutableBufferPointer { output in
                dsp_channelize(input.baseAddress, count, sampleRate, offset, bandwidth, Int32(d),
                               output.baseAddress, output.count / 2, &info)
            }
        }
        guard ok == 1 else { return nil }
        self.samples = out
        self.sampleRate = info.sample_rate
        self.offset = offset
        self.bandwidth = min(bandwidth, sampleRate)
        self.decimation = Int(info.decimation)
        noiseBandwidth = info.noise_bandwidth_hz
    }

    /// The decimation used for a channel `bandwidth` wide when none is given.
    public static func decimation(sampleRate: Double, bandwidth: Double) -> Int {
        guard sampleRate > 0, bandwidth > 0 else { return 1 }
        return max(1, Int((sampleRate / (2.5 * min(bandwidth, sampleRate))).rounded(.down)))
    }

    /// Power-weighted mean frequency of the channel, hertz relative to its
    /// 0 Hz, and the standard deviation of that estimate over `segments`
    /// parts (for a Type A uncertainty).
    public func meanFrequency(segments: Int = 16) -> (frequency: Double, segmentSpread: Double) {
        var spread = 0.0
        let f = samples.withUnsafeBufferPointer {
            dsp_mean_frequency($0.baseAddress, count, sampleRate, Int32(segments), &spread)
        }
        return (f, spread)
    }
}

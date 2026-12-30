// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// A block of complex baseband samples from a signal source.
///
/// Samples are interleaved 32-bit floats (I0, Q0, I1, Q1, ...). A complex
/// sample of magnitude 1.0 is full scale.
public struct IQBlock: Sendable {
    /// Interleaved I and Q values; `samples.count` is twice the number of complex samples.
    public var samples: [Float]
    /// Complex samples per second.
    public var sampleRate: Double
    /// Radio frequency, in hertz, that sits at 0 Hz in the baseband signal.
    /// nil when the source does not know it.
    public var centerFrequency: Double?
    /// Index of the first sample in this block, counted from the start of the stream or file.
    public var startIndex: Int
    /// Which receiver channel the block came from: 0 for single-channel
    /// sources, 0 or 1 for a dual-tuner receiver such as the RSPduo. Each
    /// channel counts `startIndex` separately.
    public var channel: Int
    /// Events at exact samples of this block (a retune, overload, dropped
    /// samples, a time anchor), oldest first. Empty for most blocks.
    public var tags: [StreamTag]

    public init(samples: [Float], sampleRate: Double, centerFrequency: Double?, startIndex: Int, channel: Int = 0,
                tags: [StreamTag] = []) {
        self.samples = samples
        self.sampleRate = sampleRate
        self.centerFrequency = centerFrequency
        self.startIndex = startIndex
        self.channel = channel
        self.tags = tags
    }

    /// Number of complex samples in the block.
    public var count: Int { samples.count / 2 }

    /// True when the block opens a stream, or a recording's next time round:
    /// nothing (a filter, an FFT frame) may join it to the block before.
    public var startsStream: Bool { tags.contains { $0.kind == .streamStart } }

    /// Duration of the block in seconds.
    public var duration: Double { sampleRate > 0 ? Double(count) / sampleRate : 0 }
}

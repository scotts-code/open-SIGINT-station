// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import CDSPCore
import Foundation
import SIGINTMeasure

/// Averages many long FFTs of a stream into one spectrum with bins of about
/// 30 Hz: narrow lines stand out of the noise that the display's shorter
/// FFT buries them in.
///
/// Not thread-safe: use one per task.
public final class SpectrumAverager {
    public let size: Int
    public let sampleRate: Double
    public let centerFrequency: Double
    private let handle: OpaquePointer
    private var frames = 0

    /// Widest bin wanted, hertz.
    public static let targetBinWidth = 35.0

    /// FFT length for a sample rate: a power of two with bins no wider than
    /// `targetBinWidth`, within 4,096 to 262,144.
    public static func size(forSampleRate rate: Double) -> Int {
        var size = 4_096
        while size < 262_144, rate / Double(size) > targetBinWidth { size *= 2 }
        return size
    }

    public init?(sampleRate: Double, centerFrequency: Double, size: Int? = nil) {
        let size = size ?? Self.size(forSampleRate: sampleRate)
        guard sampleRate > 0, dsp_fft_size_supported(Int32(size)) != 0,
              let handle = dsp_spectrum_create(Int32(size), DSP_WINDOW_BLACKMAN_HARRIS) else { return nil }
        self.size = size
        self.sampleRate = sampleRate
        self.centerFrequency = centerFrequency
        self.handle = handle
    }

    deinit { dsp_spectrum_destroy(handle) }

    /// Adds every whole frame in interleaved I/Q samples; the rest is dropped.
    public func add(_ samples: [Float]) {
        samples.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            var start = 0
            while start + 2 * size <= buffer.count {
                dsp_spectrum_accumulate(handle, base + start)
                start += 2 * size
                frames += 1
            }
        }
    }

    /// The mean of the frames added since the last call, nil if none.
    public func take() -> AveragedSpectrum? {
        guard frames > 0 else { return nil }
        // The core's averaging factor is 1, so a take is the plain mean.
        var levels = [Float](repeating: -300, count: size)
        guard dsp_spectrum_take(handle, &levels) > 0 else { return nil }
        defer { frames = 0 }
        let bin = sampleRate / Double(size)
        return AveragedSpectrum(levelsDB: levels, lowestFrequency: centerFrequency - Double(size / 2) * bin, binWidth: bin, averages: frames)
    }
}

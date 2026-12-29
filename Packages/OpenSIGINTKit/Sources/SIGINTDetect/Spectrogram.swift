// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import CDSPCore
import Foundation
import SIGINTMeasure

/// A power spectrogram from the C++ core (`dsp_spectrogram`): Hann-windowed
/// frames, linear power with a full-scale tone at 1.0, DC in the middle.
public struct Spectrogram: Sendable {
    /// Frame-major linear power, frames x fftSize.
    public var power: [Float]
    public var frames: Int
    public var fftSize: Int
    public var hop: Int
    public var sampleRate: Double
    /// Frequency at bin fftSize / 2 (the data's 0 Hz), hertz.
    public var centerFrequency: Double
    /// Time of sample 0, seconds.
    public var startTime: Double

    /// Equivalent noise bandwidth of the Hann window, bins.
    public static let hannENBW = 1.5

    public var binWidth: Double { sampleRate / Double(fftSize) }
    public var resolutionBandwidth: Double { Self.hannENBW * binWidth }
    public var frameDuration: Double { Double(fftSize) / sampleRate }

    /// Center time of frame `f`, seconds.
    public func time(ofFrame f: Double) -> Double { startTime + (f * Double(hop) + Double(fftSize) / 2) / sampleRate }
    /// Frequency of (possibly fractional) bin `k`, hertz.
    public func frequency(ofBin k: Double) -> Double { centerFrequency + (k - Double(fftSize / 2)) * binWidth }

    public subscript(frame: Int, bin: Int) -> Float { power[frame * fftSize + bin] }

    /// Converts a per-bin noise power (spectrogram scaling) to a noise power
    /// density in full-scale power per hertz: white noise of total power s2
    /// reads s2 ENBW / N per bin.
    public func noiseDensity(fromBinPower p: Double) -> Double {
        p * Double(fftSize) / Self.hannENBW / sampleRate
    }

    /// The noise power per bin that a noise density gives, the inverse of
    /// `noiseDensity(fromBinPower:)`.
    public func binPower(fromNoiseDensity density: Double) -> Double {
        density * Self.hannENBW * sampleRate / Double(fftSize)
    }

    /// Returns nil if fftSize is not a supported power of two or there are
    /// fewer samples than one frame.
    public init?(samples: [Float], sampleRate: Double, fftSize: Int, hop: Int, centerFrequency: Double = 0, startTime: Double = 0) {
        let count = samples.count / 2
        guard dsp_fft_size_supported(Int32(fftSize)) != 0, hop >= 1, count >= fftSize else { return nil }
        let maxFrames = (count - fftSize) / hop + 1
        var out = [Float](repeating: 0, count: maxFrames * fftSize)
        let frames = samples.withUnsafeBufferPointer { input in
            out.withUnsafeMutableBufferPointer { output in
                dsp_spectrogram(input.baseAddress, count, Int32(fftSize), Int32(hop), output.baseAddress, Int32(maxFrames))
            }
        }
        guard frames > 0 else { return nil }
        power = out
        self.frames = Int(frames)
        self.fftSize = fftSize
        self.hop = hop
        self.sampleRate = sampleRate
        self.centerFrequency = centerFrequency
        self.startTime = startTime
    }
}

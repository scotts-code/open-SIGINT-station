// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import CDSPCore
import Foundation

/// Spectral analysis windows. The choice trades frequency resolution against
/// leakage: see Harris, "On the use of windows for harmonic analysis with the
/// discrete Fourier transform", Proc. IEEE 66(1), 1978.
public enum SpectrumWindow: Int, CaseIterable, Identifiable, Sendable, Codable {
    case rectangular = 0
    case hann = 1
    case blackmanHarris = 2
    case flatTop = 3

    public var id: Int { rawValue }

    public var name: String {
        switch self {
        case .rectangular: return "Rectangular"
        case .hann: return "Hann"
        case .blackmanHarris: return "Blackman-Harris"
        case .flatTop: return "Flat top"
        }
    }

    var cValue: dsp_window { dsp_window(rawValue: UInt32(rawValue)) }

    /// Equivalent noise bandwidth in FFT bins for an FFT of `size` points.
    public func enbwBins(size: Int) -> Double {
        dsp_window_enbw_bins(cValue, Int32(size))
    }
}

/// A power spectrum estimator over a continuous stream of IQ samples.
///
/// Feed it blocks of any length; it cuts them into frames of `size` samples
/// (no overlap), runs each frame through the C++ core and keeps an
/// exponential average. Output is in dBFS, centered on the tuned frequency,
/// lowest frequency first.
///
/// Not thread-safe: use one analyzer per thread or task.
public final class SpectrumAnalyzer {
    public let size: Int
    public let window: SpectrumWindow
    private let handle: OpaquePointer
    private var pending: [Float] = []
    private var output: [Float]

    /// Averaging factor in (0, 1]; 1 means no averaging.
    public var averaging: Float = 1 {
        didSet { dsp_spectrum_set_averaging(handle, averaging) }
    }

    /// FFT sizes offered to the user.
    public static let supportedSizes = [256, 512, 1024, 2048, 4096, 8192, 16384, 32768, 65536]

    /// Returns nil if `size` is not a supported FFT size.
    public init?(size: Int, window: SpectrumWindow) {
        guard dsp_fft_size_supported(Int32(size)) != 0,
              let handle = dsp_spectrum_create(Int32(size), window.cValue)
        else { return nil }
        self.size = size
        self.window = window
        self.handle = handle
        output = [Float](repeating: -300, count: size)
        pending.reserveCapacity(4 * size)
    }

    deinit {
        dsp_spectrum_destroy(handle)
    }

    /// True when FFTs run on Accelerate vDSP.
    public static var usesAccelerate: Bool { dsp_uses_accelerate() != 0 }

    /// Clears the running average and any buffered samples.
    public func reset() {
        dsp_spectrum_reset(handle)
        pending.removeAll(keepingCapacity: true)
        nextFrame = 0
        framesWaiting = 0
    }

    /// Adds interleaved IQ samples. Returns the latest spectrum in dBFS if at
    /// least one new frame was completed, otherwise nil.
    @discardableResult
    public func process(_ samples: [Float]) -> [Float]? {
        pending.append(contentsOf: samples)
        let frameFloats = 2 * size
        guard pending.count >= frameFloats else { return nil }

        var offset = 0
        pending.withUnsafeBufferPointer { input in
            output.withUnsafeMutableBufferPointer { out in
                while offset + frameFloats <= input.count {
                    _ = dsp_spectrum_process(handle, input.baseAddress! + offset, out.baseAddress!)
                    offset += frameFloats
                }
            }
        }
        pending.removeFirst(offset)
        return output
    }

    /// Samples from the start of one frame to the start of the next in
    /// `accumulate`: `size` (the default) for back-to-back frames, less to
    /// overlap them, more to step over a few samples between them.
    public var hop: Double = 0

    /// Where the next frame starts in `pending`, in samples (fractional,
    /// so a hop that is not a whole number keeps its exact average).
    private var nextFrame = 0.0

    /// Adds interleaved IQ samples for the next `takeLine()`: each whole
    /// frame is transformed and kept, without changing the average yet.
    /// With `limit`, stops once that many frames wait, keeping the rest of
    /// the samples for after the next `takeLine()` (call again with no
    /// samples to go on).
    public func accumulate(_ samples: [Float], limit: Int = .max) {
        pending.append(contentsOf: samples)
        let step = hop > 0 ? hop : Double(size)
        let available = pending.count / 2
        guard Int(nextFrame) + size <= available, framesWaiting < limit else { return }
        pending.withUnsafeBufferPointer { input in
            while Int(nextFrame) + size <= available, framesWaiting < limit {
                dsp_spectrum_accumulate(handle, input.baseAddress! + 2 * Int(nextFrame))
                nextFrame += step
                framesWaiting += 1
            }
        }
        let used = min(Int(nextFrame), available)
        pending.removeFirst(2 * used)
        nextFrame -= Double(used)
    }

    /// Frames for one display line and the hop that spreads them evenly
    /// over its samples, so every line averages the same amount of signal
    /// whatever the FFT size: back-to-back frames when they fit a whole
    /// number of times, slightly overlapped or spaced otherwise.
    public static func framing(samplesPerLine: Double, size: Int) -> (frames: Int, hop: Double) {
        guard samplesPerLine > 0, size > 0 else { return (1, Double(max(size, 1))) }
        let frames = max(Int((samplesPerLine / Double(size)).rounded()), 1)
        return (frames, samplesPerLine / Double(frames))
    }

    /// Samples held for frames not yet transformed.
    public var pendingSamples: Int { pending.count / 2 }

    /// Frames added by `accumulate` since the last `takeLine()`.
    public private(set) var framesWaiting = 0

    /// One display line: the mean of every frame since the last line, folded
    /// into the running average with the weight those frames would have had
    /// one by one. So every sample counts equally, and a line holding 4 or
    /// 5 frames (an FFT length that does not divide a line's samples) reads
    /// the same. Nil if no frame has completed since the last line.
    public func takeLine() -> [Float]? {
        guard framesWaiting > 0 else { return nil }
        framesWaiting = 0
        let taken = output.withUnsafeMutableBufferPointer { dsp_spectrum_take(handle, $0.baseAddress!) }
        return taken > 0 ? output : nil
    }

    /// Drops a partly filled frame, so the next frame does not join samples
    /// from both sides of a gap (dropped samples, or a recording looping).
    /// The average is kept.
    public func discardPartialFrame() {
        pending.removeAll(keepingCapacity: true)
        nextFrame = 0
    }

    /// Frequency, in hertz relative to the center, of output bin `index`.
    public func binOffset(_ index: Int, sampleRate: Double) -> Double {
        (Double(index) - Double(size / 2)) * sampleRate / Double(size)
    }
}

// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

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

    /// Frequency, in hertz relative to the center, of output bin `index`.
    public func binOffset(_ index: Int, sampleRate: Double) -> Double {
        (Double(index) - Double(size / 2)) * sampleRate / Double(size)
    }
}

// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import CDSPCore
import Foundation

/// Mean power spectrum of a stretch of I/Q, for finding narrow signals.
struct AveragedSpectrum {
    /// Power per hertz, in bins from `first`.
    let density: [Double]
    /// Width of a bin, hertz.
    let bin: Double
    /// Bin of `density[0]`, counted from the center of the samples.
    let first: Int
    /// Spectra averaged.
    private(set) var pieces: Int

    /// The spectrum between two offsets; nil when there is too little signal.
    init?(_ iq: [Float], sampleRate: Double, from lo: Double, to hi: Double) {
        let count = iq.count / 2
        // Bins of 2.5 to 5 Hz, or as fine as the samples allow.
        var size = 64
        while sampleRate / Double(size) > 5, size * 2 <= count { size *= 2 }
        guard size <= count, let fft = dsp_fft_create(Int32(size)) else { return nil }
        defer { dsp_fft_destroy(fft) }
        let window = (0 ..< size).map { Float(0.5 - 0.5 * cos(2 * Double.pi * (Double($0) + 0.5) / Double(size))) }
        let windowPower = window.reduce(0.0) { $0 + Double($1 * $1) }
        var spectrum = [Double](repeating: 0, count: size)
        var buffer = [Float](repeating: 0, count: 2 * size), out = buffer
        var start = 0
        pieces = 0
        while start + size <= count {
            for i in 0 ..< size {
                buffer[2 * i] = iq[2 * (start + i)] * window[i]
                buffer[2 * i + 1] = iq[2 * (start + i) + 1] * window[i]
            }
            dsp_fft_forward(fft, buffer, &out)
            for i in 0 ..< size { spectrum[i] += Double(out[2 * i] * out[2 * i] + out[2 * i + 1] * out[2 * i + 1]) }
            pieces += 1
            start += size / 2
        }
        // Power per hertz.
        let scale = 1 / (Double(pieces) * windowPower * sampleRate)
        bin = sampleRate / Double(size)
        first = max(-size / 2, Int((lo / bin).rounded(.up)))
        let last = min(size / 2 - 1, Int((hi / bin).rounded(.down)))
        guard last - first >= 4 else { return nil }
        density = (first ... last).map { spectrum[($0 + size) % size] * scale }
    }
}

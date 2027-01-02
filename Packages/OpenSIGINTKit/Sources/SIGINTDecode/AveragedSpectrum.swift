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
        pieces = Int(dsp_text_spectrum(fft, iq, Int32(count), window, Int32(size), &spectrum))
        guard pieces > 0 else { return nil }
        // Power per hertz.
        let scale = 1 / (Double(pieces) * windowPower * sampleRate)
        bin = sampleRate / Double(size)
        first = max(-size / 2, Int((lo / bin).rounded(.up)))
        let last = min(size / 2 - 1, Int((hi / bin).rounded(.down)))
        guard last - first >= 4 else { return nil }
        density = (first ... last).map { spectrum[($0 + size) % size] * scale }
    }

    /// Noise per hertz: what the quietest fifth of the band holds, allowing
    /// for the spread of an average of few spectra.
    /// The sides of a saved box hold neither signal nor noise, only what its
    /// filter left, 100 dB and more down, and do not count.
    var floor: Double {
        let least = 1e-8 * (density.max() ?? 0)
        let ordered = density.filter { $0 >= least }.sorted(), k = 1 / (9 * Double(pieces))
        let usual = pow(1 - k - 0.84 * k.squareRoot(), 3)
        return max(ordered[ordered.count / 5] / usual, 1e-30)
    }
}

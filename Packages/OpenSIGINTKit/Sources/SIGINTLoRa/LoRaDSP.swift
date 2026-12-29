// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import CDSPCore
import Foundation

/// A complex FFT of fixed size, owned by one demodulator at a time.
final class LoRaFFT {
    let size: Int
    private let fft: OpaquePointer
    private var buffer: [Float]

    init?(size: Int) {
        guard dsp_fft_size_supported(Int32(size)) != 0, let fft = dsp_fft_create(Int32(size)) else { return nil }
        self.size = size
        self.fft = fft
        buffer = [Float](repeating: 0, count: 2 * size)
    }

    deinit { dsp_fft_destroy(fft) }

    /// Transforms `input` (interleaved, `size` complex samples) in place into
    /// the returned buffer.
    func forward(_ input: [Float]) -> [Float] {
        input.withUnsafeBufferPointer { inPtr in
            buffer.withUnsafeMutableBufferPointer { outPtr in
                dsp_fft_forward(fft, inPtr.baseAddress, outPtr.baseAddress)
            }
        }
        return buffer
    }
}

/// The strongest bin of one dechirped symbol window.
struct DechirpPeak {
    var bin: Int
    /// Fractional bin, refined between neighbors.
    var refinedBin: Double
    var peakPower: Double
    /// Power in the bins either side of the peak, where a tone between bins
    /// leaks up to 60% of its energy.
    var neighborPower: Double
    var totalPower: Double
    /// Peak power as a fraction of all power in the window: near 1 for a
    /// clean chirp, about (ln N + 0.58) / N for noise alone.
    var fraction: Double { totalPower > 0 ? peakPower / totalPower : 0 }
    /// Fraction of power in the peak and its two neighbors: a clean chirp
    /// scores near 1 wherever its tone falls between bins.
    var concentration: Double { totalPower > 0 ? (peakPower + neighborPower) / totalPower : 0 }
}

/// Dechirping: multiply a window of N chips by the conjugate of the base
/// upchirp (or by the base upchirp, for downchirps) and take an N-point
/// FFT. A chirp of value v becomes a tone in bin v.
///
/// The base upchirp, sampled once per chip, is
/// x[k] = exp(j 2 pi (k^2 / 2N - k / 2)), sweeping -B/2 to +B/2.
final class LoRaDechirper {
    let n: Int
    private let fft: LoRaFFT
    private let up: [Float]
    private var work: [Float]

    init?(spreadingFactor: Int) {
        n = 1 << spreadingFactor
        guard let fft = LoRaFFT(size: n) else { return nil }
        self.fft = fft
        var up = [Float](repeating: 0, count: 2 * n)
        for k in 0..<n {
            let kk = Double(k)
            // Phase in cycles, reduced before scaling to keep precision.
            var cycles = (kk * kk / (2 * Double(n)) - kk / 2).truncatingRemainder(dividingBy: 1)
            if cycles < 0 { cycles += 1 }
            up[2 * k] = Float(cos(2 * .pi * cycles))
            up[2 * k + 1] = Float(sin(2 * .pi * cycles))
        }
        self.up = up
        work = [Float](repeating: 0, count: 2 * n)
    }

    /// Dechirps the window of `y` (interleaved complex) starting at complex
    /// sample `start`. `down` analyzes a downchirp. Returns nil if the window
    /// runs past the end of `y`.
    func peak(_ y: [Float], start: Int, down: Bool = false) -> DechirpPeak? {
        guard let spectrum = spectrum(y, start: start, down: down) else { return nil }
        var best = 0
        var bestPower = -1.0
        var total = 0.0
        for k in 0..<n {
            let p = Double(spectrum[2 * k]) * Double(spectrum[2 * k]) + Double(spectrum[2 * k + 1]) * Double(spectrum[2 * k + 1])
            total += p
            if p > bestPower {
                bestPower = p
                best = k
            }
        }
        // Jacobsen's estimator on the complex bins either side.
        let l = (best - 1 + n) % n, r = (best + 1) % n
        let (lr, li) = (Double(spectrum[2 * l]), Double(spectrum[2 * l + 1]))
        let (cr, ci) = (Double(spectrum[2 * best]), Double(spectrum[2 * best + 1]))
        let (rr, ri) = (Double(spectrum[2 * r]), Double(spectrum[2 * r + 1]))
        let numR = lr - rr, numI = li - ri
        let denR = 2 * cr - lr - rr, denI = 2 * ci - li - ri
        let den = denR * denR + denI * denI
        var delta = den > 0 ? (numR * denR + numI * denI) / den : 0
        delta = max(-0.5, min(0.5, delta))
        let neighbors = lr * lr + li * li + rr * rr + ri * ri
        return DechirpPeak(bin: best, refinedBin: Double(best) + delta, peakPower: bestPower, neighborPower: neighbors, totalPower: total)
    }

    func spectrum(_ y: [Float], start: Int, down: Bool) -> [Float]? {
        guard start >= 0, 2 * (start + n) <= y.count else { return nil }
        y.withUnsafeBufferPointer { yp in
            up.withUnsafeBufferPointer { cp in
                work.withUnsafeMutableBufferPointer { w in
                    let base = 2 * start
                    for k in 0..<n {
                        let a = yp[base + 2 * k], b = yp[base + 2 * k + 1]
                        let c = cp[2 * k], d = down ? cp[2 * k + 1] : -cp[2 * k + 1]
                        w[2 * k] = a * c - b * d
                        w[2 * k + 1] = a * d + b * c
                    }
                }
            }
        }
        return fft.forward(work)
    }
}

/// Moves a LoRa channel to baseband and decimates it to one sample per
/// chip: mix by -offset, low-pass with a windowed-sinc FIR, keep every D-th
/// sample. Needs the input rate to be an integer multiple D of the chirp
/// bandwidth.
///
/// Output sample m sits at input sample `start + m D` (the filter is
/// centered, so it adds no delay).
struct LoRaChannelizer: Sendable {
    let factor: Int
    let taps: [Float]
    let sampleRate: Double
    let bandwidthHz: Double

    /// nil when the input rate is not an integer multiple of the bandwidth.
    init?(sampleRate: Double, bandwidthHz: Double) {
        let ratio = sampleRate / bandwidthHz
        let factor = Int(ratio.rounded())
        guard factor >= 1, abs(ratio - Double(factor)) < 1e-6 else { return nil }
        self.factor = factor
        self.sampleRate = sampleRate
        self.bandwidthHz = bandwidthHz
        if factor == 1 {
            taps = [1]
            return
        }
        // Cut-off 0.6 B, 24 D + 1 taps, Blackman window: flat over the
        // chirp, folding little noise back into the band.
        let length = 24 * factor + 1
        let cutoff = 0.6 / Double(factor) // cycles per input sample
        let middle = Double(length - 1) / 2
        var taps: [Double] = []
        for i in 0..<length {
            let x = Double(i) - middle
            let sinc = x == 0 ? 2 * cutoff : sin(2 * .pi * cutoff * x) / (.pi * x)
            let w = 0.42 - 0.5 * cos(2 * .pi * Double(i) / Double(length - 1)) + 0.08 * cos(4 * .pi * Double(i) / Double(length - 1))
            taps.append(sinc * w)
        }
        let sum = taps.reduce(0, +)
        self.taps = taps.map { Float($0 / sum) }
    }

    /// Returns up to `count` output samples (interleaved), the first at input
    /// sample `start`, mixing by -`offsetHz`. Samples outside the input are
    /// treated as zero, so outputs near the ends are attenuated.
    ///
    /// Mixing by -f and then low-pass filtering equals filtering with the
    /// band-pass taps h[k] e^(j 2 pi f (k - half)) and then mixing each output
    /// sample by -f at its input time, which costs no more than the plain
    /// filter and only needs the outputs that are kept.
    func channelize(_ x: [Float], start: Int, count: Int, offsetHz: Double) -> [Float] {
        let inputCount = x.count / 2
        let available = start < inputCount ? (inputCount - 1 - start) / factor + 1 : 0
        let outCount = max(0, min(count, available))
        let step = offsetHz / sampleRate
        let half = (taps.count - 1) / 2
        var bandR = [Float](repeating: 0, count: taps.count)
        var bandI = [Float](repeating: 0, count: taps.count)
        for k in 0..<taps.count {
            let cycles = (step * Double(k - half)).truncatingRemainder(dividingBy: 1)
            bandR[k] = taps[k] * Float(cos(2 * .pi * cycles))
            bandI[k] = taps[k] * Float(sin(2 * .pi * cycles))
        }
        let count = outCount
        var out = [Float](repeating: 0, count: 2 * count)
        x.withUnsafeBufferPointer { xp in
            bandR.withUnsafeBufferPointer { hr in
                bandI.withUnsafeBufferPointer { hi in
                    for m in 0..<count {
                        let center = start + m * factor
                        var accR: Float = 0, accI: Float = 0
                        let lo = max(0, center - half), top = min(inputCount - 1, center + half)
                        if lo <= top {
                            for i in lo...top {
                                let k = center - i + half
                                let a = xp[2 * i], b = xp[2 * i + 1]
                                accR += hr[k] * a - hi[k] * b
                                accI += hr[k] * b + hi[k] * a
                            }
                        }
                        // Mix the output by -offset at its input time.
                        let cycles = (-step * Double(center)).truncatingRemainder(dividingBy: 1)
                        let c = Float(cos(2 * .pi * cycles)), s = Float(sin(2 * .pi * cycles))
                        out[2 * m] = accR * c - accI * s
                        out[2 * m + 1] = accR * s + accI * c
                    }
                }
            }
        }
        return out
    }
}

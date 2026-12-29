// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import CDSPCore
import Foundation
import SIGINTMeasure

/// One detected emission: a connected region of the spectrogram above the
/// CFAR threshold (requirement F-06: emissions as time-frequency boxes).
public struct Emission: Sendable, Equatable {
    public var frames: ClosedRange<Int>
    public var bins: ClosedRange<Int>
    /// Seconds (frame centers) and hertz (bin edges).
    public var time: ClosedRange<Double>
    public var frequency: ClosedRange<Double>
    public var cells: Int
    /// Highest cell over the noise floor at its bin, dB.
    public var peakSNRDB: Double
    /// Sum of power above the noise over all cells.
    public var energy: Double
    /// The strongest frequency in each frame of the emission, refined by a
    /// parabola through the peak bin and its neighbors (in dB).
    public var ridge: [RidgePoint]

    public var binSpan: Int { bins.count }
    public var frameSpan: Int { frames.count }
}

/// Finds emissions in a spectrogram with the C++ core's two-stage noise
/// floor and CFAR threshold (`dsp_detect_emissions`).
public struct EmissionDetector: Sendable {
    /// False-alarm probability per cell.
    public var falseAlarmProbability: Double = 1e-6
    /// Components smaller than this many cells are dropped.
    public var minimumCells: Int = 3
    public var guardBins: Int = 2
    /// Half-width of the noise window in bins (0: fftSize / 16).
    public var noiseWindowBins: Int = 0
    public var maximumEmissions: Int = 4096

    public init() {}

    /// The most emissions kept: `maximumEmissions`, or eight for every
    /// frame of a long capture. A limit that stayed the same would leave a
    /// long analysis with only its strongest moments.
    public func limit(frames: Int) -> Int { max(maximumEmissions, min(maximumEmissions * 16, frames * maximumEmissions / 4096)) }

    public struct Result: Sendable {
        public var emissions: [Emission]
        /// Noise power per bin (spectrogram scaling, linear).
        public var noise: [Double]
        /// Label of each cell (0 background), frame-major.
        public var labels: [Int32]
        /// Label value of each emission, same order as `emissions`.
        public var emissionLabels: [Int32]
    }

    /// - Parameter noiseDensity: the noise floor when it is known, in
    ///   full-scale power per hertz; nil estimates it from the spectrogram.
    public func detect(_ s: Spectrogram, noiseDensity: Double? = nil) -> Result {
        var params = dsp_detect_params(pfa: falseAlarmProbability, noise_window_bins: Int32(noiseWindowBins),
                                       guard_bins: Int32(guardBins), min_cells: Int32(minimumCells),
                                       noise_power: noiseDensity.map { s.binPower(fromNoiseDensity: $0) } ?? 0)
        let maximumEmissions = limit(frames: s.frames)
        var boxes = [dsp_emission_box](repeating: dsp_emission_box(), count: maximumEmissions)
        var noise = [Float](repeating: 0, count: s.fftSize)
        var labels = [Int32](repeating: 0, count: s.frames * s.fftSize)
        let n = s.power.withUnsafeBufferPointer { p in
            boxes.withUnsafeMutableBufferPointer { b in
                noise.withUnsafeMutableBufferPointer { nz in
                    labels.withUnsafeMutableBufferPointer { l in
                        dsp_detect_emissions(p.baseAddress, Int32(s.frames), Int32(s.fftSize), &params,
                                             b.baseAddress, Int32(maximumEmissions), nz.baseAddress, l.baseAddress)
                    }
                }
            }
        }
        let noiseD = noise.map(Double.init)
        var emissions: [Emission] = []
        var emissionLabels: [Int32] = []
        for box in boxes.prefix(Int(n)) {
            let frames = Int(box.frame_first) ... Int(box.frame_last)
            let bins = Int(box.bin_first) ... Int(box.bin_last)
            var ridge: [RidgePoint] = []
            for f in frames {
                var best = -1
                var bestP: Float = 0
                for k in bins where labels[f * s.fftSize + k] == box.label {
                    if s[f, k] > bestP {
                        bestP = s[f, k]
                        best = k
                    }
                }
                guard best >= 0 else { continue }
                var k = Double(best)
                if best > 0, best < s.fftSize - 1 {
                    let a = Double(10 * log10(max(s[f, best - 1], 1e-30)))
                    let b = Double(10 * log10(max(s[f, best], 1e-30)))
                    let c = Double(10 * log10(max(s[f, best + 1], 1e-30)))
                    let d = a - 2 * b + c
                    if d < 0 { k += max(-0.5, min(0.5, 0.5 * (a - c) / d)) }
                }
                ridge.append(RidgePoint(time: s.time(ofFrame: Double(f)), frequency: s.frequency(ofBin: k),
                                        weight: max(Double(bestP) - noiseD[best], 0)))
            }
            emissions.append(Emission(
                frames: frames, bins: bins,
                time: s.time(ofFrame: Double(frames.lowerBound)) ... s.time(ofFrame: Double(frames.upperBound)),
                frequency: s.frequency(ofBin: Double(bins.lowerBound) - 0.5) ... s.frequency(ofBin: Double(bins.upperBound) + 0.5),
                cells: Int(box.cells), peakSNRDB: 10 * log10(max(box.peak_snr, 1e-30)), energy: box.energy, ridge: ridge
            ))
            emissionLabels.append(box.label)
        }
        return Result(emissions: emissions, noise: noiseD, labels: labels, emissionLabels: emissionLabels)
    }
}

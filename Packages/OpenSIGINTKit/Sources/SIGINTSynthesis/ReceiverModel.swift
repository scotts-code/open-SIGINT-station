// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// The parts of a real receiver a scene can imitate, applied after the
/// emitters and the noise are summed: an analog passband, a DC offset (the
/// spike at the center of a zero-IF receiver) and an ADC that quantizes and
/// clips.
///
/// Without a receiver model a scene is an ideal floating-point capture,
/// as before. With one, the samples are what an imperfect receiver would
/// deliver, while the ground truth still describes the signals as
/// transmitted, so tests can measure how much the receiver costs.
public struct ReceiverModel: Codable, Sendable, Equatable {
    /// ADC resolution in bits, from 2 to 24, or nil for no quantization.
    /// Samples are rounded to steps of 2^-(bits-1) of full scale and held
    /// to the codes an ADC of that width can output: for 8 bits, -128 to
    /// +127 over 128, as in the signed 8-bit samples of a HackRF.
    public var adcBits: Int?
    /// The magnitude of I or Q at which the ADC clips, in full-scale units.
    /// Default 1. With `adcBits` set, the largest positive code sits one
    /// step below it.
    public var clipLevel: Double?
    /// Width of the analog passband in Hz, centered on the tuned frequency.
    /// Anything outside it is filtered out before sampling: a sweep wider
    /// than the band is heard only while it crosses the passband. nil means
    /// the whole sample band.
    public var passbandHz: Double?
    /// Power of a constant DC offset (a zero-IF receiver's center spike), in
    /// dBFS, or nil for none. It is split equally between I and Q.
    public var dcOffsetDBFS: Double?
    /// Free text: which receiver this imitates and where its figures come from.
    public var label: String?

    public init(adcBits: Int? = nil, clipLevel: Double? = nil, passbandHz: Double? = nil,
                dcOffsetDBFS: Double? = nil, label: String? = nil) {
        self.adcBits = adcBits
        self.clipLevel = clipLevel
        self.passbandHz = passbandHz
        self.dcOffsetDBFS = dcOffsetDBFS
        self.label = label
    }

    /// A HackRF One: 8-bit signed samples, and a baseband filter that
    /// libhackrf sets to at most 75% of the sample rate. These match the
    /// `hackrfOne` receiver profile in SIGINTProfiles (8 bits, usable
    /// fraction 0.75). The DC spike is left out: its size depends on the
    /// unit, the gains and the tuning, and isn't published.
    public static func hackRFOne(sampleRate: Double) -> ReceiverModel {
        ReceiverModel(adcBits: 8, clipLevel: 1, passbandHz: 0.75 * sampleRate,
                      label: "HackRF One: 8-bit signed I/Q, baseband filter 75% of the sample rate")
    }

    /// The level at which I or Q clips (default 1).
    public var effectiveClipLevel: Double { clipLevel ?? 1 }

    /// One ADC step, in full-scale units, or nil without quantization.
    public var step: Double? {
        adcBits.map { effectiveClipLevel / Double(1 << ($0 - 1)) }
    }

    /// Power of the quantization noise in dBFS (uniform error of one step,
    /// step^2 / 12 in each of I and Q), or nil without quantization. The
    /// truth's `noisePowerDBFS` does not include it.
    public var quantizationNoiseDBFS: Double? {
        step.map { Decibels.fromPowerRatio(2 * $0 * $0 / 12) }
    }

    func validate(sampleRate: Double) throws {
        if let bits = adcBits, !(2 ... 24).contains(bits) {
            throw SynthError.invalidScene("ADC bits must be from 2 to 24")
        }
        if let clip = clipLevel, !(clip > 0 && clip.isFinite) {
            throw SynthError.invalidScene("the clip level must be positive")
        }
        if let passband = passbandHz, !(passband > 0 && passband <= sampleRate) {
            throw SynthError.invalidScene("the receiver passband must be positive and no wider than the sample rate")
        }
    }

    /// Applies the DC offset, the clipping and the quantization to one
    /// block in place, and returns how many I or Q values clipped.
    func apply(re: inout [Double], im: inout [Double]) -> Int {
        let clip = effectiveClipLevel
        if let dc = dcOffsetDBFS {
            let each = (Decibels.powerRatio(dc) / 2).squareRoot()
            for i in re.indices {
                re[i] += each
                im[i] += each
            }
        }
        var clipped = 0
        if let bits = adcBits {
            let half = Double(1 << (bits - 1))
            let step = clip / half
            @inline(__always) func quantize(_ x: Double) -> Double {
                let code = (x / step).rounded()
                if code > half - 1 { clipped += 1; return (half - 1) * step }
                if code < -half { clipped += 1; return -half * step }
                return code * step
            }
            for i in re.indices {
                re[i] = quantize(re[i])
                im[i] = quantize(im[i])
            }
        } else {
            for i in re.indices {
                if re[i] > clip { re[i] = clip; clipped += 1 } else if re[i] < -clip { re[i] = -clip; clipped += 1 }
                if im[i] > clip { im[i] = clip; clipped += 1 } else if im[i] < -clip { im[i] = -clip; clipped += 1 }
            }
        }
        return clipped
    }
}

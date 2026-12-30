// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import CDSPCore
import Foundation
import SIGINTMeasure

/// Finds pulses in a channel and measures each one into a PDW, through the
/// C++ core (`dsp_extract_pulses`).
public struct PulseExtractor: Sendable {
    /// Detection threshold above the noise, dB. 13 dB gives a per-sample
    /// false-alarm probability of exp(-10^1.3), about 2e-9, for Gaussian noise.
    public var thresholdDB: Double = 13
    public var hysteresisDB: Double = 3
    /// Moving-average length applied to |x|^2 before edge finding.
    public var smoothing: Int = 1
    public var minimumSamples: Int = 3
    /// Dips shorter than this inside a pulse do not split it.
    public var mergeGapSamples: Int = 3
    /// Dips shorter than this many times the channel's response time
    /// (1 / bandwidth) do not split a pulse either: a phase reversal in a
    /// coded pulse (Barker, polyphase) drives a band-limited envelope to
    /// zero for about that long.
    public var mergeGapResponseTimes: Double = 2.5
    /// Most pulses kept: this many, or more for a long channel (one for
    /// every 256 samples, up to 16 times this).
    public var capacity: Int = 1 << 16

    public init() {}

    public struct Result: Sendable {
        public var pulses: [PulseDescriptor]
        /// Pulses found beyond `capacity` (not measured).
        public var overflow: Int
        /// Noise power per sample used for the threshold.
        public var noisePower: Double
    }

    /// `noisePower` is the channel's noise per sample, or nil to estimate it
    /// (needs the signal off for at least 30% of the time).
    /// `frequencyOffset` and `timeOffset` are added to every PDW so they come
    /// out in absolute terms.
    /// The merge gap for `channel`, in samples.
    public func mergeGap(for channel: Channel) -> Int {
        let response = channel.bandwidth > 0 ? mergeGapResponseTimes * channel.sampleRate / channel.bandwidth : 0
        return max(mergeGapSamples, Int(response.rounded(.up)))
    }

    public func extract(from channel: Channel, noisePower: Double?, frequencyOffset: Double, timeOffset: Double) -> Result {
        var params = dsp_pulse_params(sample_rate: channel.sampleRate, noise_power: noisePower ?? 0,
                                      threshold_db: thresholdDB, hysteresis_db: hysteresisDB,
                                      smoothing: Int32(smoothing), min_samples: Int32(minimumSamples),
                                      merge_gap_samples: Int32(mergeGap(for: channel)))
        let capacity = max(capacity, min(16 * capacity, channel.count / 256))
        var out = [dsp_pdw](repeating: dsp_pdw(), count: capacity)
        var noise = 0.0
        let total = channel.samples.withUnsafeBufferPointer { input in
            out.withUnsafeMutableBufferPointer { o in
                dsp_extract_pulses(input.baseAddress, channel.count, &params, o.baseAddress, Int32(capacity), &noise)
            }
        }
        let written = min(Int(total), capacity)
        let pulses = out.prefix(written).map { p -> PulseDescriptor in
            PulseDescriptor(
                timeOfArrival: timeOffset + p.toa,
                pulseWidth: p.pulse_width,
                frequency: frequencyOffset + p.frequency_hz,
                amplitudeDBFS: 10 * log10(max(p.top_power, 1e-30)),
                snrDB: p.snr_db,
                riseTime: p.rise_time.isNaN ? nil : p.rise_time,
                fallTime: p.fall_time.isNaN ? nil : p.fall_time,
                chirpRate: p.chirp_hz_per_s,
                frequencyResidual: p.frequency_residual_hz,
                truncated: Int(p.flags) & (DSP_PULSE_TRUNCATED_START | DSP_PULSE_TRUNCATED_END) != 0,
                sampleRate: channel.sampleRate
            )
        }
        return Result(pulses: pulses, overflow: max(0, Int(total) - capacity), noisePower: noise)
    }
}

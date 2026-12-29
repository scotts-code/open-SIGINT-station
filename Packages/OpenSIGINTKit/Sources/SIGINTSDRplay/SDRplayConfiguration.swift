// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import CSDRplayShim
import Foundation
import SIGINTProfiles
import SIGINTSources

/// Turns the app's receiver settings into the SDRplay shim's configuration.
///
/// Kept apart from the receiver so the mapping can be tested on machines
/// without the SDRplay API.
public enum SDRplayConfiguration {
    /// Input names in the RSPduo reference profile (`ReceiverProfile.rspduo`).
    public static let tuner1Input = "Tuner 1 50 ohm"
    public static let tuner1HiZInput = "Tuner 1 Hi-Z"
    public static let tuner2Input = "Tuner 2 50 ohm"
    public static let dualTunerMode = "dual tuner"

    /// Names of the SDRplay-only controls in `ReceiverSettings.driverOptions`.
    public enum Option {
        /// RF gain reduction step (0 is the most gain). Default 0.
        public static let lnaState = "sdrplay.lnaState"
        /// IF filter width in kHz, to override the automatic choice.
        public static let bandwidthKHz = "sdrplay.bandwidthKHz"
        /// 1 turns on the bias-T on tuner 2's input. Default off.
        public static let biasT = "sdrplay.biasT"
        /// 1 turns on the FM broadcast band notch.
        public static let rfNotch = "sdrplay.rfNotch"
        /// 1 turns on the DAB band notch.
        public static let dabNotch = "sdrplay.dabNotch"
        /// 1 turns on the AM broadcast band notch on the Hi-Z input.
        public static let amNotch = "sdrplay.amNotch"
    }

    /// The IF filters the API offers, in kHz.
    public static let bandwidthsKHz = [200, 300, 600, 1_536, 5_000, 6_000, 7_000, 8_000]

    /// IF gain reduction limits in dB (SDRplay API Specification v3, gRdB).
    public static let gainReductionRange = 20 ... 59

    /// The widest IF filter that fits inside the sample rate, so the filter
    /// rather than aliasing sets the edge of the band.
    public static func automaticBandwidthKHz(sampleRate: Double) -> Int {
        bandwidthsKHz.last { Double($0) * 1_000 <= sampleRate } ?? bandwidthsKHz[0]
    }

    /// Samples per block handed to the app: about 20 ms, as for other sources.
    public static func blockSamples(sampleRate: Double) -> Int {
        min(max(Int(sampleRate / 50), 1_024), 1 << 18)
    }

    /// Builds the shim configuration. Assumes `profile.validate` has passed;
    /// checks only the rules that are particular to the SDRplay hardware.
    public static func make(_ channelSettings: [ReceiverSettings]) throws -> oss_sdrplay_config {
        guard let first = channelSettings.first else { throw ReceiverError.wrongChannelCount(expected: 1, got: 0) }
        var config = oss_sdrplay_config()
        config.sample_rate_hz = first.sampleRate
        config.block_samples = Int32(blockSamples(sampleRate: first.sampleRate))
        // The reference offset from a calibration is corrected in software
        // by the measurement engine, so the hardware runs uncorrected and the
        // recorded samples match the receiver profile.
        config.ppm = 0

        if first.modeName == dualTunerMode {
            guard channelSettings.count == 2,
                  first.inputName == tuner1Input || first.inputName == tuner1HiZInput,
                  channelSettings[1].inputName == tuner2Input
            else {
                throw ReceiverError.unsupported("In dual-tuner mode the first channel uses a tuner 1 input and the second uses tuner 2.")
            }
            guard first.sampleRate == 2e6 else {
                throw ReceiverError.unsupported("In dual-tuner mode the RSPduo delivers 2 MS/s per tuner.")
            }
            config.mode = OSS_SDRPLAY_DUAL_TUNER
            config.bandwidth_khz = 1_536
        } else {
            guard channelSettings.count == 1 else {
                throw ReceiverError.wrongChannelCount(expected: 1, got: channelSettings.count)
            }
            config.mode = first.inputName == tuner2Input ? OSS_SDRPLAY_SINGLE_TUNER_2 : OSS_SDRPLAY_SINGLE_TUNER_1
            let requested = first.driverOptions?[Option.bandwidthKHz].map { Int($0) }
            if let requested, !bandwidthsKHz.contains(requested) {
                throw ReceiverError.unsupported("The SDRplay IF filter cannot be \(requested) kHz wide.")
            }
            config.bandwidth_khz = Int32(requested ?? automaticBandwidthKHz(sampleRate: first.sampleRate))
        }

        var tuners = [oss_sdrplay_tuner_config(), oss_sdrplay_tuner_config()]
        for (channel, settings) in channelSettings.enumerated() {
            tuners[channel] = tuner(settings)
        }
        config.tuner = (tuners[0], tuners[1])
        return config
    }

    static func tuner(_ settings: ReceiverSettings) -> oss_sdrplay_tuner_config {
        let options = settings.driverOptions ?? [:]
        func flag(_ name: String) -> Int32 { (options[name] ?? 0) != 0 ? 1 : 0 }

        var tuner = oss_sdrplay_tuner_config()
        tuner.rf_hz = settings.centerFrequencyHz
        switch settings.gain {
        case .agc:
            tuner.agc_enabled = 1
            tuner.gain_reduction_db = 50
        case .fixed(let dB):
            // For SDRplay receivers the profile's gain figure is the IF gain
            // reduction (see `ReceiverProfile.rspduo`).
            let reduction = Int(dB.rounded())
            tuner.gain_reduction_db = Int32(min(max(reduction, gainReductionRange.lowerBound), gainReductionRange.upperBound))
            tuner.agc_enabled = 0
        }
        tuner.lna_state = Int32(max(0, Int(options[Option.lnaState] ?? 0)))
        let hiZ = settings.inputName == tuner1HiZInput
        tuner.hiz_port = hiZ ? 1 : 0
        tuner.bias_t = settings.inputName == tuner2Input ? flag(Option.biasT) : 0
        tuner.rf_notch = flag(Option.rfNotch)
        tuner.dab_notch = flag(Option.dabNotch)
        tuner.am_notch = hiZ ? flag(Option.amNotch) : 0
        return tuner
    }
}

// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import CHackRFShim
import Foundation
import SIGINTProfiles
import SIGINTSources

/// Turns the app's receiver settings into the HackRF shim's configuration.
///
/// Kept apart from the receiver so the mapping can be tested without a
/// HackRF or libhackrf. Receive only: nothing here can describe transmit.
public enum HackRFConfiguration {
    /// Names of the HackRF-only controls in `ReceiverSettings.driverOptions`.
    public enum Option {
        /// 1 turns on the RF amplifier (about 11 dB). Off by default: with
        /// it on, -5 dBm at the antenna port can destroy the front end.
        public static let amp = "hackrf.amp"
        /// IF ("LNA") gain in dB, 0 to 40 in 8 dB steps; overrides the split
        /// of the fixed gain.
        public static let lnaGain = "hackrf.lnaGain"
        /// Baseband ("VGA") gain in dB, 0 to 62 in 2 dB steps; overrides the
        /// split of the fixed gain.
        public static let vgaGain = "hackrf.vgaGain"
        /// 1 turns on 3.3 V antenna port power for an active antenna.
        public static let antennaPower = "hackrf.antennaPower"
        /// Baseband filter width in hertz, to override the automatic choice.
        public static let basebandFilterHz = "hackrf.basebandFilterHz"
    }

    /// The MAX2837 baseband filter widths libhackrf offers, in hertz
    /// (libhackrf hackrf.c, max2837_ft).
    public static let basebandFiltersHz: [UInt32] = [
        1_750_000, 2_500_000, 3_500_000, 5_000_000, 5_500_000, 6_000_000, 7_000_000, 8_000_000,
        9_000_000, 10_000_000, 12_000_000, 14_000_000, 15_000_000, 20_000_000, 24_000_000, 28_000_000,
    ]

    public static let lnaRange = 0 ... 40
    public static let lnaStep = 8
    public static let vgaRange = 0 ... 62
    public static let vgaStep = 2
    /// Nominal RF amplifier gain (GSG, "Setting Gain Controls for RX").
    public static let ampGainDB = 11

    /// Most power at the antenna port, in dBm: -5 with the amplifier on.
    /// With it off the hardware can take about +10 dBm, but GSG advise
    /// treating -5 dBm as the limit, since one wrong setting turns the amp
    /// on (HackRF One documentation, "Maximum input power").
    public static let maximumInputDBm = -5.0

    /// The warning to show beside the HackRF's gain controls.
    public static func inputLimitWarning(ampEnabled: Bool) -> String {
        if ampEnabled {
            return "RF amp on: more than -5 dBm at the antenna port can destroy the HackRF. Turn it off near strong transmitters."
        }
        return "Keep the antenna port below -5 dBm. More can destroy the front end if the RF amp is ever turned on; use an attenuator near strong transmitters."
    }

    /// The widest filter no more than 75% of the sample rate, as libhackrf
    /// chooses (`hackrf_compute_baseband_filter_bw(0.75 * rate)`).
    public static func automaticFilterHz(sampleRate: Double) -> UInt32 {
        validFilterHz(atMost: 0.75 * sampleRate)
    }

    /// The widest valid filter at or below `hz`, or the narrowest.
    public static func validFilterHz(atMost hz: Double) -> UInt32 {
        basebandFiltersHz.last { Double($0) <= hz } ?? basebandFiltersHz[0]
    }

    /// Samples per block handed to the app: about 20 ms, as for other sources.
    public static func blockSamples(sampleRate: Double) -> Int {
        min(max(Int(sampleRate / 50), 1_024), 1 << 18)
    }

    /// Splits a total gain in dB (amplifier excluded) between the IF and
    /// baseband stages, about evenly, IF in 8 dB steps first. 0 to 102 dB.
    public static func split(gainDB: Double) -> (lna: Int, vga: Int) {
        let total = min(max(gainDB, 0), Double(lnaRange.upperBound + vgaRange.upperBound))
        var lna = Int((total / 2 / Double(lnaStep)).rounded()) * lnaStep
        if total - Double(lna) > Double(vgaRange.upperBound) {
            // More than the baseband stage can take: raise the IF stage.
            lna = Int(((total - Double(vgaRange.upperBound)) / Double(lnaStep)).rounded(.up)) * lnaStep
        }
        lna = min(max(lna, lnaRange.lowerBound), lnaRange.upperBound)
        let vga = min(max(Int(((total - Double(lna)) / Double(vgaStep)).rounded()) * vgaStep, vgaRange.lowerBound), vgaRange.upperBound)
        return (lna, vga)
    }

    /// Gain used when the settings ask for AGC, which the HackRF doesn't
    /// have: GSG's suggested starting point, IF 16 and baseband 16.
    public static let defaultGain = (lna: 16, vga: 16)

    /// Builds the shim configuration. Assumes `profile.validate` has passed;
    /// checks only the rules particular to the HackRF.
    public static func make(_ channelSettings: [ReceiverSettings]) throws -> oss_hackrf_config {
        guard channelSettings.count == 1, let settings = channelSettings.first else {
            throw ReceiverError.wrongChannelCount(expected: 1, got: channelSettings.count)
        }
        let options = settings.driverOptions ?? [:]
        func flag(_ name: String) -> Int32 { (options[name] ?? 0) != 0 ? 1 : 0 }

        var config = oss_hackrf_config()
        config.rf_hz = settings.centerFrequencyHz
        config.sample_rate_hz = settings.sampleRate
        config.block_samples = Int32(blockSamples(sampleRate: settings.sampleRate))
        if let requested = options[Option.basebandFilterHz] {
            let valid = validFilterHz(atMost: requested)
            guard Double(valid) == requested else {
                throw ReceiverError.unsupported(String(format: "The HackRF baseband filter cannot be %.0f Hz wide.", requested))
            }
            config.baseband_filter_hz = valid
        } else {
            config.baseband_filter_hz = automaticFilterHz(sampleRate: settings.sampleRate)
        }

        var (lna, vga) = defaultGain
        if case .fixed(let dB) = settings.gain { (lna, vga) = split(gainDB: dB) }
        if let value = options[Option.lnaGain] {
            let rounded = Int(value)
            guard lnaRange.contains(rounded), rounded % lnaStep == 0 else {
                throw ReceiverError.unsupported("HackRF IF gain is 0 to 40 dB in 8 dB steps.")
            }
            lna = rounded
        }
        if let value = options[Option.vgaGain] {
            let rounded = Int(value)
            guard vgaRange.contains(rounded), rounded % vgaStep == 0 else {
                throw ReceiverError.unsupported("HackRF baseband gain is 0 to 62 dB in 2 dB steps.")
            }
            vga = rounded
        }
        config.lna_gain_db = UInt32(lna)
        config.vga_gain_db = UInt32(vga)
        config.amp_enabled = flag(Option.amp)
        config.antenna_power = flag(Option.antennaPower)
        return config
    }

    /// The gain the configuration gives, in dB, with the amplifier at its
    /// nominal 11 dB.
    public static func totalGainDB(_ config: oss_hackrf_config) -> Int {
        Int(config.lna_gain_db) + Int(config.vga_gain_db) + (config.amp_enabled != 0 ? ampGainDB : 0)
    }
}

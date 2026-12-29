// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import CDSPCore

/// How the channel under the VFO is turned into audio.
public enum DemodMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case am, usb, lsb, cw, nfm, wfm

    public var id: String { rawValue }

    public var name: String {
        switch self {
        case .am: return "AM"
        case .usb: return "USB"
        case .lsb: return "LSB"
        case .cw: return "CW"
        case .nfm: return "NFM"
        case .wfm: return "WFM"
        }
    }

    /// The filter width a mode starts with, Hz.
    /// The rate the demodulator works at for this mode (as `dsp_demod`):
    /// a channel fed to it needs at least this rate.
    public var ifRate: Double {
        switch self {
        case .usb, .lsb, .cw: return 12_000
        case .am: return 24_000
        case .nfm: return 48_000
        case .wfm: return 240_000
        }
    }

    public var defaultBandwidth: Double {
        switch self {
        case .am: return 8_000
        case .usb, .lsb: return 2_700
        case .cw: return 500
        case .nfm: return 12_500
        case .wfm: return 180_000
        }
    }

    /// Filter widths the demodulator accepts, Hz.
    public var bandwidthRange: ClosedRange<Double> {
        switch self {
        case .am: return 1_000 ... 20_000
        case .usb, .lsb: return 300 ... 5_000
        case .cw: return 50 ... 3_000
        case .nfm: return 2_500 ... 40_000
        case .wfm: return 30_000 ... 220_000
        }
    }

    /// Where the filter sits relative to the VFO, Hz: (low, high).
    /// SSB passes the audio band on one side; the others are centered.
    public func passband(bandwidth: Double) -> (low: Double, high: Double) {
        let width = min(max(bandwidth, bandwidthRange.lowerBound), bandwidthRange.upperBound)
        switch self {
        case .usb: return (AudioDemodulator.ssbLowCut, AudioDemodulator.ssbLowCut + width)
        case .lsb: return (-AudioDemodulator.ssbLowCut - width, -AudioDemodulator.ssbLowCut)
        default: return (-width / 2, width / 2)
        }
    }

    var cValue: dsp_demod_mode {
        switch self {
        case .am: return DSP_DEMOD_AM
        case .usb: return DSP_DEMOD_USB
        case .lsb: return DSP_DEMOD_LSB
        case .cw: return DSP_DEMOD_CW
        case .nfm: return DSP_DEMOD_NFM
        case .wfm: return DSP_DEMOD_WFM
        }
    }
}

/// Audio automatic gain control.
public enum AudioAGC: String, CaseIterable, Identifiable, Codable, Sendable {
    case off, fast, slow

    public var id: String { rawValue }

    public var name: String {
        switch self {
        case .off: return "Off"
        case .fast: return "Fast"
        case .slow: return "Slow"
        }
    }

    var cValue: dsp_demod_agc {
        switch self {
        case .off: return DSP_DEMOD_AGC_OFF
        case .fast: return DSP_DEMOD_AGC_FAST
        case .slow: return DSP_DEMOD_AGC_SLOW
        }
    }
}

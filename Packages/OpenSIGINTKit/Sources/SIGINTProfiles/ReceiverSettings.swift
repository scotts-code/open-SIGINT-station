// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// How a receiver is set up for a capture: what, with its profile, fixes
/// the limits of every measurement.
public struct ReceiverSettings: Codable, Sendable, Equatable {
    public var sampleRate: Double
    public var centerFrequencyHz: Double
    /// Name of the receiver input in use (see `ReceiverProfile.inputs`).
    public var inputName: String?
    /// Name of the operating mode (default: the profile's first mode).
    public var modeName: String?
    public var gain: GainSetting
    /// FFT length used for spectral measurements.
    public var fftSize: Int
    /// Receiver-specific controls that have no common meaning, such as the
    /// SDRplay LNA state or a bias-T switch, by name. Recorded with the
    /// capture so its conditions are known. nil when there are none.
    public var driverOptions: [String: Double]?

    public init(sampleRate: Double, centerFrequencyHz: Double, inputName: String? = nil, modeName: String? = nil,
                gain: GainSetting = .fixed(dB: 0), fftSize: Int = 4_096, driverOptions: [String: Double]? = nil) {
        self.sampleRate = sampleRate
        self.centerFrequencyHz = centerFrequencyHz
        self.inputName = inputName
        self.modeName = modeName
        self.gain = gain
        self.fftSize = fftSize
        self.driverOptions = driverOptions
    }
}

/// Gain mode. Measurement mode needs fixed gain (requirement A-05), because
/// AGC changes amplitudes between pulses and scans.
public enum GainSetting: Codable, Sendable, Equatable {
    case agc
    case fixed(dB: Double)

    public var isFixed: Bool {
        if case .fixed = self { return true }
        return false
    }

    private enum CodingKeys: String, CodingKey { case mode, dB }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .mode) {
        case "agc": self = .agc
        case "fixed": self = .fixed(dB: try c.decode(Double.self, forKey: .dB))
        case let other: throw DecodingError.dataCorruptedError(forKey: .mode, in: c, debugDescription: "Unknown gain mode \(other)")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .agc: try c.encode("agc", forKey: .mode)
        case .fixed(let dB):
            try c.encode("fixed", forKey: .mode)
            try c.encode(dB, forKey: .dB)
        }
    }
}

/// A problem with settings against a profile.
public enum SettingsIssue: Equatable, Sendable, CustomStringConvertible {
    case unknownMode(String)
    case unknownInput(String)
    case sampleRateNotSupported(rate: Double, mode: String)
    case frequencyOutsideInput(frequencyHz: Double, input: String, range: FrequencyRange)
    case frequencyOutsideReceiver(frequencyHz: Double)
    case agcInMeasurementMode
    case invalidFFTSize(Int)
    /// The source gives power sweeps only (a spectrum analyzer), so I/Q
    /// settings and I/Q measurements do not apply.
    case noIQStream

    /// Errors stop a capture; warnings (AGC on) are shown and allowed.
    public var isError: Bool {
        if case .agcInMeasurementMode = self { return false }
        return true
    }

    public var description: String {
        switch self {
        case .unknownMode(let name): return "The receiver has no mode called \(name)."
        case .unknownInput(let name): return "The receiver has no input called \(name)."
        case .sampleRateNotSupported(let rate, let mode): return String(format: "%.0f S/s is not a sample rate of %@ mode.", rate, mode)
        case .frequencyOutsideInput(let f, let input, let range):
            return String(format: "%.0f Hz is outside the %@ input's range of %.0f to %.0f Hz.", f, input, range.lowerHz, range.upperHz)
        case .frequencyOutsideReceiver(let f): return String(format: "%.0f Hz is outside the receiver's tuning range.", f)
        case .agcInMeasurementMode: return "AGC is on: amplitudes and scan measurements are unreliable. Fix the gain for measurement (A-05)."
        case .invalidFFTSize(let size): return "FFT size \(size) must be a power of two of at least 16."
        case .noIQStream: return "This source gives power sweeps only, not I/Q samples. Use its sweep settings instead."
        }
    }
}

extension ReceiverProfile {
    /// Checks settings against this profile.
    public func issues(with settings: ReceiverSettings) -> [SettingsIssue] {
        var issues: [SettingsIssue] = []
        guard providesIQ else { return [.noIQStream] }
        if let modeName = settings.modeName, mode(named: modeName) == nil {
            issues.append(.unknownMode(modeName))
        } else if let mode = mode(named: settings.modeName), !mode.sampleRates.supports(settings.sampleRate) {
            issues.append(.sampleRateNotSupported(rate: settings.sampleRate, mode: mode.name))
        }
        if !covers(settings.centerFrequencyHz) {
            issues.append(.frequencyOutsideReceiver(frequencyHz: settings.centerFrequencyHz))
        }
        if let inputName = settings.inputName {
            if let input = input(named: inputName) {
                if !input.range.contains(settings.centerFrequencyHz) {
                    issues.append(.frequencyOutsideInput(frequencyHz: settings.centerFrequencyHz, input: inputName, range: input.range))
                }
            } else {
                issues.append(.unknownInput(inputName))
            }
        }
        if !settings.gain.isFixed { issues.append(.agcInMeasurementMode) }
        let size = settings.fftSize
        if size < 16 || size & (size - 1) != 0 { issues.append(.invalidFFTSize(size)) }
        return issues
    }
}

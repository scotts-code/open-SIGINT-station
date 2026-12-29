// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// The external radio-noise environments of ITU-R P.372 ("Radio noise"),
/// used to sanity-check a level calibration on a real antenna.
///
/// P.372-16, Table 1: the median man-made (and galactic) noise figure is
/// Fam = c - d log10(f), f in MHz, valid from 0.3 to 250 MHz, in dB above
/// k T0 b. Available noise power is Pn = Fa + 10 log10(b) - 204 dBW, so the
/// density at the antenna terminals is Fa - 174 dBm/Hz (for a lossless
/// short vertical monopole over perfect ground, the reference antenna).
/// https://www.itu.int/rec/R-REC-P.372
public enum NoiseEnvironment: String, Codable, Sendable, CaseIterable {
    case city, residential, rural, quietRural, galactic

    public var label: String {
        switch self {
        case .city: return "City"
        case .residential: return "Residential"
        case .rural: return "Rural"
        case .quietRural: return "Quiet rural"
        case .galactic: return "Galactic"
        }
    }

    /// (c, d) from P.372-16 Table 1.
    var coefficients: (c: Double, d: Double) {
        switch self {
        case .city: return (76.8, 27.7)
        case .residential: return (72.5, 27.7)
        case .rural: return (67.2, 27.7)
        case .quietRural: return (53.6, 28.6)
        case .galactic: return (52.0, 23.0)
        }
    }

    public static let validRange = FrequencyRange(lowerHz: 0.3e6, upperHz: 250e6)

    /// Median external noise figure Fam at a frequency, in dB.
    public func noiseFigureDB(atHz frequency: Double) -> Double {
        let k = coefficients
        return k.c - k.d * Foundation.log10(frequency / 1e6)
    }

    /// Median noise density at the antenna terminals, in dBm/Hz.
    public func densityDBmPerHz(atHz frequency: Double) -> Double {
        noiseFigureDB(atHz: frequency) + LevelCalibration.thermalNoiseDBmPerHz
    }
}

/// The result of comparing a calibrated noise floor on an antenna with the
/// P.372 environments.
public struct RadioNoiseCheck: Codable, Sendable, Equatable {
    public enum Verdict: String, Codable, Sendable {
        /// Within the span of environments: the calibration is plausible.
        case plausible
        /// Below quiet rural by more than the margin, and the receiver's own
        /// noise is not the reason: suspect the calibration, a lossy chain
        /// that isn't in the chain profile, or an inefficient antenna.
        case tooLow
        /// The receiver's own noise is above the quietest environment, so
        /// the floor shows the receiver, not the band. Not a calibration fault.
        case receiverLimited
        /// Above city noise by more than the margin: local interference or a
        /// calibration error.
        case tooHigh
        /// Outside P.372's 0.3 to 250 MHz.
        case outOfRange
    }

    public var frequencyHz: Double
    /// Measured floor at the antenna terminals, dBm/Hz.
    public var measuredDBmPerHz: Double
    /// The receiver's own noise referred to the antenna terminals, dBm/Hz,
    /// if the noise figure is known.
    public var receiverNoiseDBmPerHz: Double?
    public var verdict: Verdict
    /// The environment whose median is closest to the reading.
    public var nearest: NoiseEnvironment?
    public var explanation: String

    /// How far outside the environments a reading may be and still pass.
    /// P.372 gives medians; the upper and lower deciles are several dB
    /// away, and a short antenna loses a few dB more, so 6 dB below quiet
    /// rural and 10 dB above city are planning margins.
    public static let lowMarginDB = 6.0
    public static let highMarginDB = 10.0

    /// Checks a floor.
    ///
    /// - Parameters:
    ///   - measuredDBmPerHz: calibrated floor referred to the antenna terminals.
    ///   - systemNoiseFigureDB: noise figure of chain plus receiver at the
    ///     antenna terminals, if known.
    public static func check(frequencyHz: Double, measuredDBmPerHz: Double,
                             systemNoiseFigureDB: Double?) -> RadioNoiseCheck {
        let receiver = systemNoiseFigureDB.map { $0 + LevelCalibration.thermalNoiseDBmPerHz }
        guard NoiseEnvironment.validRange.contains(frequencyHz) else {
            return RadioNoiseCheck(frequencyHz: frequencyHz, measuredDBmPerHz: measuredDBmPerHz, receiverNoiseDBmPerHz: receiver,
                                   verdict: .outOfRange, nearest: nil,
                                   explanation: "ITU-R P.372's noise curves cover 0.3 to 250 MHz only.")
        }
        let man: [NoiseEnvironment] = [.city, .residential, .rural, .quietRural]
        let candidates = frequencyHz >= 30e6 ? man + [.galactic] : man
        let nearest = candidates.min {
            abs($0.densityDBmPerHz(atHz: frequencyHz) - measuredDBmPerHz) < abs($1.densityDBmPerHz(atHz: frequencyHz) - measuredDBmPerHz)
        }
        let lowest = candidates.map { $0.densityDBmPerHz(atHz: frequencyHz) }.min() ?? 0
        let highest = NoiseEnvironment.city.densityDBmPerHz(atHz: frequencyHz)
        let verdict: Verdict
        let explanation: String
        if let receiver, receiver > lowest, measuredDBmPerHz <= receiver + 3 {
            verdict = .receiverLimited
            explanation = String(format: "The floor is set by the receiver (%.1f dBm/Hz at the antenna), above the quietest band noise (%.1f dBm/Hz).",
                                 receiver, lowest)
        } else if measuredDBmPerHz < lowest - lowMarginDB {
            verdict = .tooLow
            explanation = String(format: "%.1f dBm/Hz is %.1f dB below the quietest P.372 environment. Check the calibration, the chain losses and the antenna.",
                                 measuredDBmPerHz, lowest - measuredDBmPerHz)
        } else if measuredDBmPerHz > highest + highMarginDB {
            verdict = .tooHigh
            explanation = String(format: "%.1f dBm/Hz is %.1f dB above P.372 city noise: local interference or a calibration error.",
                                 measuredDBmPerHz, measuredDBmPerHz - highest)
        } else {
            verdict = .plausible
            explanation = "Within the range of P.372 environments, nearest \(nearest?.label.lowercased() ?? "unknown")."
        }
        return RadioNoiseCheck(frequencyHz: frequencyHz, measuredDBmPerHz: measuredDBmPerHz, receiverNoiseDBmPerHz: receiver,
                               verdict: verdict, nearest: nearest, explanation: explanation)
    }
}

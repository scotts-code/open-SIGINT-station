// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTProfiles

/// A band's calibrated noise floor set against the ITU-R P.372 man-made and
/// galactic noise environments (`NoiseEnvironment`, 0.3 to 250 MHz). P.372's
/// densities are at the terminals of a short lossless monopole, so a real
/// antenna, especially a short one, reads lower.
public struct ScanNoiseComparison: Codable, Sendable, Equatable {
    public enum Verdict: String, Codable, Sendable {
        /// Between quiet rural and city noise (with margins).
        case withinEnvironments
        /// Quieter than quiet rural by more than the margin: an inefficient
        /// or short antenna, chain losses, or a calibration error.
        case belowEnvironments
        /// The receiver's own noise is above the quietest environment and
        /// the floor is near it: the floor shows the receiver, not the band.
        case receiverLimited
        /// Louder than city noise by more than the margin: local
        /// interference (or a calibration error).
        case aboveEnvironments
        /// Outside P.372's 0.3 to 250 MHz.
        case outOfRange
    }

    public var frequencyHz: Double
    public var measuredDBmPerHz: Double
    public var receiverNoiseDBmPerHz: Double?
    public var nearest: NoiseEnvironment?
    /// Measured minus the nearest environment's median, dB.
    public var differenceDB: Double?
    public var verdict: Verdict

    /// The calibration check's planning margins (RadioNoiseCheck).
    public static var lowMarginDB: Double { RadioNoiseCheck.lowMarginDB }
    public static var highMarginDB: Double { RadioNoiseCheck.highMarginDB }

    public init(frequencyHz: Double, measuredDBmPerHz: Double, receiverNoiseFigureDB: Double?) {
        self.frequencyHz = frequencyHz
        self.measuredDBmPerHz = measuredDBmPerHz
        let receiver = receiverNoiseFigureDB.map { $0 + LevelCalibration.thermalNoiseDBmPerHz }
        receiverNoiseDBmPerHz = receiver
        guard NoiseEnvironment.validRange.contains(frequencyHz) else {
            nearest = nil
            differenceDB = nil
            verdict = .outOfRange
            return
        }
        let man: [NoiseEnvironment] = [.city, .residential, .rural, .quietRural]
        let candidates = frequencyHz >= 30e6 ? man + [.galactic] : man
        let near = candidates.min {
            abs($0.densityDBmPerHz(atHz: frequencyHz) - measuredDBmPerHz) < abs($1.densityDBmPerHz(atHz: frequencyHz) - measuredDBmPerHz)
        }
        nearest = near
        differenceDB = near.map { measuredDBmPerHz - $0.densityDBmPerHz(atHz: frequencyHz) }
        let lowest = candidates.map { $0.densityDBmPerHz(atHz: frequencyHz) }.min() ?? 0
        let highest = NoiseEnvironment.city.densityDBmPerHz(atHz: frequencyHz)
        if let receiver, receiver > lowest, measuredDBmPerHz <= receiver + 3 {
            verdict = .receiverLimited
        } else if measuredDBmPerHz < lowest - Self.lowMarginDB {
            verdict = .belowEnvironments
        } else if measuredDBmPerHz > highest + Self.highMarginDB {
            verdict = .aboveEnvironments
        } else {
            verdict = .withinEnvironments
        }
    }

    public var summary: String {
        switch verdict {
        case .outOfRange: return "P.372 covers 0.3 to 250 MHz only"
        case .receiverLimited: return "Receiver noise limited"
        case .belowEnvironments: return "Below quiet rural (check antenna, losses, calibration)"
        case .aboveEnvironments: return "Above city noise (local interference?)"
        case .withinEnvironments:
            guard let nearest, let d = differenceDB else { return "Within P.372 range" }
            return String(format: "Near %@ (%+.1f dB)", nearest.label.lowercased(), d)
        }
    }
}

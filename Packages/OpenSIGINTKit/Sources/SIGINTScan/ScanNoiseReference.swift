// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// The external radio-noise environments of ITU-R P.372 ("Radio noise"),
/// for comparing a scanned band's noise floor with what the band should
/// sound like.
///
/// P.372-16, Table 1: the median man-made (and galactic) noise figure is
/// Fam = c - d log10(f), f in MHz, valid from 0.3 to 250 MHz, in dB above
/// k T0 b, so the noise density at the antenna terminals is
/// Fam - 174 dBm/Hz (for a lossless short vertical monopole over perfect
/// ground, the reference antenna; real antennas deliver less).
/// https://www.itu.int/rec/R-REC-P.372
///
/// The signal-chain work adds the same table to SIGINTProfiles for
/// checking level calibrations; this copy can go once that lands.
public enum ScanNoiseEnvironment: String, Codable, Sendable, CaseIterable {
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

    var coefficients: (c: Double, d: Double) {
        switch self {
        case .city: return (76.8, 27.7)
        case .residential: return (72.5, 27.7)
        case .rural: return (67.2, 27.7)
        case .quietRural: return (53.6, 28.6)
        case .galactic: return (52.0, 23.0)
        }
    }

    /// 10 log10(k T0 / 1 mW) with T0 = 290 K.
    public static let thermalNoiseDBmPerHz = -173.98
    public static let validRange: ClosedRange<Double> = 0.3e6 ... 250e6

    /// Median external noise figure Fam, dB.
    public func noiseFigureDB(atHz frequency: Double) -> Double {
        coefficients.c - coefficients.d * log10(frequency / 1e6)
    }

    /// Median noise density at the antenna terminals, dBm/Hz.
    public func densityDBmPerHz(atHz frequency: Double) -> Double {
        noiseFigureDB(atHz: frequency) + Self.thermalNoiseDBmPerHz
    }
}

/// A band's calibrated noise floor set against the P.372 environments.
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
    public var nearest: ScanNoiseEnvironment?
    /// Measured minus the nearest environment's median, dB.
    public var differenceDB: Double?
    public var verdict: Verdict

    public static let lowMarginDB = 6.0
    public static let highMarginDB = 10.0

    public init(frequencyHz: Double, measuredDBmPerHz: Double, receiverNoiseFigureDB: Double?) {
        self.frequencyHz = frequencyHz
        self.measuredDBmPerHz = measuredDBmPerHz
        let receiver = receiverNoiseFigureDB.map { $0 + ScanNoiseEnvironment.thermalNoiseDBmPerHz }
        receiverNoiseDBmPerHz = receiver
        guard ScanNoiseEnvironment.validRange.contains(frequencyHz) else {
            nearest = nil
            differenceDB = nil
            verdict = .outOfRange
            return
        }
        let man: [ScanNoiseEnvironment] = [.city, .residential, .rural, .quietRural]
        let candidates = frequencyHz >= 30e6 ? man + [.galactic] : man
        let near = candidates.min {
            abs($0.densityDBmPerHz(atHz: frequencyHz) - measuredDBmPerHz) < abs($1.densityDBmPerHz(atHz: frequencyHz) - measuredDBmPerHz)
        }
        nearest = near
        differenceDB = near.map { measuredDBmPerHz - $0.densityDBmPerHz(atHz: frequencyHz) }
        let lowest = candidates.map { $0.densityDBmPerHz(atHz: frequencyHz) }.min() ?? 0
        let highest = ScanNoiseEnvironment.city.densityDBmPerHz(atHz: frequencyHz)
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

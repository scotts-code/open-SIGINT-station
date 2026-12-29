// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// Reads an antenna factor table and converts between power and field
/// strength.
///
/// The antenna factor AF (dB/m) is the ratio of the incident field to the
/// voltage the antenna delivers into its load (50 ohms): E = V + AF in
/// dBµV/m and dBµV. Makers of measurement antennas publish it; for a
/// home-made antenna it needs a reference antenna and a test range, so it
/// cannot come from a NanoVNA sweep. Related to gain by
/// AF = 20 log10(f in MHz) - G (dBi) - 29.79 for 50 ohms (a matched antenna).
public enum AntennaFactorImport {
    public enum ImportError: LocalizedError, Equatable {
        case malformed(String)
        case empty

        public var errorDescription: String? {
            switch self {
            case .malformed(let why): return "The antenna factor table could not be read: \(why)."
            case .empty: return "The file holds no antenna factor points."
            }
        }
    }

    /// Parses a CSV of frequency and antenna factor in dB/m. A header row is
    /// skipped and sets the frequency unit ("MHz", "kHz", "GHz"; hertz if
    /// none); commas, semicolons or tabs separate the columns; lines starting
    /// with `#` or `!` are comments. Extra columns (gain, uncertainty) are
    /// ignored.
    public static func csv(_ text: String, frequencyScale: Double? = nil) throws -> [FrequencyPoint] {
        var scale = frequencyScale ?? 1
        var points: [FrequencyPoint] = []
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix("!") { continue }
            let cells = line.split(whereSeparator: { $0 == "," || $0 == ";" || $0 == "\t" })
                .map { $0.trimmingCharacters(in: .whitespaces) }
            guard cells.count >= 2 else { throw ImportError.malformed("each row needs a frequency and an antenna factor") }
            guard let f = Double(cells[0]), let af = Double(cells[1]) else {
                if points.isEmpty {
                    let header = cells[0].lowercased()
                    if frequencyScale == nil {
                        if header.contains("ghz") { scale = 1e9 } else if header.contains("mhz") { scale = 1e6 } else if header.contains("khz") { scale = 1e3 }
                    }
                    continue
                }
                throw ImportError.malformed("\"\(line)\" is not a row of numbers")
            }
            points.append(FrequencyPoint(frequencyHz: f * scale, value: af))
        }
        guard !points.isEmpty else { throw ImportError.empty }
        return points.sorted { $0.frequencyHz < $1.frequencyHz }
    }

    /// dBµV across `ohms` for a power in dBm: V^2 / R = P, so
    /// V (dBµV) = P (dBm) + 10 log10(R) + 90. For 50 ohms that is P + 106.99.
    public static func dBuV(fromDBm power: Double, ohms: Double = 50) -> Double {
        power + 10 * Foundation.log10(ohms) + 90
    }

    /// Antenna factor of a matched antenna from its gain, dB/m:
    /// AF = 20 log10(f / 1 MHz) - G - 29.79 (50 ohms).
    public static func fromGain(dBi gain: Double, atHz frequency: Double) -> Double {
        20 * Foundation.log10(frequency / 1e6) - gain - 29.79
    }
}

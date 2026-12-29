// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

// MARK: Readings

/// The planetary K index: how disturbed Earth's magnetic field is, 0 (quiet)
/// to 9 (extreme storm), in thirds (4.67 is "5-").
public struct KpReading: Codable, Sendable, Equatable {
    /// Start of the interval the value covers (3 hours for the official
    /// index, 1 minute for the estimate).
    public var time: Date
    public var kp: Double
    /// True for NOAA's 1-minute estimate, false for the official 3-hour index.
    public var estimated: Bool

    public init(time: Date, kp: Double, estimated: Bool) {
        self.time = time
        self.kp = kp
        self.estimated = estimated
    }

    /// The whole K number the value rounds to on the NOAA scale (4.67, "5-",
    /// counts as 5).
    public var level: Int { Int((kp + 0.34).rounded(.down)) }

    /// The NOAA geomagnetic storm level, G1 to G5, or nil below storm level.
    /// G4 includes "9-"; G5 needs a full 9.
    public var stormLevel: Int? {
        if kp >= 9 { return 5 }
        let level = min(level, 8)
        return level >= 5 ? level - 4 : nil
    }
}

/// The 10.7 cm solar radio flux (F10.7), measured daily in Penticton: a
/// proxy for the extreme ultraviolet that ionizes the F layer. Solar flux
/// units, 1 sfu = 10^-22 W/m^2/Hz.
public struct SolarFluxReading: Codable, Sendable, Equatable {
    public var time: Date
    public var flux: Double

    public init(time: Date, flux: Double) {
        self.time = time
        self.flux = flux
    }
}

/// Solar X-ray flux from the primary GOES satellite, one-minute values.
public struct XRayReading: Codable, Sendable, Equatable {
    public var time: Date
    /// 0.1-0.8 nm, W/m^2: the band flare classes are defined on.
    public var long: Double?
    /// 0.05-0.4 nm, W/m^2.
    public var short: Double?

    public init(time: Date, long: Double?, short: Double?) {
        self.time = time
        self.long = long
        self.short = short
    }

    /// Flare class of the long-band flux, such as "C2.4".
    public var flareClass: String? { long.map(XRayClass.name(flux:)) }
}

/// A solar flare from the GOES flare list.
public struct FlareEvent: Codable, Sendable, Equatable {
    public var begin: Date
    public var peak: Date?
    public var end: Date?
    /// Peak class, such as "M1.2".
    public var peakClass: String

    public init(begin: Date, peak: Date?, end: Date?, peakClass: String) {
        self.begin = begin
        self.peak = peak
        self.end = end
        self.peakClass = peakClass
    }

    /// Peak flux in the long band, W/m^2.
    public var peakFlux: Double? { XRayClass.flux(name: peakClass) }

    /// NOAA radio blackout level, R1 to R5, or nil below M1.
    public var blackoutLevel: Int? { peakFlux.flatMap(XRayClass.blackoutLevel(flux:)) }
}

/// An ionosonde in the station list. Only the code and name are kept: the
/// app never needs, stores or sends a position.
public struct IonosondeStation: Codable, Sendable, Equatable, Hashable, Identifiable {
    /// URSI code, such as "AU930".
    public var code: String
    public var name: String
    public var id: String { code }

    public init(code: String, name: String) {
        self.code = code
        self.name = name
    }
}

/// One scaled ionogram: the ionosphere straight above an ionosonde.
public struct IonosondeReading: Codable, Sendable, Equatable {
    public var time: Date
    public var station: String
    /// F2 critical frequency, MHz: the highest frequency reflected straight
    /// back down (near-vertical paths, NVIS).
    public var foF2: Double?
    /// MUF(3000)F2, MHz: the highest frequency a 3000 km one-hop F2 path
    /// centered on the station supports.
    public var mufD: Double?
    /// E layer critical frequency, MHz.
    public var foE: Double?
    /// Sporadic E critical frequency, MHz, when present.
    public var foEs: Double?
    /// Height of the F2 peak, km.
    public var hmF2: Double?
    /// Autoscaling confidence, 0-100, when the feed gives it.
    public var confidence: Double?

    public init(time: Date, station: String, foF2: Double? = nil, mufD: Double? = nil, foE: Double? = nil,
                foEs: Double? = nil, hmF2: Double? = nil, confidence: Double? = nil) {
        self.time = time
        self.station = station
        self.foF2 = foF2
        self.mufD = mufD
        self.foE = foE
        self.foEs = foEs
        self.hmF2 = hmF2
        self.confidence = confidence
    }
}

// MARK: X-ray classes

/// Converts between X-ray flux and flare class letters.
public enum XRayClass {
    static let letters: [(Character, Double)] = [("A", 1e-8), ("B", 1e-7), ("C", 1e-6), ("M", 1e-5), ("X", 1e-4)]

    /// "C2.4" for 2.4e-6 W/m^2. X keeps counting past 9.9 (X12).
    public static func name(flux: Double) -> String {
        var chosen = letters[0]
        for entry in letters where flux >= entry.1 { chosen = entry }
        let value = max(flux / chosen.1, 0)
        return "\(chosen.0)\(String(format: "%.1f", value))"
    }

    /// 2.4e-6 for "C2.4"; nil for anything else.
    public static func flux(name: String) -> Double? {
        let trimmed = name.trimmingCharacters(in: .whitespaces).uppercased()
        guard let first = trimmed.first, let scale = letters.first(where: { $0.0 == first })?.1 else { return nil }
        let rest = trimmed.dropFirst()
        if rest.isEmpty { return scale }
        guard let value = Double(rest) else { return nil }
        return value * scale
    }

    /// NOAA radio blackout scale from the long-band peak flux: R1 at M1,
    /// R2 at M5, R3 at X1, R4 at X10, R5 at X20.
    public static func blackoutLevel(flux: Double) -> Int? {
        switch flux {
        case 2e-3...: return 5
        case 1e-3...: return 4
        case 1e-4...: return 3
        case 5e-5...: return 2
        case 1e-5...: return 1
        default: return nil
        }
    }
}

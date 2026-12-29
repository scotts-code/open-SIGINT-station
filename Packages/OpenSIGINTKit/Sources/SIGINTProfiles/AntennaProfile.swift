// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// A saved antenna setup (requirements AN-01 and AN-02), such as "Home
/// random wire" or "Field telescopic". The antenna changes between home and
/// field, so it is a profile the user switches rather than an assumption.
///
/// The optional `site` holds a location. It is private: it stays in the
/// user's git-ignored profile files and is left out of recordings and logs
/// unless the user explicitly includes it (see `ProfileMetadata`).
public struct AntennaProfile: Codable, Sendable, Equatable, Identifiable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    /// Stable identifier, used as the file name.
    public var id: String
    public var name: String
    public var type: AntennaType
    /// Where the antenna is usable (AN-06 warns outside it).
    public var usableRange: FrequencyRange
    public var polarization: Polarization
    public var directionality: Directionality
    /// Wire or element length, in meters.
    public var lengthMeters: Double?
    /// Other dimensions in words, for example "2 x 5 m dipole, 1 m loop".
    public var dimensions: String?
    public var heightAboveGroundMeters: Double?
    public var feedline: Feedline?
    /// LNAs, filters, attenuators and splitters between antenna and receiver,
    /// in order from the antenna.
    public var chain: [ChainElement]
    /// Antenna gain in dBi against frequency, if known.
    public var gainDBi: [FrequencyPoint]
    /// Antenna factor in dB/m against frequency, from a calibration; with it
    /// field strength can be reported (AN-04).
    public var antennaFactorDBPerMeter: [FrequencyPoint]
    /// Where the antenna factor came from (file name only), and how
    /// uncertain it is, as a standard uncertainty in dB.
    public var antennaFactorSource: String?
    public var antennaFactorUncertaintyDB: Double?
    /// The antenna's match (S11), from a one-port `.s1p` sweep at its feed
    /// point or at the radio end of its feedline; gives the mismatch loss.
    public var match: PortMatch?
    /// Private location; see the type's notes.
    public var site: AntennaSite?
    public var notes: String?

    public init(
        id: String, name: String, type: AntennaType, usableRange: FrequencyRange,
        polarization: Polarization = .unknown, directionality: Directionality = .omnidirectional,
        lengthMeters: Double? = nil, dimensions: String? = nil, heightAboveGroundMeters: Double? = nil,
        feedline: Feedline? = nil, chain: [ChainElement] = [], gainDBi: [FrequencyPoint] = [],
        antennaFactorDBPerMeter: [FrequencyPoint] = [], site: AntennaSite? = nil, notes: String? = nil
    ) {
        schemaVersion = Self.currentSchemaVersion
        self.id = id
        self.name = name
        self.type = type
        self.usableRange = usableRange
        self.polarization = polarization
        self.directionality = directionality
        self.lengthMeters = lengthMeters
        self.dimensions = dimensions
        self.heightAboveGroundMeters = heightAboveGroundMeters
        self.feedline = feedline
        self.chain = chain
        self.gainDBi = gainDBi
        self.antennaFactorDBPerMeter = antennaFactorDBPerMeter
        self.site = site
        self.notes = notes
    }

    /// True if amplitudes can be absolute with this antenna (AN-04).
    public var isCalibrated: Bool { !antennaFactorDBPerMeter.isEmpty }

    /// Antenna factor at a frequency in dB/m, interpolated; nil outside the
    /// table (an antenna factor is never extrapolated).
    public func antennaFactor(atHz frequency: Double) -> Double? {
        let table = antennaFactorDBPerMeter.sorted { $0.frequencyHz < $1.frequencyHz }
        guard let first = table.first, let last = table.last,
              frequency >= first.frequencyHz, frequency <= last.frequencyHz else { return nil }
        return table.interpolated(atHz: frequency)
    }

    /// Field strength in dBµV/m for a power at the antenna terminals in
    /// dBm, into the reference impedance (50 ohms by default):
    ///
    ///     V (dBµV) = P (dBm) + 10 log10(R) + 90  (P + 107.0 for 50 ohms)
    ///     E (dBµV/m) = V (dBµV) + AF (dB/m)
    ///
    /// nil without an antenna factor at that frequency.
    public func fieldStrengthDBuVPerMeter(fromDBm power: Double, atHz frequency: Double, ohms: Double = 50) -> Double? {
        guard let af = antennaFactor(atHz: frequency) else { return nil }
        return AntennaFactorImport.dBuV(fromDBm: power, ohms: ohms) + af
    }

    /// Net gain of the chain and feedline at a frequency, in dB (negative
    /// for a loss). Filter passbands are not applied here; check
    /// `passes(_:)` for whether the frequency gets through at all.
    public func chainGainDB(atHz frequency: Double) -> Double {
        var total = 0.0
        for element in chain { total += element.gainDB }
        if let feedline { total -= feedline.lossDB(atHz: frequency) }
        return total
    }

    /// False if any filter in the chain excludes the frequency.
    public func passes(_ frequencyHz: Double) -> Bool {
        chain.allSatisfy { $0.passband?.contains(frequencyHz) ?? true }
    }

    /// A warning if a band lies partly or wholly outside the antenna's
    /// usable range or a filter's passband (AN-06); nil if it is fine.
    public func warning(for band: FrequencyRange) -> AntennaWarning? {
        if !usableRange.overlaps(band) { return .outsideUsableRange(band: band, usable: usableRange) }
        if !usableRange.contains(band) { return .partlyOutsideUsableRange(band: band, usable: usableRange) }
        for element in chain {
            if let passband = element.passband, !passband.contains(band) {
                return .blockedByFilter(element: element.name, passband: passband)
            }
        }
        return nil
    }
}

public enum AntennaType: String, Codable, Sendable, CaseIterable {
    case randomWire, longWire, endFed, dipole, invertedV, vertical, whip, telescopic
    case loop, magneticLoop, activeLoop, activeWhip, yagi, logPeriodic, discone, collinear, patch, helical, other
}

public enum Polarization: String, Codable, Sendable, CaseIterable {
    case vertical, horizontal, slant, rightHandCircular, leftHandCircular, mixed, unknown
}

/// Whether the antenna points somewhere.
public enum Directionality: Codable, Sendable, Equatable {
    case omnidirectional
    /// Bearing in degrees true, and -3 dB beamwidth in degrees, if known.
    case directional(bearingDegrees: Double?, beamwidthDegrees: Double?)

    private enum CodingKeys: String, CodingKey { case kind, bearingDegrees, beamwidthDegrees }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .kind) {
        case "omnidirectional": self = .omnidirectional
        case "directional":
            self = .directional(
                bearingDegrees: try c.decodeIfPresent(Double.self, forKey: .bearingDegrees),
                beamwidthDegrees: try c.decodeIfPresent(Double.self, forKey: .beamwidthDegrees)
            )
        case let other: throw DecodingError.dataCorruptedError(forKey: .kind, in: c, debugDescription: "Unknown directionality \(other)")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .omnidirectional: try c.encode("omnidirectional", forKey: .kind)
        case .directional(let bearing, let beamwidth):
            try c.encode("directional", forKey: .kind)
            try c.encodeIfPresent(bearing, forKey: .bearingDegrees)
            try c.encodeIfPresent(beamwidth, forKey: .beamwidthDegrees)
        }
    }
}

/// Coaxial or other feedline.
public struct Feedline: Codable, Sendable, Equatable {
    /// For example "RG-58" or "LMR-400".
    public var type: String
    public var lengthMeters: Double
    /// Loss per 100 m against frequency, in dB, from the cable datasheet.
    public var lossDBPer100m: [FrequencyPoint]

    public init(type: String, lengthMeters: Double, lossDBPer100m: [FrequencyPoint] = []) {
        self.type = type
        self.lengthMeters = lengthMeters
        self.lossDBPer100m = lossDBPer100m
    }

    /// Loss of this length at a frequency, in dB (0 if no table).
    public func lossDB(atHz frequency: Double) -> Double {
        (lossDBPer100m.interpolated(atHz: frequency) ?? 0) * lengthMeters / 100
    }
}

/// One element between antenna and receiver.
public struct ChainElement: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case lna, filter, attenuator, splitter, biasTee, balun, other
    }

    public var kind: Kind
    public var name: String
    /// Gain in dB; negative for loss (a 2-way splitter is about -3.5 dB).
    public var gainDB: Double
    public var noiseFigureDB: Double?
    /// For filters: the passband.
    public var passband: FrequencyRange?

    public init(kind: Kind, name: String, gainDB: Double = 0, noiseFigureDB: Double? = nil, passband: FrequencyRange? = nil) {
        self.kind = kind
        self.name = name
        self.gainDB = gainDB
        self.noiseFigureDB = noiseFigureDB
        self.passband = passband
    }
}

/// Private location of an antenna. Never committed, never written to
/// recordings unless the user includes it.
public struct AntennaSite: Codable, Sendable, Equatable {
    public var latitude: Double?
    public var longitude: Double?
    public var note: String?

    public init(latitude: Double? = nil, longitude: Double? = nil, note: String? = nil) {
        self.latitude = latitude
        self.longitude = longitude
        self.note = note
    }
}

/// Why an analysis band does not suit the active antenna (AN-06).
public enum AntennaWarning: Equatable, Sendable, CustomStringConvertible {
    case outsideUsableRange(band: FrequencyRange, usable: FrequencyRange)
    case partlyOutsideUsableRange(band: FrequencyRange, usable: FrequencyRange)
    case blockedByFilter(element: String, passband: FrequencyRange)

    public var description: String {
        func mhz(_ r: FrequencyRange) -> String { String(format: "%.3f to %.3f MHz", r.lowerHz / 1e6, r.upperHz / 1e6) }
        switch self {
        case .outsideUsableRange(let band, let usable):
            return "The band \(mhz(band)) is outside this antenna's usable range of \(mhz(usable))."
        case .partlyOutsideUsableRange(let band, let usable):
            return "Part of the band \(mhz(band)) is outside this antenna's usable range of \(mhz(usable))."
        case .blockedByFilter(let element, let passband):
            return "The filter \(element) passes only \(mhz(passband)), so part of the band is blocked."
        }
    }
}

/// Which antenna profile is on each receiver input (AN-03). Switching in the
/// field is one call to `assign`.
public struct AntennaAssignments: Codable, Sendable, Equatable {
    /// Antenna id by "receiver id/input name".
    public private(set) var byInput: [String: String]

    public init() { byInput = [:] }

    private static func key(receiverID: String, inputName: String) -> String {
        receiverID + "/" + inputName
    }

    public mutating func assign(antennaID: String?, receiverID: String, inputName: String) {
        byInput[Self.key(receiverID: receiverID, inputName: inputName)] = antennaID
    }

    public func antennaID(receiverID: String, inputName: String) -> String? {
        byInput[Self.key(receiverID: receiverID, inputName: inputName)]
    }

    /// Drops assignments to an antenna that no longer exists.
    public mutating func removeAntenna(id: String) {
        byInput = byInput.filter { $0.value != id }
    }
}

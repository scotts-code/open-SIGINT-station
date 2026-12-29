// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// A navigation satellite by constellation letter and number, as RINEX
/// names it: G01 is GPS, R GLONASS, E Galileo, C BeiDou, J QZSS, S SBAS.
public struct GNSSSatellite: Hashable, Sendable, Comparable, CustomStringConvertible {
    public var system: Character
    public var number: Int

    public init(system: Character, number: Int) {
        self.system = system
        self.number = number
    }

    public var description: String { String(system) + (number < 10 ? "0" : "") + String(number) }

    /// Constellations in RINEX's usual order, GPS first.
    private static let order: [Character] = ["G", "E", "R", "C", "J", "I", "S"]

    public static func < (a: GNSSSatellite, b: GNSSSatellite) -> Bool {
        let x = order.firstIndex(of: a.system) ?? order.count, y = order.firstIndex(of: b.system) ?? order.count
        return x == y ? a.number < b.number : x < y
    }

    public static func systemName(_ system: Character) -> String {
        switch system {
        case "G": return "GPS"
        case "R": return "GLONASS"
        case "E": return "Galileo"
        case "C": return "BeiDou"
        case "J": return "QZSS"
        case "I": return "NavIC"
        case "S": return "SBAS"
        default: return "system \(system)"
        }
    }
}

/// The two carriers compared for one satellite.
public struct FrequencyPair: Hashable, Sendable {
    /// Short names, such as L1 and L2 or E1 and E5a.
    public var firstName: String
    public var secondName: String
    public var firstHz: Double
    public var secondHz: Double

    public init(firstName: String, secondName: String, firstHz: Double, secondHz: Double) {
        self.firstName = firstName
        self.secondName = secondName
        self.firstHz = firstHz
        self.secondHz = secondHz
    }

    public var name: String { firstName + "/" + secondName }
}

/// One satellite's measurements on two carriers. All arrays are as long as
/// `times`; NaN marks a missing value.
public struct SatelliteTrack: Sendable, Equatable {
    public var satellite: GNSSSatellite
    public var pair: FrequencyPair
    /// Seconds since 1970 on the file's own time scale (see
    /// `GNSSObservations.timeSystem`), in order.
    public var times: [Double]
    /// Carrier phase in cycles.
    public var phase1: [Double]
    public var phase2: [Double]
    /// Pseudorange in meters.
    public var code1: [Double]
    public var code2: [Double]
    /// Signal strength on the first carrier (C/N0) in dB-Hz.
    public var signal: [Double]
    /// The receiver said it may have lost count of cycles since the epoch before.
    public var lostLock: [Bool]
}

/// What a GNSS observation file holds for electron content work. The
/// station's position, name and equipment are in the file too; they are left
/// out on purpose, so nothing made from this can give the location away.
public struct GNSSObservations: Sendable, Equatable {
    /// Satellites with carrier phase on two frequencies.
    public var tracks: [SatelliteTrack] = []
    /// Seconds between epochs, nil with fewer than two epochs.
    public var interval: Double?
    /// GPS, GLO (UTC), GAL, BDT and so on, as the file says.
    public var timeSystem = "GPS"
    public var formatVersion = 0.0
    /// What was left out and why, in plain words.
    public var notes: [String] = []

    public init() {}

    public var timeRange: ClosedRange<Double>? {
        let starts = tracks.compactMap(\.times.first), ends = tracks.compactMap(\.times.last)
        guard let first = starts.min(), let last = ends.max() else { return nil }
        return first ... last
    }
}

/// Why a file could not be opened.
public enum GNSSFileError: Error, Equatable, LocalizedError {
    case notObservations
    case navigationFile
    case oldCompression
    case damaged(line: Int)
    case damagedArchive
    case tooLarge
    case unsupported(String)
    case noDualFrequency

    public var errorDescription: String? {
        switch self {
        case .notObservations: return "This is not a RINEX observation file."
        case .navigationFile: return "This RINEX file holds satellite orbits or weather, not observations. Look for the station's observation file (often ending in o, d, rnx or crx)."
        case .oldCompression: return "This file uses the old .Z compression. Unpack it first with \"uncompress\" in Terminal, then open the result."
        case .damaged(let line): return "The file is damaged or cut short near line \(line)."
        case .damagedArchive: return "The compressed file is damaged or cut short. Try downloading it again."
        case .tooLarge: return "The file is larger than the app can open (1 GB unpacked)."
        case .unsupported(let what): return "This file can't be read: \(what)."
        case .noDualFrequency: return "The file has no satellite with carrier phase on two frequencies, so it can't show electron content. Single-frequency receivers, and many low-cost boards, don't record it."
        }
    }
}

/// Carrier frequencies and preferred pairs per constellation.
enum GNSSBands {
    struct Band { var name: String; var hz: Double }

    /// - Parameters:
    ///   - band: RINEX band digit.
    ///   - channel: GLONASS frequency channel (-7 to 6).
    /// Frequencies: RINEX 4.00, tables 4 to 10.
    static func band(_ band: Character, system: Character, version: Double, channel: Int?) -> Band? {
        switch (system, band) {
        case ("G", "1"), ("J", "1"), ("S", "1"): return Band(name: "L1", hz: 1_575.42e6)
        case ("G", "2"), ("J", "2"): return Band(name: "L2", hz: 1_227.60e6)
        case ("G", "5"), ("J", "5"), ("S", "5"): return Band(name: "L5", hz: 1_176.45e6)
        case ("E", "1"): return Band(name: "E1", hz: 1_575.42e6)
        case ("E", "5"): return Band(name: "E5a", hz: 1_176.45e6)
        case ("E", "7"): return Band(name: "E5b", hz: 1_207.140e6)
        case ("E", "8"): return Band(name: "E5", hz: 1_191.795e6)
        case ("E", "6"): return Band(name: "E6", hz: 1_278.75e6)
        case ("R", "1"): return channel.map { Band(name: "G1", hz: 1_602e6 + Double($0) * 562_500) }
        case ("R", "2"): return channel.map { Band(name: "G2", hz: 1_246e6 + Double($0) * 437_500) }
        case ("C", "2"): return Band(name: "B1I", hz: 1_561.098e6)
        // RINEX 3.02 called B1I band 1; from 3.03 band 1 is B1C.
        case ("C", "1"): return version < 3.025 ? Band(name: "B1I", hz: 1_561.098e6) : Band(name: "B1C", hz: 1_575.42e6)
        case ("C", "5"): return Band(name: "B2a", hz: 1_176.45e6)
        case ("C", "7"): return Band(name: "B2I", hz: 1_207.140e6)
        case ("C", "6"): return Band(name: "B3I", hz: 1_268.52e6)
        default: return nil
        }
    }

    /// Pairs to try, best first.
    static func pairs(_ system: Character) -> [(Character, Character)] {
        switch system {
        case "G", "J": return [("1", "2"), ("1", "5")]
        case "E": return [("1", "5"), ("1", "7"), ("1", "8"), ("1", "6")]
        case "R": return [("1", "2")]
        case "C": return [("2", "6"), ("2", "7"), ("1", "6"), ("1", "7"), ("2", "5"), ("1", "5")]
        case "S": return [("1", "5")]
        default: return []
        }
    }
}

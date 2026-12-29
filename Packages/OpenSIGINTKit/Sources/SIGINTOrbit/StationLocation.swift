// open-SIGINT-station: the station's position, kept on this Mac only.
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
//
// Doppler and pass prediction need to know where the station is. The project
// keeps locations out of every shared file, so:
// - The location is typed in by the user; nothing reads it from Location
//   Services.
// - It lives in its own file, station-location.json, in Application Support.
//   The file is git-ignored and the privacy check refuses it by name.
// - It is never written into recordings, analyses, reports, logs or exports,
//   and its description hides the numbers so it can't end up in a log by
//   accident.
// See Docs/satellite-doppler-assessment.md, "Privacy: the station location".

import Foundation

public struct StationLocation: Sendable, Equatable, Codable {
    /// Geodetic latitude, degrees north (WGS-84).
    public var latitudeDegrees: Double
    /// Longitude, degrees east (WGS-84); west is negative.
    public var longitudeDegrees: Double
    /// Height above the WGS-84 ellipsoid in metres. Height above sea level
    /// is close enough: the difference (tens of metres) changes Doppler by
    /// well under 1 Hz.
    public var heightMeters: Double

    public init(latitudeDegrees: Double, longitudeDegrees: Double, heightMeters: Double = 0) {
        self.latitudeDegrees = latitudeDegrees
        self.longitudeDegrees = longitudeDegrees
        self.heightMeters = heightMeters
    }

    public static let wgs84EquatorialRadiusKm = 6378.137
    public static let wgs84Flattening = 1.0 / 298.257223563
    public static let wgs84EccentricitySquared = wgs84Flattening * (2 - wgs84Flattening)

    public var isValid: Bool {
        latitudeDegrees.isFinite && longitudeDegrees.isFinite && heightMeters.isFinite
            && abs(latitudeDegrees) <= 90 && abs(longitudeDegrees) <= 360
            && heightMeters > -500 && heightMeters < 10_000
    }

    /// Earth-fixed position in km.
    public var earthFixedPosition: Vector3 {
        let lat = latitudeDegrees * .pi / 180
        let lon = longitudeDegrees * .pi / 180
        let a = StationLocation.wgs84EquatorialRadiusKm
        let e2 = StationLocation.wgs84EccentricitySquared
        let sinLat = sin(lat)
        let n = a / (1 - e2 * sinLat * sinLat).squareRoot()
        let h = heightMeters / 1000
        return Vector3((n + h) * cos(lat) * cos(lon),
                       (n + h) * cos(lat) * sin(lon),
                       (n * (1 - e2) + h) * sinLat)
    }

    /// The same location rounded to a number of decimal places of a degree,
    /// for users who prefer to keep a coarser position: 2 places is about
    /// 1.1 km, 3 places about 110 m.
    public func rounded(decimals: Int) -> StationLocation {
        let scale = pow(10.0, Double(decimals))
        return StationLocation(latitudeDegrees: (latitudeDegrees * scale).rounded() / scale,
                               longitudeDegrees: (longitudeDegrees * scale).rounded() / scale,
                               heightMeters: heightMeters.rounded())
    }

    /// The largest Doppler error that a position error of `kilometres`
    /// causes, for a downlink at `frequencyHz` on an overhead pass at
    /// `closestRangeKm` by a satellite moving at `speedKmPerSecond`:
    /// f / c times v d / r. The planning figure shown beside the fields.
    public static func dopplerErrorHz(positionErrorKm kilometres: Double, frequencyHz: Double,
                                      closestRangeKm: Double = 420, speedKmPerSecond: Double = 7.66) -> Double {
        frequencyHz / speedOfLightKmPerSecond * speedKmPerSecond * kilometres / closestRangeKm
    }
}

extension StationLocation: CustomStringConvertible, CustomDebugStringConvertible {
    /// Hides the numbers, so a location printed or logged by mistake gives
    /// nothing away. Read the properties when they are really needed.
    public var description: String { "StationLocation(hidden)" }
    public var debugDescription: String { description }
}

/// Reads and writes `station-location.json`.
public struct StationLocationStore: Sendable {
    public static let fileName = "station-location.json"
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    /// `~/Library/Application Support/open-SIGINT-station/Station` (or the
    /// platform's equivalent), outside the repository.
    public static var defaultDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("open-SIGINT-station", isDirectory: true)
            .appendingPathComponent("Station", isDirectory: true)
    }

    public var fileURL: URL { directory.appendingPathComponent(StationLocationStore.fileName) }

    /// The saved location, or nil when none is saved (or the file can't be
    /// read).
    public func load() -> StationLocation? {
        guard let data = try? Data(contentsOf: fileURL),
              let location = try? JSONDecoder().decode(StationLocation.self, from: data),
              location.isValid else { return nil }
        return location
    }

    public func save(_ location: StationLocation) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(location).write(to: fileURL, options: [.atomic])
        #if os(macOS) || os(Linux)
        // Readable by this user only.
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
        #endif
    }

    public func delete() throws {
        if FileManager.default.fileExists(atPath: fileURL.path) {
            try FileManager.default.removeItem(at: fileURL)
        }
    }
}

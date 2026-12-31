// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// Latitude and longitude, degrees, north and east positive.
public struct AircraftPosition: Equatable, Sendable {
    public var latitude: Double
    public var longitude: Double

    public init(latitude: Double, longitude: Double) {
        self.latitude = latitude
        self.longitude = longitude
    }

    /// Great-circle distance, nautical miles.
    public func distance(to other: AircraftPosition) -> Double {
        let a = latitude * .pi / 180, b = other.latitude * .pi / 180
        let dLat = b - a, dLon = (other.longitude - longitude) * .pi / 180
        let h = pow(sin(dLat / 2), 2) + cos(a) * cos(b) * pow(sin(dLon / 2), 2)
        return 2 * 3_440.065 * asin(min(1, h.squareRoot()))
    }
}

/// Compact position reporting: how ADS-B squeezes a position into 34 bits.
/// Written from the description in "The 1090 Megahertz Riddle", chapter 5.
enum CompactPositionReporting {
    /// Zones of longitude at a latitude, for even frames; odd ones have one less.
    static func zones(_ latitude: Double) -> Int {
        let a = abs(latitude)
        if a < 1e-9 { return 59 }
        if a > 87 { return 1 }
        if a == 87 { return 2 }
        let x = 1 - (1 - cos(.pi / 30)) / pow(cos(a * .pi / 180), 2)
        return Int(2 * .pi / acos(x))
    }

    private static func mod(_ x: Double, _ y: Double) -> Double { x - y * (x / y).rounded(.down) }

    /// From an even and an odd frame of an aircraft in the air. nil when they
    /// straddle a zone boundary.
    static func global(even: CompactPosition, odd: CompactPosition, newestIsOdd: Bool) -> AircraftPosition? {
        let scale = 131_072.0
        let latE = Double(even.latitude) / scale, latO = Double(odd.latitude) / scale
        let lonE = Double(even.longitude) / scale, lonO = Double(odd.longitude) / scale
        let j = (59 * latE - 60 * latO + 0.5).rounded(.down)
        var north = 360.0 / 60 * (mod(j, 60) + latE), south = 360.0 / 59 * (mod(j, 59) + latO)
        if north >= 270 { north -= 360 }
        if south >= 270 { south -= 360 }
        guard abs(north) <= 90, abs(south) <= 90, zones(north) == zones(south) else { return nil }
        let latitude = newestIsOdd ? south : north
        let count = zones(latitude)
        let n = Double(max(count - (newestIsOdd ? 1 : 0), 1))
        let m = (lonE * Double(count - 1) - lonO * Double(count) + 0.5).rounded(.down)
        var longitude = 360 / n * (mod(m, n) + (newestIsOdd ? lonO : lonE))
        if longitude >= 180 { longitude -= 360 }
        return AircraftPosition(latitude: latitude, longitude: longitude)
    }

    /// From one frame and a position known to be within half a zone: 180
    /// nautical miles in the air, 45 on the ground.
    static func nearby(_ p: CompactPosition, near reference: AircraftPosition) -> AircraftPosition? {
        let scale = 131_072.0, span = p.onGround ? 90.0 : 360.0
        let lat = Double(p.latitude) / scale, lon = Double(p.longitude) / scale
        let dLat = span / (p.odd ? 59 : 60)
        let j = (reference.latitude / dLat).rounded(.down) + (0.5 + mod(reference.latitude, dLat) / dLat - lat).rounded(.down)
        let latitude = dLat * (j + lat)
        guard abs(latitude) <= 90 else { return nil }
        let dLon = span / Double(max(zones(latitude) - (p.odd ? 1 : 0), 1))
        let m = (reference.longitude / dLon).rounded(.down) + (0.5 + mod(reference.longitude, dLon) / dLon - lon).rounded(.down)
        var longitude = dLon * (m + lon)
        if longitude >= 180 { longitude -= 360 }
        if longitude < -180 { longitude += 360 }
        return AircraftPosition(latitude: latitude, longitude: longitude)
    }

    /// The other way, for test signals.
    static func encode(_ position: AircraftPosition, odd: Bool, onGround: Bool = false) -> CompactPosition {
        let scale = 131_072.0, span = onGround ? 90.0 : 360.0
        let dLat = span / (odd ? 59 : 60)
        let y = (scale * mod(position.latitude, dLat) / dLat + 0.5).rounded(.down)
        let sent = dLat * (y / scale + (position.latitude / dLat).rounded(.down))
        let dLon = span / Double(max(zones(sent) - (odd ? 1 : 0), 1))
        let x = (scale * mod(position.longitude, dLon) / dLon + 0.5).rounded(.down)
        return CompactPosition(odd: odd, latitude: Int(y) & 0x1FFFF, longitude: Int(x) & 0x1FFFF, onGround: onGround)
    }
}

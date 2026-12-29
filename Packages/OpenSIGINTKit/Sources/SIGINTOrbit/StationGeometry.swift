// open-SIGINT-station: where a satellite is as seen from the station.
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
//
// TEME (SGP4's frame) to Earth-fixed by Greenwich mean sidereal time, the
// station on the WGS-84 ellipsoid, then azimuth, elevation, range and range
// rate. Polar motion (a few metres) and UT1 minus UTC (under 0.9 s) are left
// out; both are far below the elements' own error. References: Vallado,
// Fundamentals of Astrodynamics and Applications, sections 3.4 and 3.7, and
// the teme2ecef routine that comes with the SGP4 reference code.

import Foundation

/// Earth's rotation rate in rad/s (IERS, nominal length of day).
public let earthRotationRate = 7.292115e-5

/// The speed of light in km/s.
public let speedOfLightKmPerSecond = 299_792.458

/// Position and velocity in an Earth-fixed frame, km and km/s.
public struct EarthFixedState: Sendable, Equatable {
    public var position: Vector3
    public var velocity: Vector3
}

public enum Frames {
    /// TEME to Earth-fixed (pseudo Earth-fixed: no polar motion) at a time.
    public static func earthFixed(_ teme: TEMEState, at julian: JulianDate) -> EarthFixedState {
        let g = SiderealTime.gmst(julian)
        let c = cos(g), s = sin(g)
        let r = Vector3(c * teme.position.x + s * teme.position.y,
                        -s * teme.position.x + c * teme.position.y,
                        teme.position.z)
        let vRot = Vector3(c * teme.velocity.x + s * teme.velocity.y,
                           -s * teme.velocity.x + c * teme.velocity.y,
                           teme.velocity.z)
        // Remove the frame's rotation: v_fixed = R v - omega x r.
        let omegaCrossR = Vector3(-earthRotationRate * r.y, earthRotationRate * r.x, 0)
        return EarthFixedState(position: r, velocity: vRot - omegaCrossR)
    }

    /// Earth-fixed position to geodetic latitude, longitude (degrees) and
    /// height above the WGS-84 ellipsoid (km). Used for the sub-satellite
    /// point.
    public static func geodetic(_ r: Vector3) -> (latitude: Double, longitude: Double, heightKm: Double) {
        let a = StationLocation.wgs84EquatorialRadiusKm
        let e2 = StationLocation.wgs84EccentricitySquared
        let p = (r.x * r.x + r.y * r.y).squareRoot()
        let lon = atan2(r.y, r.x)
        var lat = atan2(r.z, p * (1 - e2))
        var h = 0.0
        for _ in 0..<6 {
            let sinLat = sin(lat)
            let n = a / (1 - e2 * sinLat * sinLat).squareRoot()
            h = p / cos(lat) - n
            lat = atan2(r.z, p * (1 - e2 * n / (n + h)))
        }
        return (lat * 180 / .pi, lon * 180 / .pi, h)
    }
}

/// How a satellite looks from the station at one moment.
public struct LookAngles: Sendable, Equatable {
    public var date: Date
    /// Degrees clockwise from true north.
    public var azimuthDegrees: Double
    /// Degrees above the horizon, geometric (no refraction).
    public var elevationDegrees: Double
    public var rangeKm: Double
    /// km/s, positive when the satellite is moving away.
    public var rangeRateKmPerSecond: Double
    /// The sub-satellite point and height.
    public var subSatelliteLatitude: Double
    public var subSatelliteLongitude: Double
    public var heightKm: Double

    /// Elevation as it appears, with standard atmospheric refraction added
    /// (Bennett's formula); for display only.
    public var apparentElevationDegrees: Double {
        let e = elevationDegrees
        guard e > -1 else { return e }
        let refractionArcmin = 1.0 / tan((e + 7.31 / (e + 4.4)) * .pi / 180)
        return e + refractionArcmin / 60.0
    }

    /// The received frequency of a downlink sent at `frequencyHz`, to first
    /// order: f (1 - v_r / c). The second-order terms (relativistic and
    /// transverse Doppler, gravitational shift) are each below one part in a
    /// billion, under 0.5 Hz at 437 MHz.
    public func receivedFrequency(sent frequencyHz: Double) -> Double {
        frequencyHz * (1 - rangeRateKmPerSecond / speedOfLightKmPerSecond)
    }

    /// The Doppler shift of a downlink, in Hz.
    public func dopplerShift(sent frequencyHz: Double) -> Double {
        -frequencyHz * rangeRateKmPerSecond / speedOfLightKmPerSecond
    }
}

/// A satellite ready to be looked at from a station: its elements, the
/// propagator and the station.
public struct SatelliteTracker: Sendable {
    public let elements: OrbitalElements
    public let station: StationLocation
    private var sgp4: SGP4
    private let stationECEF: Vector3

    public init(elements: OrbitalElements, station: StationLocation) throws {
        self.elements = elements
        self.station = station
        self.sgp4 = try SGP4(elements: elements)
        self.stationECEF = station.earthFixedPosition
    }

    /// Look angles at a date. Throws when SGP4 cannot propagate there (the
    /// satellite has decayed, or the elements break down far from their
    /// epoch).
    public mutating func look(at date: Date) throws -> LookAngles {
        try look(julian: JulianDate(date))
    }

    public mutating func look(julian: JulianDate) throws -> LookAngles {
        let teme = try sgp4.propagate(julian: julian)
        let fixed = Frames.earthFixed(teme, at: julian)
        let rho = fixed.position - stationECEF
        let range = rho.length
        let lat = station.latitudeDegrees * .pi / 180
        let lon = station.longitudeDegrees * .pi / 180
        let sinLat = sin(lat), cosLat = cos(lat), sinLon = sin(lon), cosLon = cos(lon)
        let east = -sinLon * rho.x + cosLon * rho.y
        let north = -sinLat * cosLon * rho.x - sinLat * sinLon * rho.y + cosLat * rho.z
        let up = cosLat * cosLon * rho.x + cosLat * sinLon * rho.y + sinLat * rho.z
        var azimuth = atan2(east, north) * 180 / .pi
        if azimuth < 0 { azimuth += 360 }
        let elevation = asin(max(-1, min(1, up / range))) * 180 / .pi
        // The station is fixed in this frame, so the satellite's Earth-fixed
        // velocity is the relative velocity.
        let rangeRate = rho.dot(fixed.velocity) / range
        let sub = Frames.geodetic(fixed.position)
        return LookAngles(date: julian.date, azimuthDegrees: azimuth, elevationDegrees: elevation,
                          rangeKm: range, rangeRateKmPerSecond: rangeRate,
                          subSatelliteLatitude: sub.latitude, subSatelliteLongitude: sub.longitude,
                          heightKm: sub.heightKm)
    }
}

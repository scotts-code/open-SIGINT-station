// open-SIGINT-station: Julian dates and sidereal time for orbit work.
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
//
// jday, days2mdhms and gstime follow the SGP4 reference code (Vallado et al.,
// AIAA 2006-6753) so epochs and Greenwich sidereal time match it exactly.

import Foundation

/// A Julian date kept as a whole part and a fraction, so a time inside a day
/// keeps its full precision (a single Double near 2.46 million days only
/// resolves about 40 microseconds).
public struct JulianDate: Sendable, Equatable, Comparable, Codable {
    public var whole: Double
    public var fraction: Double

    public init(whole: Double, fraction: Double) {
        self.whole = whole
        self.fraction = fraction
    }

    /// The Julian date of 1970-01-01 00:00 UTC.
    public static let unixEpoch = 2440587.5

    public init(_ date: Date) {
        let days = date.timeIntervalSince1970 / 86400.0
        let wholeDays = floor(days)
        self.init(whole: JulianDate.unixEpoch + wholeDays, fraction: days - wholeDays)
    }

    /// From a calendar date and time (UTC), as the reference code's jday.
    public init(year: Int, month: Int, day: Int, hour: Int, minute: Int, second: Double) {
        let y = Double(year), m = Double(month)
        var jd = 367.0 * y - floor(7.0 * (y + floor((m + 9.0) / 12.0)) * 0.25) + floor(275.0 * m / 9.0)
            + Double(day) + 1721013.5
        var frac = (second + Double(minute) * 60.0 + Double(hour) * 3600.0) / 86400.0
        if abs(frac) > 1.0 {
            let dtt = floor(frac)
            jd += dtt
            frac -= dtt
        }
        self.init(whole: jd, fraction: frac)
    }

    /// From a two-line element epoch: a year and a fractional day of the year
    /// (day 1.0 is 1 January 00:00), as the reference code's days2mdhms then
    /// jday.
    public init(year: Int, dayOfYear days: Double) {
        var lmonth = [0, 31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        let dayofyr = Int(floor(days))
        if year % 4 == 0 { lmonth[2] = 29 }
        var i = 1
        var inttemp = 0
        while dayofyr > inttemp + lmonth[i] && i < 12 {
            inttemp += lmonth[i]
            i += 1
        }
        let mon = i
        let day = dayofyr - inttemp
        var temp = (days - Double(dayofyr)) * 24.0
        let hr = Int(floor(temp))
        temp = (temp - Double(hr)) * 60.0
        let minute = Int(floor(temp))
        let sec = (temp - Double(minute)) * 60.0
        self.init(year: year, month: mon, day: day, hour: hr, minute: minute, second: sec)
    }

    public var value: Double { whole + fraction }

    public var date: Date {
        Date(timeIntervalSince1970: ((whole - JulianDate.unixEpoch) + fraction) * 86400.0)
    }

    /// This date moved by a number of seconds.
    public func adding(seconds: Double) -> JulianDate {
        var f = fraction + seconds / 86400.0
        let d = floor(f)
        f -= d
        return JulianDate(whole: whole + d, fraction: f)
    }

    /// Seconds from `other` to this date.
    public func seconds(since other: JulianDate) -> Double {
        ((whole - other.whole) + (fraction - other.fraction)) * 86400.0
    }

    public static func < (lhs: JulianDate, rhs: JulianDate) -> Bool {
        lhs.seconds(since: rhs) < 0
    }
}

public enum SiderealTime {
    /// Greenwich mean sidereal time in radians (IAU-82), from a UT1 Julian
    /// date, as the reference code's gstime. UTC is used for UT1: the two
    /// differ by under 0.9 s, about 0.4 km of Earth rotation at the equator,
    /// well under the elements' own error.
    public static func gmst(julianUT1 jdut1: Double) -> Double {
        let twopi = 2.0 * Double.pi
        let deg2rad = Double.pi / 180.0
        let tut1 = (jdut1 - 2451545.0) / 36525.0
        var temp = -6.2e-6 * tut1 * tut1 * tut1 + 0.093104 * tut1 * tut1
            + (876600.0 * 3600.0 + 8640184.812866) * tut1 + 67310.54841
        temp = fmod(temp * deg2rad / 240.0, twopi)
        if temp < 0.0 { temp += twopi }
        return temp
    }

    public static func gmst(_ julian: JulianDate) -> Double {
        gmst(julianUT1: julian.value)
    }
}

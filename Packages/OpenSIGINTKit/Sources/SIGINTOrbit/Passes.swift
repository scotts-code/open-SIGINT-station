// open-SIGINT-station: satellite passes over the station, and the Doppler
// shift through each one.
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// One pass of a satellite above a minimum elevation.
public struct SatellitePass: Sendable, Equatable {
    public var catalogNumber: Int
    public var name: String?
    /// Acquisition of signal: rises above the minimum elevation.
    public var aos: Date
    /// Time of closest approach (and, to within a second or so, maximum
    /// elevation).
    public var tca: Date
    /// Loss of signal: sets below the minimum elevation.
    public var los: Date
    public var maxElevationDegrees: Double
    public var aosAzimuthDegrees: Double
    public var tcaAzimuthDegrees: Double
    public var losAzimuthDegrees: Double
    /// True when the satellite was already up at the start of the search, so
    /// `aos` is the search start rather than a real rise.
    public var startedBeforeWindow: Bool
    /// True when it was still up at the end, so `los` is the search end.
    public var endsAfterWindow: Bool

    public var duration: TimeInterval { los.timeIntervalSince(aos) }
}

/// One row of a Doppler table.
public struct DopplerSample: Sendable, Equatable {
    public var date: Date
    public var look: LookAngles
    /// Received minus sent frequency, Hz.
    public var shiftHz: Double
    /// How fast the shift changes, Hz/s.
    public var rateHzPerSecond: Double
}

public struct PassPredictor: Sendable {
    public var minimumElevationDegrees: Double
    private var tracker: SatelliteTracker

    public init(tracker: SatelliteTracker, minimumElevationDegrees: Double = 0) {
        self.tracker = tracker
        self.minimumElevationDegrees = minimumElevationDegrees
    }

    public init(elements: OrbitalElements, station: StationLocation, minimumElevationDegrees: Double = 0) throws {
        self.init(tracker: try SatelliteTracker(elements: elements, station: station),
                  minimumElevationDegrees: minimumElevationDegrees)
    }

    /// The coarse search step: small enough not to step over a short low
    /// pass of a low orbit (about 1/200 of an orbit, 10 to 60 s), and 5
    /// minutes for deep-space orbits.
    var searchStep: TimeInterval {
        let period = tracker.elements.periodMinutes * 60
        if period >= 225 * 60 { return 300 }
        return min(60, max(10, period / 200))
    }

    private mutating func elevation(_ date: Date) -> Double? {
        (try? tracker.look(at: date))?.elevationDegrees
    }

    /// Every pass that is above the minimum elevation at some time between
    /// `start` and `end`, in time order. A satellite that can't be propagated
    /// in part of the window simply has no passes there.
    public mutating func passes(from start: Date, to end: Date) -> [SatellitePass] {
        guard end > start else { return [] }
        let step = searchStep
        let minEl = minimumElevationDegrees
        var result: [SatellitePass] = []
        var t = start
        var previous = elevation(t)
        var rise: Date? = (previous ?? -90) >= minEl ? start : nil
        while t < end {
            let next = min(t.addingTimeInterval(step), end)
            let el = elevation(next)
            let wasUp = (previous ?? -90) >= minEl
            let isUp = (el ?? -90) >= minEl
            if !wasUp && isUp {
                rise = crossing(from: t, to: next, rising: true)
            } else if wasUp && !isUp, let r = rise {
                let set = crossing(from: t, to: next, rising: false)
                if let pass = makePass(rise: r, set: set, startedBefore: r == start, endsAfter: false) { result.append(pass) }
                rise = nil
            }
            previous = el
            t = next
        }
        if let r = rise, let pass = makePass(rise: r, set: end, startedBefore: r == start, endsAfter: true) {
            result.append(pass)
        }
        return result
    }

    /// The next pass that starts after `date`, searching up to `days` ahead.
    public mutating func nextPass(after date: Date, searchingDays days: Double = 2) -> SatellitePass? {
        passes(from: date, to: date.addingTimeInterval(days * 86400)).first { !$0.startedBeforeWindow }
    }

    /// Bisects the elevation crossing to 0.1 s.
    private mutating func crossing(from a: Date, to b: Date, rising: Bool) -> Date {
        var lo = a, hi = b
        while hi.timeIntervalSince(lo) > 0.1 {
            let mid = lo.addingTimeInterval(hi.timeIntervalSince(lo) / 2)
            let up = (elevation(mid) ?? -90) >= minimumElevationDegrees
            if up == rising { hi = mid } else { lo = mid }
        }
        return rising ? hi : lo
    }

    private mutating func makePass(rise: Date, set: Date, startedBefore: Bool, endsAfter: Bool) -> SatellitePass? {
        guard set >= rise,
              let aosLook = try? tracker.look(at: rise),
              let losLook = try? tracker.look(at: set) else { return nil }
        // Golden-section search for the highest point (a pass has one peak).
        let g = (5.0.squareRoot() - 1) / 2
        var a = rise, b = set
        var c = b.addingTimeInterval(-g * b.timeIntervalSince(a))
        var d = a.addingTimeInterval(g * b.timeIntervalSince(a))
        var fc = elevation(c) ?? -90, fd = elevation(d) ?? -90
        while b.timeIntervalSince(a) > 0.5 {
            if fc > fd {
                b = d; d = c; fd = fc
                c = b.addingTimeInterval(-g * b.timeIntervalSince(a)); fc = elevation(c) ?? -90
            } else {
                a = c; c = d; fc = fd
                d = a.addingTimeInterval(g * b.timeIntervalSince(a)); fd = elevation(d) ?? -90
            }
        }
        let peak = a.addingTimeInterval(b.timeIntervalSince(a) / 2)
        guard let peakLook = try? tracker.look(at: peak) else { return nil }
        // Keep the ends if the peak lies there (a pass cut by the window).
        var best = peakLook
        if aosLook.elevationDegrees > best.elevationDegrees { best = aosLook }
        if losLook.elevationDegrees > best.elevationDegrees { best = losLook }
        return SatellitePass(catalogNumber: tracker.elements.catalogNumber, name: tracker.elements.name,
                             aos: rise, tca: best.date, los: set,
                             maxElevationDegrees: best.elevationDegrees,
                             aosAzimuthDegrees: aosLook.azimuthDegrees, tcaAzimuthDegrees: best.azimuthDegrees,
                             losAzimuthDegrees: losLook.azimuthDegrees,
                             startedBeforeWindow: startedBefore, endsAfterWindow: endsAfter)
    }
}

/// The Doppler shift of one downlink at any time, for one satellite and
/// station. Used for tables now, and to steer a channel later (step 4).
public struct DopplerTrack: Sendable {
    public let frequencyHz: Double
    private var tracker: SatelliteTracker

    public init(tracker: SatelliteTracker, frequencyHz: Double) {
        self.tracker = tracker
        self.frequencyHz = frequencyHz
    }

    public init(elements: OrbitalElements, station: StationLocation, frequencyHz: Double) throws {
        self.init(tracker: try SatelliteTracker(elements: elements, station: station), frequencyHz: frequencyHz)
    }

    /// Shift in Hz at a date.
    public mutating func shift(at date: Date) throws -> Double {
        try tracker.look(at: date).dopplerShift(sent: frequencyHz)
    }

    /// Shift and its rate at a date. The rate is a centred difference over
    /// one second, accurate to well under 1 Hz/s for any orbit.
    public mutating func sample(at date: Date) throws -> DopplerSample {
        let look = try tracker.look(at: date)
        let before = try tracker.look(at: date.addingTimeInterval(-0.5)).dopplerShift(sent: frequencyHz)
        let after = try tracker.look(at: date.addingTimeInterval(0.5)).dopplerShift(sent: frequencyHz)
        return DopplerSample(date: date, look: look, shiftHz: look.dopplerShift(sent: frequencyHz),
                             rateHzPerSecond: after - before)
    }

    /// A table from `start` to `end` every `step` seconds, ending exactly at
    /// `end`.
    public mutating func table(from start: Date, to end: Date, step: TimeInterval) -> [DopplerSample] {
        guard step > 0, end >= start else { return [] }
        var rows: [DopplerSample] = []
        var t = start
        while t < end {
            if let row = try? sample(at: t) { rows.append(row) }
            t = t.addingTimeInterval(step)
        }
        if let row = try? sample(at: end) { rows.append(row) }
        return rows
    }

    /// The table for one pass.
    public mutating func table(for pass: SatellitePass, step: TimeInterval = 10) -> [DopplerSample] {
        table(from: pass.aos, to: pass.los, step: step)
    }
}

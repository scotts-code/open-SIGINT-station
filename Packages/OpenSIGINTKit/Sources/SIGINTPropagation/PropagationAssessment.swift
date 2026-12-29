// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// One plain-language line about conditions and what they do to HF.
public struct PropagationNote: Sendable, Equatable, Identifiable {
    public enum Level: Int, Sendable, Comparable {
        case info, notice, warning
        public static func < (a: Level, b: Level) -> Bool { a.rawValue < b.rawValue }
    }

    public var level: Level
    public var title: String
    public var detail: String
    public var id: String { title }

    public init(level: Level, title: String, detail: String) {
        self.level = level
        self.title = title
        self.detail = detail
    }
}

/// Conditions at one moment, from the archive.
public struct PropagationConditions: Sendable, Equatable {
    public var time: Date
    public var kp: KpReading?
    public var solarFlux: SolarFluxReading?
    public var xray: XRayReading?
    public var flares: [FlareEvent]
    public var ionosonde: IonosondeReading?
    public var stationName: String?

    public init(archive: PropagationArchive, at time: Date, station: String?) {
        self.time = time
        kp = archive.kp(at: time)
        solarFlux = archive.solarFlux(at: time)
        xray = archive.xray(at: time)
        flares = archive.flares(at: time)
        ionosonde = station.flatMap { archive.ionosonde($0, at: time) }
        stationName = station.map { code in archive.stations.first { $0.code == code }?.name ?? code }
    }
}

/// Turns conditions into notes that explain changes in band occupancy and
/// noise. The thresholds are NOAA's space weather scales; the effects are
/// the usual textbook ones and are stated as what to expect, not as a
/// measurement of this station's path.
public enum PropagationAssessment {
    /// Notes for a moment, worst first. `frequency` (hertz) is where the
    /// receiver is tuned, for the comparison with the ionosonde's values.
    public static func notes(_ c: PropagationConditions, frequency: Double? = nil) -> [PropagationNote] {
        var notes: [PropagationNote] = []
        if let note = flareNote(c) { notes.append(note) }
        if let kp = c.kp { notes.append(kpNote(kp)) }
        if let flux = c.solarFlux { notes.append(fluxNote(flux)) }
        if let reading = c.ionosonde { notes += ionosondeNotes(reading, station: c.stationName ?? reading.station, frequency: frequency, now: c.time) }
        return notes.enumerated().sorted { a, b in
            a.element.level != b.element.level ? a.element.level > b.element.level : a.offset < b.offset
        }.map(\.element)
    }

    static func flareNote(_ c: PropagationConditions) -> PropagationNote? {
        let worst = c.flares.max { ($0.peakFlux ?? 0) < ($1.peakFlux ?? 0) }
        let flux = max(worst?.peakFlux ?? 0, c.xray?.long ?? 0)
        guard flux > 0 else { return nil }
        let name = XRayClass.name(flux: flux)
        if let level = XRayClass.blackoutLevel(flux: flux) {
            return PropagationNote(
                level: .warning, title: "R\(level) radio blackout (\(name) flare)",
                detail: "X-rays from the flare ionize the D layer on the sunlit side of Earth. HF signals there are absorbed, lower frequencies first and most: expect the noise floor and distant signals to drop suddenly (a shortwave fadeout) and recover over minutes to hours. The night side is not affected.")
        }
        if flux >= 1e-6 {
            return PropagationNote(level: .notice, title: "X-ray flux \(name)",
                                   detail: "C-class activity: minor extra daytime absorption on the lowest HF bands at most.")
        }
        return PropagationNote(level: .info, title: "X-ray flux \(name)", detail: "Quiet sun in X-rays: no flare absorption.")
    }

    static func kpNote(_ kp: KpReading) -> PropagationNote {
        let value = String(format: "%.2f", kp.kp)
        let estimate = kp.estimated ? " (estimate)" : ""
        if let g = kp.stormLevel {
            return PropagationNote(
                level: .warning, title: "G\(g) geomagnetic storm, Kp \(value)\(estimate)",
                detail: "The storm disturbs the F layer: MUFs usually drop, absorption and fading rise, and paths near the auroral zone (high latitudes, polar routes) degrade most. Noise from aurora and flutter on signals are common; very high Kp can open VHF auroral and lower-latitude paths.")
        }
        if kp.level == 4 {
            return PropagationNote(level: .notice, title: "Active field, Kp \(value)\(estimate)",
                                   detail: "Some degradation on high-latitude paths and more fading; mid-latitude HF mostly normal.")
        }
        return PropagationNote(level: .info, title: "Quiet field, Kp \(value)\(estimate)",
                               detail: "Geomagnetic conditions are not limiting HF.")
    }

    static func fluxNote(_ flux: SolarFluxReading) -> PropagationNote {
        let value = String(format: "%.0f", flux.flux)
        let detail: String
        switch flux.flux {
        case ..<80: detail = "Low: the F layer is thin, so the higher HF bands (above about 20 MHz) are often closed and the lower bands carry most daytime DX."
        case ..<120: detail = "Moderate: daytime MUFs often reach the middle HF bands; the highest bands open only on good paths."
        case ..<180: detail = "High: daytime MUFs often reach the upper HF bands, so 10 to 30 MHz carries more distant signals."
        default: detail = "Very high: daytime MUFs can reach 30 MHz and beyond; expect busy upper HF bands by day."
        }
        return PropagationNote(level: .info, title: "Solar flux \(value) sfu", detail: detail)
    }

    static func ionosondeNotes(_ r: IonosondeReading, station: String, frequency: Double?, now: Date) -> [PropagationNote] {
        var parts: [String] = []
        if let foF2 = r.foF2 { parts.append(String(format: "foF2 %.2f MHz", foF2)) }
        if let muf = r.mufD { parts.append(String(format: "MUF(3000) %.1f MHz", muf)) }
        if let foEs = r.foEs, foEs >= 5 { parts.append(String(format: "sporadic E %.1f MHz", foEs)) }
        let age = Int(now.timeIntervalSince(r.time) / 60)
        var notes = [PropagationNote(
            level: .info, title: "\(station): " + parts.joined(separator: ", "),
            detail: "Measured straight above the ionosonde \(age) minutes before this time. foF2 is the highest frequency reflected straight back down (near-vertical paths); MUF(3000) is the highest for a 3000 km hop with its midpoint near the station. Paths whose midpoint is far from the station can differ a lot.")]
        guard let frequency, frequency > 0 else { return notes }
        let mhz = frequency / 1e6
        let tuned = String(format: "%.3f MHz", mhz)
        if let muf = r.mufD, mhz > muf {
            notes.append(PropagationNote(
                level: .notice, title: "\(tuned) is above the MUF(3000) near \(station)",
                detail: "One-hop F2 paths of 3000 km or less through that region are closed at this frequency, so signals heard here likely come by sporadic E, longer multi-hop paths, ground wave or a local source."))
        } else if let foF2 = r.foF2, mhz < foF2 {
            notes.append(PropagationNote(
                level: .info, title: "\(tuned) is below foF2 near \(station)",
                detail: "Near-vertical (NVIS) skywave can reach this frequency, so nearby stations out to a few hundred kilometers can be heard with no skip zone."))
        }
        return notes
    }

    // MARK: Event log lines

    static let clock: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "HH:mm"
        return f
    }()

    public static func flareLine(_ flare: FlareEvent) -> String {
        let peak = flare.peak.map { " peaking \(clock.string(from: $0)) UTC" } ?? ""
        let scale = flare.blackoutLevel.map { " (R\($0) radio blackout)" } ?? ""
        return "Solar flare \(flare.peakClass)\(peak)\(scale)"
    }

    public static func kpLine(_ reading: KpReading) -> String {
        let storm = reading.stormLevel.map { " (G\($0) storm)" } ?? ""
        return "Planetary Kp \(String(format: "%.2f", reading.kp)) from \(clock.string(from: reading.time)) UTC\(storm)"
    }
}

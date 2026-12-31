// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// One aircraft, put together from its frames.
public struct Aircraft: Identifiable, Equatable, Sendable {
    /// The 24-bit address, six hexadecimal digits; "~" in front when it is
    /// not the aircraft's registered one.
    public var id: String
    public var firstHeard: Date
    public var lastHeard: Date
    public var frames = 1
    /// Whether it sends ADS-B. Without it only altitude and squawk are heard.
    public var sendsADSB = false
    public var origin = ADSBOrigin.aircraft
    public var flight: String?
    /// US registration, worked out from the address.
    public var registration: String?
    public var category: String?
    public var altitudeFeet: Int?
    public var altitudeIsGPS = false
    public var onGround = false
    public var velocity: AircraftVelocity?
    public var position: AircraftPosition?
    public var positionTime: Date?
    /// The code the pilot set, once heard twice in a row.
    public var squawk: String?
    /// Level of the last frame, dB below full scale, and above the noise.
    public var powerDBFS: Double?
    public var snrDB: Double?

    /// What a pilot in trouble sets the squawk to.
    public var emergency: String? {
        switch squawk {
        case "7500": return "Unlawful interference"
        case "7600": return "Radio failure"
        case "7700": return "Emergency"
        default: return nil
        }
    }

    /// One line for the message log.
    public var summary: String {
        var parts: [String] = []
        if let flight { parts.append("flight \(flight)") }
        if let registration { parts.append(registration) }
        if onGround { parts.append("on the ground") } else if let altitudeFeet { parts.append("\(altitudeFeet) ft") }
        if let knots = velocity?.knots { parts.append("\(Int(knots.rounded())) knots") }
        if let position { parts.append(String(format: "%.4f, %.4f", position.latitude, position.longitude)) }
        if let squawk { parts.append("squawk \(squawk)" + (emergency.map { " (\($0.lowercased()))" } ?? "")) }
        parts.append(frames == 1 ? "1 message" : "\(frames) messages")
        return "Aircraft \(id): " + parts.joined(separator: ", ")
    }

    fileprivate var even: (position: CompactPosition, time: Date)?
    fileprivate var odd: (position: CompactPosition, time: Date)?
    /// A position that did not fit the last one, waiting for a second that agrees.
    fileprivate var doubted: AircraftPosition?
    /// A squawk heard once, waiting for a second reply that agrees.
    fileprivate var doubtedSquawk: String?
    fileprivate var altitudeTime: Date?
    /// An altitude that did not fit the last one, waiting for a second that agrees.
    fileprivate var doubtedAltitude: (feet: Int, isGPS: Bool, time: Date)?

    fileprivate init(id: String, time: Date) {
        self.id = id
        firstHeard = time
        lastHeard = time
    }

    public static func == (a: Aircraft, b: Aircraft) -> Bool {
        a.id == b.id && a.lastHeard == b.lastHeard && a.frames == b.frames
    }
}

/// Puts frames together into aircraft.
public struct AircraftTracker: Sendable {
    /// Everything heard and not yet forgotten, by id.
    private var byID: [String: Aircraft] = [:]
    /// Aircraft are dropped this long after their last frame, seconds.
    public static let life = 300.0
    /// Even and odd positions are paired within this, seconds.
    static let pairSeconds = 10.0

    public init() {}

    /// Aircraft heard at least twice: one frame alone may be a chance hit in noise.
    public var aircraft: [Aircraft] { all.filter { $0.frames > 1 } }

    /// Every aircraft, in the order they were first heard.
    public var all: [Aircraft] { byID.values.sorted { ($0.firstHeard, $0.id) < ($1.firstHeard, $1.id) } }

    public mutating func clear() { byID = [:] }

    /// Forgets aircraft not heard for `life`.
    public mutating func forget(before now: Date) {
        byID = byID.filter { now.timeIntervalSince($0.value.lastHeard) < Self.life }
    }

    /// Returns the aircraft as it is with the frame added.
    @discardableResult
    public mutating func add(_ frame: ModeSFrame, at time: Date, powerDBFS: Double? = nil, snrDB: Double? = nil) -> Aircraft {
        let address = ADSBDecoder.hex(frame.address)
        // Positions carry the "other address" flag, the rest of such a frame's messages do not:
        // go by what the address is known as.
        let other = "~" + address
        let id = frame.hasOtherAddress || (frame.format == 18 && byID[other] != nil) ? other : address
        var a = byID[id] ?? Aircraft(id: id, time: time)
        if byID[id] != nil {
            // A recording that started over: what was put together no longer holds.
            if time < a.lastHeard.addingTimeInterval(-1) { a = Aircraft(id: id, time: time) } else { a.frames += 1 }
        }
        a.lastHeard = max(a.lastHeard, time)
        a.powerDBFS = powerDBFS ?? a.powerDBFS
        a.snrDB = snrDB ?? a.snrDB
        if id == address, a.registration == nil { a.registration = AircraftRegistration.unitedStates(address: frame.address) }
        if frame.format == 17 || frame.format == 18 {
            // What the aircraft says itself outranks what the ground relays.
            if !a.sendsADSB || frame.origin == .aircraft { a.origin = frame.origin }
            a.sendsADSB = true
        }
        switch frame.content {
        case let .flight(name, category):
            a.flight = name
            a.category = category
        case let .velocity(velocity):
            a.velocity = velocity
        case let .squawk(code):
            // Most replies with a squawk are checked only against addresses heard
            // lately, so now and then a garbled one gets through.
            if code == a.squawk || code == a.doubtedSquawk {
                a.squawk = code
                a.doubtedSquawk = nil
            } else {
                a.doubtedSquawk = code
            }
        case let .altitude(feet):
            if let feet, !a.altitudeIsGPS || a.altitudeFeet == nil { climb(&a, to: feet, isGPS: false, at: time) }
        case let .position(position, feet, gps, knots, track):
            if a.onGround != position.onGround {
                a.even = nil
                a.odd = nil
            }
            a.onGround = position.onGround
            if position.onGround {
                a.altitudeFeet = nil
                a.altitudeTime = nil
                a.doubtedAltitude = nil
                a.velocity = AircraftVelocity(kind: .ground, knots: knots, direction: track)
            } else if let feet {
                climb(&a, to: feet, isGPS: gps, at: time)
            }
            place(&a, position, at: time)
        case .presence:
            break
        }
        byID[id] = a
        return a
    }

    /// Takes an altitude that fits the last one. The first, or a jump, must
    /// come up twice: garbled replies get through now and then. Any height
    /// counts, because some aircraft do fly very high.
    private func climb(_ a: inout Aircraft, to feet: Int, isGPS: Bool, at time: Date) {
        func fits(_ old: Int, _ oldIsGPS: Bool, _ when: Date) -> Bool {
            // 18,000 ft/min, and never more than 10,000 ft on trust.
            let reach = min(10_000, 500 + 300 * abs(time.timeIntervalSince(when)))
            return isGPS == oldIsGPS && Double(abs(feet - old)) <= reach
        }
        let follows = a.altitudeFeet.flatMap { old in a.altitudeTime.map { fits(old, a.altitudeIsGPS, $0) } } ?? false
        guard follows || a.doubtedAltitude.map({ fits($0.feet, $0.isGPS, $0.time) }) ?? false else {
            a.doubtedAltitude = (feet, isGPS, time)
            return
        }
        a.altitudeFeet = feet
        a.altitudeIsGPS = isGPS
        a.altitudeTime = time
        a.doubtedAltitude = nil
    }

    private func place(_ a: inout Aircraft, _ p: CompactPosition, at time: Date) {
        if p.odd { a.odd = (p, time) } else { a.even = (p, time) }
        var found: AircraftPosition?
        if let last = a.position, let when = a.positionTime, time.timeIntervalSince(when) < 60 {
            // Near its last position, one frame is enough.
            found = CompactPositionReporting.nearby(p, near: last)
            if let here = found, !Self.plausible(from: last, to: here, seconds: time.timeIntervalSince(when)) { found = nil }
        }
        // On the ground a pair fits four places on Earth, so an aircraft first
        // heard there gets no position until it is known where the station is.
        if found == nil, !p.onGround, let even = a.even, let odd = a.odd, abs(even.time.timeIntervalSince(odd.time)) < Self.pairSeconds {
            guard let here = CompactPositionReporting.global(even: even.position, odd: odd.position, newestIsOdd: p.odd) else { return }
            // The first position, or one far from the last, must come up twice.
            guard let before = a.doubted, before.distance(to: here) < 5 else {
                a.doubted = here
                return
            }
            found = here
        }
        guard let found else { return }
        a.position = found
        a.positionTime = time
        a.doubted = nil
    }

    /// Whether an aircraft can have gone that far: 1,500 knots, and a mile for rounding.
    private static func plausible(from: AircraftPosition, to: AircraftPosition, seconds: Double) -> Bool {
        from.distance(to: to) < 1 + max(seconds, 0) * 1_500 / 3_600
    }
}

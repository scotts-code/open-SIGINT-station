// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// One radiosonde, put together from its frames.
public struct Radiosonde: Identifiable, Equatable, Sendable {
    public enum Maker: String, Sendable {
        case vaisala = "RS41", graw = "DFM"
    }

    public let id: String
    public let maker: Maker
    /// "Vaisala RS41-NG"; the variant comes with the calibration.
    public internal(set) var type: String
    public internal(set) var serial: String?
    public internal(set) var frequencyHz: Double
    public let firstHeard: Date
    public internal(set) var lastHeard: Date
    public internal(set) var frames = 0
    public internal(set) var snrDB: Double?
    public internal(set) var latitude: Double?
    public internal(set) var longitude: Double?
    /// Meters, by GPS: above sea level for a DFM, above the WGS 84 ellipsoid for an RS41.
    public internal(set) var heightMeters: Double?
    public internal(set) var highestMeters: Double?
    /// Meters a second, up positive.
    public internal(set) var climb: Double?
    public internal(set) var speed: Double?
    /// Degrees from north that it moves to.
    public internal(set) var direction: Double?
    public internal(set) var temperature: Double?
    public internal(set) var humidity: Double?
    /// Hectopascals, from sondes with a pressure sensor.
    public internal(set) var pressure: Double?
    public internal(set) var batteryVolts: Double?
    /// A military sonde: only its serial number can be read.
    public internal(set) var isEncrypted = false
    /// Carries further instruments, such as an ozone sonde.
    public internal(set) var hasInstruments = false
    /// RS41: pieces of the calibration received, of `calibrationPieces`.
    public internal(set) var calibrationHeld = 0
    public static let calibrationPieces = RS41Calibration.pieces

    public var heightIsAboveSeaLevel: Bool { maker == .graw }

    /// What is still missing before a value can be shown.
    public var waitingFor: String? {
        if isEncrypted { return "its data is encrypted" }
        switch maker {
        case .vaisala:
            if humidity == nil, calibrationHeld < Self.calibrationPieces { return "calibration \(calibrationHeld) of \(Self.calibrationPieces)" }
        case .graw:
            if temperature == nil { return "waiting for the sensor references" }
        }
        return nil
    }

    /// One line for the message log.
    public var summary: String {
        var parts = [type + (serial.map { " \($0)" } ?? "")]
        if let latitude, let longitude { parts.append(String(format: "%.4f, %.4f", latitude, longitude)) }
        if let heightMeters { parts.append("height \(Int(heightMeters.rounded())) m") }
        if let climb { parts.append(String(format: "%@ %.1f m/s", climb < 0 ? "falling" : "rising", abs(climb))) }
        if let temperature { parts.append(String(format: "%.1f °C", temperature)) }
        if let humidity { parts.append("humidity \(Int(humidity.rounded()))%") }
        if let pressure { parts.append(String(format: "%.1f hPa", pressure)) }
        if let waitingFor { parts.append(waitingFor) }
        parts.append(frames == 1 ? "1 frame" : "\(frames) frames")
        return "Weather balloon " + parts.joined(separator: ", ")
    }

    var calibration = RS41Calibration()
    var graw = DFMAssembly()
    /// DFM: the serial number came twice alike. Until then it may still be put right.
    var serialIsSure = false
    /// A position that did not fit the last one, waiting for another that agrees.
    var doubted: (latitude: Double, longitude: Double, time: Date)?
    var placeTime: Date?

    init(id: String, maker: Maker, frequencyHz: Double, time: Date) {
        self.id = id
        self.maker = maker
        self.frequencyHz = frequencyHz
        type = maker == .vaisala ? "Vaisala RS41" : "GRAW DFM"
        firstHeard = time
        lastHeard = time
    }

    public static func == (a: Radiosonde, b: Radiosonde) -> Bool {
        a.id == b.id && a.lastHeard == b.lastHeard && a.frames == b.frames
    }

    /// Takes a place on the Earth if a balloon can have got there from the
    /// last one. `isSure`: it came with a check sum.
    mutating func move(latitude lat: Double, longitude lon: Double, at time: Date, isSure: Bool) -> Bool {
        guard (-90 ... 90).contains(lat), (-180 ... 180).contains(lon), lat != 0 || lon != 0 else { return false }
        func fits(_ oldLat: Double, _ oldLon: Double, _ when: Date) -> Bool {
            let north = (lat - oldLat) * 111_000, east = (lon - oldLon) * 111_000 * cos(lat * Double.pi / 180)
            // Jet streams stay below 150 m/s.
            return hypot(north, east) < 500 + 150 * abs(time.timeIntervalSince(when))
        }
        if !isSure {
            let follows = latitude.flatMap { a in longitude.flatMap { b in placeTime.map { fits(a, b, $0) } } } ?? false
            guard follows || doubted.map({ fits($0.latitude, $0.longitude, $0.time) }) ?? false else {
                doubted = (lat, lon, time)
                return false
            }
        }
        (latitude, longitude, placeTime, doubted) = (lat, lon, time, nil)
        return true
    }

    mutating func rise(to height: Double) {
        heightMeters = height
        highestMeters = max(highestMeters ?? height, height)
    }
}

/// Puts frames together into radiosondes.
public struct SondeTracker: Sendable {
    /// Every sonde heard, in the order they were first heard.
    public private(set) var all: [Radiosonde] = []
    private var nextID = 1
    /// Sondes are dropped this long after their last frame, seconds: longer than a flight.
    public static let life = 4 * 3_600.0
    /// A sonde without a serial number yet is the one heard on its frequency within this, seconds.
    static let sameSeconds = 300.0
    static let sameHertz = 5_000.0

    public init() {}

    /// Sondes heard at least twice, or whose serial number is known.
    public var sondes: [Radiosonde] { all.filter { $0.frames > 1 || $0.serial != nil } }

    public mutating func clear() { all = [] }

    public mutating func forget(before now: Date) { all.removeAll { now.timeIntervalSince($0.lastHeard) >= Self.life } }

    /// Adds a frame as `RadiosondeDecoder` gives it. Returns whether it was one.
    @discardableResult
    public mutating func add(type: String?, raw: String?, frequencyHz: Double, at time: Date, snrDB: Double? = nil) -> Bool {
        guard let raw else { return false }
        switch type {
        case Radiosonde.Maker.vaisala.rawValue:
            guard let data = [UInt8](hexText: raw), data.count >= RS41Frame.bytes else { return false }
            return add(RS41Frame(data: data), frequencyHz, time, snrDB)
        case Radiosonde.Maker.graw.rawValue:
            guard let frame = DFMFrame(text: raw) else { return false }
            add(frame, frequencyHz, time, snrDB)
            return true
        default:
            return false
        }
    }

    /// The sonde a frame is from, by its serial number if it gives one.
    private func place(_ maker: Radiosonde.Maker, serial: String?, _ frequencyHz: Double, _ time: Date) -> Int? {
        if let serial, let i = all.lastIndex(where: { $0.maker == maker && $0.serial == serial }) { return i }
        return all.lastIndex { s in
            s.maker == maker && (serial == nil || s.serial == nil) && abs(s.frequencyHz - frequencyHz) < Self.sameHertz
                && abs(time.timeIntervalSince(s.lastHeard)) < Self.sameSeconds
        }
    }

    private mutating func heard(_ maker: Radiosonde.Maker, serial: String?, _ frequencyHz: Double, _ time: Date, _ snrDB: Double?) -> Int {
        var i: Int
        if let known = place(maker, serial: serial, frequencyHz, time) { i = known } else {
            all.append(Radiosonde(id: "\(maker.rawValue)-\(nextID)", maker: maker, frequencyHz: frequencyHz, time: time))
            nextID += 1
            i = all.count - 1
        }
        all[i].frames += 1
        all[i].lastHeard = max(all[i].lastHeard, time)
        all[i].frequencyHz = frequencyHz
        all[i].snrDB = snrDB ?? all[i].snrDB
        all[i].serial = serial ?? all[i].serial
        return i
    }

    private mutating func add(_ frame: RS41Frame, _ frequencyHz: Double, _ time: Date, _ snrDB: Double?) -> Bool {
        let status = frame.status
        guard status != nil || place(.vaisala, serial: nil, frequencyHz, time) != nil else { return false }
        let i = heard(.vaisala, serial: status?.serial, frequencyHz, time, snrDB)
        var s = all[i]
        defer { all[i] = s }
        if let status {
            s.batteryVolts = status.batteryVolts
            s.calibration.add(status.piece, number: status.pieceNumber)
            s.calibrationHeld = s.calibration.held.count
            if let name = s.calibration.typeName { s.type = "Vaisala " + name }
        }
        if frame.isEncrypted { s.isEncrypted = true }
        if frame.hasInstruments { s.hasInstruments = true }
        guard !s.isEncrypted else { return true }
        if let place = frame.place, let here = EarthPlace(xyz: place.xyz), (-1_000 ... 60_000).contains(here.height),
           s.move(latitude: here.latitude, longitude: here.longitude, at: time, isSure: true) {
            s.rise(to: here.height)
            let v = here.northEastUp(place.velocity)
            s.climb = v.up
            s.speed = hypot(v.north, v.east)
            s.direction = (atan2(v.east, v.north) * 180 / Double.pi + 360).truncatingRemainder(dividingBy: 360)
        }
        if let m = frame.measurements {
            s.temperature = s.calibration.temperature(m) ?? s.temperature
            s.pressure = s.calibration.pressure(m) ?? s.pressure
            if let t = s.calibration.temperature(m) {
                // Without a pressure sensor, by the height: it matters little.
                let p = s.calibration.pressure(m) ?? 1_013.25 * exp(-1.18575919e-4 * (s.heightMeters ?? 0))
                s.humidity = s.calibration.humidity(m, temperature: t, pressure: p) ?? s.humidity
            }
        }
        return true
    }

    private mutating func add(_ frame: DFMFrame, _ frequencyHz: Double, _ time: Date, _ snrDB: Double?) {
        var i = heard(.graw, serial: nil, frequencyHz, time, snrDB)
        if let config = frame.config, let (serial, isSure) = all[i].graw.add(config: config, at: time) {
            if let known = all[i].serial, known != serial, all[i].serialIsSure, isSure {
                // Another sonde took the frequency over.
                all[i].frames -= 1
                all.append(Radiosonde(id: "DFM-\(nextID)", maker: .graw, frequencyHz: frequencyHz, time: time))
                nextID += 1
                i = all.count - 1
                all[i].frames = 1
                all[i].snrDB = snrDB
            }
            if isSure || !all[i].serialIsSure {
                all[i].serial = serial
                all[i].serialIsSure = isSure
            }
        }
        var s = all[i]
        defer { all[i] = s }
        if let t = s.graw.temperature { s.temperature = t }
        if let volts = s.graw.batteryVolts { s.batteryVolts = volts }
        if s.graw.isDFM17 { s.type = "GRAW DFM-17" }
        for block in frame.places {
            guard let place = s.graw.add(place: block, at: time) else { continue }
            guard s.move(latitude: place.latitude, longitude: place.longitude, at: time, isSure: false) else { continue }
            s.rise(to: place.height)
            (s.climb, s.speed, s.direction) = (place.climb, place.speed, place.direction)
        }
    }
}

/// What a DFM sends in pieces: place in nine blocks over a second, sensors
/// and serial number one block a frame.
struct DFMAssembly: Equatable, Sendable {
    struct Place: Equatable {
        var latitude: Double, longitude: Double, height: Double
        var climb: Double, speed: Double, direction: Double
    }

    private var pieces: [Int: UInt64] = [:]
    private var lastPiece = -1
    private var lastTime = Date.distantPast
    /// How the place is laid out, once given twice alike.
    private var layout: Int?, doubtedLayout: Int?

    private var sensors: [Int: (value: Double, time: Date)] = [:]
    private var lastAirTemperature: Date?
    private var battery: UInt64?
    /// Sensor channels sent before each other one, once two rounds agree.
    private var fast: Int?, doubtedFast: Int?
    /// Halves of the serial number, and how often each came alike.
    private var serialHalves: [Int: (value: UInt64, times: Int)] = [:]
    /// The channel that carries the serial number, which tells the kinds apart.
    private var serialChannel: Int?
    /// A DFM-17, as far as a frame can tell.
    var isDFM17: Bool { (serialChannel ?? 0) >= 10 }

    static func == (a: DFMAssembly, b: DFMAssembly) -> Bool { a.pieces == b.pieces && a.lastTime == b.lastTime }

    /// Adds a block about the place; returns the place when a round is complete.
    mutating func add(place block: DFMFrame.Block, at time: Date) -> Place? {
        // The blocks of a round come in order, within a second.
        if block.channel <= lastPiece || abs(time.timeIntervalSince(lastTime)) > 4.5 * DFMFrame.seconds { pieces = [:] }
        (pieces[block.channel], lastPiece, lastTime) = (block.value, block.channel, time)
        if block.channel == 0 {
            let given = Int(block.value >> 24 & 255), now = (3 ... 4).contains(given) ? 3 : 2
            if doubtedLayout == now { layout = now }
            doubtedLayout = now
        }
        guard let layout else { return nil }
        let at = layout == 2 ? 2 : 1
        guard block.channel == at + 2, let a = pieces[at], let b = pieces[at + 1], let c = pieces[at + 2] else { return nil }
        func long(_ v: UInt64) -> Double { Double(Int32(truncatingIfNeeded: v >> 16)) }
        func short(_ v: UInt64) -> Double { Double(Int16(truncatingIfNeeded: v)) / 100 }
        func heading(_ v: UInt64) -> Double { Double(v & 0xFFFF) / 100 }
        var place = Place(latitude: long(a) / 1e7, longitude: long(b) / 1e7, height: long(c) / 100, climb: 0, speed: 0, direction: 0)
        if layout == 2 {
            (place.speed, place.direction, place.climb) = (short(a), heading(b), short(c))
        } else {
            guard let first = pieces[0] else { return nil }
            (place.speed, place.direction, place.climb) = (short(first), heading(a), short(b))
        }
        guard (-1_000 ... 60_000).contains(place.height), (0 ... 200).contains(place.speed), (0 ... 360).contains(place.direction),
              abs(place.climb) < 150 else { return nil }
        return place
    }

    /// Adds a block about the sensors or the sonde; returns the serial number once both halves are known.
    /// It is sure when each half came twice alike.
    mutating func add(config block: DFMFrame.Block, at time: Date) -> (serial: String, isSure: Bool)? {
        let digits = block.value, top = Int(digits >> 20 & 15)
        if block.channel == 0 {
            if let last = lastAirTemperature {
                // The sensors, then one other block, then the sensors again.
                let round = Int((time.timeIntervalSince(last) / DFMFrame.seconds).rounded()) - 1
                if (1 ... 7).contains(round) {
                    if doubtedFast == round { fast = round }
                    doubtedFast = round
                }
            }
            lastAirTemperature = time
        }
        sensors[block.channel] = (Double(digits & 0xFFFFF) / Double(1 << top), time)
        if block.channel == 5 { battery = digits }
        // The serial number: C, then half of it, then which half.
        guard block.channel >= 6, top == 0xC, digits & 15 <= 1 else { return nil }
        let half = Int(digits & 15), value = digits >> 4 & 0xFFFF
        let times = serialHalves[half].map { $0.value == value ? $0.times + 1 : 1 } ?? 1
        serialHalves[half] = (value, times)
        guard let high = serialHalves[0], let low = serialHalves[1] else { return nil }
        let number = high.value << 16 | low.value
        // Serial numbers start with the year.
        guard (1_000_000 ... 99_999_999).contains(number) else { return nil }
        serialChannel = block.channel
        return (String(format: "%08d", Int(number)), high.times > 1 && low.times > 1)
    }

    /// Volts; only for a DFM-17, which gives it in millivolts.
    var batteryVolts: Double? {
        guard isDFM17, let digits = battery, digits & 15 == 0 else { return nil }
        let volts = Double(digits >> 4 & 0xFFFF) / 1_000
        return (1 ... 10).contains(volts) ? volts : nil
    }

    /// °C, from the thermistor's value between two references. Waits for the
    /// serial number: the kinds differ in the resistor they compare with, by 10 degrees or more.
    var temperature: Double? {
        guard let fast, serialChannel != nil, let air = sensors[0] else { return nil }
        let first = max(3, fast)
        guard let zero = sensors[first], let span = sensors[first + 1], span.value > 0, air.value > 0,
              [zero, span].allSatisfy({ abs(air.time.timeIntervalSince($0.time)) < 60 }) else { return nil }
        let ratio = (air.value - zero.value) / span.value
        guard ratio > 0 else { return nil }
        let t = isDFM17 ? Self.temperature17(ohms: ratio * Self.reference17) : Self.temperatureOlder(ohms: ratio * 220_000)
        return (-120 ... 70).contains(t) ? t : nil
    }

    /// Ohms. Fitted by h3lix1/dfm17-temperature (public domain) to the weather
    /// service's own readings of 14 flights.
    static let reference17 = 339_600.0

    /// The DFM-17's thermistor, EPCOS B57540 (5 kilohms at 25 °C, curve 8402):
    /// a Steinhart-Hart curve through its data sheet's table.
    static func temperature17(ohms: Double) -> Double {
        let x = log(ohms / 5_000)
        let inverse: Double = 0.00335401 + x * (0.000294725 + x * (3.93379e-06 + x * 6.70422e-08))
        return 1 / inverse - 273.15
    }

    /// The DFM-06 and DFM-09. Their thermistor's constant is not published; this one is from open receivers.
    static func temperatureOlder(ohms: Double) -> Double {
        1 / (log(ohms / 5_000) / 3_450 + 1 / 298.15) - 273.15
    }
}

/// A place by latitude, longitude and height on the WGS 84 ellipsoid.
struct EarthPlace: Equatable {
    /// Degrees and meters.
    var latitude: Double, longitude: Double, height: Double

    private static let a = 6_378_137.0, e2 = 6.69437999014e-3

    init(latitude: Double, longitude: Double, height: Double) {
        self.latitude = latitude
        self.longitude = longitude
        self.height = height
    }

    /// From meters along the axes through the Earth's center; nil far from its surface.
    init?(xyz: [Double]) {
        let (x, y, z) = (xyz[0], xyz[1], xyz[2]), p = hypot(x, y)
        guard (6.3e6 ... 6.5e6).contains(hypot(p, z)) else { return nil }
        var phi = atan2(z, p * (1 - Self.e2)), n = Self.a
        for _ in 0 ..< 6 {
            n = Self.a / (1 - Self.e2 * sin(phi) * sin(phi)).squareRoot()
            phi = atan2(z + Self.e2 * n * sin(phi), p)
        }
        let h = p * cos(phi) + z * sin(phi) - Self.a * (1 - Self.e2 * sin(phi) * sin(phi)).squareRoot()
        self.init(latitude: phi * 180 / Double.pi, longitude: atan2(y, x) * 180 / Double.pi, height: h)
    }

    var xyz: [Double] {
        let phi = latitude * Double.pi / 180, l = longitude * Double.pi / 180
        let n = Self.a / (1 - Self.e2 * sin(phi) * sin(phi)).squareRoot()
        return [(n + height) * cos(phi) * cos(l), (n + height) * cos(phi) * sin(l), (n * (1 - Self.e2) + height) * sin(phi)]
    }

    /// A velocity along the Earth's axes as seen from here.
    func northEastUp(_ v: [Double]) -> (north: Double, east: Double, up: Double) {
        let phi = latitude * Double.pi / 180, l = longitude * Double.pi / 180
        let outward = v[0] * cos(l) + v[1] * sin(l)
        return (v[2] * cos(phi) - outward * sin(phi), v[1] * cos(l) - v[0] * sin(l), outward * cos(phi) + v[2] * sin(phi))
    }

    /// The other way around.
    func global(north: Double, east: Double, up: Double) -> [Double] {
        let phi = latitude * Double.pi / 180, l = longitude * Double.pi / 180
        let outward = up * cos(phi) - north * sin(phi)
        return [outward * cos(l) - east * sin(l), outward * sin(l) + east * cos(l), north * cos(phi) + up * sin(phi)]
    }
}

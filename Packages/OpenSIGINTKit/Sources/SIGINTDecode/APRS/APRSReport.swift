// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// What an APRS packet says, read from its information field by the APRS
/// Protocol Reference (version 1.0.1) and its 1.2 additions.
public struct APRSReport: Equatable, Sendable {
    public enum Kind: String, Sendable {
        case position, object, item, message, bulletin, status, weather, telemetry, query, capabilities, other
    }

    public struct Position: Equatable, Sendable {
        /// Degrees, north and east positive.
        public var latitude: Double
        public var longitude: Double
        /// Digits the sender left out on purpose (0 to 4).
        public var hiddenDigits = 0
    }

    public struct Weather: Equatable, Sendable {
        public var windDirection: Int?
        /// Miles an hour.
        public var windSpeed: Int?
        public var windGust: Int?
        /// Degrees Fahrenheit.
        public var temperature: Int?
        /// Inches in the last hour.
        public var rainLastHour: Double?
        public var humidity: Int?
        /// Hectopascals.
        public var pressure: Double?

        var isEmpty: Bool { self == Weather() }
    }

    /// What a fixed station says it transmits with (the code "PHG5132").
    public struct Equipment: Equatable, Sendable {
        /// The code as sent.
        public var code: String
        public var watts: Int
        /// Above the average terrain around it.
        public var antennaFeet: Int
        public var gainDB: Int
        /// Degrees of the strongest direction, 45 to 360; nil for all alike.
        public var direction: Int?

        /// Reads the code at the start of a comment. Some stations add how
        /// many packets they send an hour, and a slash.
        init?(_ comment: ArraySlice<UInt8>) {
            let start = Array(comment.prefix(9)), c = start.dropFirst(3).prefix(4).map { Int($0) - 0x30 }
            guard start.starts(with: Array("PHG".utf8)), c.count == 4, (0 ... 9).contains(c[0]), (0 ... 11).contains(c[1]), (0 ... 9).contains(c[2]), (0 ... 8).contains(c[3]) else { return nil }
            watts = c[0] * c[0]
            antennaFeet = 10 << c[1]
            gainDB = c[2]
            direction = c[3] == 0 ? nil : c[3] * 45
            let rated = start.count == 9 && start[8] == UInt8(ascii: "/") && (isDigit(start[7]) || (0x41 ... 0x5A).contains(start[7]))
            code = string(start.prefix(rated ? 9 : 7))
        }

        /// The code in words.
        var text: String {
            "\(watts) W, antenna \(antennaFeet) ft above average terrain, \(gainDB) dB gain " + (direction.map { "toward \($0)°" } ?? "in all directions")
        }
    }

    public var kind: Kind
    public var position: Position?
    /// The two characters that choose the map symbol: table, then symbol.
    public var symbol: String?
    /// Degrees, 1 to 360.
    public var course: Int?
    public var speedKnots: Double?
    public var altitudeFeet: Int?
    /// Name of an object or item, which the sender reports for something else.
    public var name: String?
    /// An object or item that is no longer there.
    public var isRemoved = false
    /// Who a message is for, and its number.
    public var addressee: String?
    public var messageNumber: String?
    public var weather: Weather?
    /// The sender's transmitter and antenna.
    public var equipment: Equipment?
    /// What a Mic-E radio is set to ("En route", "Emergency").
    public var micEStatus: String?
    /// Comment, status or message text.
    public var text = ""
    /// The station a gateway passed the packet on for.
    public var original: String?

    init(kind: Kind, text: String = "") {
        self.kind = kind
        self.text = text
    }

    /// - Parameter destination: the frame's destination; Mic-E radios put the latitude there.
    public init(information: [UInt8], destination: String) {
        self = Self.read(information[...], destination: destination, depth: 0)
        text = Self.clean(text)
    }

    // MARK: Reading

    private static func read(_ info: ArraySlice<UInt8>, destination: String, depth: Int) -> APRSReport {
        let all = string(info), rest = info.dropFirst()
        guard let type = info.first else { return APRSReport(kind: .other) }
        switch type {
        case UInt8(ascii: "!"), UInt8(ascii: "="):
            if let report = position(rest) { return report }
        case UInt8(ascii: "/"), UInt8(ascii: "@"):
            if isTime(rest.prefix(7)), let report = position(rest.dropFirst(7)) { return report }
        case UInt8(ascii: "`"), UInt8(ascii: "'"), 0x1C, 0x1D:
            if let report = micE(rest, destination: destination) { return report }
        case UInt8(ascii: ";"):
            if let report = object(rest) { return report }
        case UInt8(ascii: ")"):
            if let report = item(rest) { return report }
        case UInt8(ascii: ":"):
            if let report = message(rest) { return report }
        case UInt8(ascii: ">"):
            return APRSReport(kind: .status, text: string(isTime(rest.prefix(7)) && rest.dropFirst(6).first == UInt8(ascii: "z") ? rest.dropFirst(7) : rest))
        case UInt8(ascii: "_"):
            // Weather without a position: month, day, hours and minutes first.
            if rest.count > 8, rest.prefix(8).allSatisfy({ isDigit($0) }) {
                var report = APRSReport(kind: .weather)
                let (weather, left) = Self.weather(rest.dropFirst(8), wind: nil)
                report.weather = weather
                report.text = string(left)
                if !weather.isEmpty { return report }
            }
        case UInt8(ascii: "T"):
            if rest.first == UInt8(ascii: "#") { return APRSReport(kind: .telemetry, text: string(rest)) }
        case UInt8(ascii: "?"):
            return APRSReport(kind: .query, text: string(rest))
        case UInt8(ascii: "<"):
            return APRSReport(kind: .capabilities, text: string(rest))
        case UInt8(ascii: "$"):
            if let report = nmea(all) { return report }
        case UInt8(ascii: "}"):
            // A gateway repeats a packet from elsewhere: "CALL>DEST,PATH:information".
            if depth == 0, let colon = rest.firstIndex(of: UInt8(ascii: ":")), let more = rest[..<colon].firstIndex(of: UInt8(ascii: ">")) {
                let to = string(rest[(more + 1) ..< colon]).split(separator: ",").first.map(String.init) ?? ""
                var report = read(rest[(colon + 1)...], destination: to.split(separator: "-").first.map(String.init) ?? to, depth: 1)
                report.original = string(rest[..<more])
                return report
            }
        default:
            break
        }
        // Some stations put their own text before the position.
        if type != UInt8(ascii: "!"), let mark = info.prefix(40).firstIndex(of: UInt8(ascii: "!")), let report = position(info[(mark + 1)...]) { return report }
        return APRSReport(kind: .other, text: all)
    }

    private static func isDigit(_ c: UInt8) -> Bool { (0x30 ... 0x39).contains(c) }

    /// "092345z", "092345/" or "234517h".
    private static func isTime(_ s: ArraySlice<UInt8>) -> Bool {
        s.count == 7 && s.prefix(6).allSatisfy { isDigit($0) } && [UInt8(ascii: "z"), UInt8(ascii: "/"), UInt8(ascii: "h")].contains(s[s.endIndex - 1])
    }

    /// Text, without the bytes that stand for no character.
    static func string(_ bytes: some Sequence<UInt8>) -> String {
        String(String.UnicodeScalarView(String(decoding: Array(bytes), as: UTF8.self).unicodeScalars.filter { $0 != "\u{FFFD}" }))
    }

    /// One line without control characters.
    static func clean(_ text: String) -> String {
        var out = ""
        for scalar in text.unicodeScalars {
            if scalar.value < 0x20 || (0x7F ... 0x9F).contains(scalar.value) { out += out.hasSuffix(" ") ? "" : " " } else { out.unicodeScalars.append(scalar) }
        }
        return out.trimmingCharacters(in: .whitespaces)
    }

    private static func position(_ s: ArraySlice<UInt8>) -> APRSReport? {
        guard let first = s.first else { return nil }
        if isDigit(first) || first == UInt8(ascii: " ") { return plainPosition(s) }
        return compressedPosition(s)
    }

    /// "4903.50N/07201.75W-comment".
    private static func plainPosition(_ s: ArraySlice<UInt8>) -> APRSReport? {
        let b = Array(s.prefix(19))
        guard b.count == 19, b[4] == UInt8(ascii: "."), b[14] == UInt8(ascii: ".") else { return nil }
        var hidden = 0
        /// Degrees and minutes; a space hides a digit, and the middle of what it hides is taken.
        func angle(_ digits: ArraySlice<UInt8>, degreeDigits: Int) -> Double? {
            var d = digits.filter { $0 != UInt8(ascii: ".") }
            let blanks = d.reversed().prefix { $0 == UInt8(ascii: " ") }.count
            guard blanks <= 4 else { return nil }
            hidden = max(hidden, blanks)
            for (k, i) in d.indices.suffix(blanks).enumerated() { d[i] = k == 0 ? (blanks == 4 ? 0x33 : 0x35) : 0x30 }
            guard d.allSatisfy({ isDigit($0) }) else { return nil }
            let n = d.map { Double($0 - 0x30) }
            let degrees = n.prefix(degreeDigits).reduce(0) { $0 * 10 + $1 }
            let minutes = n.dropFirst(degreeDigits).reduce(0) { $0 * 10 + $1 } / 100
            return minutes < 60 ? degrees + minutes / 60 : nil
        }
        guard var latitude = angle(b[0 ..< 7], degreeDigits: 2), var longitude = angle(b[9 ..< 17], degreeDigits: 3), latitude <= 90, longitude <= 180 else { return nil }
        switch b[7] {
        case UInt8(ascii: "N"), UInt8(ascii: "n"): break
        case UInt8(ascii: "S"), UInt8(ascii: "s"): latitude = -latitude
        default: return nil
        }
        switch b[17] {
        case UInt8(ascii: "E"), UInt8(ascii: "e"): break
        case UInt8(ascii: "W"), UInt8(ascii: "w"): longitude = -longitude
        default: return nil
        }
        guard (0x21 ... 0x7E).contains(b[8]), (0x21 ... 0x7E).contains(b[18]) else { return nil }
        var report = APRSReport(kind: .position)
        report.position = Position(latitude: latitude, longitude: longitude, hiddenDigits: hidden)
        report.symbol = string([b[8], b[18]])
        report.takeComment(s.dropFirst(19), courseAllowed: true)
        return report
    }

    /// "/5L!!<*e7>7P[comment": base 91, four characters an angle.
    private static func compressedPosition(_ s: ArraySlice<UInt8>) -> APRSReport? {
        let b = Array(s.prefix(13))
        guard b.count == 13, [0x2F, 0x5C].contains(b[0]) || (0x41 ... 0x5A).contains(b[0]) || (0x61 ... 0x6A).contains(b[0]),
              b[1 ... 8].allSatisfy({ (0x21 ... 0x7B).contains($0) }), (0x21 ... 0x7E).contains(b[9]) else { return nil }
        func value(_ r: Range<Int>) -> Double { b[r].reduce(0) { $0 * 91 + Double($1 - 33) } }
        let latitude = 90 - value(1 ..< 5) / 380_926, longitude = -180 + value(5 ..< 9) / 190_463
        guard abs(latitude) <= 90, abs(longitude) <= 180 else { return nil }
        var report = APRSReport(kind: .position)
        report.position = Position(latitude: latitude, longitude: longitude)
        // Small letters stand for a digit laid over the symbol.
        let table = (0x61 ... 0x6A).contains(b[0]) ? b[0] - 0x61 + 0x30 : b[0]
        report.symbol = string([table, b[9]])
        if (0x21 ... 0x7B).contains(b[10]), (0x21 ... 0x7B).contains(b[11]), (0x21 ... 0x7E).contains(b[12]) {
            let c = Int(b[10]) - 33, v = Int(b[11]) - 33, how = Int(b[12]) - 33
            if how & 0x18 == 0x10 {
                report.altitudeFeet = Int(pow(1.002, Double(c * 91 + v)).rounded())
            } else if c < 90, b[9] != UInt8(ascii: "_") {
                report.course = c == 0 ? 360 : c * 4
                report.speedKnots = pow(1.08, Double(v)) - 1
            } else if c < 90 {
                report.weather = Weather(windDirection: c * 4, windSpeed: Int(((pow(1.08, Double(v)) - 1) * 1.150_78).rounded()))
            }
        }
        report.takeComment(s.dropFirst(13), courseAllowed: false)
        return report
    }

    /// Takes the course, speed, altitude and weather out of a comment.
    private mutating func takeComment(_ s: ArraySlice<UInt8>, courseAllowed: Bool) {
        var rest = s
        let start = Array(s.prefix(7))
        func number(_ r: Range<Int>) -> Int? { Int(Self.string(start[r])) }
        let pair = start.count == 7 && start[3] == UInt8(ascii: "/")
        if symbol?.last == "_" {
            var wind: (Int?, Int?) = (weather?.windDirection, weather?.windSpeed)
            if courseAllowed, pair {
                wind = (number(0 ..< 3), number(4 ..< 7))
                rest = rest.dropFirst(7)
            }
            let (found, left) = Self.weather(rest, wind: wind)
            if !found.isEmpty {
                kind = .weather
                weather = found
                rest = left
            }
        } else if courseAllowed, pair, let c = number(0 ..< 3), let v = number(4 ..< 7), c <= 360 {
            if c > 0 {
                course = c
                speedKnots = Double(v)
            }
            rest = rest.dropFirst(7)
        }
        if let found = Equipment(rest[...]) {
            equipment = found
            rest = rest.dropFirst(found.code.utf8.count)
        }
        var comment = Self.string(rest)
        if let mark = comment.range(of: "/A="), let end = comment.index(mark.upperBound, offsetBy: 6, limitedBy: comment.endIndex),
           let feet = Int(comment[mark.upperBound ..< end]) {
            altitudeFeet = feet
            comment.removeSubrange(mark.lowerBound ..< end)
        }
        text = Self.withoutTelemetry(comment)
    }

    /// Without "|ss11223344|", telemetry in base 91 that means nothing to a reader.
    private static func withoutTelemetry(_ comment: String) -> String {
        let b = Array(comment.utf8)
        guard let last = b.lastIndex(of: UInt8(ascii: "|")), let first = b[..<last].lastIndex(of: UInt8(ascii: "|")),
              [4, 6, 8, 10, 12, 14].contains(last - first - 1), b[(first + 1) ..< last].allSatisfy({ (0x21 ... 0x7B).contains($0) }) else { return comment }
        return string(b[..<first] + b[(last + 1)...])
    }

    /// "g005t077r000p000P000h50b09900" and the like.
    private static func weather(_ s: ArraySlice<UInt8>, wind: (Int?, Int?)?) -> (Weather, ArraySlice<UInt8>) {
        var out = Weather(windDirection: wind?.0, windSpeed: wind?.1), rest = s
        let lengths: [Character: Int] = ["c": 3, "s": 3, "g": 3, "t": 3, "r": 3, "p": 3, "P": 3, "h": 2, "b": 5, "L": 3, "l": 3, "#": 3]
        while let c = rest.first, let length = lengths[Character(UnicodeScalar(c))], rest.count > length {
            let field = rest.dropFirst().prefix(length)
            // A field may be blank or dots when there is no sensor.
            guard field.allSatisfy({ isDigit($0) || [0x2E, 0x20, 0x2D].contains($0) }) else { break }
            let value = Int(string(field))
            switch Character(UnicodeScalar(c)) {
            case "c": out.windDirection = value
            case "s": out.windSpeed = value
            case "g": out.windGust = value
            case "t": out.temperature = value
            case "r": out.rainLastHour = value.map { Double($0) / 100 }
            case "h": out.humidity = value.map { $0 == 0 ? 100 : $0 }
            case "b": out.pressure = value.map { Double($0) / 10 }
            default: break
            }
            rest = rest.dropFirst(length + 1)
        }
        return (out, rest)
    }

    private static func object(_ s: ArraySlice<UInt8>) -> APRSReport? {
        guard s.count > 17 else { return nil }
        let mark = s[s.startIndex + 9]
        guard mark == UInt8(ascii: "*") || mark == UInt8(ascii: "_"), isTime(s.dropFirst(10).prefix(7)), var report = position(s.dropFirst(17)) else { return nil }
        if report.kind == .position { report.kind = .object }
        report.name = clean(string(s.prefix(9)))
        report.isRemoved = mark == UInt8(ascii: "_")
        return report
    }

    private static func item(_ s: ArraySlice<UInt8>) -> APRSReport? {
        guard let end = s.prefix(10).firstIndex(where: { $0 == UInt8(ascii: "!") || $0 == UInt8(ascii: "_") }), end - s.startIndex >= 3,
              var report = position(s[(end + 1)...]) else { return nil }
        if report.kind == .position { report.kind = .item }
        report.name = clean(string(s[..<end]))
        report.isRemoved = s[end] == UInt8(ascii: "_")
        return report
    }

    private static func message(_ s: ArraySlice<UInt8>) -> APRSReport? {
        guard s.count >= 10, s[s.startIndex + 9] == UInt8(ascii: ":") else { return nil }
        let to = clean(string(s.prefix(9)))
        var text = string(s.dropFirst(10))
        for start in ["PARM.", "UNIT.", "EQNS.", "BITS."] where text.hasPrefix(start) { return APRSReport(kind: .telemetry, text: text) }
        var report = APRSReport(kind: to.hasPrefix("BLN") || to.hasPrefix("NWS") ? .bulletin : .message)
        report.addressee = to
        if let mark = text.lastIndex(of: "{"), text.distance(from: mark, to: text.endIndex) <= 9 {
            report.messageNumber = clean(String(text[text.index(after: mark)...]))
            text = String(text[..<mark])
        }
        report.text = text
        return report
    }

    /// Mic-E, which hand-held and mobile radios send: latitude in the
    /// destination, the rest in nine odd bytes.
    private static func micE(_ s: ArraySlice<UInt8>, destination: String) -> APRSReport? {
        let to = Array(destination.utf8), b = Array(s.prefix(8))
        guard to.count == 6, b.count == 8, b[0 ... 5].allSatisfy({ (0x1C ... 0x7F).contains($0) }),
              (0x21 ... 0x7E).contains(b[6]), (0x21 ... 0x7E).contains(b[7]) else { return nil }
        var digits: [Int] = [], hidden = 0
        for c in to {
            switch c {
            case 0x30 ... 0x39: digits.append(Int(c) - 0x30)
            case 0x41 ... 0x4A: digits.append(Int(c) - 0x41)
            case 0x50 ... 0x59: digits.append(Int(c) - 0x50)
            case 0x4B, 0x4C, 0x5A:
                hidden += 1
                digits.append(hidden == 1 ? 5 : 0)
            default: return nil
            }
        }
        // The last three hold flags beside the digit; the first three, the radio's status.
        let north = to[3] >= 0x50, farther = to[4] >= 0x50, west = to[5] >= 0x50
        let minutes = Double(digits[2] * 10 + digits[3]) + Double(digits[4] * 10 + digits[5]) / 100
        let latitude = Double(digits[0] * 10 + digits[1]) + minutes / 60
        var degrees = Int(b[0]) - 28 + (farther ? 100 : 0)
        if (180 ... 189).contains(degrees) { degrees -= 80 } else if (190 ... 199).contains(degrees) { degrees -= 190 }
        var whole = Int(b[1]) - 28
        if whole >= 60 { whole -= 60 }
        let longitude = Double(degrees) + (Double(whole) + Double(Int(b[2]) - 28) / 100) / 60
        guard minutes < 60, latitude <= 90, (0 ... 180).contains(longitude) else { return nil }
        var report = APRSReport(kind: .position)
        report.position = Position(latitude: north ? latitude : -latitude, longitude: west ? -longitude : longitude, hiddenDigits: min(hidden, 4))
        report.symbol = string([b[7], b[6]])
        var speed = (Int(b[3]) - 28) * 10 + (Int(b[4]) - 28) / 10, course = (Int(b[4]) - 28) % 10 * 100 + Int(b[5]) - 28
        if speed >= 800 { speed -= 800 }
        if course >= 400 { course -= 400 }
        if (1 ... 360).contains(course) {
            report.course = course
            report.speedKnots = Double(speed)
        }
        let bits = to.prefix(3).map { $0 >= 0x50 ? 2 : $0 >= 0x41 ? 1 : 0 }
        let code = bits.reduce(0) { $0 * 2 + ($1 > 0 ? 1 : 0) }
        // Custom meanings (letters A to K) are the sender's own.
        if code == 0 || !bits.contains(1) {
            report.micEStatus = ["Emergency", "Priority", "Special", "Committed", "Returning", "In service", "En route", "Off duty"][code]
        }
        var rest = Array(s.dropFirst(8))
        // Some radios end the packet with a carriage return, after their make.
        while let last = rest.last, last < 0x20 { rest.removeLast() }
        // A radio's make: one byte before the text, and one or two after it.
        if let first = rest.first, [0x20, 0x3E, 0x5D, 0x60, 0x27].contains(first) {
            rest.removeFirst()
            rest.removeLast(makeLength(rest, after: first))
        }
        if rest.count >= 4, rest[3] == UInt8(ascii: "}") {
            let digits = rest[0 ... 2]
            if digits.allSatisfy({ (0x21 ... 0x7B).contains($0) }) {
                let meters = digits.reduce(0) { $0 * 91 + Int($1) - 33 } - 10_000
                report.altitudeFeet = Int((Double(meters) / 0.3048).rounded())
                rest.removeFirst(4)
            } else if digits.contains(where: { !(0x20 ... 0x7E).contains($0) }) {
                // An altitude the sender garbled: no height can be read, and it is no text either.
                rest.removeFirst(4)
            }
        }
        report.text = withoutTelemetry(string(rest))
        return report
    }

    /// How many bytes at the end of a Mic-E text name the radio, by the byte
    /// before the text. An ending that is not known stays in the text.
    private static func makeLength(_ text: [UInt8], after type: UInt8) -> Int {
        guard let last = text.last else { return 0 }
        switch type {
        case UInt8(ascii: ">"): return [UInt8(ascii: "="), UInt8(ascii: "^"), UInt8(ascii: "&")].contains(last) ? 1 : 0
        case UInt8(ascii: "]"): return last == UInt8(ascii: "=") ? 1 : 0
        case UInt8(ascii: "`"), UInt8(ascii: "'"):
            guard text.count >= 2 else { return 0 }
            let make = text[text.count - 2]
            if make == UInt8(ascii: "_"), (0x20 ... 0x7E).contains(last) { return 2 }
            // Bars also stand around telemetry; one left without its pair belongs there.
            if make == UInt8(ascii: "|"), text.filter({ $0 == make }).count % 2 == 0 { return 0 }
            return ["(5", "(8", "|3", "|4", ":4", ":8"].contains { Array($0.utf8) == [make, last] } ? 2 : 0
        default: return 0
        }
    }

    /// Raw GPS sentences that hold a position, with a checksum that fits.
    private static func nmea(_ s: String) -> APRSReport? {
        let line = s.prefix { !$0.isNewline }
        let body = line.dropFirst().prefix { $0 != "*" }
        if let star = line.firstIndex(of: "*") {
            guard let sent = UInt8(line[line.index(after: star)...].prefix(2), radix: 16), body.utf8.reduce(0, ^) == sent else { return nil }
        }
        let f = body.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        guard let name = f.first, name.count == 5 else { return nil }
        let at: Int
        switch name.suffix(3) {
        case "RMC" where f.count > 8 && f[2] == "A": at = 3
        case "GGA" where f.count > 9 && f[6] != "0": at = 2
        default: return nil
        }
        func angle(_ text: String, _ side: String) -> Double? {
            guard let value = Double(text), value >= 0 else { return nil }
            let degrees = (value / 100).rounded(.down)
            return (degrees + (value - degrees * 100) / 60) * (side == "S" || side == "W" ? -1 : 1)
        }
        guard let latitude = angle(f[at], f[at + 1]), let longitude = angle(f[at + 2], f[at + 3]), abs(latitude) <= 90, abs(longitude) <= 180 else { return nil }
        var report = APRSReport(kind: .position)
        report.position = Position(latitude: latitude, longitude: longitude)
        if at == 3 {
            report.speedKnots = Double(f[7])
            report.course = Double(f[8]).map { Int($0.rounded()) }
        } else {
            report.altitudeFeet = Double(f[9]).map { Int(($0 / 0.3048).rounded()) }
        }
        return report
    }

    // MARK: Showing

    /// What the symbol stands for, for the common ones.
    public var symbolName: String? {
        guard let symbol, let table = symbol.first, let code = symbol.last else { return nil }
        if table == "/" { return Self.symbols[code] }
        return Self.otherSymbols[code]
    }

    private static let symbols: [Character: String] = [
        "!": "police", "#": "repeater of packets", "$": "phone", "&": "gateway", "'": "small aircraft", "(": "satellite station", "*": "snowmobile",
        "+": "Red Cross", "-": "house", ".": "station", "<": "motorcycle", "=": "train", ">": "car", ";": "campground", "C": "canoe", "E": "eyeball",
        "I": "station", "K": "school", "O": "balloon", "P": "police", "R": "recreational vehicle", "S": "space shuttle", "U": "bus", "X": "helicopter",
        "Y": "yacht", "[": "person", "^": "large aircraft", "_": "weather station", "`": "dish antenna", "a": "ambulance", "b": "bicycle",
        "d": "fire station", "e": "horse", "f": "fire truck", "g": "glider", "h": "hospital", "j": "jeep", "k": "truck", "l": "laptop", "n": "node",
        "o": "emergency operations center", "p": "dog", "r": "repeater", "s": "power boat", "u": "large truck", "v": "van", "y": "house with antenna",
    ]
    private static let otherSymbols: [Character: String] = [
        "!": "emergency", "#": "repeater of packets", "&": "gateway", "-": "house", ">": "car", "^": "aircraft", "_": "weather station", "a": "gateway",
        "k": "sport utility vehicle", "n": "person", "s": "ship", "u": "truck", "v": "van", "K": "handheld radio", "O": "balloon", "S": "satellite",
        "r": "repeater", "'": "crash site", "w": "flooding", "h": "store",
    ]

    /// One line for a reader.
    public var summary: String {
        var parts: [String] = []
        if let original { parts.append("from \(original), passed on by a gateway") }
        if let name { parts.append((kind == .item ? "item " : "object ") + name + (isRemoved ? " (removed)" : "")) }
        if micEStatus == "Emergency" { parts.append("EMERGENCY") }
        switch kind {
        case .message:
            let to = addressee ?? ""
            if text.hasPrefix("ack"), text.count <= 8, !text.contains(" ") { return joined(parts + ["message \(text.dropFirst(3)) received, to \(to)"]) }
            if text.hasPrefix("rej"), text.count <= 8, !text.contains(" ") { return joined(parts + ["message \(text.dropFirst(3)) refused, to \(to)"]) }
            return joined(parts + ["message to \(to): \"\(text)\""])
        case .bulletin: return joined(parts + ["bulletin \(addressee ?? ""): \"\(text)\""])
        case .status: return joined(parts + ["status: \"\(text)\""])
        case .telemetry: return joined(parts + ["telemetry \(text)"])
        case .query: return joined(parts + ["query \(text)"])
        case .capabilities: return joined(parts + ["abilities: \(text)"])
        case .other: return joined(parts + (text.isEmpty ? ["empty packet"] : ["\"\(text)\""]))
        case .position, .object, .item, .weather: break
        }
        if let kind = symbolName { parts.append(kind) }
        if let position {
            let digits = position.hiddenDigits == 0 ? 4 : position.hiddenDigits <= 2 ? 2 : 1
            let place = String(format: "%.\(digits)f° %@, %.\(digits)f° %@", abs(position.latitude), position.latitude < 0 ? "S" : "N",
                               abs(position.longitude), position.longitude < 0 ? "W" : "E")
            parts.append(position.hiddenDigits == 0 ? place : "about " + place)
        }
        if let speedKnots, speedKnots >= 0.5 {
            parts.append("\(Int((speedKnots * 1.150_78).rounded())) mph" + (course.map { " toward \($0)°" } ?? ""))
        }
        if let altitudeFeet { parts.append("altitude \(altitudeFeet) ft") }
        if let weather { parts += weather.parts }
        if let equipment { parts.append("\(equipment.code): \(equipment.text)") }
        if !text.isEmpty { parts.append("\"\(text)\"") }
        return joined(parts)
    }

    private func joined(_ parts: [String]) -> String { parts.joined(separator: ", ") }
}

extension APRSReport.Weather {
    var parts: [String] {
        var out: [String] = []
        if let temperature { out.append("\(temperature) °F") }
        if let humidity { out.append("humidity \(humidity)%") }
        if let windSpeed { out.append("wind \(windSpeed) mph" + (windSpeed > 0 ? windDirection.map { " from \($0)°" } ?? "" : "")) }
        if let windGust, windGust > 0 { out.append("gusts \(windGust) mph") }
        if let rainLastHour, rainLastHour > 0 { out.append(String(format: "rain %.2f in the last hour", rainLastHour).replacingOccurrences(of: " in the", with: " in. in the")) }
        if let pressure { out.append(String(format: "%.1f hPa", pressure)) }
        return out
    }
}

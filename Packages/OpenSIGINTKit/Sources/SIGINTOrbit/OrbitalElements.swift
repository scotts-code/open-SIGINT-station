// open-SIGINT-station: general perturbations (GP) mean elements, read from
// two-line element sets (TLE) or CCSDS Orbit Mean-elements Messages (OMM).
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
//
// The two formats carry the same numbers. OMM is the main format: catalog
// numbers past 69999 cannot be written in a TLE at all (CelesTrak,
// "We will run out of 5-digit catalog numbers"), so newer objects are only
// published as OMM. TLEs are still read, including the Alpha-5 form
// (A0000 = 100000), for older files and pasted elements.

import Foundation

/// One satellite's mean elements at an epoch, in the units the formats use.
/// They only make sense with the SGP4 propagator, which they were fitted for.
public struct OrbitalElements: Sendable, Equatable, Codable {
    public var name: String?
    /// NORAD catalog number.
    public var catalogNumber: Int
    /// International designator (COSPAR ID), such as "1998-067A".
    public var internationalDesignator: String?
    public var classification: String
    public var epochJulian: JulianDate
    /// Revolutions per day.
    public var meanMotionRevsPerDay: Double
    public var eccentricity: Double
    public var inclinationDegrees: Double
    public var raanDegrees: Double
    public var argumentOfPericenterDegrees: Double
    public var meanAnomalyDegrees: Double
    /// Drag term, per Earth radius.
    public var bstar: Double
    /// First and second derivatives of mean motion as published (rev/day^2
    /// and rev/day^3). SGP4 does not use them; kept so elements round-trip.
    public var meanMotionDot: Double
    public var meanMotionDDot: Double
    public var elementSetNumber: Int?
    public var revolutionNumber: Int?

    public init(name: String? = nil, catalogNumber: Int, internationalDesignator: String? = nil,
                classification: String = "U", epochJulian: JulianDate, meanMotionRevsPerDay: Double,
                eccentricity: Double, inclinationDegrees: Double, raanDegrees: Double,
                argumentOfPericenterDegrees: Double, meanAnomalyDegrees: Double, bstar: Double,
                meanMotionDot: Double = 0, meanMotionDDot: Double = 0,
                elementSetNumber: Int? = nil, revolutionNumber: Int? = nil) {
        self.name = name
        self.catalogNumber = catalogNumber
        self.internationalDesignator = internationalDesignator
        self.classification = classification
        self.epochJulian = epochJulian
        self.meanMotionRevsPerDay = meanMotionRevsPerDay
        self.eccentricity = eccentricity
        self.inclinationDegrees = inclinationDegrees
        self.raanDegrees = raanDegrees
        self.argumentOfPericenterDegrees = argumentOfPericenterDegrees
        self.meanAnomalyDegrees = meanAnomalyDegrees
        self.bstar = bstar
        self.meanMotionDot = meanMotionDot
        self.meanMotionDDot = meanMotionDDot
        self.elementSetNumber = elementSetNumber
        self.revolutionNumber = revolutionNumber
    }

    public var epoch: Date { epochJulian.date }

    /// Orbital period in minutes.
    public var periodMinutes: Double { 1440.0 / meanMotionRevsPerDay }

    /// Age of the elements at a date, in days (negative before the epoch).
    public func ageDays(at date: Date) -> Double {
        JulianDate(date).seconds(since: epochJulian) / 86400.0
    }
}

public enum ElementsError: Error, Equatable, CustomStringConvertible {
    case lineTooShort(line: Int)
    case wrongLineNumber(line: Int)
    case badField(String)
    case checksum(line: Int)
    case catalogNumbersDiffer
    case missingField(String)
    case notOMM

    public var description: String {
        switch self {
        case .lineTooShort(let line): return "TLE line \(line) is shorter than 69 characters"
        case .wrongLineNumber(let line): return "TLE line \(line) does not start with \(line)"
        case .badField(let name): return "cannot read the \(name) field"
        case .checksum(let line): return "TLE line \(line) fails its checksum"
        case .catalogNumbersDiffer: return "the two TLE lines are for different catalog numbers"
        case .missingField(let name): return "OMM is missing \(name)"
        case .notOMM: return "not an OMM JSON or CSV document"
        }
    }
}

// MARK: - Two-line element sets

public enum TLE {
    /// Reads a two-line element set. A name line before it (the "three-line"
    /// form) can be passed as `name`. Characters past column 69 are ignored.
    public static func parse(line1 rawLine1: String, line2 rawLine2: String, name: String? = nil,
                             verifyChecksum: Bool = true) throws -> OrbitalElements {
        let l1 = Array(rawLine1.trimmingCharacters(in: CharacterSet(charactersIn: "\r\n")).utf8)
        let l2 = Array(rawLine2.trimmingCharacters(in: CharacterSet(charactersIn: "\r\n")).utf8)
        guard l1.count >= 68 else { throw ElementsError.lineTooShort(line: 1) }
        guard l2.count >= 68 else { throw ElementsError.lineTooShort(line: 2) }
        guard l1[0] == UInt8(ascii: "1") else { throw ElementsError.wrongLineNumber(line: 1) }
        guard l2[0] == UInt8(ascii: "2") else { throw ElementsError.wrongLineNumber(line: 2) }
        if verifyChecksum {
            guard l1.count >= 69, checksum(l1) == digit(l1[68]) else { throw ElementsError.checksum(line: 1) }
            guard l2.count >= 69, checksum(l2) == digit(l2[68]) else { throw ElementsError.checksum(line: 2) }
        }

        // Columns are 1-based in the format description; field(a, b) takes
        // columns a through b.
        func field(_ l: [UInt8], _ a: Int, _ b: Int) -> String {
            let end = min(b, l.count)
            guard a - 1 < end else { return "" }
            return String(decoding: l[(a - 1)..<end], as: UTF8.self).trimmingCharacters(in: .whitespaces)
        }
        func number(_ l: [UInt8], _ a: Int, _ b: Int, _ name: String) throws -> Double {
            let text = field(l, a, b)
            guard let value = Double(text) else { throw ElementsError.badField(name) }
            return value
        }

        let catalog = try decodeCatalogNumber(field(l1, 3, 7))
        guard try decodeCatalogNumber(field(l2, 3, 7)) == catalog else { throw ElementsError.catalogNumbersDiffer }
        let classification = field(l1, 8, 8)
        let designator = field(l1, 10, 17)
        guard let yy = Int(field(l1, 19, 20)) else { throw ElementsError.badField("epoch year") }
        let dayOfYear = try number(l1, 21, 32, "epoch day")
        // Two-digit years: 57 to 99 are 1957 to 1999, 00 to 56 are 2000 to 2056.
        let year = yy < 57 ? yy + 2000 : yy + 1900
        let ndot = Double(field(l1, 34, 43)) ?? 0
        let nddot = (try? impliedDecimal(field(l1, 45, 52))) ?? 0
        let bstar = try impliedDecimal(field(l1, 54, 61))
        let setNumber = Int(field(l1, 65, 68))

        let inclination = try number(l2, 9, 16, "inclination")
        let raan = try number(l2, 18, 25, "right ascension of the ascending node")
        guard let eccDigits = Double("0." + field(l2, 27, 33).replacingOccurrences(of: " ", with: "0")) else {
            throw ElementsError.badField("eccentricity")
        }
        let argp = try number(l2, 35, 42, "argument of perigee")
        let meanAnomaly = try number(l2, 44, 51, "mean anomaly")
        let meanMotion = try number(l2, 53, 63, "mean motion")
        let revNumber = Int(field(l2, 64, 68))

        return OrbitalElements(
            name: name?.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "^0 ", with: "", options: .regularExpression),
            catalogNumber: catalog, internationalDesignator: designator.isEmpty ? nil : designator,
            classification: classification.isEmpty ? "U" : classification,
            epochJulian: JulianDate(year: year, dayOfYear: dayOfYear),
            meanMotionRevsPerDay: meanMotion, eccentricity: eccDigits, inclinationDegrees: inclination,
            raanDegrees: raan, argumentOfPericenterDegrees: argp, meanAnomalyDegrees: meanAnomaly,
            bstar: bstar, meanMotionDot: ndot, meanMotionDDot: nddot,
            elementSetNumber: setNumber, revolutionNumber: revNumber)
    }

    /// Reads every element set in a text of two- or three-line sets. Lines
    /// that are neither are skipped.
    public static func parseAll(_ text: String, verifyChecksum: Bool = true) -> (elements: [OrbitalElements], errors: [ElementsError]) {
        let lines = text.split(whereSeparator: \.isNewline).map(String.init)
        var result: [OrbitalElements] = []
        var errors: [ElementsError] = []
        var i = 0
        while i < lines.count {
            let line = lines[i]
            if line.hasPrefix("1 "), i + 1 < lines.count, lines[i + 1].hasPrefix("2 ") {
                let name = i > 0 && !lines[i - 1].hasPrefix("1 ") && !lines[i - 1].hasPrefix("2 ")
                    && !lines[i - 1].hasPrefix("#") ? lines[i - 1] : nil
                do {
                    result.append(try parse(line1: line, line2: lines[i + 1], name: name, verifyChecksum: verifyChecksum))
                } catch let error as ElementsError {
                    errors.append(error)
                } catch {}
                i += 2
            } else {
                i += 1
            }
        }
        return (result, errors)
    }

    /// The TLE checksum: the sum of the digits of the first 68 columns, with
    /// each minus sign counting 1, modulo 10.
    static func checksum(_ line: [UInt8]) -> Int {
        var sum = 0
        for c in line.prefix(68) {
            if c >= UInt8(ascii: "0") && c <= UInt8(ascii: "9") { sum += Int(c - UInt8(ascii: "0")) }
            if c == UInt8(ascii: "-") { sum += 1 }
        }
        return sum % 10
    }

    private static func digit(_ c: UInt8) -> Int { Int(c) - Int(UInt8(ascii: "0")) }

    /// "12345-4" means 0.12345e-4; a leading sign may come first.
    static func impliedDecimal(_ text: String) throws -> Double {
        var s = text.trimmingCharacters(in: .whitespaces)
        if s.isEmpty { return 0 }
        var sign = 1.0
        if s.hasPrefix("-") { sign = -1; s.removeFirst() } else if s.hasPrefix("+") { s.removeFirst() }
        guard s.count >= 2 else { throw ElementsError.badField("implied decimal") }
        let expText = String(s.suffix(2))
        let mantissaText = String(s.dropLast(2)).trimmingCharacters(in: .whitespaces)
        guard let exponent = Int(expText.replacingOccurrences(of: "+", with: "")),
              let mantissa = Double("0." + mantissaText.replacingOccurrences(of: " ", with: "0")) else {
            throw ElementsError.badField("implied decimal")
        }
        return sign * mantissa * pow(10.0, Double(exponent))
    }

    /// Five characters to a catalog number, including Alpha-5 (a letter for
    /// the ten-thousands, skipping I and O: A0000 is 100000, Z9999 339999).
    public static func decodeCatalogNumber(_ text: String) throws -> Int {
        let s = text.trimmingCharacters(in: .whitespaces)
        if let n = Int(s) { return n }
        guard let first = s.first, first.isLetter, let rest = Int(s.dropFirst()), s.count == 5 else {
            throw ElementsError.badField("catalog number")
        }
        let letters = Array("ABCDEFGHJKLMNPQRSTUVWXYZ")
        guard let index = letters.firstIndex(of: Character(first.uppercased())) else {
            throw ElementsError.badField("catalog number")
        }
        return (index + 10) * 10000 + rest
    }

    /// A catalog number in the five characters a TLE has room for, or nil
    /// when it needs six digits (above 339999).
    public static func encodeCatalogNumber(_ n: Int) -> String? {
        if n < 100000 { return String(format: "%05d", n) }
        let letters = Array("ABCDEFGHJKLMNPQRSTUVWXYZ")
        let index = n / 10000 - 10
        guard index < letters.count else { return nil }
        return String(letters[index]) + String(format: "%04d", n % 10000)
    }
}

// MARK: - OMM (JSON and CSV)

public enum OMM {
    /// Reads an OMM JSON document: an array of objects (CelesTrak's
    /// FORMAT=json) or one object. Numbers may be JSON numbers or strings.
    public static func parseJSON(_ data: Data) throws -> [OrbitalElements] {
        let object = try JSONSerialization.jsonObject(with: data)
        let records: [[String: Any]]
        if let array = object as? [[String: Any]] {
            records = array
        } else if let one = object as? [String: Any] {
            records = [one]
        } else {
            throw ElementsError.notOMM
        }
        return try records.map { record in
            try elements(from: record.mapValues { value -> String in
                if let s = value as? String { return s }
                if let n = value as? NSNumber { return n.stringValue }
                return ""
            })
        }
    }

    /// Reads an OMM CSV document (CelesTrak's FORMAT=csv): a header row of
    /// OMM keyword names, then one row per object.
    public static func parseCSV(_ text: String) throws -> [OrbitalElements] {
        var rows = csvRows(text)
        guard !rows.isEmpty else { return [] }
        let header = rows.removeFirst().map { $0.trimmingCharacters(in: .whitespaces).uppercased() }
        guard header.contains("EPOCH"), header.contains("MEAN_MOTION") else { throw ElementsError.notOMM }
        return try rows.filter { !($0.count == 1 && $0[0].isEmpty) }.map { row in
            var record: [String: String] = [:]
            for (i, key) in header.enumerated() where i < row.count { record[key] = row[i] }
            return try elements(from: record)
        }
    }

    /// Reads JSON, CSV or TLE text, whichever it is.
    public static func parseAny(_ data: Data) throws -> [OrbitalElements] {
        let text = String(decoding: data, as: UTF8.self)
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("[") || trimmed.hasPrefix("{") { return try parseJSON(data) }
        if trimmed.uppercased().hasPrefix("OBJECT_NAME") || trimmed.uppercased().contains("MEAN_MOTION,") {
            return try parseCSV(text)
        }
        let tle = TLE.parseAll(text)
        if tle.elements.isEmpty, let first = tle.errors.first { throw first }
        return tle.elements
    }

    static func elements(from r: [String: String]) throws -> OrbitalElements {
        func string(_ key: String) -> String? {
            guard let v = r[key]?.trimmingCharacters(in: .whitespaces), !v.isEmpty else { return nil }
            return v
        }
        func double(_ key: String) throws -> Double {
            guard let s = string(key) else { throw ElementsError.missingField(key) }
            guard let v = Double(s) else { throw ElementsError.badField(key) }
            return v
        }
        guard let epochText = string("EPOCH") else { throw ElementsError.missingField("EPOCH") }
        guard let catalogText = string("NORAD_CAT_ID"), let catalog = Int(catalogText) else {
            throw ElementsError.missingField("NORAD_CAT_ID")
        }
        return OrbitalElements(
            name: string("OBJECT_NAME"), catalogNumber: catalog,
            internationalDesignator: string("OBJECT_ID"),
            classification: string("CLASSIFICATION_TYPE") ?? "U",
            epochJulian: try parseEpoch(epochText),
            meanMotionRevsPerDay: try double("MEAN_MOTION"),
            eccentricity: try double("ECCENTRICITY"),
            inclinationDegrees: try double("INCLINATION"),
            raanDegrees: try double("RA_OF_ASC_NODE"),
            argumentOfPericenterDegrees: try double("ARG_OF_PERICENTER"),
            meanAnomalyDegrees: try double("MEAN_ANOMALY"),
            bstar: (try? double("BSTAR")) ?? 0,
            meanMotionDot: (try? double("MEAN_MOTION_DOT")) ?? 0,
            meanMotionDDot: (try? double("MEAN_MOTION_DDOT")) ?? 0,
            elementSetNumber: string("ELEMENT_SET_NO").flatMap { Int($0) },
            revolutionNumber: string("REV_AT_EPOCH").flatMap { Int($0) })
    }

    /// "2026-12-20T04:52:48.472320" (UTC, with or without a trailing Z),
    /// kept to the microsecond.
    static func parseEpoch(_ text: String) throws -> JulianDate {
        var s = text.trimmingCharacters(in: .whitespaces)
        if s.hasSuffix("Z") { s.removeLast() }
        let parts = s.split(whereSeparator: { $0 == "T" || $0 == " " })
        guard parts.count == 2 else { throw ElementsError.badField("EPOCH") }
        let date = parts[0].split(separator: "-").compactMap { Int($0) }
        let time = parts[1].split(separator: ":")
        guard date.count == 3, time.count == 3, let h = Int(time[0]), let m = Int(time[1]), let sec = Double(time[2]) else {
            throw ElementsError.badField("EPOCH")
        }
        return JulianDate(year: date[0], month: date[1], day: date[2], hour: h, minute: m, second: sec)
    }

    /// Minimal CSV: commas, double-quoted fields with "" for a quote.
    static func csvRows(_ text: String) -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var quoted = false
        var iterator = text.makeIterator()
        var pending: Character? = nil
        while let c = pending ?? iterator.next() {
            pending = nil
            if quoted {
                if c == "\"" {
                    if let next = iterator.next() {
                        if next == "\"" { field.append("\"") } else { quoted = false; pending = next }
                    } else {
                        quoted = false
                    }
                } else {
                    field.append(c)
                }
            } else if c == "\"" {
                quoted = true
            } else if c == "," {
                row.append(field); field = ""
            } else if c == "\n" || c == "\r\n" || c == "\r" {
                row.append(field); field = ""
                rows.append(row); row = []
            } else {
                field.append(c)
            }
        }
        if !field.isEmpty || !row.isEmpty { row.append(field); rows.append(row) }
        return rows
    }
}

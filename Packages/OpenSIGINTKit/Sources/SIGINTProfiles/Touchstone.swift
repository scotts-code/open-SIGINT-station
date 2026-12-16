// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Reads two-port network data for a chain component: Touchstone `.s2p`
/// files (version 1.x and the common subset of 2.0) and simple CSV tables.
///
/// Touchstone (IBIS Open Forum, "Touchstone File Format Specification",
/// versions 1.1 and 2.0, https://ibis.org): comment lines start with `!`; one option line
/// `# <unit> <parameter> <format> R <ohms>` with unit Hz/kHz/MHz/GHz
/// (default GHz), parameter S (only S is read here), format MA, DB or RI
/// (default MA) and reference R (default 50). Each data point of a two-port
/// file is the frequency then S11, S21, S12, S22 as pairs (eight numbers),
/// which may wrap onto several lines. Version 2.0 adds `[Keyword]` lines; a
/// file with `[Two-Port Data Order] 12_21` swaps S21 and S12.
public enum NetworkDataImport {
    public enum ImportError: LocalizedError, Equatable {
        case notTwoPort(Int)
        case notOnePort(Int)
        case unsupportedParameter(String)
        case malformed(String)
        case empty

        public var errorDescription: String? {
            switch self {
            case .notTwoPort(1):
                return "This is a one-port (.s1p) file: it describes a match, not a part in the chain. Import it under Calibration > Antenna as the antenna's match or the chain's input match."
            case .notTwoPort(let ports): return "The file describes \(ports) ports; only two-port (.s2p) data can be used for a chain component."
            case .notOnePort(let ports):
                return "The file describes \(ports) ports; a match needs one-port (.s1p) data. A two-port (.s2p) sweep of a cable or filter goes on its component instead."
            case .unsupportedParameter(let p): return "The file holds \(p)-parameters; only S-parameters are supported."
            case .malformed(let why): return "The file could not be read: \(why)."
            case .empty: return "The file holds no data points."
            }
        }
    }

    /// The option line and keywords of a Touchstone file, with every data
    /// number in order.
    struct Parsed {
        var unitScale = 1e9
        var format = "MA"
        var reference = 50.0
        var ports: Int?
        var order21First = true
        var numbers: [Double] = []
    }

    /// Reads the header and data numbers of any Touchstone file. Option
    /// tokens may be separated by spaces or tabs and are case-insensitive
    /// (NanoVNA-Saver writes `# HZ S RI R 50`, NanoVNA-App `# Hz S RI R 50`).
    static func parse(_ text: String) throws -> Parsed {
        var parsed = Parsed()
        var sawOptions = false
        for rawLine in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            var line = String(rawLine)
            if let bang = line.firstIndex(of: "!") { line = String(line[..<bang]) }
            line = line.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if line.hasPrefix("[") {
                let lower = line.lowercased()
                if lower.hasPrefix("[number of ports]") {
                    let value = line.split(separator: "]").last.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
                    parsed.ports = Int(value) ?? parsed.ports
                } else if lower.hasPrefix("[two-port data order]") {
                    parsed.order21First = !lower.contains("12_21")
                }
                continue
            }
            if line.hasPrefix("#") {
                guard !sawOptions else { continue } // only the first option line counts
                sawOptions = true
                let tokens = line.dropFirst().split(whereSeparator: { $0 == " " || $0 == "\t" }).map { $0.uppercased() }
                var i = 0
                while i < tokens.count {
                    let t = tokens[i]
                    switch t {
                    case "HZ": parsed.unitScale = 1
                    case "KHZ": parsed.unitScale = 1e3
                    case "MHZ": parsed.unitScale = 1e6
                    case "GHZ": parsed.unitScale = 1e9
                    case "S": break
                    case "Y", "Z", "H", "G": throw ImportError.unsupportedParameter(t)
                    case "MA", "DB", "RI": parsed.format = t
                    case "R":
                        if i + 1 < tokens.count, let r = Double(tokens[i + 1]) { parsed.reference = r; i += 1 }
                    default: break
                    }
                    i += 1
                }
                continue
            }
            for token in line.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "," }) {
                guard let value = Double(token) else { throw ImportError.malformed("\"\(token)\" is not a number") }
                parsed.numbers.append(value)
            }
        }
        return parsed
    }

    /// Parses a Touchstone two-port file into a measured response (S21 as
    /// gain, S11 as input return loss, both in dB; S21's phase is kept for
    /// group delay but not applied to the spectrum).
    public static func touchstone(_ text: String, fileName: String? = nil) throws -> MeasuredResponse {
        let parsed = try parse(text)
        let ports = parsed.ports ?? 2
        guard ports == 2 else { throw ImportError.notTwoPort(ports) }
        let numbers = parsed.numbers
        guard !numbers.isEmpty else { throw ImportError.empty }
        guard numbers.count % 9 == 0 else {
            throw ImportError.malformed("\(numbers.count) numbers do not make whole two-port points of 9 values")
        }

        var gain: [FrequencyPoint] = []
        var phase: [FrequencyPoint] = []
        var match: [FrequencyPoint] = []
        var index = 0
        while index < numbers.count {
            let f = numbers[index] * parsed.unitScale
            let first = Self.complex(numbers[index + 3], numbers[index + 4], format: parsed.format)
            let second = Self.complex(numbers[index + 5], numbers[index + 6], format: parsed.format)
            let s21 = parsed.order21First ? first : second
            let s21Pair = parsed.order21First ? (numbers[index + 3], numbers[index + 4]) : (numbers[index + 5], numbers[index + 6])
            gain.append(FrequencyPoint(frequencyHz: f, value: Self.decibels(s21Pair.0, s21Pair.1, format: parsed.format)))
            phase.append(FrequencyPoint(frequencyHz: f, value: s21.phaseDegrees))
            match.append(FrequencyPoint(frequencyHz: f, value: Self.decibels(numbers[index + 1], numbers[index + 2], format: parsed.format)))
            index += 9
        }
        var response = MeasuredResponse(source: .touchstone, fileName: fileName, gainDB: gain, inputReturnDB: match,
                                        referenceOhms: parsed.reference)
        response.gainPhaseDegrees = phase.sorted { $0.frequencyHz < $1.frequencyHz }
        return response
    }

    /// Parses a Touchstone one-port file (`.s1p`): the reflection
    /// coefficient S11 of an antenna or of a port, as measured by a NanoVNA
    /// on its CH0 (S11) port.
    public static func onePort(_ text: String, fileName: String? = nil) throws -> PortMatch {
        let parsed = try parse(text)
        if let ports = parsed.ports, ports != 1 { throw ImportError.notOnePort(ports) }
        let numbers = parsed.numbers
        guard !numbers.isEmpty else { throw ImportError.empty }
        if numbers.count % 3 != 0 {
            // A two-port file opened as a one-port one.
            if numbers.count % 9 == 0 { throw ImportError.notOnePort(2) }
            throw ImportError.malformed("\(numbers.count) numbers do not make whole one-port points of 3 values")
        }
        // Frequencies rise through a file; if every third number does not,
        // this is two-port data (nine numbers a point) and not one-port.
        var previous = -Double.infinity
        var stride = 0
        while stride < numbers.count {
            guard numbers[stride] > previous else {
                if numbers.count % 9 == 0 { throw ImportError.notOnePort(2) }
                throw ImportError.malformed("the frequencies do not rise")
            }
            previous = numbers[stride]
            stride += 3
        }
        var points: [ReflectionPoint] = []
        var index = 0
        while index < numbers.count {
            let gamma = Self.complex(numbers[index + 1], numbers[index + 2], format: parsed.format)
            points.append(ReflectionPoint(frequencyHz: numbers[index] * parsed.unitScale, real: gamma.re, imaginary: gamma.im))
            index += 3
        }
        return PortMatch(fileName: fileName, points: points, referenceOhms: parsed.reference)
    }

    /// A complex value from a Touchstone pair in the file's format.
    static func complex(_ first: Double, _ second: Double, format: String) -> Complex {
        switch format {
        case "RI": return Complex(re: first, im: second)
        case "DB": return Complex(magnitude: Foundation.pow(10, first / 20), degrees: second)
        default: return Complex(magnitude: first, degrees: second)
        }
    }

    /// A complex value as dB magnitude, from a Touchstone pair.
    static func decibels(_ first: Double, _ second: Double, format: String) -> Double {
        format == "DB" ? first : complex(first, second, format: format).decibels
    }

    /// Parses a CSV table: frequency, gain in dB, and optionally noise
    /// figure in dB. A header row is skipped; frequency units come from the
    /// header ("MHz", "kHz", "GHz") or `frequencyScale` (default hertz).
    /// Commas, semicolons or tabs separate the columns.
    public static func csv(_ text: String, fileName: String? = nil, frequencyScale: Double? = nil) throws -> MeasuredResponse {
        var scale = frequencyScale ?? 1
        var gain: [FrequencyPoint] = []
        var noise: [FrequencyPoint] = []
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix("!") { continue }
            let cells = line.split(whereSeparator: { $0 == "," || $0 == ";" || $0 == "\t" })
                .map { $0.trimmingCharacters(in: .whitespaces) }
            guard cells.count >= 2 else { throw ImportError.malformed("each row needs a frequency and a gain") }
            guard let f = Double(cells[0]), let g = Double(cells[1]) else {
                if gain.isEmpty {
                    let header = cells[0].lowercased()
                    if frequencyScale == nil {
                        if header.contains("ghz") { scale = 1e9 } else if header.contains("mhz") { scale = 1e6 } else if header.contains("khz") { scale = 1e3 }
                    }
                    continue
                }
                throw ImportError.malformed("\"\(line)\" is not a row of numbers")
            }
            gain.append(FrequencyPoint(frequencyHz: f * scale, value: g))
            if cells.count >= 3, let nf = Double(cells[2]) { noise.append(FrequencyPoint(frequencyHz: f * scale, value: nf)) }
        }
        guard !gain.isEmpty else { throw ImportError.empty }
        return MeasuredResponse(source: .csv, fileName: fileName, gainDB: gain, noiseFigureDB: noise.isEmpty ? nil : noise)
    }

    /// Picks the parser from a file name's extension (`.s2p` or `.csv`).
    public static func load(_ text: String, fileName: String) throws -> MeasuredResponse {
        let ext = (fileName as NSString).pathExtension.lowercased()
        if ext.hasPrefix("s"), ext.hasSuffix("p"), let n = Int(ext.dropFirst().dropLast()), n != 2 {
            throw ImportError.notTwoPort(n)
        }
        return ext == "s2p" || ext == "ts" ? try touchstone(text, fileName: fileName) : try csv(text, fileName: fileName)
    }
}

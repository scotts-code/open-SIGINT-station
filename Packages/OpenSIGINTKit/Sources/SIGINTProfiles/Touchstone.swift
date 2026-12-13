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
        case unsupportedParameter(String)
        case malformed(String)
        case empty

        public var errorDescription: String? {
            switch self {
            case .notTwoPort(let ports): return "The file describes \(ports) ports; only two-port (.s2p) data can be used for a chain component."
            case .unsupportedParameter(let p): return "The file holds \(p)-parameters; only S-parameters are supported."
            case .malformed(let why): return "The file could not be read: \(why)."
            case .empty: return "The file holds no data points."
            }
        }
    }

    /// Parses a Touchstone two-port file into a measured response (S21 as
    /// gain, S11 as input return loss, both in dB).
    public static func touchstone(_ text: String, fileName: String? = nil) throws -> MeasuredResponse {
        var unitScale = 1e9
        var format = "MA"
        var reference = 50.0
        var ports = 2
        var order21First = true
        var numbers: [Double] = []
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
                    ports = Int(value) ?? ports
                } else if lower.hasPrefix("[two-port data order]") {
                    order21First = !lower.contains("12_21")
                }
                continue
            }
            if line.hasPrefix("#") {
                guard !sawOptions else { continue } // only the first option line counts
                sawOptions = true
                let tokens = line.dropFirst().split(separator: " ", omittingEmptySubsequences: true).map { $0.uppercased() }
                var i = 0
                while i < tokens.count {
                    let t = tokens[i]
                    switch t {
                    case "HZ": unitScale = 1
                    case "KHZ": unitScale = 1e3
                    case "MHZ": unitScale = 1e6
                    case "GHZ": unitScale = 1e9
                    case "S": break
                    case "Y", "Z", "H", "G": throw ImportError.unsupportedParameter(t)
                    case "MA", "DB", "RI": format = t
                    case "R":
                        if i + 1 < tokens.count, let r = Double(tokens[i + 1]) { reference = r; i += 1 }
                    default: break
                    }
                    i += 1
                }
                continue
            }
            for token in line.split(whereSeparator: { $0 == " " || $0 == "\t" }) {
                guard let value = Double(token) else { throw ImportError.malformed("\"\(token)\" is not a number") }
                numbers.append(value)
            }
        }
        guard ports == 2 else { throw ImportError.notTwoPort(ports) }
        guard !numbers.isEmpty else { throw ImportError.empty }
        guard numbers.count % 9 == 0 else {
            throw ImportError.malformed("\(numbers.count) numbers do not make whole two-port points of 9 values")
        }

        var gain: [FrequencyPoint] = []
        var match: [FrequencyPoint] = []
        var index = 0
        while index < numbers.count {
            let f = numbers[index] * unitScale
            let s11 = Self.decibels(numbers[index + 1], numbers[index + 2], format: format)
            let a = Self.decibels(numbers[index + 3], numbers[index + 4], format: format)
            let b = Self.decibels(numbers[index + 5], numbers[index + 6], format: format)
            gain.append(FrequencyPoint(frequencyHz: f, value: order21First ? a : b))
            match.append(FrequencyPoint(frequencyHz: f, value: s11))
            index += 9
        }
        return MeasuredResponse(source: .touchstone, fileName: fileName, gainDB: gain, inputReturnDB: match, referenceOhms: reference)
    }

    /// A complex value as dB magnitude, from a Touchstone pair.
    static func decibels(_ first: Double, _ second: Double, format: String) -> Double {
        switch format {
        case "DB": return first
        case "RI":
            let magnitude = (first * first + second * second).squareRoot()
            return 20 * Foundation.log10(max(magnitude, 1e-15))
        default: return 20 * Foundation.log10(max(abs(first), 1e-15))
        }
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

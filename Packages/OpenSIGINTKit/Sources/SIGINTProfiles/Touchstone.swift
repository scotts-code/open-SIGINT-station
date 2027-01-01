// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// Reads network data for chain components and matches: Touchstone files
/// of any port count (version 1.x and 2.0) and simple CSV tables. The
/// Touchstone reader itself is in `TouchstoneReader.swift`.
public enum NetworkDataImport {
    public enum ImportError: LocalizedError, Equatable {
        case notTwoPort(Int)
        case notOnePort(Int)
        case needsPortChoice(Int)
        case unsupportedParameter(String)
        case malformed(String)
        case empty

        public var errorDescription: String? {
            switch self {
            case .notTwoPort(1):
                return "This is a one-port (.s1p) file: it describes a match, not a part in the chain. Import it under Receiver > Calibration > Antenna as the antenna's match or the chain's input match."
            case .notTwoPort(let ports): return "The file describes \(ports) ports; a chain component needs two-port (.s2p) data, or two ports chosen from a larger file."
            case .notOnePort(let ports):
                return "The file describes \(ports) ports; a match needs one-port (.s1p) data. A two-port (.s2p) sweep of a cable or filter goes on its component instead."
            case .needsPortChoice(let ports):
                return "The file describes \(ports) ports. Choose the port that faces the antenna and the one that faces the receiver."
            case .unsupportedParameter(let p): return "The file holds \(p)-parameters; only S, Z and Y parameters are supported."
            case .malformed(let why): return "The file could not be read: \(why)."
            case .empty: return "The file holds no data points."
            }
        }
    }

    /// Parses a Touchstone two-port file into a measured response (S21 as
    /// gain, S11 as input return loss, both in dB), keeping the complex
    /// S-parameters for the chain's cascade and any noise parameters.
    ///
    /// A file with more ports (`.s3p`, `.s4p`: a splitter, diplexer or
    /// coupler) needs `ports`: which port faces the antenna and which the
    /// receiver. The other ports are taken as terminated in their reference
    /// impedance, the way the file was measured.
    public static func touchstone(_ text: String, fileName: String? = nil, ports: (input: Int, output: Int)? = nil,
                                  portCountHint: Int? = nil) throws -> MeasuredResponse {
        let hint = portCountHint ?? fileName.flatMap(Self.portCount(fromFileName:)) ?? 2
        let data = try network(text, portCountHint: hint)
        let pair: (input: Int, output: Int)
        if let ports {
            guard (1...data.ports).contains(ports.input), (1...data.ports).contains(ports.output), ports.input != ports.output else {
                throw ImportError.malformed("ports \(ports.input) and \(ports.output) are not two different ports of a \(data.ports)-port file")
            }
            pair = ports
        } else {
            if data.ports == 1 { throw ImportError.notTwoPort(1) }
            guard data.ports == 2 else { throw ImportError.needsPortChoice(data.ports) }
            pair = (1, 2)
        }
        let points = try data.twoPort(input: pair.input, output: pair.output)
        var response = MeasuredResponse(source: .touchstone, fileName: fileName,
                                        gainDB: points.map { FrequencyPoint(frequencyHz: $0.frequencyHz, value: $0.s.s21.decibels) },
                                        inputReturnDB: points.map { FrequencyPoint(frequencyHz: $0.frequencyHz, value: $0.s.s11.decibels) },
                                        referenceOhms: 50)
        response.gainPhaseDegrees = points.map { FrequencyPoint(frequencyHz: $0.frequencyHz, value: $0.s.s21.phaseDegrees) }
        response.sParameters = points
        if !data.noise.isEmpty, data.ports == 2, pair == (1, 2) {
            response.noiseParameters = data.noise
            response.noiseFigureDB = data.noise.map {
                FrequencyPoint(frequencyHz: $0.frequencyHz, value: $0.noiseFigureDB(source: .zero, referenceOhms: 50))
            }
        }
        if data.ports > 2 { response.ports = [pair.input, pair.output] }
        return response
    }

    /// The number of ports named by a Touchstone 1.x extension (`.s2p` is
    /// 2), nil for any other name.
    public static func portCount(fromFileName name: String) -> Int? {
        let ext = (name as NSString).pathExtension.lowercased()
        guard ext.hasPrefix("s"), ext.hasSuffix("p"), ext.count >= 3 else { return nil }
        return Int(ext.dropFirst().dropLast())
    }

    /// The number of ports a Touchstone file holds, for asking which two to
    /// use before importing it.
    public static func portCount(_ text: String, fileName: String?) throws -> Int {
        try network(text, portCountHint: fileName.flatMap(portCount(fromFileName:)) ?? 2).ports
    }

    /// Parses a Touchstone one-port file (`.s1p`): the reflection
    /// coefficient S11 of an antenna or of a port, as measured by a NanoVNA
    /// on its CH0 (S11) port.
    public static func onePort(_ text: String, fileName: String? = nil) throws -> PortMatch {
        let data: NetworkData
        do {
            data = try network(text, portCountHint: 1)
        } catch ImportError.malformed(let why) {
            // A two-port file opened as a one-port one usually fails here:
            // its frequencies do not rise every three numbers.
            if (try? network(text, portCountHint: 2)) != nil { throw ImportError.notOnePort(2) }
            throw ImportError.malformed(why)
        }
        guard data.ports == 1 else { throw ImportError.notOnePort(data.ports) }
        let reference = data.referenceOhms.first ?? 50
        var points: [ReflectionPoint] = []
        for (f, matrix) in zip(data.frequenciesHz, data.matrices) {
            var gamma = matrix[0]
            if abs(reference - 50) > 1e-9 {
                // Into 50 ohms, which the rest of the chain uses.
                gamma = ComplexMatrix.renormalized(ComplexMatrix(size: 1, elements: [gamma]), from: [reference], to: [50])?.elements[0] ?? gamma
            }
            points.append(ReflectionPoint(frequencyHz: f, real: gamma.re, imaginary: gamma.im))
        }
        return PortMatch(fileName: fileName, points: points, referenceOhms: 50)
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

    /// Picks the parser from a file name's extension (`.s2p`, `.s3p`,
    /// `.s4p`, `.ts` or `.csv`). `ports` picks two ports of a file with more.
    public static func load(_ text: String, fileName: String, ports: (input: Int, output: Int)? = nil) throws -> MeasuredResponse {
        let ext = (fileName as NSString).pathExtension.lowercased()
        if let n = portCount(fromFileName: fileName) {
            if n == 1 { throw ImportError.notTwoPort(1) }
            return try touchstone(text, fileName: fileName, ports: ports, portCountHint: n)
        }
        return ext == "ts" ? try touchstone(text, fileName: fileName, ports: ports) : try csv(text, fileName: fileName)
    }
}

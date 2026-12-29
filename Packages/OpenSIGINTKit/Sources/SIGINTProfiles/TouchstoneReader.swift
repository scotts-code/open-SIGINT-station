// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// Everything a Touchstone file holds: an N-port S-matrix per frequency
/// (converted from Z or Y if the file holds those), the reference
/// impedance of each port, and the noise parameters of a two-port.
public struct NetworkData: Sendable, Equatable {
    public var ports: Int
    public var frequenciesHz: [Double]
    /// One row-major `ports` x `ports` S-matrix per frequency.
    public var matrices: [[Complex]]
    /// Reference impedance of each port, in ohms.
    public var referenceOhms: [Double]
    public var noise: [NoiseParameterPoint]

    /// Two ports as a two-port, renormalized to 50 ohms: S11 is the input
    /// port's reflection, S21 the transmission from input to output. The
    /// other ports stay terminated in their reference impedance.
    public func twoPort(input: Int, output: Int) throws -> [TwoPortPoint] {
        let i = input - 1
        let o = output - 1
        var result: [TwoPortPoint] = []
        for (f, m) in zip(frequenciesHz, matrices) {
            var sub = ComplexMatrix(size: 2, elements: [m[i * ports + i], m[i * ports + o], m[o * ports + i], m[o * ports + o]])
            let refs = [referenceOhms[i], referenceOhms[o]]
            if refs.contains(where: { abs($0 - 50) > 1e-9 }) {
                guard let renormalized = ComplexMatrix.renormalized(sub, from: refs, to: [50, 50]) else {
                    throw NetworkDataImport.ImportError.malformed("the data at \(f) Hz cannot be referred to 50 ohms")
                }
                sub = renormalized
            }
            result.append(TwoPortPoint(frequencyHz: f, s: TwoPortS(s11: sub[0, 0], s21: sub[1, 0], s12: sub[0, 1], s22: sub[1, 1])))
        }
        return result
    }
}

extension NetworkDataImport {
    /// Reads any Touchstone file (IBIS Open Forum, "Touchstone File Format
    /// Specification", versions 1.1 and 2.0, https://ibis.org).
    ///
    /// * Comments start with `!`. The option line is
    ///   `# <unit> <parameter> <format> R <ohms>`: unit Hz, kHz, MHz or GHz
    ///   (default GHz); parameter S, Y or Z (default S; H and G are refused);
    ///   format MA, DB or RI (default MA); reference R (default 50).
    ///   Tokens are case-insensitive.
    /// * Version 1.x has no port count inside the file: it comes from the
    ///   extension (`portCountHint`). Two-port rows are S11 S21 S12 S22;
    ///   three ports and up are the matrix row by row. Values wrap freely
    ///   over lines. In 1.x, Z and Y values are normalized to R.
    /// * A two-port file may end with a noise block: rows of frequency,
    ///   minimum noise figure (dB), optimum source reflection (magnitude
    ///   and angle) and effective noise resistance normalized to R. In 1.x
    ///   it starts where the frequency stops rising; in 2.0 at
    ///   `[Noise Data]`.
    /// * Version 2.0 keywords read: `[Version]`, `[Number of Ports]`,
    ///   `[Two-Port Data Order]`, `[Number of Frequencies]`, `[Reference]`
    ///   (one impedance per port), `[Matrix Format]` (Full, Lower or Upper),
    ///   `[Network Data]`, `[Noise Data]`, `[End]`. Mixed-mode data is
    ///   refused. In 2.0, Z and Y values are in ohms and siemens.
    public static func network(_ text: String, portCountHint: Int = 2) throws -> NetworkData {
        var unitScale = 1e9
        var parameter = "S"
        var format = "MA"
        var optionReference = 50.0
        var version2 = false
        var ports: Int?
        var order21First = true
        var matrixFormat = "FULL"
        var references: [Double] = []
        var readingReference = false
        var inNoise = false
        var ended = false

        var networkNumbers: [Double] = []
        // Noise rows, five numbers each, kept by line.
        var noiseRows: [[Double]] = []
        // For 1.x: where the frequencies stop rising.
        var dataLines: [[Double]] = []
        var sawOptions = false

        for rawLine in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            if ended { break }
            var line = String(rawLine)
            if let bang = line.firstIndex(of: "!") { line = String(line[..<bang]) }
            line = line.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if line.hasPrefix("[") {
                readingReference = false
                guard let close = line.firstIndex(of: "]") else { throw ImportError.malformed("\"\(line)\" is not a keyword") }
                let keyword = line[line.index(after: line.startIndex)..<close].lowercased()
                let value = line[line.index(after: close)...].trimmingCharacters(in: .whitespaces)
                switch keyword {
                case "version":
                    version2 = (Double(value) ?? 1) >= 2
                case "number of ports":
                    ports = Int(value)
                case "two-port data order":
                    order21First = !value.contains("12_21")
                case "reference":
                    references = value.split(whereSeparator: { $0 == " " || $0 == "\t" }).compactMap { Double($0) }
                    readingReference = true
                case "matrix format":
                    matrixFormat = value.uppercased()
                case "mixed-mode order":
                    throw ImportError.unsupportedParameter("mixed-mode")
                case "noise data":
                    inNoise = true
                case "end":
                    ended = true
                default:
                    break // [Network Data], [Number of Frequencies], [Begin Information] and others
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
                    case "HZ": unitScale = 1
                    case "KHZ": unitScale = 1e3
                    case "MHZ": unitScale = 1e6
                    case "GHZ": unitScale = 1e9
                    case "S", "Y", "Z": parameter = t
                    case "H", "G": throw ImportError.unsupportedParameter(t)
                    case "MA", "DB", "RI": format = t
                    case "R":
                        if i + 1 < tokens.count, let r = Double(tokens[i + 1]) { optionReference = r; i += 1 }
                    default: break
                    }
                    i += 1
                }
                continue
            }
            var numbers: [Double] = []
            for token in line.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "," }) {
                guard let value = Double(token) else { throw ImportError.malformed("\"\(token)\" is not a number") }
                numbers.append(value)
            }
            if readingReference {
                // [Reference] values may continue on the next lines.
                references += numbers
                if references.count >= (ports ?? portCountHint) { readingReference = false }
                continue
            }
            if inNoise { noiseRows.append(numbers) } else { dataLines.append(numbers) }
        }

        let n = ports ?? portCountHint
        guard n >= 1 else { throw ImportError.malformed("the port count is \(n)") }
        // Numbers per frequency point.
        let valuesPerMatrix: Int
        switch matrixFormat {
        case "LOWER", "UPPER": valuesPerMatrix = n * (n + 1) / 2
        default: valuesPerMatrix = n * n
        }
        let perPoint = 1 + 2 * valuesPerMatrix

        // Split network data from a 1.x noise block: at the start of a point,
        // a frequency that does not rise begins the noise rows.
        var previousFrequency = -Double.infinity
        var pending = 0
        var lineIndex = 0
        while lineIndex < dataLines.count {
            let row = dataLines[lineIndex]
            if pending == 0, n == 2, let f = row.first, f <= previousFrequency, !version2 {
                noiseRows += dataLines[lineIndex...]
                break
            }
            var k = 0
            while k < row.count {
                if pending == 0 {
                    guard row[k] > previousFrequency else { throw ImportError.malformed("the frequencies do not rise") }
                    previousFrequency = row[k]
                }
                networkNumbers.append(row[k])
                pending = (pending + 1) % perPoint
                k += 1
            }
            lineIndex += 1
        }
        guard !networkNumbers.isEmpty else { throw ImportError.empty }
        guard networkNumbers.count % perPoint == 0 else {
            throw ImportError.malformed("\(networkNumbers.count) numbers do not make whole \(n)-port points of \(perPoint) values")
        }

        let reference = references.count >= n ? Array(references.prefix(n)) : Array(repeating: optionReference, count: n)
        guard reference.allSatisfy({ $0 > 0 }) else { throw ImportError.malformed("a reference impedance is not positive") }

        var frequencies: [Double] = []
        var matrices: [[Complex]] = []
        var index = 0
        while index < networkNumbers.count {
            frequencies.append(networkNumbers[index] * unitScale)
            var values: [Complex] = []
            for v in 0..<valuesPerMatrix {
                values.append(complex(networkNumbers[index + 1 + 2 * v], networkNumbers[index + 2 + 2 * v], format: format))
            }
            var m = Array(repeating: Complex.zero, count: n * n)
            switch matrixFormat {
            case "LOWER", "UPPER":
                var v = 0
                for row in 0..<n {
                    let columns = matrixFormat == "LOWER" ? Array(0...row) : Array(row..<n)
                    for column in columns {
                        m[row * n + column] = values[v]
                        m[column * n + row] = values[v]
                        v += 1
                    }
                }
            default:
                if n == 2 {
                    // Two-port order S11, S21, S12, S22 unless [Two-Port Data Order] 12_21.
                    m[0] = values[0]
                    m[2] = order21First ? values[1] : values[2]
                    m[1] = order21First ? values[2] : values[1]
                    m[3] = values[3]
                } else {
                    m = values
                }
            }
            if parameter != "S" {
                var matrix = ComplexMatrix(size: n, elements: m)
                if !version2 {
                    // 1.x: Z and Y are normalized to R.
                    let r = reference[0]
                    matrix.elements = matrix.elements.map { parameter == "Z" ? r * $0 : (1 / r) * $0 }
                }
                if parameter == "Y" {
                    guard let z = matrix.inverse else {
                        throw ImportError.malformed("the Y matrix at \(frequencies.last ?? 0) Hz cannot be inverted")
                    }
                    matrix = z
                }
                guard let s = ComplexMatrix.sFromZ(matrix, reference: reference) else {
                    throw ImportError.malformed("the Z matrix at \(frequencies.last ?? 0) Hz cannot be turned into S-parameters")
                }
                m = s.elements
            }
            matrices.append(m)
            index += perPoint
        }

        var noise: [NoiseParameterPoint] = []
        if n == 2 {
            let flat = noiseRows.flatMap { $0 }
            guard flat.count % 5 == 0 else {
                throw ImportError.malformed("the noise data has \(flat.count) numbers, not whole rows of 5")
            }
            var k = 0
            while k < flat.count {
                // The optimum source reflection is always magnitude and angle;
                // Rn is normalized to the reference impedance.
                noise.append(NoiseParameterPoint(frequencyHz: flat[k] * unitScale, minimumNoiseFigureDB: flat[k + 1],
                                                 optimumSource: Complex(magnitude: flat[k + 2], degrees: flat[k + 3]),
                                                 noiseResistanceOhms: flat[k + 4] * reference[0]))
                k += 5
            }
        }
        return NetworkData(ports: n, frequenciesHz: frequencies, matrices: matrices, referenceOhms: reference, noise: noise)
    }
}

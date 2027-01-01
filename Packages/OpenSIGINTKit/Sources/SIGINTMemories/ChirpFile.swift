// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// CHIRP's CSV files, read and written from the column layout alone.
public enum ChirpFile {
    /// The columns, in CHIRP's order.
    public static let columns = [
        "Location", "Name", "Frequency", "Duplex", "Offset", "Tone", "rToneFreq", "cToneFreq", "DtcsCode", "DtcsPolarity", "RxDtcsCode",
        "CrossMode", "Mode", "TStep", "Skip", "Power", "Comment", "URCALL", "RPT1CALL", "RPT2CALL", "DVCODE",
    ]
    /// What CHIRP writes in a column nobody set.
    static let standard = [
        "rToneFreq": "88.5", "cToneFreq": "88.5", "DtcsCode": "023", "DtcsPolarity": "NN", "RxDtcsCode": "023", "CrossMode": "Tone->Tone",
        "TStep": "5.00",
    ]
    /// Columns a `Station` holds as properties of its own.
    private static let ownColumns: Set<String> = ["location", "name", "frequency", "comment"]

    static func read(_ data: Data) throws -> StationFile {
        // A zero byte means it isn't text at all.
        guard !data.prefix(4_096).contains(0), let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            throw StationFile.Problem.unknownKind
        }
        var rows = CSV.rows(text)
        guard let header = rows.first.map({ $0.map { $0.trimmingCharacters(in: .whitespaces) } }), header.count > 1 else {
            throw StationFile.Problem.unknownKind
        }
        rows.removeFirst()
        let lowered = header.map { $0.lowercased() }
        let missing = ["Name", "Frequency"].filter { !lowered.contains($0.lowercased()) }
        guard missing.isEmpty else { throw StationFile.Problem.missingColumns(missing) }

        // CHIRP's own spelling where it has one.
        let spelling = Dictionary(uniqueKeysWithValues: columns.map { ($0.lowercased(), $0) })
        var stations: [ImportedStation] = []
        var unread = 0
        for row in rows where row.contains(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) {
            var values: [String: String] = [:]
            for (name, value) in zip(lowered, row) where values[name] == nil { values[name] = value.trimmingCharacters(in: .whitespaces) }
            guard let mhz = number(values["frequency"]), mhz > 0, mhz < 1e6 else {
                // CHIRP writes some empty channels with no frequency.
                if values["frequency"]?.isEmpty == false, number(values["frequency"]) != 0 { unread += 1 }
                continue
            }
            let hertz = (mhz * 1e6).rounded()
            let modeName = values["mode"] ?? ""
            let mode = RadioMode.settle(named: modeName, known: RadioMode.id(chirp: modeName), at: hertz)
            var fields: [String: String] = [:]
            for (index, name) in lowered.enumerated() where !ownColumns.contains(name) {
                if let value = values[name], !value.isEmpty { fields[spelling[name] ?? header[index]] = value }
            }
            let station = Station(name: values["name"] ?? "", frequencyHz: hertz, mode: mode.id,
                                  shiftHz: shift(duplex: values["duplex"] ?? "", offset: number(values["offset"]) ?? 0, hertz: hertz),
                                  comment: values["comment"] ?? "", fields: fields)
            stations.append(ImportedStation(id: stations.count, station: station, question: mode.question))
        }
        let notes = unread == 0 ? [] : [unread == 1 ? "1 row has no usable frequency and was left out."
                                                    : "\(unread) rows have no usable frequency and were left out."]
        return StationFile(kind: "CHIRP file", stations: stations, notes: notes)
    }

    private static func number(_ text: String?) -> Double? {
        text.flatMap { Double($0) }.flatMap { $0.isFinite ? $0 : nil }
    }

    /// Hz from the receive to the transmit frequency. With a blank Duplex
    /// the offset column means nothing; "split" gives the transmit frequency.
    private static func shift(duplex: String, offset: Double, hertz: Double) -> Double {
        switch duplex {
        case "+": return (offset * 1e6).rounded()
        case "-": return -(offset * 1e6).rounded()
        case "split": return offset > 0 ? (offset * 1e6).rounded() - hertz : 0
        default: return 0
        }
    }

    /// A CHIRP file of `stations`, numbered from 1.
    public static func write(_ stations: [Station]) -> Data {
        var lines = [columns.joined(separator: ",")]
        for (index, station) in stations.enumerated() {
            var values = standard.merging(station.fields) { $1 }
            values["Location"] = String(index + 1)
            values["Name"] = station.name
            values["Frequency"] = mhz(station.frequencyHz)
            values["Comment"] = station.comment
            if station.shiftHz != 0 {
                // Further apart than any repeater shift: two frequencies.
                let isSplit = station.fields["Duplex"] == "split" || abs(station.shiftHz) >= 50e6
                values["Duplex"] = isSplit ? "split" : station.shiftHz > 0 ? "+" : "-"
                values["Offset"] = mhz(isSplit ? station.frequencyHz + station.shiftHz : abs(station.shiftHz))
            } else {
                // "off" (no transmitting) stays as it was.
                if station.fields["Duplex"] != "off" { values["Duplex"] = "" }
                values["Offset"] = station.fields["Offset"] ?? mhz(0)
            }
            // The file's own name for the mode, unless the user changed it.
            let original = station.fields["Mode"] ?? ""
            let known = RadioMode.id(chirp: original)
            values["Mode"] = !original.isEmpty && (known == station.mode || known == nil) ? original : RadioMode.chirp(station.mode)
            lines.append(columns.map { CSV.field(values[$0] ?? "") }.joined(separator: ","))
        }
        return Data((lines.joined(separator: "\r\n") + "\r\n").utf8)
    }

    private static func mhz(_ hertz: Double) -> String {
        String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), hertz / 1e6)
    }
}

/// Comma-separated values with quotes (RFC 4180).
enum CSV {
    static func rows(_ text: String) -> [[String]] {
        var rows: [[String]] = [], row: [String] = [], field = ""
        var quoted = false, pendingQuote = false
        func endRow() {
            row.append(field)
            rows.append(row)
            row = []
            field = ""
        }
        // By scalar: "\r\n" is a single Character.
        for scalar in text.unicodeScalars {
            if scalar == "\u{FEFF}" && rows.isEmpty && row.isEmpty && field.isEmpty { continue }
            if quoted {
                if pendingQuote {
                    pendingQuote = false
                    if scalar == "\"" {
                        field.unicodeScalars.append(scalar)
                        continue
                    }
                    quoted = false
                } else if scalar == "\"" {
                    pendingQuote = true
                    continue
                } else {
                    field.unicodeScalars.append(scalar)
                    continue
                }
            }
            switch scalar {
            case "\"" where field.isEmpty: quoted = true
            case ",":
                row.append(field)
                field = ""
            case "\r": break
            case "\n": endRow()
            default: field.unicodeScalars.append(scalar)
            }
        }
        if !field.isEmpty || !row.isEmpty { endRow() }
        return rows
    }

    static func field(_ value: String) -> String {
        guard value.contains(where: { $0 == "," || $0 == "\"" || $0.isNewline }) else { return value }
        return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}

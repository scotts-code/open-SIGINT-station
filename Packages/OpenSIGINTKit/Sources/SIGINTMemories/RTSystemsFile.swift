// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// RT Systems' radio files (.VX8, .ID51, .ID5100, .TMD710G and others),
/// worked out from files of four radios by three makers. All begin with "^"
/// and the radio's name, and hold one 295-byte record per memory channel.
/// What differs between radios is the number of channels, the banks and the
/// codes for the shift's direction, which is taken from the two frequencies
/// instead.
///
/// The layout isn't published, so everything read is checked, and a file
/// that doesn't fit is refused rather than half read.
enum RTSystemsFile {
    /// Radios whose files the reader was checked with.
    private static let checkedRadios: Set<String> = ["Yaesu VX-8", "Icom D51", "Kenwood TM-D710G"]
    private static let recordsStart = 0x5F
    private static let recordSize = 295
    private static let countOffset = 0x34

    /// Offsets in a record. Numbers are little-endian, text is UTF-16.
    private enum Field {
        static let receive = 0, transmit = 4, mode = 13, name = 14 ..< 42, toneMode = 44, tone = 45, toneSquelch = 46
        static let bankBits = 56, bankIndex = 61, nameTail = 85 ..< 131, comment = 132 ..< 290
    }

    /// Where a radio's file says which bank a memory is in.
    private enum Banks {
        /// One bit per bank: a memory can be in several (Yaesu).
        case bits(names: Int, count: Int)
        /// One bank at most (Icom). The names were not found for every radio.
        case index(names: Int?, count: Int)
    }

    static func isOne(_ data: Data) -> Bool {
        let head = [UInt8](data.prefix(0x24))
        guard head.count == 0x24, head[0] == UInt8(ascii: "^"), let end = head.firstIndex(of: 0), end > 3 else { return false }
        return head[..<end].allSatisfy { (0x20 ... 0x7E).contains($0) }
    }

    static func read(_ data: Data) throws -> StationFile {
        let bytes = [UInt8](data)
        let radio = String(decoding: bytes[1...].prefix { $0 != 0 }, as: UTF8.self)
        guard bytes.count > recordsStart, word(bytes, countOffset - 4) == recordsStart - 1 else { throw StationFile.Problem.damaged("no channel table") }
        let count = word(bytes, countOffset)
        guard count > 0, count <= 10_000, recordsStart + count * recordSize <= bytes.count else {
            throw StationFile.Problem.damaged("\(count) channels")
        }
        let layout = bankLayout(radio: radio, channels: count)
        let names = bankNames(layout, in: bytes)
        var stations: [ImportedStation] = []
        var unknownTones = 0
        var leftToRadio = 0
        for channel in 0 ..< count {
            let start = recordsStart + channel * recordSize
            let receive = word(bytes, start + Field.receive)
            guard receive != 0 else { continue }
            let transmit = word(bytes, start + Field.transmit)
            guard (10_000 ... 3_000_000_000).contains(receive), transmit == 0 || (10_000 ... 3_000_000_000).contains(transmit) else {
                throw StationFile.Problem.damaged("channel \(channel + 1) has no usable frequency")
            }
            guard let name = text(bytes, start, Field.name), let tail = text(bytes, start, Field.nameTail),
                  let comment = text(bytes, start, Field.comment) else {
                throw StationFile.Problem.damaged("channel \(channel + 1) has no readable name")
            }
            let hertz = Double(receive)
            let chirpMode = modeName(bytes[start + Field.mode])
            let settled = RadioMode.settle(named: chirpMode, known: RadioMode.id(chirp: chirpMode), at: hertz)
            // No mode at all: the radio picks it. Said once, not for each.
            let isLeftToRadio = chirpMode.isEmpty
            if isLeftToRadio { leftToRadio += 1 }
            var fields = isLeftToRadio ? [:] : ["Mode": chirpMode]
            let toneMode = bytes[start + Field.toneMode]
            let sent = toneText(bytes[start + Field.tone]), wanted = toneText(bytes[start + Field.toneSquelch])
            if toneMode != 0 {
                // Both kept even where the setting isn't known.
                fields["rToneFreq"] = sent
                fields["cToneFreq"] = wanted
                if toneMode == 1, sent != nil, wanted != nil {
                    fields["Tone"] = "Tone"
                } else {
                    unknownTones += 1
                    fields[Station.unreadToneField] = "transmit \(sent ?? "?") Hz, receive \(wanted ?? "?") Hz"
                }
            }
            let station = Station(name: (name + tail).trimmingCharacters(in: .whitespaces), frequencyHz: hertz, mode: settled.id,
                                  shiftHz: transmit == 0 ? 0 : Double(transmit) - hertz,
                                  comment: comment.trimmingCharacters(in: .whitespaces), fields: fields)
            stations.append(ImportedStation(id: stations.count, station: station,
                                            banks: bankNumbers(layout, bytes, start).map { names[$0] ?? fallbackName($0, layout) },
                                            question: isLeftToRadio ? nil : settled.question))
        }
        var notes: [String] = []
        if !checkedRadios.contains(radio) { notes.append("The app hasn't been checked with files for this radio. Look the stations over.") }
        if stations.contains(where: { !$0.banks.isEmpty }), names.isEmpty {
            notes.append("The bank names could not be found in this file, so the banks have letters.")
        }
        if leftToRadio > 0 {
            notes.append("The file leaves the mode of \(leftToRadio) of the stations to the radio. They get the usual mode for their frequency.")
        }
        if unknownTones > 0 { notes.append("The app doesn't know the kind of tone setting of \(unknownTones) of the stations. Each says so, and an export leaves their tones off.") }
        return StationFile(kind: "RT Systems file for \(radio)", stations: stations, notes: notes)
    }

    // MARK: Parts

    private static func bankLayout(radio: String, channels: Int) -> Banks? {
        switch (radio, channels) {
        case ("Yaesu VX-8", _): return .bits(names: 0x52B3C, count: 24)
        // The same name stands in files for the ID-51 and the ID-5100.
        case ("Icom D51", 500): return .index(names: 0x68F0C, count: 26)
        case ("Icom D51", _): return .index(names: nil, count: 26)
        default: return nil
        }
    }

    private static func bankNumbers(_ banks: Banks?, _ bytes: [UInt8], _ record: Int) -> [Int] {
        switch banks {
        case .bits(_, let count):
            let bits = word(bytes, record + Field.bankBits)
            return (0 ..< count).filter { bits >> $0 & 1 == 1 }
        case .index(_, let count):
            let index = Int(bytes[record + Field.bankIndex])
            return index < count ? [index] : []
        case nil: return []
        }
    }

    /// Names in 17-byte places, filled up with zeros. Empty when they aren't
    /// where they should be.
    private static func bankNames(_ banks: Banks?, in bytes: [UInt8]) -> [Int: String] {
        let start: Int, count: Int
        switch banks {
        case .bits(let names, let number): (start, count) = (names, number)
        case .index(let names?, let number): (start, count) = (names, number)
        default: return [:]
        }
        guard start + count * 17 <= bytes.count else { return [:] }
        var names: [Int: String] = [:]
        for index in 0 ..< count {
            let place = bytes[(start + index * 17) ..< (start + (index + 1) * 17)]
            let name = place.prefix { $0 != 0 }
            guard name.count < 17, name.allSatisfy({ (0x20 ... 0x7E).contains($0) }), place.dropFirst(name.count).allSatisfy({ $0 == 0 }) else {
                return [:]
            }
            let trimmed = String(decoding: name, as: UTF8.self).trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty { names[index] = trimmed }
        }
        return names
    }

    private static func fallbackName(_ index: Int, _ banks: Banks?) -> String {
        if case .index = banks, index < 26 { return "Bank " + String(UnicodeScalar(UInt8(ascii: "A") + UInt8(index))) }
        return "Bank \(index + 1)"
    }

    /// CHIRP's name for a mode code; empty when the code isn't known.
    private static func modeName(_ code: UInt8) -> String {
        switch code {
        case 0: return "FM"
        case 1: return "AM"
        case 13: return "DV"
        default: return ""
        }
    }

    /// The 50 standard access tones (CTCSS), Hz.
    private static let tones = [
        "67.0", "69.3", "71.9", "74.4", "77.0", "79.7", "82.5", "85.4", "88.5", "91.5", "94.8", "97.4", "100.0", "103.5", "107.2", "110.9", "114.8",
        "118.8", "123.0", "127.3", "131.8", "136.5", "141.3", "146.2", "151.4", "156.7", "159.8", "162.2", "165.5", "167.9", "171.3", "173.8",
        "177.3", "179.9", "183.5", "186.2", "189.9", "192.8", "196.6", "199.5", "203.5", "206.5", "210.7", "218.1", "225.7", "229.1", "233.6",
        "241.8", "250.3", "254.1",
    ]

    private static func toneText(_ index: UInt8) -> String? { Int(index) < tones.count ? tones[Int(index)] : nil }

    private static func word(_ bytes: [UInt8], _ offset: Int) -> Int {
        guard offset + 4 <= bytes.count else { return 0 }
        return Int(bytes[offset]) | Int(bytes[offset + 1]) << 8 | Int(bytes[offset + 2]) << 16 | Int(bytes[offset + 3]) << 24
    }

    /// The text up to the first zero, or nil when it holds something no
    /// name has: then the record isn't what it was taken for.
    private static func text(_ bytes: [UInt8], _ record: Int, _ range: Range<Int>) -> String? {
        var units: [UInt16] = []
        for offset in stride(from: record + range.lowerBound, to: record + range.upperBound - 1, by: 2) {
            let unit = UInt16(bytes[offset]) | UInt16(bytes[offset + 1]) << 8
            if unit == 0 { break }
            guard unit >= 0x20, unit < 0x2500 else { return nil }
            units.append(unit)
        }
        return String(decoding: units, as: UTF16.self)
    }
}

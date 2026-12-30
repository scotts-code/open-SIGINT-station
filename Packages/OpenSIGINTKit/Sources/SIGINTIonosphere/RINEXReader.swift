// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// Reads GNSS observation files: RINEX 2, 3 and 4, plain, Hatanaka
/// compressed (CRINEX 1 and 3) or gzipped. RINEX is the text format every
/// reference station archive and most receiver boards' tools write.
///
/// Written from the format descriptions: RINEX 2.11 (Gurtner and Estey,
/// 2007), RINEX 4.00 (IGS/RTCM, 2021), and Y. Hatanaka, "A Compression
/// Format and Tools for GNSS Observation Data" (Bulletin of the Geographical
/// Survey Institute 55, 2008).
public enum RINEXReader {
    /// The most text to unpack, 1 GB: a day at one second is about 250 MB.
    static let limit = 1 << 30

    public static func read(contentsOf url: URL) throws -> GNSSObservations {
        if let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > limit { throw GNSSFileError.tooLarge }
        return try read(Data(contentsOf: url))
    }

    public static func read(_ data: Data) throws -> GNSSObservations {
        var bytes = [UInt8](data)
        if bytes.starts(with: [0x1F, 0x9D]) { throw GNSSFileError.oldCompression }
        if Gzip.isGzip(bytes) {
            do {
                bytes = try Gzip.unpack(bytes, limit: limit)
            } catch Gzip.Failure.tooLarge {
                throw GNSSFileError.tooLarge
            } catch {
                throw GNSSFileError.damagedArchive
            }
        }
        var parser = RINEXParser(bytes: bytes)
        return try parser.parse()
    }
}

/// One line's bytes, reading as spaces past its end: RINEX writers trim them.
struct RINEXLine {
    let bytes: ArraySlice<UInt8>

    var count: Int { bytes.count }

    subscript(_ column: Int) -> UInt8 {
        let i = bytes.startIndex + column
        return i < bytes.endIndex ? bytes[i] : 0x20
    }

    func text(_ from: Int, _ to: Int) -> String {
        let a = min(bytes.startIndex + from, bytes.endIndex), b = min(bytes.startIndex + to, bytes.endIndex)
        return String(decoding: bytes[a ..< b], as: UTF8.self)
    }

    func trimmed(_ from: Int, _ to: Int) -> String { text(from, to).trimmingCharacters(in: .whitespaces) }

    /// A blank or malformed field is nil.
    func integer(_ from: Int, _ to: Int) -> Int? {
        var value = 0, digits = 0, negative = false
        for column in from ..< to {
            let c = self[column]
            if c >= 0x30, c <= 0x39 {
                value = value * 10 + Int(c - 0x30)
                digits += 1
                if digits > 17 { return nil }
            } else if c == 0x2D, digits == 0 {
                negative = true
            } else if c != 0x20 {
                return nil
            }
        }
        return digits == 0 ? nil : (negative ? -value : value)
    }

    /// Fixed-point text such as "133927681.983", exact to the last digit a
    /// Double can hold.
    func decimal(_ from: Int, _ to: Int) -> Double? {
        var value = 0, digits = 0, negative = false
        var scale = 1.0, inFraction = false
        for column in from ..< to {
            let c = self[column]
            if c >= 0x30, c <= 0x39 {
                value = value * 10 + Int(c - 0x30)
                digits += 1
                if inFraction { scale *= 10 }
                if digits > 17 { return nil }
            } else if c == 0x2E {
                inFraction = true
            } else if c == 0x2D, digits == 0 {
                negative = true
            } else if c != 0x20 {
                return nil
            }
        }
        guard digits > 0 else { return nil }
        let result = Double(value) / scale
        return negative ? -result : result
    }
}

struct RINEXParser {
    let bytes: [UInt8]
    private var position = 0
    private var lineNumber = 0

    // Header.
    private var version = 0.0
    private var compression = 0 // CRINEX major version, 0 when plain
    private var defaultSystem: Character = "G"
    private var timeSystem: String?
    private var types: [Character: [Column]] = [:]
    /// RINEX 2 has one list for every system.
    private var commonTypes: [Column] = []
    private var glonassChannels: [Int: Int] = [:]
    private var notes: [String] = []

    private var buffers: [GNSSSatellite: Buffer] = [:]

    init(bytes: [UInt8]) { self.bytes = bytes }

    /// One observation type: what it is and which band it is on.
    private struct Column {
        enum Kind { case phase, code, signal, other }
        var kind: Kind
        var band: Character

        /// "L1", "P2" or "S1" in RINEX 2; "L1C", "C2W" or "S5Q" from 3 on.
        init(_ name: Substring) {
            let first = name.first ?? " "
            band = name.dropFirst().first ?? " "
            switch first {
            case "L": kind = .phase
            case "C", "P": kind = .code
            case "S": kind = .signal
            default: kind = .other
            }
        }
    }

    private struct Buffer {
        var times: [Double] = []
        var columns: [[Double]]
        var lost: [[Bool]]

        mutating func append(_ time: Double, _ values: [Double], _ lostFlags: [Bool]) {
            times.append(time)
            for i in values.indices {
                columns[i].append(values[i])
                lost[i].append(lostFlags[i])
            }
        }
    }

    // MARK: Lines

    private mutating func nextLine() -> RINEXLine? {
        guard position < bytes.count else { return nil }
        let start = position
        while position < bytes.count, bytes[position] != 0x0A { position += 1 }
        var end = position
        if position < bytes.count { position += 1 }
        if end > start, bytes[end - 1] == 0x0D { end -= 1 }
        lineNumber += 1
        return RINEXLine(bytes: bytes[start ..< end])
    }

    private mutating func requireLine() throws -> RINEXLine {
        guard let line = nextLine() else { throw GNSSFileError.damaged(line: lineNumber) }
        return line
    }

    private func damaged() -> GNSSFileError { .damaged(line: lineNumber) }

    // MARK: Reading

    mutating func parse() throws -> GNSSObservations {
        try readHeader()
        do {
            if compression > 0 { try readCompressed() } else { try readPlain() }
        } catch let error as GNSSFileError {
            // A download cut short still holds good hours.
            guard case .damaged(let line) = error, !buffers.isEmpty else { throw error }
            notes.append("The file is damaged or cut short near line \(line). Everything before that is shown.")
        }
        return try finish()
    }

    private mutating func readHeader() throws {
        guard var line = nextLine() else { throw GNSSFileError.notObservations }
        if line.text(60, 80).hasPrefix("CRINEX VERS") {
            compression = Int(line.decimal(0, 9) ?? 0)
            guard compression == 1 || compression == 3 else { throw GNSSFileError.unsupported("its Hatanaka compression version is unknown") }
            _ = nextLine()
            line = try requireLine()
        }
        guard line.text(60, 80).hasPrefix("RINEX VERSION") else { throw GNSSFileError.notObservations }
        guard line[20] == UInt8(ascii: "O") else { throw GNSSFileError.navigationFile }
        version = line.decimal(0, 9) ?? 0
        guard version >= 2, version < 5 else { throw GNSSFileError.unsupported("RINEX version \(version) is unknown") }
        let system = Character(UnicodeScalar(line[40]))
        if system != " ", system != "M" { defaultSystem = system }

        var currentSystem: Character = " "
        while true {
            line = try requireLine()
            let label = line.trimmed(60, 80)
            switch label {
            case "END OF HEADER":
                if version < 3 ? commonTypes.isEmpty : types.isEmpty { throw GNSSFileError.notObservations }
                return
            case "# / TYPES OF OBSERV":
                for name in line.text(6, 60).split(separator: " ") { commonTypes.append(Column(name)) }
            case "SYS / # / OBS TYPES":
                if line[0] != 0x20 { currentSystem = Character(UnicodeScalar(line[0])) }
                for name in line.text(6, 60).split(separator: " ") { types[currentSystem, default: []].append(Column(name)) }
            case "TIME OF FIRST OBS":
                let name = line.trimmed(48, 51)
                if !name.isEmpty { timeSystem = name }
            case "GLONASS SLOT / FRQ #":
                for i in 0 ..< 8 {
                    if line[4 + 7 * i] == UInt8(ascii: "R"), let slot = line.integer(5 + 7 * i, 7 + 7 * i), let k = line.integer(8 + 7 * i, 10 + 7 * i) {
                        glonassChannels[slot] = k
                    }
                }
            case "WAVELENGTH FACT L1/2":
                if (line.integer(0, 6) ?? 1) > 1 || (line.integer(6, 12) ?? 1) > 1 {
                    throw GNSSFileError.unsupported("its receiver counted half cycles, as receivers from the 1990s did")
                }
            case "SYS / SCALE FACTOR":
                if (line.integer(2, 6) ?? 1) > 1 { throw GNSSFileError.unsupported("its values use scale factors") }
            default:
                break
            }
        }
    }

    private func columns(for system: Character) -> [Column] { version < 3 ? commonTypes : types[system] ?? [] }

    private struct Epoch {
        var time: Double
        var flag: Int
        var count: Int
    }

    /// The epoch line of either version, already rebuilt when compressed.
    private func epoch(_ line: RINEXLine) -> Epoch? {
        let modern = version >= 3
        let shift = modern ? 3 : 0
        guard let flag = line.integer(28 + shift, 29 + shift), let count = line.integer(29 + shift, 32 + shift), count >= 0 else { return nil }
        if flag > 1 { return Epoch(time: .nan, flag: flag, count: count) }
        guard var year = modern ? line.integer(2, 6) : line.integer(1, 3), let month = line.integer(4 + shift, 6 + shift),
              let day = line.integer(7 + shift, 9 + shift), let hour = line.integer(10 + shift, 12 + shift),
              let minute = line.integer(13 + shift, 15 + shift), let second = line.decimal(15 + shift, 26 + shift),
              (1 ... 12).contains(month), (1 ... 31).contains(day) else { return nil }
        if !modern { year += year < 80 ? 2_000 : 1_900 }
        let days = Self.daysSince1970(year: year, month: month, day: day)
        let time = Double(days * 86_400 + hour * 3_600 + minute * 60) + second
        return Epoch(time: time, flag: flag, count: count)
    }

    /// Civil date to days (H. Hinnant, "chrono-Compatible Low-Level Date Algorithms").
    static func daysSince1970(year: Int, month: Int, day: Int) -> Int {
        let y = month <= 2 ? year - 1 : year
        let era = y / 400, yearOfEra = y - era * 400
        let dayOfYear = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        return era * 146_097 + yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear - 719_468
    }

    private func satellite(_ line: RINEXLine, at column: Int) -> GNSSSatellite? {
        guard let number = line.integer(column + 1, column + 3), number > 0 else { return nil }
        let letter = line[column]
        return GNSSSatellite(system: letter == 0x20 ? defaultSystem : Character(UnicodeScalar(letter)), number: number)
    }

    /// Event records: skipped, unless they change the list of observations.
    /// Returns false when reading should stop.
    private mutating func skipEvent(_ count: Int) throws -> Bool {
        for _ in 0 ..< count {
            let label = try requireLine().trimmed(60, 80)
            if label == "# / TYPES OF OBSERV" || label == "SYS / # / OBS TYPES" {
                notes.append("The file's list of observations changes partway. Only the part before that is shown.")
                return false
            }
        }
        return true
    }

    private mutating func readPlain() throws {
        while let line = nextLine() {
            if version >= 3, line[0] != UInt8(ascii: ">") {
                if line.trimmed(0, 80).isEmpty { continue }
                throw damaged()
            }
            if version < 3, line.trimmed(0, 80).isEmpty { continue }
            guard let epoch = epoch(line) else { throw damaged() }
            if epoch.flag > 1, epoch.flag < 6 || version >= 3 {
                guard try skipEvent(epoch.count) else { return }
                continue
            }
            if version >= 3 {
                for _ in 0 ..< epoch.count {
                    let row = try requireLine()
                    guard let satellite = satellite(row, at: 0) else { throw damaged() }
                    let list = columns(for: satellite.system)
                    var values = [Double](repeating: .nan, count: list.count)
                    var lost = [Bool](repeating: false, count: list.count)
                    for i in 0 ..< list.count { Self.field(row, at: 3 + 16 * i, &values[i], &lost[i]) }
                    store(satellite, time: epoch.time, values: values, lost: lost)
                }
            } else {
                var satellites: [GNSSSatellite] = []
                var names = line
                for i in 0 ..< epoch.count {
                    if i > 0, i % 12 == 0 { names = try requireLine() }
                    guard let satellite = satellite(names, at: 32 + 3 * (i % 12)) else { throw damaged() }
                    satellites.append(satellite)
                }
                for satellite in satellites {
                    var values = [Double](repeating: .nan, count: commonTypes.count)
                    var lost = [Bool](repeating: false, count: commonTypes.count)
                    var row = RINEXLine(bytes: [])
                    for i in 0 ..< commonTypes.count {
                        if i % 5 == 0 { row = try requireLine() }
                        Self.field(row, at: 16 * (i % 5), &values[i], &lost[i])
                    }
                    // Flag 6 repeats values with their slips; they aren't new ones.
                    if epoch.flag <= 1 { store(satellite, time: epoch.time, values: values, lost: lost) }
                }
            }
        }
    }

    /// F14.3 value, then the loss-of-lock digit. Zero means missing.
    private static func field(_ line: RINEXLine, at column: Int, _ value: inout Double, _ lost: inout Bool) {
        guard column < line.count, let number = line.decimal(column, column + 14), number != 0 else { return }
        value = number
        lost = lockLost(line[column + 14])
    }

    /// Bit 0 of the loss-of-lock indicator: a cycle slip is possible.
    private static func lockLost(_ digit: UInt8) -> Bool { digit >= 0x30 && digit <= 0x39 && (digit - 0x30) & 1 == 1 }

    private mutating func store(_ satellite: GNSSSatellite, time: Double, values: [Double], lost: [Bool]) {
        // A repeated or backward epoch (spliced files) can't be ordered.
        if let last = buffers[satellite]?.times.last, time <= last { return }
        buffers[satellite, default: Buffer(columns: [[Double]](repeating: [], count: values.count),
                                           lost: [[Bool]](repeating: [], count: values.count))].append(time, values, lost)
    }

    // MARK: Hatanaka compression

    /// Differences kept for one satellite while it stays in view.
    private struct Differences {
        static let maximumOrder = 9
        /// Per observation: order asked for (-1 when there is no value to
        /// build on), order reached, and the running differences.
        var order: [Int]
        var level: [Int]
        var terms: [Int]
        var flags: [UInt8]

        init(count: Int) {
            order = [Int](repeating: -1, count: count)
            level = [Int](repeating: 0, count: count)
            terms = [Int](repeating: 0, count: count * (Self.maximumOrder + 1))
            flags = [UInt8](repeating: 0x20, count: count * 2)
        }

        mutating func start(_ i: Int, order newOrder: Int, value: Int) {
            order[i] = newOrder
            level[i] = 0
            terms[i * (Self.maximumOrder + 1)] = value
        }

        /// The next value from its highest difference. Wrapping arithmetic:
        /// a damaged file gives nonsense, not a crash.
        mutating func next(_ i: Int, difference: Int) -> Int {
            let base = i * (Self.maximumOrder + 1)
            if level[i] < order[i] { level[i] += 1 }
            let top = level[i]
            if top == 0 {
                terms[base] = difference
            } else {
                terms[base + top] = difference
                for k in stride(from: top - 1, through: 0, by: -1) { terms[base + k] = terms[base + k] &+ terms[base + k + 1] }
            }
            return terms[base]
        }
    }

    /// Text differences: a space keeps the old character, "&" blanks it.
    private static func patch(_ old: inout [UInt8], with new: ArraySlice<UInt8>) {
        for (i, c) in new.enumerated() {
            if i >= old.count { old.append(0x20) }
            if c == UInt8(ascii: "&") { old[i] = 0x20 } else if c != 0x20 { old[i] = c }
        }
    }

    private mutating func readCompressed() throws {
        let modern = compression == 3
        var epochText: [UInt8] = []
        var states: [GNSSSatellite: Differences] = [:]
        while let line = nextLine() {
            if line.count == 0 { continue }
            let mark = modern ? UInt8(ascii: ">") : UInt8(ascii: "&")
            if line[0] == mark {
                epochText = Array(line.bytes)
                if !modern { epochText[0] = 0x20 }
                states = [:]
            } else {
                guard !epochText.isEmpty else { throw damaged() }
                Self.patch(&epochText, with: line.bytes)
            }
            let full = RINEXLine(bytes: epochText[...])
            guard let epoch = epoch(full) else { throw damaged() }
            if epoch.flag > 1 {
                guard try skipEvent(epoch.count) else { return }
                epochText = []
                continue
            }
            _ = try requireLine() // receiver clock offset
            var next: [GNSSSatellite: Differences] = [:]
            for i in 0 ..< epoch.count {
                guard let satellite = satellite(full, at: (modern ? 41 : 32) + 3 * i) else { throw damaged() }
                let count = columns(for: satellite.system).count
                var state = states.removeValue(forKey: satellite) ?? Differences(count: count)
                var values = [Double](repeating: .nan, count: count)
                let row = try requireLine()
                try Self.unpack(row, into: &values, state: &state, error: damaged())
                var lost = [Bool](repeating: false, count: count)
                for k in 0 ..< count where !values[k].isNaN { lost[k] = Self.lockLost(state.flags[2 * k]) }
                store(satellite, time: epoch.time, values: values, lost: lost)
                next[satellite] = state
            }
            states = next
        }
    }

    /// One satellite's line: a value per observation, then the flags.
    private static func unpack(_ row: RINEXLine, into values: inout [Double], state: inout Differences, error: GNSSFileError) throws {
        let text = row.bytes
        var p = text.startIndex
        for i in 0 ..< values.count {
            guard p < text.endIndex else {
                state.order[i] = -1
                continue
            }
            var end = p
            while end < text.endIndex, text[end] != 0x20 { end += 1 }
            let field = text[p ..< end]
            p = min(end + 1, text.endIndex)
            if field.isEmpty {
                state.order[i] = -1
                continue
            }
            let value: Int
            if field.count > 2, field[field.startIndex + 1] == UInt8(ascii: "&") {
                let order = Int(field[field.startIndex]) - 0x30
                guard (0 ... Differences.maximumOrder).contains(order), let start = integer(field.dropFirst(2)) else { throw error }
                state.start(i, order: order, value: start)
                value = start
            } else {
                guard state.order[i] >= 0, let difference = integer(field) else { throw error }
                value = state.next(i, difference: difference)
            }
            if value != 0 { values[i] = Double(value) / 1_000 }
        }
        if p < text.endIndex { patch(&state.flags, with: text[p...]) }
    }

    private static func integer(_ text: ArraySlice<UInt8>) -> Int? {
        var digits = text
        let negative = digits.first == UInt8(ascii: "-")
        if negative { digits = digits.dropFirst() }
        guard !digits.isEmpty, digits.count < 19 else { return nil }
        var value = 0
        for c in digits {
            guard c >= 0x30, c <= 0x39 else { return nil }
            value = value * 10 + Int(c - 0x30)
        }
        return negative ? -value : value
    }

    // MARK: Choosing what to compare

    private mutating func finish() throws -> GNSSObservations {
        var result = GNSSObservations()
        result.formatVersion = version
        result.timeSystem = timeSystem ?? (defaultSystem == "R" ? "GLO" : "GPS")
        var missingChannels = false, skipped = Set<Character>(), single = 0
        for (satellite, buffer) in buffers {
            if satellite.system == "R", glonassChannels[satellite.number] == nil {
                missingChannels = true
                continue
            }
            // RINEX 2 never settled which band numbers BeiDou uses.
            if GNSSBands.pairs(satellite.system).isEmpty || (satellite.system == "C" && version < 3) {
                skipped.insert(satellite.system)
                continue
            }
            if let track = track(satellite, buffer) { result.tracks.append(track) } else { single += 1 }
        }
        buffers = [:]
        result.tracks.sort { $0.satellite < $1.satellite }
        if missingChannels { notes.append("GLONASS is left out: the file does not list the satellites' frequency channels.") }
        for system in skipped.sorted() { notes.append("\(GNSSSatellite.systemName(system)) is left out: its frequencies can't be told from this file.") }
        if single > 0 { notes.append("\(single) satellite\(single == 1 ? "" : "s") had carrier phase on one frequency only.") }
        guard !result.tracks.isEmpty else { throw GNSSFileError.noDualFrequency }
        result.interval = Self.interval(result.tracks)
        result.notes = notes
        return result
    }

    /// The usual spacing of epochs.
    private static func interval(_ tracks: [SatelliteTrack]) -> Double? {
        var steps: [Double] = []
        for track in tracks {
            for i in 1 ..< max(track.times.count, 1) { steps.append(track.times[i] - track.times[i - 1]) }
        }
        guard !steps.isEmpty else { return nil }
        steps.sort()
        return max((steps[steps.count / 2] * 1_000).rounded() / 1_000, 0.001)
    }

    /// The first pair of carriers with nearly the most epochs, and for each carrier the
    /// tracking mode with the most. Modes are never mixed within a
    /// satellite: they differ by fractions of a cycle.
    private func track(_ satellite: GNSSSatellite, _ buffer: Buffer) -> SatelliteTrack? {
        let list = columns(for: satellite.system)
        let channel = glonassChannels[satellite.number]
        func of(_ kind: Column.Kind, _ band: Character) -> [Int] {
            list.indices.filter { list[$0].kind == kind && list[$0].band == band }
        }
        var best: (count: Int, first: Int, second: Int, bands: (Character, Character))?
        for bands in GNSSBands.pairs(satellite.system) {
            for a in of(.phase, bands.0) {
                for b in of(.phase, bands.1) {
                    let x = buffer.columns[a], y = buffer.columns[b]
                    var count = 0
                    for i in x.indices where !x[i].isNaN && !y[i].isNaN { count += 1 }
                    // The usual pair stays unless another has clearly more, so
                    // that satellites can be compared with each other.
                    let margin = best.map { $0.bands == bands ? 0 : $0.count / 10 } ?? 0
                    if count > (best?.count ?? 1) + margin { best = (count, a, b, bands) }
                }
            }
        }
        guard let best, let first = GNSSBands.band(best.bands.0, system: satellite.system, version: version, channel: channel),
              let second = GNSSBands.band(best.bands.1, system: satellite.system, version: version, channel: channel) else { return nil }
        func fullest(_ kind: Column.Kind, _ band: Character) -> [Double] {
            var chosen: (count: Int, index: Int)?
            for c in of(kind, band) {
                let count = buffer.columns[c].reduce(0) { $0 + ($1.isNaN ? 0 : 1) }
                if count > (chosen?.count ?? 0) { chosen = (count, c) }
            }
            return chosen.map { buffer.columns[$0.index] } ?? [Double](repeating: .nan, count: buffer.times.count)
        }
        let lost = zip(buffer.lost[best.first], buffer.lost[best.second]).map { $0 || $1 }
        return SatelliteTrack(satellite: satellite,
                              pair: FrequencyPair(firstName: first.name, secondName: second.name, firstHz: first.hz, secondHz: second.hz),
                              times: buffer.times, phase1: buffer.columns[best.first], phase2: buffer.columns[best.second],
                              code1: fullest(.code, best.bands.0), code2: fullest(.code, best.bands.1),
                              signal: fullest(.signal, best.bands.0), lostLock: lost)
    }
}

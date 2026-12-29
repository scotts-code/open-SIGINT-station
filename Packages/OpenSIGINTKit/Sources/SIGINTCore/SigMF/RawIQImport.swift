// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// Opens raw IQ files from other tools (rtl_sdr, gqrx, GNU Radio, SDR#,
/// HDSDR, inspectrum users) by describing them with a SigMF sidecar.
///
/// A raw file carries no sample rate or frequency, so the app guesses what it
/// can from the file name and, for WAV, from the header, then asks the user
/// to confirm. The answer is saved as a `.sigmf-meta` file that names the raw
/// file in `core:dataset` (a SigMF non-conforming dataset): the raw file is
/// never changed or copied, and opening it again needs no questions.
public enum RawIQImport {
    /// What the app knows, or guesses, about a raw file.
    public struct Description: Equatable, Sendable {
        public var datatype: SigMFDatatype
        public var sampleRate: Double?
        public var centerFrequency: Double?
        /// Bytes before the first sample (a WAV header).
        public var headerBytes: Int
        /// Bytes after the last sample (chunks after a WAV's data).
        public var trailingBytes: Int
        public var startDate: Date?
        /// True when the datatype came from the header or an unambiguous
        /// extension; false when it is only a common default (.raw, .bin, .dat).
        public var datatypeIsKnown: Bool
        /// Where each guess came from, for the confirmation sheet.
        public var notes: [String]

        public init(datatype: SigMFDatatype, sampleRate: Double? = nil, centerFrequency: Double? = nil,
                    headerBytes: Int = 0, trailingBytes: Int = 0, startDate: Date? = nil,
                    datatypeIsKnown: Bool = true, notes: [String] = []) {
            self.datatype = datatype
            self.sampleRate = sampleRate
            self.centerFrequency = centerFrequency
            self.headerBytes = headerBytes
            self.trailingBytes = trailingBytes
            self.startDate = startDate
            self.datatypeIsKnown = datatypeIsKnown
            self.notes = notes
        }

        /// A header fixes the datatype: the user may not change it.
        public var isWAV: Bool { headerBytes > 0 }
    }

    public enum ImportError: LocalizedError, Equatable {
        case notRawIQ(String)
        case wav(String)
        case missingSampleRate

        public var errorDescription: String? {
            switch self {
            case .notRawIQ(let name): return "\(name) is not a raw IQ file this app knows."
            case .wav(let reason): return "This WAV file cannot be read as IQ: \(reason)"
            case .missingSampleRate: return "Enter the sample rate the file was recorded at."
            }
        }
    }

    /// Datatypes the user can pick for a headerless file.
    public static let choices: [SigMFDatatype] = [
        .cu8, .ci8, .ci16LE, .cf32LE, SigMFDatatype(isComplex: true, component: .f64),
    ]

    /// File extensions and what they hold. The last element says whether the
    /// extension settles the datatype or only suggests it.
    static let extensions: [String: (SigMFDatatype, Bool)] = [
        "cu8": (.cu8, true), "uc8": (.cu8, true), "u8": (.cu8, true),
        "cs8": (.ci8, true), "sc8": (.ci8, true), "c8": (.ci8, true), "ci8": (.ci8, true), "s8": (.ci8, true),
        "cs16": (.ci16LE, true), "sc16": (.ci16LE, true), "c16": (.ci16LE, true), "ci16": (.ci16LE, true), "s16": (.ci16LE, true),
        "cf32": (.cf32LE, true), "fc32": (.cf32LE, true), "cfile": (.cf32LE, true), "f32": (.cf32LE, true),
        "cf64": (SigMFDatatype(isComplex: true, component: .f64), true), "fc64": (SigMFDatatype(isComplex: true, component: .f64), true),
        // Common but ambiguous: gqrx and GNU Radio write complex float32,
        // rtl_sdr users often name 8-bit captures .bin.
        "raw": (.cf32LE, false), "dat": (.cf32LE, false), "bin": (.cu8, false), "iq": (.cu8, false),
    ]

    /// Every extension this importer reads, WAV included.
    public static var fileExtensions: [String] { Array(extensions.keys) + ["wav"] }

    /// True for a file this importer can describe.
    public static func canImport(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return ext == "wav" || extensions[ext] != nil
    }

    // MARK: Guessing

    /// Everything that can be learned without asking: the datatype from the
    /// extension or WAV header, and rate, frequency and time from the file
    /// name and WAV `auxi` chunk.
    public static func describe(_ url: URL) throws -> Description {
        let ext = url.pathExtension.lowercased()
        var description: Description
        if ext == "wav" {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            let head = try handle.read(upToCount: 1 << 16) ?? Data()
            let size = (try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? head.count
            description = try describeWAV(head: head, fileSize: size)
        } else if let (datatype, known) = extensions[ext] {
            var notes: [String] = []
            if known {
                notes.append("Sample format from the .\(ext) extension.")
            } else {
                notes.append("A .\(ext) file can hold any sample format: \(datatype) is only the most common one. Check it.")
            }
            description = Description(datatype: datatype, datatypeIsKnown: known, notes: notes)
        } else {
            throw ImportError.notRawIQ(url.lastPathComponent)
        }
        apply(nameHints(url.lastPathComponent), to: &description)
        return description
    }

    /// Hints read from a file name.
    public struct NameHints: Equatable, Sendable {
        public var sampleRate: Double?
        public var centerFrequency: Double?
        public var startDate: Date?
        public var origin: String?
    }

    /// Reads the patterns other programs use when naming recordings:
    /// gqrx `gqrx_YYYYMMDD_HHMMSS_<freq>_<rate>_fc.raw`, SDR# and HDSDR
    /// `..._YYYYMMDD_HHMMSSZ_<freq>Hz_...`, and any `<n>Hz`/`<n>kHz`/`<n>MHz`
    /// or `<n>sps`/`<n>ksps`/`<n>Msps` token.
    public static func nameHints(_ fileName: String) -> NameHints {
        var hints = NameHints()
        let stem = (fileName as NSString).deletingPathExtension
        let tokens = stem.split(whereSeparator: { $0 == "_" || $0 == " " || $0 == "-" }).map(String.init)

        if tokens.count >= 5, tokens[0].lowercased() == "gqrx",
           let frequency = Double(tokens[3]), let rate = Double(tokens[4]) {
            hints.centerFrequency = frequency
            hints.sampleRate = rate
            hints.startDate = date(day: tokens[1], time: tokens[2])
            hints.origin = "gqrx file name"
            return hints
        }

        for (index, token) in tokens.enumerated() {
            let lower = token.lowercased()
            if hints.startDate == nil, lower.count == 8, Int(lower) != nil, index + 1 < tokens.count {
                hints.startDate = date(day: token, time: tokens[index + 1])
            }
            guard let (value, unit) = splitNumber(lower) else { continue }
            if let scale = frequencyUnits[unit], hints.centerFrequency == nil {
                hints.centerFrequency = value * scale
            } else if let scale = rateUnits[unit], hints.sampleRate == nil {
                hints.sampleRate = value * scale
            }
        }
        if hints.centerFrequency != nil || hints.sampleRate != nil || hints.startDate != nil {
            hints.origin = "file name"
        }
        return hints
    }

    static let frequencyUnits: [String: Double] = ["hz": 1, "khz": 1e3, "mhz": 1e6, "ghz": 1e9]
    static let rateUnits: [String: Double] = [
        "sps": 1, "ksps": 1e3, "msps": 1e6, "s/s": 1, "ks/s": 1e3, "ms/s": 1e6, "ss": 1, "kss": 1e3, "mss": 1e6,
    ]

    /// "433.92mhz" -> (433.92, "mhz").
    static func splitNumber(_ token: String) -> (Double, String)? {
        let digits = token.prefix { $0.isNumber || $0 == "." }
        guard !digits.isEmpty, let value = Double(digits) else { return nil }
        let unit = String(token.dropFirst(digits.count))
        guard !unit.isEmpty else { return nil }
        return (value, unit)
    }

    /// "20231010" and "120000" or "120000Z", read as UTC (gqrx, SDR# and
    /// HDSDR name files in UTC).
    static func date(day: String, time: String) -> Date? {
        var clock = time
        if clock.hasSuffix("Z") || clock.hasSuffix("z") { clock.removeLast() }
        guard day.count == 8, clock.count == 6, Int(day) != nil, Int(clock) != nil else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let d = Array(day), t = Array(clock)
        var parts = DateComponents()
        parts.year = Int(String(d[0 ..< 4]))
        parts.month = Int(String(d[4 ..< 6]))
        parts.day = Int(String(d[6 ..< 8]))
        parts.hour = Int(String(t[0 ..< 2]))
        parts.minute = Int(String(t[2 ..< 4]))
        parts.second = Int(String(t[4 ..< 6]))
        guard let month = parts.month, (1 ... 12).contains(month), let hour = parts.hour, hour < 24 else { return nil }
        return calendar.date(from: parts)
    }

    static func apply(_ hints: NameHints, to description: inout Description) {
        guard let origin = hints.origin else { return }
        if description.sampleRate == nil, let rate = hints.sampleRate {
            description.sampleRate = rate
            description.notes.append("Sample rate from the \(origin).")
        }
        if description.centerFrequency == nil, let frequency = hints.centerFrequency {
            description.centerFrequency = frequency
            description.notes.append("Center frequency from the \(origin).")
        }
        if description.startDate == nil, let date = hints.startDate {
            description.startDate = date
            description.notes.append("Start time from the \(origin), read as UTC.")
        }
    }

    // MARK: WAV

    /// Reads a stereo WAV file's header: the I and Q channels' format, the
    /// data chunk's place, and the center frequency and start time from an
    /// `auxi` chunk (written by HDSDR and SDR#), when there is one.
    public static func describeWAV(head: Data, fileSize: Int) throws -> Description {
        let bytes = [UInt8](head)
        func u16(_ at: Int) -> Int { Int(bytes[at]) | Int(bytes[at + 1]) << 8 }
        func u32(_ at: Int) -> Int { u16(at) | u16(at + 2) << 16 }
        func tag(_ at: Int) -> String { String(decoding: bytes[at ..< at + 4], as: UTF8.self) }

        guard bytes.count >= 12, tag(0) == "RIFF", tag(8) == "WAVE" else {
            throw ImportError.wav(bytes.count >= 4 && tag(0) == "RF64" ? "RF64 files are not supported yet." : "it has no RIFF/WAVE header.")
        }
        var format: Int?
        var channels = 0
        var rate = 0
        var bits = 0
        var dataStart: Int?
        var dataSize = 0
        var center: Double?
        var start: Date?
        var at = 12
        while at + 8 <= bytes.count {
            let id = tag(at)
            let size = u32(at + 4)
            let body = at + 8
            if id == "data" {
                dataStart = body
                dataSize = size == 0xFFFF_FFFF ? fileSize - body : size
                break
            }
            guard body + size <= bytes.count else { break }
            if id == "fmt ", size >= 16 {
                format = u16(body)
                channels = u16(body + 2)
                rate = u32(body + 4)
                bits = u16(body + 14)
                if format == 0xFFFE, size >= 26 { format = u16(body + 24) }
            } else if id == "auxi", size >= 36 {
                let frequency = u32(body + 32)
                if frequency > 0 { center = Double(frequency) }
                start = systemTime(bytes, at: body)
            }
            at = body + size + (size & 1)
        }
        guard let format else { throw ImportError.wav("it has no fmt chunk.") }
        guard let dataStart else { throw ImportError.wav("no data chunk in the first 64 KB.") }
        guard channels == 2 else { throw ImportError.wav("it has \(channels) channel\(channels == 1 ? "" : "s"); IQ needs two (I and Q).") }
        let datatype: SigMFDatatype
        switch (format, bits) {
        case (1, 8): datatype = .cu8
        case (1, 16): datatype = .ci16LE
        case (3, 32): datatype = .cf32LE
        case (3, 64): datatype = SigMFDatatype(isComplex: true, component: .f64)
        default: throw ImportError.wav("\(bits)-bit \(format == 3 ? "float" : "integer") samples are not supported. Supported: 8 and 16-bit integer, 32 and 64-bit float.")
        }
        let available = max(fileSize - dataStart, 0)
        let used = min(dataSize, available)
        var notes = ["Sample format and rate from the WAV header."]
        if center != nil { notes.append("Center frequency from the WAV auxi chunk.") }
        if start != nil { notes.append("Start time from the WAV auxi chunk.") }
        return Description(datatype: datatype, sampleRate: rate > 0 ? Double(rate) : nil, centerFrequency: center,
                           headerBytes: dataStart, trailingBytes: max(available - used, 0), startDate: start,
                           datatypeIsKnown: true, notes: notes)
    }

    /// A Windows SYSTEMTIME (eight little-endian UInt16: year, month, day
    /// of week, day, hour, minute, second, millisecond).
    static func systemTime(_ bytes: [UInt8], at: Int) -> Date? {
        guard at + 16 <= bytes.count else { return nil }
        func field(_ i: Int) -> Int { Int(bytes[at + 2 * i]) | Int(bytes[at + 2 * i + 1]) << 8 }
        guard field(0) > 1900, (1 ... 12).contains(field(1)) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        var parts = DateComponents()
        parts.year = field(0)
        parts.month = field(1)
        parts.day = field(3)
        parts.hour = field(4)
        parts.minute = field(5)
        parts.second = field(6)
        parts.nanosecond = field(7) * 1_000_000
        return calendar.date(from: parts)
    }

    // MARK: Sidecar

    /// The SigMF metadata that describes a raw file.
    public static func metadata(for dataURL: URL, _ description: Description) throws -> SigMFMetadata {
        guard let rate = description.sampleRate, rate > 0 else { throw ImportError.missingSampleRate }
        var metadata = SigMFMetadata()
        metadata.version = SigMFMetadata.specVersion
        metadata.datatypeString = description.datatype.description
        metadata.sampleRate = rate
        metadata.dataset = dataURL.lastPathComponent
        metadata.recordingDescription = "Raw IQ file \(dataURL.lastPathComponent), described when it was opened in open-SIGINT-station."
        if description.trailingBytes > 0 { metadata.global["core:trailing_bytes"] = .int(Int64(description.trailingBytes)) }
        var capture: [String: JSONValue] = ["core:sample_start": .int(0)]
        if let frequency = description.centerFrequency { capture["core:frequency"] = .double(frequency) }
        if description.headerBytes > 0 { capture["core:header_bytes"] = .int(Int64(description.headerBytes)) }
        if let date = description.startDate {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime]
            capture["core:datetime"] = .string(formatter.string(from: date))
        }
        metadata.captures = [capture]
        return metadata
    }

    /// Where the sidecar for a raw file goes: `name.sigmf-meta` beside it,
    /// or `name.ext.sigmf-meta` when the first is taken by another file's.
    public static func sidecarCandidates(for dataURL: URL) -> [URL] {
        [dataURL.deletingPathExtension().appendingPathExtension("sigmf-meta"),
         dataURL.appendingPathExtension("sigmf-meta")]
    }

    /// A sidecar saved earlier for this raw file, opened as a recording.
    public static func existingRecording(for dataURL: URL) -> SigMFRecording? {
        for url in sidecarCandidates(for: dataURL) where FileManager.default.fileExists(atPath: url.path) {
            guard let data = try? Data(contentsOf: url), let metadata = try? SigMFMetadata.decode(from: data),
                  metadata.dataset == dataURL.lastPathComponent else { continue }
            if let recording = try? SigMFRecording(metadata: metadata, metadataURL: url, dataURL: dataURL) { return recording }
        }
        return nil
    }

    /// The result of opening a raw file.
    public struct Opened: Sendable {
        public var recording: SigMFRecording
        /// The sidecar written, or nil if it could not be (a read-only folder):
        /// then the description lives only until the file is closed.
        public var savedSidecar: URL?
        public var saveError: String?
    }

    /// Opens a raw file with a confirmed description, saving the sidecar
    /// when asked and possible.
    public static func open(_ dataURL: URL, description: Description, saveSidecar: Bool = true) throws -> Opened {
        let metadata = try metadata(for: dataURL, description)
        let free = sidecarCandidates(for: dataURL).first { !FileManager.default.fileExists(atPath: $0.path) }
        let target = free ?? sidecarCandidates(for: dataURL)[0]
        var saved: URL?
        var saveError: String?
        if saveSidecar {
            if let free {
                do {
                    try metadata.encoded().write(to: free, options: .withoutOverwriting)
                    saved = free
                } catch {
                    saveError = error.localizedDescription
                }
            } else {
                saveError = "\(target.lastPathComponent) already exists and describes another file."
            }
        }
        let recording = try SigMFRecording(metadata: metadata, metadataURL: saved ?? target, dataURL: dataURL)
        return Opened(recording: recording, savedSidecar: saved, saveError: saveError)
    }
}

// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// The contents of a `.sigmf-meta` file.
///
/// Every field is kept as JSON, so that namespaces and fields this app does
/// not know about are preserved when a file is read and written again. Typed
/// accessors cover the `core` fields the app uses.
public struct SigMFMetadata: Codable, Equatable, Sendable {
    public var global: [String: JSONValue]
    public var captures: [[String: JSONValue]]
    public var annotations: [[String: JSONValue]]

    /// The SigMF specification version this app writes.
    public static let specVersion = "1.2.0"

    public init(global: [String: JSONValue] = [:], captures: [[String: JSONValue]] = [], annotations: [[String: JSONValue]] = []) {
        self.global = global
        self.captures = captures
        self.annotations = annotations
    }

    enum CodingKeys: String, CodingKey {
        case global, captures, annotations
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        global = try container.decode([String: JSONValue].self, forKey: .global)
        captures = try container.decodeIfPresent([[String: JSONValue]].self, forKey: .captures) ?? []
        annotations = try container.decodeIfPresent([[String: JSONValue]].self, forKey: .annotations) ?? []
    }

    // MARK: Reading and writing

    public static func decode(from data: Data) throws -> SigMFMetadata {
        try JSONDecoder().decode(SigMFMetadata.self, from: data)
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    // MARK: Global fields

    public var datatypeString: String? {
        get { global["core:datatype"]?.stringValue }
        set { global["core:datatype"] = newValue.map(JSONValue.string) }
    }

    public var datatype: SigMFDatatype? {
        datatypeString.flatMap(SigMFDatatype.init)
    }

    public var sampleRate: Double? {
        get { global["core:sample_rate"]?.doubleValue }
        set { global["core:sample_rate"] = newValue.map(JSONValue.double) }
    }

    public var version: String? {
        get { global["core:version"]?.stringValue }
        set { global["core:version"] = newValue.map(JSONValue.string) }
    }

    public var recordingDescription: String? {
        get { global["core:description"]?.stringValue }
        set { global["core:description"] = newValue.map(JSONValue.string) }
    }

    public var author: String? {
        get { global["core:author"]?.stringValue }
        set { global["core:author"] = newValue.map(JSONValue.string) }
    }

    public var hardware: String? {
        get { global["core:hw"]?.stringValue }
        set { global["core:hw"] = newValue.map(JSONValue.string) }
    }

    public var recorder: String? {
        get { global["core:recorder"]?.stringValue }
        set { global["core:recorder"] = newValue.map(JSONValue.string) }
    }

    /// File name of a non-conforming dataset (`core:dataset`), in the same
    /// folder as the metadata file.
    public var dataset: String? {
        get { global["core:dataset"]?.stringValue }
        set { global["core:dataset"] = newValue.map(JSONValue.string) }
    }

    /// Bytes to skip at the start of the data file. SigMF puts
    /// `core:header_bytes` in the first capture segment.
    public var headerBytes: Int {
        Int(captures.first?["core:header_bytes"]?.doubleValue ?? 0)
    }

    /// Bytes to ignore at the end of the data file (`core:trailing_bytes`).
    public var trailingBytes: Int {
        Int(global["core:trailing_bytes"]?.doubleValue ?? 0)
    }

    // MARK: Captures

    /// Start sample of each capture segment, in file order.
    public var captureStarts: [Int] {
        captures.map { Int($0["core:sample_start"]?.intValue ?? 0) }
    }

    /// The center frequency in force at a sample index, from the capture
    /// segment that contains it.
    public func centerFrequency(atSample index: Int) -> Double? {
        var frequency: Double?
        for capture in captures {
            let start = Int(capture["core:sample_start"]?.intValue ?? 0)
            if start > index { break }
            frequency = capture["core:frequency"]?.doubleValue
        }
        return frequency
    }

    /// Recording start time from the first capture segment, if present.
    public var startDate: Date? {
        guard let text = captures.first?["core:datetime"]?.stringValue else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: text)
    }
}

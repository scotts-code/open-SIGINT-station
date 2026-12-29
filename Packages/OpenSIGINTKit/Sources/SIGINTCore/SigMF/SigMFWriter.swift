// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// Writes a SigMF recording of complex 32-bit float samples (`cf32_le`).
///
/// Samples are streamed to the data file as they arrive; the metadata file is
/// written by `finish()`. Existing files are never overwritten.
public final class SigMFWriter {
    public let metadataURL: URL
    public let dataURL: URL
    public private(set) var metadata: SigMFMetadata
    public private(set) var samplesWritten = 0
    private var handle: FileHandle?

    /// - Parameters:
    ///   - baseURL: path without extension; `.sigmf-meta` and `.sigmf-data` are added.
    ///   - recorder: the `core:recorder` value.
    ///   - extraGlobal: further global fields, for example receiver and antenna profiles.
    public init(
        baseURL: URL,
        sampleRate: Double,
        centerFrequency: Double?,
        startDate: Date = Date(),
        description: String? = nil,
        hardware: String? = nil,
        recorder: String = "open-SIGINT-station",
        extraGlobal: [String: JSONValue] = [:]
    ) throws {
        metadataURL = baseURL.appendingPathExtension("sigmf-meta")
        dataURL = baseURL.appendingPathExtension("sigmf-data")
        let fileManager = FileManager.default
        for url in [metadataURL, dataURL] where fileManager.fileExists(atPath: url.path) {
            throw SigMFError.fileExists(url)
        }

        var global = extraGlobal
        global["core:datatype"] = .string(SigMFDatatype.cf32LE.description)
        global["core:sample_rate"] = .double(sampleRate)
        global["core:version"] = .string(SigMFMetadata.specVersion)
        global["core:recorder"] = .string(recorder)
        if let description { global["core:description"] = .string(description) }
        if let hardware { global["core:hw"] = .string(hardware) }

        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var capture: [String: JSONValue] = [
            "core:sample_start": 0,
            "core:datetime": .string(formatter.string(from: startDate)),
        ]
        if let centerFrequency { capture["core:frequency"] = .double(centerFrequency) }
        metadata = SigMFMetadata(global: global, captures: [capture], annotations: [])

        guard fileManager.createFile(atPath: dataURL.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: dataURL.path])
        }
        handle = try FileHandle(forWritingTo: dataURL)
    }

    /// Appends interleaved complex float samples.
    public func append(_ samples: [Float]) throws {
        guard let handle else { throw SigMFError.writerFinished }
        precondition(samples.count % 2 == 0, "samples must be interleaved I/Q pairs")
        // Apple platforms are little-endian, so the in-memory layout is cf32_le.
        let data = samples.withUnsafeBufferPointer { Data(buffer: $0) }
        try handle.write(contentsOf: data)
        samplesWritten += samples.count / 2
    }

    /// Starts a new capture segment at the next sample to be written, for a
    /// retune, a change of settings or a gap in the samples (SigMF 1.2,
    /// "Captures Array"). `fields` are added to the segment, which carries
    /// `core:frequency` and `core:datetime` when given. A segment at the
    /// same sample as the last one replaces it.
    public func addCapture(frequency: Double?, date: Date?, fields: [String: JSONValue] = [:]) {
        var capture = fields
        capture["core:sample_start"] = .int(Int64(samplesWritten))
        if let frequency { capture["core:frequency"] = .double(frequency) }
        if let date {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            capture["core:datetime"] = .string(formatter.string(from: date))
        }
        if let last = metadata.captures.last, last["core:sample_start"]?.intValue == Int64(samplesWritten) {
            metadata.captures[metadata.captures.count - 1] = last.merging(capture) { _, new in new }
        } else {
            metadata.captures.append(capture)
        }
    }

    /// Adds an annotation covering a span of samples.
    public func annotate(sampleStart: Int, sampleCount: Int, fields: [String: JSONValue]) {
        var annotation = fields
        annotation["core:sample_start"] = .int(Int64(sampleStart))
        annotation["core:sample_count"] = .int(Int64(sampleCount))
        metadata.annotations.append(annotation)
    }

    /// Closes the data file and writes the metadata file.
    @discardableResult
    public func finish() throws -> SigMFRecording {
        guard let handle else { throw SigMFError.writerFinished }
        try handle.close()
        self.handle = nil
        metadata.annotations.sort {
            ($0["core:sample_start"]?.intValue ?? 0) < ($1["core:sample_start"]?.intValue ?? 0)
        }
        try metadata.encoded().write(to: metadataURL, options: .withoutOverwriting)
        return try SigMFRecording(url: metadataURL)
    }
}

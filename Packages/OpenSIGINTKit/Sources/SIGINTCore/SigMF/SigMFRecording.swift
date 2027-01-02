// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

public enum SigMFError: LocalizedError, Equatable {
    case missingMetadataFile(URL)
    case missingDataFile(URL)
    case unsupportedFile(URL)
    case missingField(String)
    case invalidDatatype(String)
    case unsupportedDatatype(String)
    case fileExists(URL)
    case writerFinished

    private static func incomplete(missing url: URL) -> String {
        "A SigMF recording is two files, .sigmf-meta and .sigmf-data, in one folder. \(url.lastPathComponent) is missing."
    }

    public var errorDescription: String? {
        switch self {
        case .missingMetadataFile(let url): return Self.incomplete(missing: url)
        case .missingDataFile(let url): return Self.incomplete(missing: url)
        case .unsupportedFile(let url): return "\(url.lastPathComponent) is not a .sigmf-meta or .sigmf-data file. SigMF archives (.sigmf) are not supported yet: extract them first."
        case .missingField(let field): return "The SigMF metadata has no \(field) field."
        case .invalidDatatype(let text): return "\(text) is not a valid SigMF datatype."
        case .unsupportedDatatype(let text): return "Playback of \(text) data is not supported yet. Supported: complex f32, f64, i16, i8 and u8."
        case .fileExists(let url): return "\(url.lastPathComponent) already exists."
        case .writerFinished: return "The recording has already been finished."
        }
    }
}

/// A SigMF recording on disk: a `.sigmf-meta` file and its `.sigmf-data` file.
///
/// A non-conforming dataset is also supported: when the metadata names a
/// data file in `core:dataset` (for example a raw `.cu8` file described by a
/// sidecar written by `RawIQImport`), that file is read instead, skipping
/// `core:header_bytes` at its start and `core:trailing_bytes` at its end.
public struct SigMFRecording: Sendable {
    public let metadataURL: URL
    public let dataURL: URL
    public let metadata: SigMFMetadata
    public let datatype: SigMFDatatype
    public let sampleRate: Double
    /// Number of whole samples in the data file.
    public let sampleCount: Int
    /// Bytes before the first sample (a WAV header, say); 0 for a conforming dataset.
    public let dataOffset: Int

    /// Opens a recording from either of its two files, or from the shared base
    /// path without an extension.
    public init(url: URL) throws {
        let base: URL
        switch url.pathExtension.lowercased() {
        case "sigmf-meta", "sigmf-data": base = url.deletingPathExtension()
        case "": base = url
        default: throw SigMFError.unsupportedFile(url)
        }
        let metadataURL = base.appendingPathExtension("sigmf-meta")
        guard FileManager.default.fileExists(atPath: metadataURL.path) else { throw SigMFError.missingMetadataFile(metadataURL) }
        let metadata = try SigMFMetadata.decode(from: Data(contentsOf: metadataURL))
        let dataURL: URL
        if let dataset = metadata.dataset {
            dataURL = metadataURL.deletingLastPathComponent().appendingPathComponent(dataset)
        } else {
            dataURL = base.appendingPathExtension("sigmf-data")
        }
        try self.init(metadata: metadata, metadataURL: metadataURL, dataURL: dataURL)
    }

    /// A recording from metadata held in memory, for a data file whose
    /// description could not be saved beside it. `metadataURL` is where the
    /// description would live; it need not exist.
    public init(metadata: SigMFMetadata, metadataURL: URL, dataURL: URL) throws {
        self.metadataURL = metadataURL
        self.dataURL = dataURL
        self.metadata = metadata
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: dataURL.path) else { throw SigMFError.missingDataFile(dataURL) }

        guard let datatypeText = metadata.datatypeString else { throw SigMFError.missingField("core:datatype") }
        guard let datatype = SigMFDatatype(datatypeText) else { throw SigMFError.invalidDatatype(datatypeText) }
        self.datatype = datatype
        guard let sampleRate = metadata.sampleRate, sampleRate > 0 else { throw SigMFError.missingField("core:sample_rate") }
        self.sampleRate = sampleRate

        let attributes = try fileManager.attributesOfItem(atPath: dataURL.path)
        let bytes = (attributes[.size] as? NSNumber)?.intValue ?? 0
        let header = max(metadata.headerBytes, 0)
        let trailing = max(metadata.trailingBytes, 0)
        dataOffset = header
        sampleCount = max(bytes - header - trailing, 0) / datatype.bytesPerSample
    }

    /// Display name: the file name without extensions.
    public var name: String {
        if metadata.dataset != nil { return dataURL.deletingPathExtension().lastPathComponent }
        return metadataURL.deletingPathExtension().lastPathComponent
    }

    /// Length in seconds.
    public var duration: Double { Double(sampleCount) / sampleRate }

    /// Center frequency of the first capture segment.
    public var centerFrequency: Double? { metadata.centerFrequency(atSample: 0) }
}

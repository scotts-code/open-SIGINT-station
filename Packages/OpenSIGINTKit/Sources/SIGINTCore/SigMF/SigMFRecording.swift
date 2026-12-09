// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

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

    public var errorDescription: String? {
        switch self {
        case .missingMetadataFile(let url): return "No SigMF metadata file at \(url.lastPathComponent)."
        case .missingDataFile(let url): return "No SigMF data file at \(url.lastPathComponent)."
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
public struct SigMFRecording: Sendable {
    public let metadataURL: URL
    public let dataURL: URL
    public let metadata: SigMFMetadata
    public let datatype: SigMFDatatype
    public let sampleRate: Double
    /// Number of whole samples in the data file.
    public let sampleCount: Int

    /// Opens a recording from either of its two files, or from the shared base
    /// path without an extension.
    public init(url: URL) throws {
        let base: URL
        switch url.pathExtension.lowercased() {
        case "sigmf-meta", "sigmf-data": base = url.deletingPathExtension()
        case "": base = url
        default: throw SigMFError.unsupportedFile(url)
        }
        metadataURL = base.appendingPathExtension("sigmf-meta")
        dataURL = base.appendingPathExtension("sigmf-data")

        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: metadataURL.path) else { throw SigMFError.missingMetadataFile(metadataURL) }
        guard fileManager.fileExists(atPath: dataURL.path) else { throw SigMFError.missingDataFile(dataURL) }

        metadata = try SigMFMetadata.decode(from: Data(contentsOf: metadataURL))
        guard let datatypeText = metadata.datatypeString else { throw SigMFError.missingField("core:datatype") }
        guard let datatype = SigMFDatatype(datatypeText) else { throw SigMFError.invalidDatatype(datatypeText) }
        self.datatype = datatype
        guard let sampleRate = metadata.sampleRate, sampleRate > 0 else { throw SigMFError.missingField("core:sample_rate") }
        self.sampleRate = sampleRate

        let attributes = try fileManager.attributesOfItem(atPath: dataURL.path)
        let bytes = (attributes[.size] as? NSNumber)?.intValue ?? 0
        sampleCount = bytes / datatype.bytesPerSample
    }

    /// Display name: the file name without extensions.
    public var name: String { metadataURL.deletingPathExtension().lastPathComponent }

    /// Length in seconds.
    public var duration: Double { Double(sampleCount) / sampleRate }

    /// Centre frequency of the first capture segment.
    public var centerFrequency: Double? { metadata.centerFrequency(atSample: 0) }
}

// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// Reads samples from a recording's data file as raw bytes. Conversion to
/// float is done by the caller (see `SampleConverter` in SIGINTSources), so
/// this type has no DSP dependency.
public final class SigMFSampleReader {
    public let recording: SigMFRecording
    private let handle: FileHandle

    public init(recording: SigMFRecording) throws {
        self.recording = recording
        handle = try FileHandle(forReadingFrom: recording.dataURL)
    }

    deinit {
        try? handle.close()
    }

    /// Reads up to `count` samples starting at sample `index`. Returns fewer
    /// at the end of the file, and empty data past it.
    public func readRaw(at index: Int, count: Int) throws -> Data {
        let start = max(0, min(index, recording.sampleCount))
        let available = max(0, min(count, recording.sampleCount - start))
        guard available > 0 else { return Data() }
        let size = recording.datatype.bytesPerSample
        try handle.seek(toOffset: UInt64(recording.dataOffset + start * size))
        return try handle.read(upToCount: available * size) ?? Data()
    }
}

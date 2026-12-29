// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// Writes mono 16-bit PCM WAV files. The header's sizes are filled in by
/// `finish()`; a file that was not finished still plays in most programs.
public final class WAVWriter {
    public let url: URL
    public let sampleRate: Int
    public private(set) var sampleCount = 0
    private let handle: FileHandle
    private var finished = false

    public init(url: URL, sampleRate: Int = 48_000) throws {
        self.url = url
        self.sampleRate = sampleRate
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard FileManager.default.createFile(atPath: url.path, contents: Self.header(sampleRate: sampleRate, dataBytes: 0)) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
        }
        handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
    }

    deinit {
        try? finish()
    }

    public var duration: Double { Double(sampleCount) / Double(sampleRate) }

    /// Appends samples in -1...1; values outside are clipped.
    public func append(_ samples: [Float]) throws {
        guard !finished, !samples.isEmpty else { return }
        var data = Data(count: samples.count * 2)
        data.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) in
            for (index, sample) in samples.enumerated() {
                let clipped = max(-1, min(1, sample))
                let value = Int16(clipped * 32_767).littleEndian
                raw.storeBytes(of: value, toByteOffset: index * 2, as: Int16.self)
            }
        }
        try handle.write(contentsOf: data)
        sampleCount += samples.count
    }

    public func finish() throws {
        guard !finished else { return }
        finished = true
        try handle.seek(toOffset: 0)
        try handle.write(contentsOf: Self.header(sampleRate: sampleRate, dataBytes: sampleCount * 2))
        try handle.close()
    }

    static func header(sampleRate: Int, dataBytes: Int) -> Data {
        var data = Data()
        func put(_ text: String) { data.append(contentsOf: Array(text.utf8)) }
        func put32(_ value: Int) { withUnsafeBytes(of: UInt32(truncatingIfNeeded: value).littleEndian) { data.append(contentsOf: $0) } }
        func put16(_ value: Int) { withUnsafeBytes(of: UInt16(truncatingIfNeeded: value).littleEndian) { data.append(contentsOf: $0) } }
        put("RIFF")
        put32(36 + dataBytes)
        put("WAVE")
        put("fmt ")
        put32(16)
        put16(1)               // PCM
        put16(1)               // mono
        put32(sampleRate)
        put32(sampleRate * 2)  // bytes per second
        put16(2)               // bytes per frame
        put16(16)              // bits per sample
        put("data")
        put32(dataBytes)
        return data
    }
}

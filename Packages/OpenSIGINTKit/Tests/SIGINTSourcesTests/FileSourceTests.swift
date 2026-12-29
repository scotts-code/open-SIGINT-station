// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTAnalysis
import SIGINTCore
@testable import SIGINTSources
import XCTest

final class FileSourceTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    /// Writes a raw data file and a minimal metadata file.
    private func makeRecording(datatype: String, bytes: [UInt8], sampleRate: Double = 1_000_000) throws -> SigMFRecording {
        let base = directory.appendingPathComponent(datatype)
        try Data(bytes).write(to: base.appendingPathExtension("sigmf-data"))
        let metadata = SigMFMetadata(
            global: ["core:datatype": .string(datatype), "core:sample_rate": .double(sampleRate), "core:version": "1.2.0"],
            captures: [["core:sample_start": 0, "core:frequency": 100_000_000]]
        )
        try metadata.encoded().write(to: base.appendingPathExtension("sigmf-meta"))
        return try SigMFRecording(url: base.appendingPathExtension("sigmf-meta"))
    }

    func testConvertsIntegerFormats() throws {
        let cu8 = try makeRecording(datatype: "cu8", bytes: [0, 255])
        let cu8Raw = try SigMFSampleReader(recording: cu8).readRaw(at: 0, count: 1)
        XCTAssertEqual(try SampleConverter.complexFloats(from: cu8Raw, datatype: cu8.datatype), [-1, 1])

        // ci16_le: 16384 = 0x4000, -32768 = 0x8000
        let ci16 = try makeRecording(datatype: "ci16_le", bytes: [0x00, 0x40, 0x00, 0x80])
        let ci16Raw = try SigMFSampleReader(recording: ci16).readRaw(at: 0, count: 1)
        XCTAssertEqual(try SampleConverter.complexFloats(from: ci16Raw, datatype: ci16.datatype), [0.5, -1])

        let ci16BE = try makeRecording(datatype: "ci16_be", bytes: [0x40, 0x00, 0x80, 0x00])
        let ci16BERaw = try SigMFSampleReader(recording: ci16BE).readRaw(at: 0, count: 1)
        XCTAssertEqual(try SampleConverter.complexFloats(from: ci16BERaw, datatype: ci16BE.datatype), [0.5, -1])
    }

    func testRejectsRealData() throws {
        let real = try makeRecording(datatype: "rf32_le", bytes: [0, 0, 0, 0])
        XCTAssertThrowsError(try FileSource(recording: real))
    }

    func testPlaysEveryBlockInOrder() async throws {
        // 1 MS/s for 100,000 samples is 0.1 s of signal; play it at 8x.
        let count = 100_000
        let bytes = [UInt8](repeating: 128, count: 2 * count)
        let recording = try makeRecording(datatype: "cu8", bytes: bytes)
        let source = try FileSource(recording: recording)
        source.loops = false
        source.speed = 8

        let stream = source.makeBlockStream()
        source.play()
        var expectedStart = 0
        for await block in stream {
            XCTAssertEqual(block.startIndex, expectedStart)
            XCTAssertEqual(block.centerFrequency, 100_000_000)
            expectedStart += block.count
            if expectedStart >= count { break }
        }
        XCTAssertEqual(expectedStart, count)
        source.stop()
    }

    func testALoopingRecordingCountsItsSamplesOn() async throws {
        let count = 50_000
        // The I value tells where in the file a sample is.
        var bytes = [UInt8](repeating: 128, count: 2 * count)
        for n in 0 ..< count { bytes[2 * n] = UInt8(n * 250 / count) }
        let source = try FileSource(recording: try makeRecording(datatype: "cu8", bytes: bytes))
        source.speed = 8
        let stream = source.makeBlockStream()
        source.play()
        var expected = 0
        var starts: [Int] = []
        for await block in stream {
            XCTAssertEqual(block.startIndex, expected)
            if block.startsStream { starts.append(block.startIndex) }
            let place = block.startIndex % count
            XCTAssertEqual(block.samples[0], (Float(place * 250 / count) - 127.5) / 127.5, accuracy: 0.01)
            expected += block.count
            if expected >= 3 * count { break }
        }
        source.stop()
        XCTAssertEqual(starts, [0, count, 2 * count], "tagged each time round, and nowhere else")
    }
}

/// End to end: write a recording, play it back, and find the tone in the spectrum.
final class PlaybackSpectrumTests: XCTestCase {
    func testRecordedTonePlaysBackAtTheRightFrequency() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let rate = 1_024_000.0
        let toneOffset = 64_000.0  // exactly bin 64 of a 1024-point FFT
        let writer = try SigMFWriter(baseURL: directory.appendingPathComponent("tone"), sampleRate: rate, centerFrequency: 14_000_000)
        let samples: [Float] = (0 ..< 102_400).flatMap { i -> [Float] in
            let phase = 2 * Double.pi * toneOffset * Double(i) / rate
            return [Float(0.1 * cos(phase)), Float(0.1 * sin(phase))]
        }
        try writer.append(samples)
        let recording = try writer.finish()

        let source = try FileSource(recording: recording)
        source.loops = false
        source.speed = 16
        let analyzer = try XCTUnwrap(SpectrumAnalyzer(size: 1024, window: .hann))
        var latest: [Float]?
        var received = 0
        let stream = source.makeBlockStream()
        source.play()
        for await block in stream {
            if let spectrum = analyzer.process(block.samples) { latest = spectrum }
            received += block.count
            if received >= recording.sampleCount { break }
        }
        source.stop()

        let spectrum = try XCTUnwrap(latest)
        let peak = spectrum.indices.max { spectrum[$0] < spectrum[$1] }!
        let frequency = 14_000_000 + analyzer.binOffset(peak, sampleRate: rate)
        XCTAssertEqual(frequency, 14_064_000, accuracy: 1)
        XCTAssertEqual(spectrum[peak], -20, accuracy: 0.05, "amplitude 0.1 is -20 dBFS")
    }
}

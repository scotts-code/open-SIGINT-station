// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
@testable import SIGINTCore
import XCTest

final class SigMFTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testDatatypeParsing() {
        XCTAssertEqual(SigMFDatatype("cf32_le"), .cf32LE)
        XCTAssertEqual(SigMFDatatype("ci16_le"), .ci16LE)
        XCTAssertEqual(SigMFDatatype("cu8"), .cu8)
        XCTAssertEqual(SigMFDatatype("ci16_be")?.isBigEndian, true)
        XCTAssertEqual(SigMFDatatype("rf32_le")?.isComplex, false)
        XCTAssertEqual(SigMFDatatype("cf32_le")?.bytesPerSample, 8)
        XCTAssertEqual(SigMFDatatype("cu8")?.bytesPerSample, 2)
        XCTAssertNil(SigMFDatatype("cf32"), "multi-byte types need a byte order")
        XCTAssertNil(SigMFDatatype("cu8_le"), "single-byte types have no byte order")
        XCTAssertNil(SigMFDatatype("xf32_le"))
        XCTAssertEqual(SigMFDatatype("ci16_be")?.description, "ci16_be")
    }

    func testMetadataKeepsUnknownFields() throws {
        let json = """
        {
          "global": {
            "core:datatype": "ci16_le",
            "core:sample_rate": 2048000,
            "core:version": "1.2.0",
            "antenna:type": "random wire",
            "example:nested": {"a": [1, 2.5, true, null]}
          },
          "captures": [
            {"core:sample_start": 0, "core:frequency": 14230000},
            {"core:sample_start": 1000, "core:frequency": 7100000.5}
          ],
          "annotations": []
        }
        """
        let metadata = try SigMFMetadata.decode(from: Data(json.utf8))
        XCTAssertEqual(metadata.datatype, .ci16LE)
        XCTAssertEqual(metadata.sampleRate, 2_048_000)
        XCTAssertEqual(metadata.centerFrequency(atSample: 0), 14_230_000)
        XCTAssertEqual(metadata.centerFrequency(atSample: 999), 14_230_000)
        XCTAssertEqual(metadata.centerFrequency(atSample: 1000), 7_100_000.5)
        XCTAssertEqual(metadata.global["antenna:type"]?.stringValue, "random wire")

        let roundTrip = try SigMFMetadata.decode(from: metadata.encoded())
        XCTAssertEqual(roundTrip, metadata)
    }

    func testWriteThenRead() throws {
        let base = directory.appendingPathComponent("tone")
        let writer = try SigMFWriter(baseURL: base, sampleRate: 48_000, centerFrequency: 10_000_000, description: "test tone")
        let samples: [Float] = (0 ..< 1000).flatMap { i -> [Float] in
            let phase = 2 * Float.pi * 0.1 * Float(i)
            return [cos(phase), sin(phase)]
        }
        try writer.append(samples)
        writer.annotate(sampleStart: 10, sampleCount: 20, fields: ["core:comment": "marker"])
        let recording = try writer.finish()

        XCTAssertEqual(recording.sampleCount, 1000)
        XCTAssertEqual(recording.datatype, .cf32LE)
        XCTAssertEqual(recording.sampleRate, 48_000)
        XCTAssertEqual(recording.centerFrequency, 10_000_000)
        XCTAssertEqual(recording.metadata.recordingDescription, "test tone")
        XCTAssertEqual(recording.metadata.version, SigMFMetadata.specVersion)
        XCTAssertEqual(recording.metadata.annotations.count, 1)
        XCTAssertNotNil(recording.metadata.startDate)

        // Opening by either file gives the same recording.
        let byData = try SigMFRecording(url: base.appendingPathExtension("sigmf-data"))
        XCTAssertEqual(byData.sampleCount, 1000)

        let reader = try SigMFSampleReader(recording: recording)
        let raw = try reader.readRaw(at: 990, count: 100)
        XCTAssertEqual(raw.count, 10 * 8, "reads stop at the end of the file")
        let values = raw.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        XCTAssertEqual(values[0], samples[2 * 990], accuracy: 1e-6)
        XCTAssertEqual(values[1], samples[2 * 990 + 1], accuracy: 1e-6)
    }

    func testWriterRefusesToOverwrite() throws {
        let base = directory.appendingPathComponent("existing")
        try SigMFWriter(baseURL: base, sampleRate: 1000, centerFrequency: nil).finish()
        XCTAssertThrowsError(try SigMFWriter(baseURL: base, sampleRate: 1000, centerFrequency: nil))
    }

    func testFrequencyFormatting() {
        XCTAssertEqual(FrequencyFormatting.string(hertz: 14_230_000), "14.230000 MHz")
        XCTAssertEqual(FrequencyFormatting.string(hertz: -12_500), "-12.500 kHz")
        XCTAssertEqual(FrequencyFormatting.sampleRate(2_048_000), "2.048 MS/s")
    }
}

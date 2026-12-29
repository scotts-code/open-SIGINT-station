// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
@testable import SIGINTCore
import XCTest

final class RawIQImportTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func utc(_ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ mi: Int, _ s: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi, second: s))!
    }

    func testFileNameHints() {
        let gqrx = RawIQImport.nameHints("gqrx_20231010_123456_433920000_2000000_fc.raw")
        XCTAssertEqual(gqrx.centerFrequency, 433_920_000)
        XCTAssertEqual(gqrx.sampleRate, 2_000_000)
        XCTAssertEqual(gqrx.startDate, utc(2023, 10, 10, 12, 34, 56))

        let sdrsharp = RawIQImport.nameHints("SDRSharp_20200101_120000Z_433920000Hz_IQ.wav")
        XCTAssertEqual(sdrsharp.centerFrequency, 433_920_000)
        XCTAssertEqual(sdrsharp.startDate, utc(2020, 1, 1, 12, 0, 0))

        let units = RawIQImport.nameHints("weather_315MHz_250ksps.cu8")
        XCTAssertEqual(units.centerFrequency, 315_000_000)
        XCTAssertEqual(units.sampleRate, 250_000)

        let hdsdr = RawIQImport.nameHints("HDSDR_20240501_080000Z_7074kHz_RF.wav")
        XCTAssertEqual(hdsdr.centerFrequency, 7_074_000)

        let plain = RawIQImport.nameHints("capture.cu8")
        XCTAssertNil(plain.origin)
        XCTAssertNil(plain.sampleRate)
    }

    func testDescribeByExtension() throws {
        let url = directory.appendingPathComponent("weather_433.92MHz_1Msps.cs16")
        try Data(count: 400).write(to: url)
        let description = try RawIQImport.describe(url)
        XCTAssertEqual(description.datatype, .ci16LE)
        XCTAssertTrue(description.datatypeIsKnown)
        XCTAssertEqual(description.centerFrequency ?? 0, 433_920_000, accuracy: 1e-3)
        XCTAssertEqual(description.sampleRate, 1_000_000)

        let bin = directory.appendingPathComponent("x.bin")
        try Data(count: 4).write(to: bin)
        XCTAssertFalse(try RawIQImport.describe(bin).datatypeIsKnown, ".bin only suggests cu8")

        XCTAssertTrue(RawIQImport.canImport(url))
        XCTAssertFalse(RawIQImport.canImport(directory.appendingPathComponent("notes.txt")))
        XCTAssertThrowsError(try RawIQImport.describe(directory.appendingPathComponent("notes.txt")))
    }

    func testOpenWritesSidecarAndReopens() throws {
        // Four cu8 samples: (0,255) (128,128) (255,0) (1,2).
        let url = directory.appendingPathComponent("capture.cu8")
        try Data([0, 255, 128, 128, 255, 0, 1, 2]).write(to: url)
        var description = try RawIQImport.describe(url)
        description.sampleRate = 250_000
        description.centerFrequency = 315_000_000

        let opened = try RawIQImport.open(url, description: description)
        XCTAssertEqual(opened.savedSidecar?.lastPathComponent, "capture.sigmf-meta")
        XCTAssertNil(opened.saveError)
        XCTAssertEqual(opened.recording.sampleCount, 4)
        XCTAssertEqual(opened.recording.name, "capture")
        XCTAssertEqual(opened.recording.centerFrequency, 315_000_000)

        // The sidecar opens as an ordinary SigMF recording reading the raw file.
        let recording = try SigMFRecording(url: directory.appendingPathComponent("capture.sigmf-meta"))
        XCTAssertEqual(recording.dataURL.lastPathComponent, "capture.cu8")
        XCTAssertEqual(recording.datatype, .cu8)
        XCTAssertEqual(recording.sampleRate, 250_000)
        let raw = try SigMFSampleReader(recording: recording).readRaw(at: 2, count: 2)
        XCTAssertEqual([UInt8](raw), [255, 0, 1, 2])

        // Opening the raw file again finds the sidecar.
        XCTAssertEqual(RawIQImport.existingRecording(for: url)?.sampleRate, 250_000)

        // A missing rate is refused.
        description.sampleRate = nil
        XCTAssertThrowsError(try RawIQImport.open(url, description: description))
    }

    func testSidecarNameTakenByAnotherFile() throws {
        let cu8 = directory.appendingPathComponent("same.cu8")
        let cs16 = directory.appendingPathComponent("same.cs16")
        try Data(count: 8).write(to: cu8)
        try Data(count: 8).write(to: cs16)
        var description = RawIQImport.Description(datatype: .cu8, sampleRate: 1e6)
        _ = try RawIQImport.open(cu8, description: description)
        description.datatype = .ci16LE
        let second = try RawIQImport.open(cs16, description: description)
        XCTAssertEqual(second.savedSidecar?.lastPathComponent, "same.cs16.sigmf-meta")
        XCTAssertEqual(RawIQImport.existingRecording(for: cs16)?.datatype, .ci16LE)
        XCTAssertEqual(RawIQImport.existingRecording(for: cu8)?.datatype, .cu8)
    }

    func testOpenWithoutSavingKeepsDescriptionInMemory() throws {
        let url = directory.appendingPathComponent("memory.cf32")
        try Data(count: 64).write(to: url)
        let opened = try RawIQImport.open(url, description: RawIQImport.Description(datatype: .cf32LE, sampleRate: 48_000),
                                          saveSidecar: false)
        XCTAssertNil(opened.savedSidecar)
        XCTAssertEqual(opened.recording.sampleCount, 8)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("memory.sigmf-meta").path))
    }

    /// A 16-bit stereo WAV with an auxi chunk (as HDSDR writes) and a LIST
    /// chunk after the data.
    private func wav(frames: [Int16], rate: Int, center: Int?, trailing: Bool) -> Data {
        var out = Data()
        func u16(_ v: Int) { out.append(UInt8(v & 0xFF)); out.append(UInt8((v >> 8) & 0xFF)) }
        func u32(_ v: Int) { u16(v & 0xFFFF); u16((v >> 16) & 0xFFFF) }
        func tag(_ s: String) { out.append(contentsOf: Array(s.utf8)) }
        tag("RIFF"); u32(0); tag("WAVE")
        tag("fmt "); u32(16); u16(1); u16(2); u32(rate); u32(rate * 4); u16(4); u16(16)
        if let center {
            tag("auxi"); u32(40)
            for v in [2024, 5, 3, 1, 8, 30, 15, 250] { u16(v) }   // start
            for _ in 0 ..< 8 { u16(0) }                           // stop
            u32(center); u32(0)
        }
        tag("data"); u32(frames.count * 2)
        for v in frames { u16(Int(UInt16(bitPattern: v))) }
        if trailing { tag("LIST"); u32(4); tag("INFO") }
        return out
    }

    func testWAVHeaderAndAuxi() throws {
        let url = directory.appendingPathComponent("HDSDR_20240501_080000Z_7074kHz_RF.wav")
        try wav(frames: [1, -1, 2, -2, 3, -3], rate: 192_000, center: 7_100_000, trailing: true).write(to: url)
        let description = try RawIQImport.describe(url)
        XCTAssertEqual(description.datatype, .ci16LE)
        XCTAssertEqual(description.sampleRate, 192_000)
        XCTAssertEqual(description.centerFrequency, 7_100_000, "the auxi chunk wins over the file name")
        XCTAssertEqual(description.headerBytes, 12 + 24 + 48 + 8)
        XCTAssertEqual(description.trailingBytes, 12)
        XCTAssertEqual(description.startDate.map { $0.timeIntervalSince(utc(2024, 5, 1, 8, 30, 15)) } ?? 99, 0.25, accuracy: 1e-6)
        XCTAssertTrue(description.isWAV)

        let opened = try RawIQImport.open(url, description: description)
        XCTAssertEqual(opened.recording.sampleCount, 3)
        let raw = try SigMFSampleReader(recording: opened.recording).readRaw(at: 1, count: 1)
        XCTAssertEqual([UInt8](raw), [2, 0, 0xFE, 0xFF])
    }

    func testWAVRejectsMono() {
        var data = wav(frames: [0, 0], rate: 48_000, center: nil, trailing: false)
        data[22] = 1   // channel count
        XCTAssertThrowsError(try RawIQImport.describeWAV(head: data, fileSize: data.count))
        XCTAssertThrowsError(try RawIQImport.describeWAV(head: Data("nothing here".utf8), fileSize: 12))
    }

    func testAnnotationLookupAndBoxes() {
        let metadata = SigMFMetadata(annotations: [
            ["core:sample_start": .int(1000), "core:sample_count": .int(500), "core:label": .string("burst"),
             "core:freq_lower_edge": .double(433.9e6), "core:freq_upper_edge": .double(433.94e6)],
            ["core:sample_start": .int(0), "core:sample_count": .int(100), "core:comment": .string("first\nsecond")],
            ["core:sample_start": .int(3000), "core:generator": .string("synth")],
            ["core:sample_count": .int(5)],   // no start: skipped
        ])
        let annotations = RecordingAnnotations(metadata: metadata, sampleCount: 4000)
        XCTAssertEqual(annotations.items.count, 3)
        XCTAssertEqual(annotations.items.map(\.label), ["first", "burst", "synth"])
        XCTAssertEqual(annotations.overlapping(0 ..< 50), [0])
        XCTAssertEqual(annotations.overlapping(100 ..< 1000), [])
        XCTAssertEqual(annotations.overlapping(1499 ..< 1600), [1])
        XCTAssertEqual(annotations.overlapping(3900 ..< 4000), [2], "an open end runs to the end of the recording")

        // Lines of 250 samples: 1 to 16 cover the whole recording, then it
        // loops and 17 to 20 cover its first 1000 samples again.
        var lines: [(number: Int, samples: Range<Int>)] = []
        for number in 1 ... 16 { lines.append((number, (number - 1) * 250 ..< number * 250)) }
        for number in 17 ... 20 { lines.append((number, (number - 17) * 250 ..< (number - 16) * 250)) }
        let boxes = annotations.boxes(lines: lines)
        XCTAssertEqual(boxes.filter { $0.index == 0 }.map(\.topLine).sorted(), [1, 17], "shown again after the loop")
        XCTAssertEqual(boxes.first { $0.index == 1 }, RecordingAnnotations.Box(index: 1, topLine: 6, bottomLine: 5))
        XCTAssertEqual(boxes.first { $0.index == 2 }, RecordingAnnotations.Box(index: 2, topLine: 16, bottomLine: 13))
        XCTAssertEqual(boxes.count, 4)
        // The stream counts on when the recording loops.
        XCTAssertEqual(annotations.fileRange(3_750 ..< 4_000), 3_750 ..< 4_000)
        XCTAssertEqual(annotations.fileRange(4_000 ..< 4_250), 0 ..< 250)
        XCTAssertEqual(annotations.fileRange(11_900 ..< 12_150), 0 ..< 150, "across the end: the part after it")
    }

    func testASignalAndItsPulsesShareOneLabel() {
        var items = [RecordingAnnotation(sampleStart: 0, sampleCount: 2_100_000, lowerFrequency: 1e6, upperFrequency: 2e6,
                                         label: "search radar", comment: "PRI 1 ms")]
        items += (0 ..< 2_034).map {
            RecordingAnnotation(sampleStart: 5 + $0 * 1_000, sampleCount: 20, lowerFrequency: 1e6, upperFrequency: 2e6,
                                label: "search radar pulse")
        }
        // Another signal's pulses, elsewhere in the band, are not its own.
        items += (0 ..< 50).map {
            RecordingAnnotation(sampleStart: $0 * 1_000, sampleCount: 20, lowerFrequency: 5e6, upperFrequency: 6e6,
                                label: "search radar pulse")
        }
        let joined = RecordingAnnotations(items, sampleCount: 2_100_000).joined(gap: 6_000)
        XCTAssertEqual(joined.items.map(\.label), ["search radar", "search radar pulse"])
        XCTAssertEqual(joined.items.first?.comment, "PRI 1 ms")
        XCTAssertNil(joined.items.last?.comment)
    }

    func testCrowdedAnnotationsAreJoined() {
        // A pulse every 1,000 samples for 100 pulses, a pause, then 50
        // more; another radar's pulses among them; and one long signal.
        func pulse(_ start: Int, _ label: String, _ low: Double) -> RecordingAnnotation {
            RecordingAnnotation(sampleStart: start, sampleCount: 20, lowerFrequency: low, upperFrequency: low + 1e5, label: label,
                                comment: "pulse at \(start)")
        }
        var items = (0 ..< 100).map { pulse($0 * 1_000, "A", 1e6) }
        items += (0 ..< 50).map { pulse(500_000 + $0 * 1_000, "A", 1e6) }
        items += (0 ..< 80).map { pulse($0 * 1_300 + 7, "B", 2e6) }
        items.append(RecordingAnnotation(sampleStart: 0, sampleCount: 600_000, label: "scene"))
        items.append(pulse(300_000, "alone", 1e6))
        let joined = RecordingAnnotations(items, sampleCount: 600_000).joined(gap: 6_000)
        XCTAssertEqual(joined.items.map(\.label), ["A", "scene", "B", "alone", "A"])
        XCTAssertEqual(joined.items.map(\.sampleCount), [99_020, 600_000, 79 * 1_300 + 20, 20, 49_020])
        XCTAssertNil(joined.items[0].comment, "one pulse's comment does not describe the rest")
        XCTAssertEqual(joined.items[3].comment, "pulse at 300000")
        XCTAssertEqual(joined.boxes(lines: (0 ..< 9).map { ($0, $0 * 66_667 ..< ($0 + 1) * 66_667) }).count, 5)
    }
}

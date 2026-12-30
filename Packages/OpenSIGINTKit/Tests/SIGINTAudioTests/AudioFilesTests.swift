// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import XCTest
@testable import SIGINTAudio

final class AudioFilesTests: XCTestCase {
    func testWAVHeaderAndSamples() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("oss-test-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try WAVWriter(url: url, sampleRate: 48_000)
        try writer.append([0, 0.5, -0.5, 2])
        try writer.finish()
        let data = try Data(contentsOf: url)
        XCTAssertEqual(data.count, 44 + 8)
        XCTAssertEqual(String(decoding: data.prefix(4), as: UTF8.self), "RIFF")
        func u32(_ offset: Int) -> UInt32 { data[offset ..< offset + 4].reversed().reduce(0) { ($0 << 8) | UInt32($1) } }
        func i16(_ offset: Int) -> Int16 { Int16(bitPattern: UInt16(data[offset]) | UInt16(data[offset + 1]) << 8) }
        XCTAssertEqual(u32(4), 36 + 8)
        XCTAssertEqual(u32(24), 48_000)
        XCTAssertEqual(u32(40), 8)
        XCTAssertEqual(i16(44), 0)
        XCTAssertEqual(i16(46), 16_383)
        XCTAssertEqual(i16(48), -16_383)
        XCTAssertEqual(i16(50), 32_767, "clipped")
        XCTAssertEqual(writer.duration, 4.0 / 48_000)
    }

    func testRingBufferWaitsThenPlaysThenRefills() {
        let ring = AudioRingBuffer(capacity: 100, startLevel: 10, maxLevel: 50)
        var out = [Float](repeating: 1, count: 8)
        ring.write([Float](repeating: 1, count: 5))
        out.withUnsafeMutableBufferPointer { ring.read(into: $0.baseAddress!, frames: 8, gain: 1) }
        XCTAssertEqual(out, [Float](repeating: 0, count: 8), "silent until the start level is queued")
        ring.write([Float](repeating: 1, count: 5))
        out.withUnsafeMutableBufferPointer { ring.read(into: $0.baseAddress!, frames: 8, gain: 0.5) }
        XCTAssertEqual(out, [Float](repeating: 0.5, count: 8))
        XCTAssertEqual(ring.level, 2)
        // Running dry is a break in the sound; waiting to start is not.
        XCTAssertEqual(ring.breaks, 0)
        for _ in 0 ..< 2 { out.withUnsafeMutableBufferPointer { ring.read(into: $0.baseAddress!, frames: 8, gain: 1) } }
        XCTAssertEqual(ring.breaks, 1)
    }

    func testRingBufferSkipsAheadWhenTooFull() {
        let ring = AudioRingBuffer(capacity: 100, startLevel: 10, maxLevel: 50)
        ring.write([Float](repeating: 1, count: 60))
        XCTAssertEqual(ring.level, 10)
    }
}

// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore
@testable import SIGINTStation
import XCTest

final class SampleRingTests: XCTestCase {
    /// Interleaved I/Q where sample n has I = Q = ramp(n), within full scale.
    private static func ramp(start: Int, count: Int) -> [Float] {
        var samples = [Float](repeating: 0, count: 2 * count)
        for n in 0 ..< count {
            let v = Float((start + n) % 200 - 100) / 128
            samples[2 * n] = v
            samples[2 * n + 1] = -v
        }
        return samples
    }

    private static func block(start: Int, count: Int, center: Double? = 10e6, rate: Double = 1e6,
                       tags: [StreamTag] = []) -> IQBlock {
        IQBlock(samples: Self.ramp(start: start, count: count), sampleRate: rate, centerFrequency: center,
                startIndex: start, tags: tags)
    }

    func testRoundTripInEachStorage() {
        for (storage, tolerance) in [(SampleStorage.float32, Float(0)), (.int16, 1 / 32767), (.int8, 1 / 127)] {
            let ring = SampleRing(storage: storage, capacity: 1_000)
            ring.append(Self.block(start: 0, count: 300))
            let (samples, range) = ring.floats(0 ..< 300)
            XCTAssertEqual(range, 0 ..< 300)
            let expected = Self.ramp(start: 0, count: 300)
            for i in samples.indices {
                XCTAssertEqual(samples[i], expected[i], accuracy: tolerance, "\(storage) value \(i)")
            }
        }
    }

    func testBytesFollowStorage() {
        XCTAssertEqual(SampleRing(storage: .int8, capacity: 1_000).bytes, 2_000)
        XCTAssertEqual(SampleRing(storage: .int16, capacity: 1_000).bytes, 4_000)
        XCTAssertEqual(SampleRing(storage: .float32, capacity: 1_000).bytes, 8_000)
        // 30 s of a 20 MS/s HackRF in its own 8-bit format: 1.2 GB.
        let hackRF = SampleRing.capacityBytes(storage: .int8, seconds: 30, sampleRate: 20e6)
        XCTAssertEqual(hackRF, 1_200_000_000)
        XCTAssertEqual(SampleStorage.fitting(adcBits: 8), .int8)
        XCTAssertEqual(SampleStorage.fitting(adcBits: 14), .int16)
        XCTAssertEqual(SampleStorage.fitting(adcBits: nil), .float32)
    }

    func testFullScaleIsClipped() {
        let ring = SampleRing(storage: .int16, capacity: 10)
        ring.append(IQBlock(samples: [2, -2, 0.5, -0.5], sampleRate: 1, centerFrequency: nil, startIndex: 0))
        let (samples, _) = ring.floats(0 ..< 2)
        XCTAssertEqual(samples[0], 32_767 / 32_768, accuracy: 1e-7)
        XCTAssertEqual(samples[1], -1, accuracy: 1e-7)
        XCTAssertEqual(samples[2], 0.5, accuracy: 1e-7)
    }

    /// Driver samples (code / 32768 for 16 bits, code / 128 for 8 bits)
    /// come back exactly, the most negative code included.
    func testDriverSamplesComeBackExactly() {
        for (storage, scale, codes) in [(SampleStorage.int16, Float(32_768), [-32_768, -1, 0, 1, 12_345, 32_767]),
                                        (.int8, 128, [-128, -1, 0, 1, 77, 127])] {
            let input = codes.map { Float($0) / scale }
            let ring = SampleRing(storage: storage, capacity: 16)
            ring.append(IQBlock(samples: input, sampleRate: 1, centerFrequency: nil, startIndex: 0))
            let (samples, _) = ring.floats(0 ..< input.count / 2)
            XCTAssertEqual(samples, input, "\(storage)")
        }
    }

    /// A jump backwards (a seek) forgets every tag of the old stream, even
    /// one at an index the new stream will reach again.
    func testJumpBackwardsForgetsOldTags() {
        let ring = SampleRing(storage: .int16, capacity: 1_000)
        ring.append(Self.block(start: 0, count: 100))
        ring.append(Self.block(start: 500, count: 100, tags: [StreamTag(sampleIndex: 550, .overload(true))]))
        XCTAssertEqual(ring.tags(in: 0 ..< 1_000).count, 2)
        ring.append(Self.block(start: 200, count: 100))
        XCTAssertEqual(ring.tags(in: 0 ..< 1_000), [])
        XCTAssertEqual(ring.indexRange, 200 ..< 300)
    }

    func testWrapsAndKeepsNewest() {
        let ring = SampleRing(storage: .float32, capacity: 1_000)
        for k in 0 ..< 7 { ring.append(Self.block(start: k * 300, count: 300)) }
        XCTAssertEqual(ring.indexRange, 1_100 ..< 2_100)
        let (samples, range) = ring.floats(0 ..< 2_100)
        XCTAssertEqual(range, 1_100 ..< 2_100)
        XCTAssertEqual(samples, Self.ramp(start: 1_100, count: 1_000))
    }

    func testBlockLongerThanRingKeepsItsEnd() {
        let ring = SampleRing(storage: .float32, capacity: 100)
        ring.append(Self.block(start: 0, count: 250))
        XCTAssertEqual(ring.indexRange, 150 ..< 250)
        XCTAssertEqual(ring.floats(150 ..< 250).samples, Self.ramp(start: 150, count: 100))
    }

    func testShortGapReadsAsZerosAndIsTagged() {
        let ring = SampleRing(storage: .float32, capacity: 1_000)
        ring.append(Self.block(start: 0, count: 100))
        ring.append(Self.block(start: 150, count: 100))
        XCTAssertEqual(ring.indexRange, 0 ..< 250)
        XCTAssertEqual(ring.droppedSamples, 50)
        XCTAssertEqual(ring.tags(in: 0 ..< 250), [StreamTag(sampleIndex: 150, .samplesDropped(50))])
        let gap = ring.floats(100 ..< 150).samples
        XCTAssertEqual(gap, [Float](repeating: 0, count: 100))
        XCTAssertEqual(ring.floats(150 ..< 250).samples, Self.ramp(start: 150, count: 100))
    }

    func testJumpBackStartsOver() {
        let ring = SampleRing(storage: .float32, capacity: 1_000)
        ring.append(Self.block(start: 500, count: 100))
        ring.append(Self.block(start: 0, count: 100, tags: [StreamTag(sampleIndex: 0, .streamStart)]))
        XCTAssertEqual(ring.indexRange, 0 ..< 100)
        XCTAssertEqual(ring.tags(in: 0 ..< 100), [StreamTag(sampleIndex: 0, .streamStart)])
    }

    /// A recording moved forward by hand: the part passed over was not lost.
    func testATaggedJumpForwardStartsOverWithNothingDropped() {
        let ring = SampleRing(storage: .float32, capacity: 1_000)
        ring.append(Self.block(start: 0, count: 100))
        let tag = StreamTag(sampleIndex: 300, .streamStart)
        ring.append(Self.block(start: 300, count: 100, tags: [tag]))
        XCTAssertEqual(ring.indexRange, 300 ..< 400)
        XCTAssertEqual(ring.tags(in: 0 ..< 400), [tag])
        XCTAssertEqual(ring.droppedSamples, 0)
        // A loop carries straight on, so what was played stays.
        ring.append(Self.block(start: 400, count: 100, tags: [StreamTag(sampleIndex: 400, .streamStart)]))
        XCTAssertEqual(ring.indexRange, 300 ..< 500)
    }

    func testSegmentsFollowRetunes() {
        let ring = SampleRing(storage: .float32, capacity: 1_000)
        ring.append(Self.block(start: 0, count: 100, center: 10e6))
        ring.append(Self.block(start: 100, count: 100, center: 14e6,
                          tags: [StreamTag(sampleIndex: 100, .retune(centerFrequencyHz: 14e6))]))
        XCTAssertEqual(ring.segment(at: 50)?.centerFrequency, 10e6)
        XCTAssertEqual(ring.segment(at: 150)?.centerFrequency, 14e6)
        XCTAssertNil(ring.segment(at: 500))
        // Once the 10 MHz samples age out, the 14 MHz segment still applies.
        for k in 2 ..< 13 { ring.append(Self.block(start: k * 100, count: 100, center: 14e6)) }
        XCTAssertEqual(ring.indexRange, 300 ..< 1_300)
        XCTAssertEqual(ring.segment(at: 300)?.centerFrequency, 14e6)
        XCTAssertEqual(ring.tags(in: 0 ..< 1_300), [], "tags on aged-out samples are dropped")
    }

    func testTimeAnchorLookup() {
        let ring = SampleRing(storage: .float32, capacity: 10_000)
        let a = TimeAnchor(sampleIndex: 99, time: 1_000, sampleRate: 1e6, uncertainty: 0.01, source: .hostClock)
        let b = TimeAnchor(sampleIndex: 1_099, time: 1_000.001, sampleRate: 1e6, uncertainty: 0.01, source: .hostClock)
        ring.append(Self.block(start: 0, count: 100, tags: [StreamTag(sampleIndex: 0, .time(a))]))
        ring.append(Self.block(start: 1_000, count: 100, tags: [StreamTag(sampleIndex: 1_000, .time(b))]))
        XCTAssertEqual(ring.timeAnchor(atOrBefore: 500), a)
        XCTAssertEqual(ring.timeAnchor(atOrBefore: 1_050), b)
    }

    func testReadersKeepTheirOwnPlace() throws {
        let ring = SampleRing(storage: .float32, capacity: 1_000)
        ring.append(Self.block(start: 0, count: 200))
        let fromOldest = ring.makeReader(start: .oldest, policy: .lossless)
        let fromNewest = ring.makeReader(start: .newest, policy: .lossless)
        let back = ring.makeReader(start: .samplesBack(50), policy: .lossless)
        ring.append(Self.block(start: 200, count: 100))

        var out = [Float](repeating: 0, count: 2 * 1_000)
        let a = try out.withUnsafeMutableBufferPointer { try fromOldest.read(into: $0) }
        XCTAssertEqual(a.range, 0 ..< 300)
        XCTAssertEqual(Array(out[0 ..< 600]), Self.ramp(start: 0, count: 300))
        let b = try out.withUnsafeMutableBufferPointer { try fromNewest.read(into: $0) }
        XCTAssertEqual(b.range, 200 ..< 300)
        let c = try out.withUnsafeMutableBufferPointer { try back.read(into: $0) }
        XCTAssertEqual(c.range, 150 ..< 300)
        XCTAssertEqual(fromOldest.available, 0)
    }

    func testReadIsLimitedByOutputRoom() throws {
        let ring = SampleRing(storage: .int16, capacity: 1_000)
        ring.append(Self.block(start: 0, count: 500))
        let reader = ring.makeReader(start: .oldest, policy: .lossless)
        var out = [Float](repeating: 0, count: 2 * 128)
        var total = 0
        while true {
            let got = try out.withUnsafeMutableBufferPointer { try reader.read(into: $0) }
            if got.count == 0 { break }
            XCTAssertEqual(got.range.lowerBound, total)
            total += got.count
        }
        XCTAssertEqual(total, 500)
    }

    func testLosslessReaderReportsOverrun() throws {
        let ring = SampleRing(storage: .float32, capacity: 1_000)
        let reader = ring.makeReader(start: .newest, policy: .lossless)
        for k in 0 ..< 5 { ring.append(Self.block(start: k * 300, count: 300)) }
        var out = [Float](repeating: 0, count: 2 * 2_000)
        XCTAssertThrowsError(try out.withUnsafeMutableBufferPointer { try reader.read(into: $0) }) { error in
            XCTAssertEqual(error as? SampleRing.Overrun, SampleRing.Overrun(lost: 500, resumeIndex: 500))
        }
        let next = try out.withUnsafeMutableBufferPointer { try reader.read(into: $0) }
        XCTAssertEqual(next.range, 500 ..< 1_500)
    }

    func testSkipAheadReaderJumpsToRecentSamples() throws {
        let ring = SampleRing(storage: .float32, capacity: 10_000)
        let reader = ring.makeReader(start: .newest, policy: .skipAhead(maxLag: 400))
        for k in 0 ..< 10 { ring.append(Self.block(start: k * 300, count: 300)) }
        var out = [Float](repeating: 0, count: 2 * 2_000)
        let got = try out.withUnsafeMutableBufferPointer { try reader.read(into: $0) }
        XCTAssertEqual(got.skipped, 2_600)
        XCTAssertEqual(got.range, 2_600 ..< 3_000)
    }

    func testStoredSamplesAreLentInTwoPartsAcrossTheWrap() {
        let ring = SampleRing(storage: .int16, capacity: 1_000)
        for k in 0 ..< 4 { ring.append(Self.block(start: k * 300, count: 300)) }
        // Held: 200 ..< 1200; slots of 900 ..< 1100 wrap at 1000.
        let parts = ring.withStoredSamples(900 ..< 1_100) { span in
            (span.range, span.first.count, span.second?.count ?? 0, span.storage)
        }
        XCTAssertEqual(parts?.0, 900 ..< 1_100)
        XCTAssertEqual(parts?.1, 100 * 4)
        XCTAssertEqual(parts?.2, 100 * 4)
        XCTAssertEqual(parts?.3, .int16)
        XCTAssertNil(ring.withStoredSamples(0 ..< 100) { _ in 1 })
    }

    /// A driver thread writing while a lossless reader keeps up: every
    /// sample arrives once and in order.
    func testConcurrentWriterAndReader() throws {
        let capacity = 1 << 16
        let ring = SampleRing(storage: .int16, capacity: capacity)
        let reader = ring.makeReader(start: .newest, policy: .lossless)
        let blocks = 400
        let size = 1_000
        // The writer stays less than a ring behind the reader, so a slow
        // runner (sanitizers) that pauses the reader doesn't make it overrun:
        // overruns are tested elsewhere, this tests reading while writing.
        let progress = ReadProgress()
        let writer = Thread {
            for k in 0 ..< blocks {
                while (k + 1) * size - progress.value > capacity - size { usleep(50) }
                ring.append(Self.block(start: k * size, count: size))
                if k % 8 == 0 { usleep(200) }
            }
        }
        writer.start()
        var out = [Float](repeating: 0, count: 2 * 4_096)
        var next = 0
        let deadline = Date().addingTimeInterval(20)
        while next < blocks * size, Date() < deadline {
            let got = try out.withUnsafeMutableBufferPointer { try reader.read(into: $0) }
            if got.count == 0 { usleep(100); continue }
            XCTAssertEqual(got.range.lowerBound, next)
            let expected = Self.ramp(start: got.range.lowerBound, count: got.count)
            for i in 0 ..< 2 * got.count where abs(out[i] - expected[i]) > 1e-4 {
                XCTFail("sample \(got.range.lowerBound + i / 2) differs")
                break
            }
            next = got.range.upperBound
            progress.value = next
        }
        XCTAssertEqual(next, blocks * size)
    }

    /// How far the reader has got, shared with the writer thread.
    private final class ReadProgress: @unchecked Sendable {
        private let lock = NSLock()
        private var stored = 0
        var value: Int {
            get { lock.withLock { stored } }
            set { lock.withLock { stored = newValue } }
        }
    }

    /// Throughput in this build: writing 16-bit storage and reading it back
    /// as floats. Printed for the record, not asserted (debug builds are
    /// much slower than the app's release build).
    func testThroughputIsReported() throws {
        let ring = SampleRing(storage: .int16, capacity: 1 << 20)
        let reader = ring.makeReader(start: .newest, policy: .lossless)
        let size = 16_384
        let input = Self.ramp(start: 0, count: size)
        var out = [Float](repeating: 0, count: 2 * size)
        let rounds = 128
        let started = Date()
        for k in 0 ..< rounds {
            input.withUnsafeBufferPointer {
                ring.append(interleaved: $0, startIndex: k * size, centerFrequency: 1e6, sampleRate: 1e6)
            }
            _ = try out.withUnsafeMutableBufferPointer { try reader.read(into: $0) }
        }
        let seconds = Date().timeIntervalSince(started)
        let nanosecondsPerSample = seconds * 1e9 / Double(rounds * size)
        print("SampleRing int16 write + read: \(String(format: "%.1f", nanosecondsPerSample)) ns per sample")
        XCTAssertEqual(reader.position, rounds * size)
    }

    // MARK: Copies of a range

    func testACopyMatchesTheRingInMemoryAndInAFile() throws {
        for storage in SampleStorage.allCases {
            // Wrapped round, over more than one chunk, with a retune and gaps.
            let ring = SampleRing(storage: storage, capacity: 100_000)
            let time = TimeAnchor(sampleIndex: 1_000, time: 5, sampleRate: 1e6, uncertainty: 0, source: .hostClock)
            ring.append(Self.block(start: 0, count: 60_000, tags: [StreamTag(sampleIndex: 1_000, .time(time))]))
            ring.append(Self.block(start: 60_100, count: 30_000))
            ring.append(Self.block(start: 90_100, count: 9_900, center: 11e6))
            for directory in [nil, FileManager.default.temporaryDirectory] {
                let range = 20_000 ..< 95_000
                let copy = try XCTUnwrap(try ring.copy(of: range, inFileAt: directory))
                XCTAssertEqual(copy.isInFile, directory != nil)
                XCTAssertEqual(copy.indexRange, range)
                XCTAssertEqual(copy.floats(range).samples, ring.floats(range).samples)
                XCTAssertEqual(copy.segments(in: range), ring.segments(in: range))
                XCTAssertEqual(copy.timeAnchor(atOrBefore: 20_000), time, "an anchor from before the range is kept")
                let part = 50_000 ..< 80_000
                let own = try XCTUnwrap(copy.slice(channel: 0, range: part))
                XCTAssertEqual(own.samples, ring.slice(channel: 0, range: part)?.samples)
                XCTAssertEqual(own.missingSamples, 100)
            }
            // Ends inside the gap: the missing samples still count.
            let short = try XCTUnwrap(try ring.copy(of: 50_000 ..< 60_040))
            XCTAssertEqual(short.slice(channel: 0, range: 50_000 ..< 60_040)?.missingSamples, 40)
        }
    }

    func testACopyOutlivesTheRingsSamples() throws {
        let ring = SampleRing(storage: .int16, capacity: 1_000)
        ring.append(Self.block(start: 0, count: 1_000))
        let before = ring.floats(500 ..< 900).samples
        let copy = try XCTUnwrap(try ring.copy(of: 500 ..< 900, inFileAt: FileManager.default.temporaryDirectory))
        ring.append(Self.block(start: 1_000, count: 5_000))
        XCTAssertEqual(copy.floats(500 ..< 900).samples, before)
        XCTAssertNil(try ring.copy(of: 500 ..< 900), "nothing of it is left in the ring")
        XCTAssertEqual(try ring.copy(of: 4_900 ..< 5_100)?.indexRange, 5_000 ..< 5_100)
        XCTAssertThrowsError(try ring.copy(of: 5_000 ..< 5_100, inFileAt: URL(fileURLWithPath: "/nonexistent-folder")))
    }

    func testACopyMadeWhileTheRingIsWrittenHasNoTears() async throws {
        let ring = SampleRing(storage: .float32, capacity: 200_000)
        ring.append(Self.block(start: 0, count: 200_000))
        let writer = Task.detached {
            for i in 0 ..< 200 { ring.append(Self.block(start: 200_000 + i * 2_000, count: 2_000)) }
        }
        for _ in 0 ..< 10 {
            guard let copy = try ring.copy(of: ring.indexRange) else { continue }
            let held = copy.indexRange
            XCTAssertEqual(copy.floats(held).samples, Self.ramp(start: held.lowerBound, count: held.count))
        }
        await writer.value
    }
}

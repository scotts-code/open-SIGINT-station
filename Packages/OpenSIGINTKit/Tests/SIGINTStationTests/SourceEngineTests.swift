// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTAnalysis
import SIGINTCore
import SIGINTDisplay
import SIGINTProfiles
import SIGINTSources
@testable import SIGINTStation
import XCTest

final class SourceEngineTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    /// Samples whose I value tells their index (mod 1000), in full-scale
    /// units an int16 ring keeps to within 1/32767.
    private static func block(_ start: Int, count: Int = 1_000, frequency: Double = 10e6, channel: Int = 0,
                              rate: Double = 2e6) -> IQBlock {
        var samples = [Float](repeating: 0, count: 2 * count)
        for n in 0 ..< count {
            samples[2 * n] = Float((start + n) % 1_000) / 1_000
            samples[2 * n + 1] = -0.5
        }
        return IQBlock(samples: samples, sampleRate: rate, centerFrequency: frequency, startIndex: start, channel: channel)
    }

    private var context: RecordingContext {
        let settings = ReceiverSettings(sampleRate: 2e6, centerFrequencyHz: 10e6, inputName: "Tuner 1 Hi-Z",
                                        modeName: "single tuner", gain: .fixed(dB: 40))
        return RecordingContext(receiver: .rspduo, settings: settings)
    }

    /// A recording that loops: the second time round starts at 4,000.
    func testALoopKeepsTheSignalAndSplitsARecording() throws {
        let engine = SourceEngine(rollingSeconds: 0.004)
        for i in 0 ..< 8 {
            var block = Self.block(i * 1_000)
            if i % 4 == 0 {
                let anchor = TimeAnchor(sampleIndex: i * 1_000, time: 5_000, sampleRate: 2e6, uncertainty: 1, source: .recording)
                block.tags = [StreamTag(sampleIndex: i * 1_000, .streamStart), StreamTag(sampleIndex: i * 1_000, .time(anchor))]
            }
            engine.ingest(block)
        }
        XCTAssertEqual(engine.sampleRange(channel: 0), 0 ..< 8_000)
        let slice = try XCTUnwrap(engine.slice(channel: 0, range: 3_500 ..< 4_500))
        XCTAssertEqual(slice.count, 1_000)
        XCTAssertEqual(slice.missingSamples, 0)

        try engine.startRecording(baseURL: directory.appendingPathComponent("loop"), context: context, channel: 0,
                                  fromBufferSeconds: 0.003)
        try engine.stopRecording()
        let recording = try SigMFRecording(url: directory.appendingPathComponent("loop.sigmf-meta"))
        XCTAssertEqual(recording.sampleCount, 6_000)
        XCTAssertEqual(recording.metadata.captureStarts, [0, 2_000], "a new piece where the recording looped")
        // Sample 2,000 of the first time round, not of the second.
        let start = try XCTUnwrap(recording.metadata.startDate).timeIntervalSince1970
        XCTAssertEqual(start, 5_000.001, accuracy: 1e-3)
    }

    func testTheOldestSamplesKeepTheirTimeAnchor() throws {
        let engine = SourceEngine(rollingSeconds: 0.0025)
        for i in 0 ..< 20 {
            var block = Self.block(i * 1_000)
            let anchor = TimeAnchor(sampleIndex: 0, time: 100, sampleRate: 2e6, uncertainty: 1, source: .recording)
            if i == 0 { block.tags = [StreamTag(sampleIndex: 0, .time(anchor))] }
            engine.ingest(block)
        }
        XCTAssertEqual(try XCTUnwrap(engine.timeAnchor(channel: 0, near: 16_000)).time, 100)
    }

    func testKeepsEveryTunerAndTheLastSeconds() {
        // 2.5 ms at 2 MS/s is 5,000 samples.
        let engine = SourceEngine(rollingSeconds: 0.0025)
        for i in 0 ..< 10 { engine.ingest(Self.block(i * 1_000)) }
        engine.ingest(Self.block(0, channel: 1))
        XCTAssertEqual(engine.sampleRange(channel: 0), 5_000 ..< 10_000)
        XCTAssertEqual(engine.sampleRange(channel: 1), 0 ..< 1_000)
        XCTAssertNil(engine.sampleRange(channel: 2))

        let slice = engine.slice(channel: 0, range: 4_000 ..< 6_500)
        XCTAssertEqual(slice?.startIndex, 5_000)
        XCTAssertEqual(slice?.count, 1_500)
        XCTAssertEqual(slice?.tooOldSamples, 1_000)
        XCTAssertEqual(slice?.missingSamples, 0)
        XCTAssertEqual(slice?.retuned, false)
        XCTAssertEqual(slice?.centerFrequency, 10e6)
        XCTAssertEqual(slice?.sampleRate, 2e6)
        XCTAssertEqual(slice?.samples[2 * 10] ?? 0, 0.010, accuracy: 1e-4)
        XCTAssertEqual(slice?.samples[1] ?? 0, -0.5, accuracy: 1e-4)
    }

    func testSliceAfterRetuneKeepsTheNewestTuning() {
        let engine = SourceEngine(rollingSeconds: 1)
        engine.ingest(Self.block(0))
        engine.ingest(Self.block(1_000))
        engine.ingest(Self.block(2_000, frequency: 11e6))
        let slice = engine.slice(channel: 0, range: 500 ..< 2_500)
        XCTAssertEqual(slice?.retuned, true)
        XCTAssertEqual(slice?.startIndex, 2_000)
        XCTAssertEqual(slice?.count, 500)
        XCTAssertEqual(slice?.centerFrequency, 11e6)
        XCTAssertEqual(slice?.tooOldSamples, 0)
        // Within one tuning: not retuned.
        XCTAssertEqual(engine.slice(channel: 0, range: 0 ..< 1_500)?.retuned, false)
        XCTAssertEqual(engine.slice(channel: 0, range: 0 ..< 1_500)?.centerFrequency, 10e6)
    }

    func testDroppedSamplesCountAsMissing() {
        let engine = SourceEngine(rollingSeconds: 1)
        engine.ingest(Self.block(0))
        engine.ingest(Self.block(1_300))
        XCTAssertEqual(engine.status().dropped, 300)
        let slice = engine.slice(channel: 0, range: 900 ..< 1_400)
        XCTAssertEqual(slice?.count, 500)
        XCTAssertEqual(slice?.missingSamples, 300)
        XCTAssertEqual(slice?.samples[2 * 200] ?? 1, 0)
        engine.resetDropCount()
        XCTAssertEqual(engine.status().dropped, 0)
    }

    func testNewRateStartsAgainAndRestartEmpties() {
        let engine = SourceEngine(rollingSeconds: 1)
        engine.ingest(Self.block(0))
        engine.ingest(Self.block(1_000))
        engine.ingest(Self.block(2_000, rate: 1e6))
        XCTAssertEqual(engine.sampleRange(channel: 0), 2_000 ..< 3_000)
        XCTAssertEqual(engine.slice(channel: 0, range: 0 ..< 3_000)?.sampleRate, 1e6)
        engine.ingest(Self.block(0, rate: 1e6))
        XCTAssertEqual(engine.sampleRange(channel: 0), 0 ..< 1_000)
        engine.reset()
        XCTAssertNil(engine.sampleRange(channel: 0))
    }

    func testNewLengthKeepsTheNewestSamples() {
        let engine = SourceEngine(rollingSeconds: 0.005)
        for i in 0 ..< 10 { engine.ingest(Self.block(i * 1_000)) }
        XCTAssertEqual(engine.sampleRange(channel: 0), 0 ..< 10_000)
        engine.setRollingDuration(0.002)
        engine.ingest(Self.block(10_000))
        XCTAssertEqual(engine.sampleRange(channel: 0), 7_000 ..< 11_000)
        XCTAssertEqual(engine.slice(channel: 0, range: 7_000 ..< 7_001)?.samples.first ?? 1, 0, accuracy: 1e-4)
        engine.setRollingDuration(0.01)
        engine.ingest(Self.block(11_000))
        XCTAssertEqual(engine.sampleRange(channel: 0), 7_000 ..< 12_000)
        XCTAssertEqual(engine.ring(channel: 0)?.capacity, 20_000)
        XCTAssertEqual(engine.slice(channel: 0, range: 8_123 ..< 8_124)?.samples.first ?? 0, 0.123, accuracy: 1e-4)
    }

    func testMemoryLimitShortensTheBuffer() {
        let engine = SourceEngine(rollingSeconds: 30, storage: .int16, maximumBytesPerTuner: 8_000_000)
        XCTAssertEqual(engine.capacity(sampleRate: 10e6), 2_000_000)
        XCTAssertEqual(engine.bufferReach(sampleRate: 10e6), 0.2, accuracy: 1e-9)
        XCTAssertEqual(engine.capacity(sampleRate: 1_000), 30_000)
    }

    /// The slices match the old block buffer's for the same stream, gaps and
    /// retunes included (step 2 must not change what the screen sees).
    func testSlicesMatchTheOldBuffer() {
        let engine = SourceEngine(rollingSeconds: 0.01)
        var old = RollingIQBuffer(duration: 0.01, maximumBytesPerChannel: 1 << 30, storage: .int16)
        var index = 0
        var frequency = 10e6
        for step in 0 ..< 60 {
            if step % 13 == 12 { index += 250 }
            if step % 17 == 16 { frequency += 1e5 }
            let block = Self.block(index, count: 700, frequency: frequency)
            engine.ingest(block)
            old.append(block)
            index += 700
        }
        let held = old.sampleRange(channel: 0)!
        for (lower, upper) in [(held.lowerBound - 500, held.lowerBound + 3_000), (held.upperBound - 9_000, held.upperBound),
                               (held.lowerBound + 1_234, held.lowerBound + 5_678)] {
            let a = engine.slice(channel: 0, range: lower ..< upper)
            let b = old.slice(channel: 0, range: lower ..< upper)
            XCTAssertEqual(a?.startIndex, b?.startIndex)
            XCTAssertEqual(a?.count, b?.count)
            XCTAssertEqual(a?.centerFrequency, b?.centerFrequency)
            XCTAssertEqual(a?.retuned, b?.retuned)
            XCTAssertEqual(a?.missingSamples, b?.missingSamples)
            // The ring scales by 32768 (as the drivers do), the old buffer
            // by 32767: allow one int16 step.
            let x = a?.samples ?? [], y = b?.samples ?? []
            XCTAssertEqual(x.count, y.count)
            XCTAssertLessThan(zip(x, y).map { abs($0 - $1) }.max() ?? 0, 1.5 / 32767)
        }
    }

    func testRecordingFromTheBufferCarriesOnLive() throws {
        let engine = SourceEngine(rollingSeconds: 0.0025)
        for i in 0 ..< 10 { engine.ingest(Self.block(i * 1_000)) }
        try engine.startRecording(baseURL: directory.appendingPathComponent("rolling"), context: context, channel: 0,
                                  fromBufferSeconds: 0.001, now: Date(timeIntervalSince1970: 1_000))
        engine.ingest(Self.block(10_000))
        engine.ingest(Self.block(0, channel: 1))
        XCTAssertEqual(engine.status().recordedSeconds, 0.0015, accuracy: 1e-9)
        try engine.stopRecording()
        XCTAssertEqual(engine.status().recordedSeconds, 0)
        let data = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .first { $0.pathExtension == "sigmf-data" }
        let size = try XCTUnwrap(data.flatMap { try? FileManager.default.attributesOfItem(atPath: $0.path)[.size] as? Int })
        XCTAssertEqual(size, 3_000 * 8)
    }

    func testRecordingFromTheBufferLeavesOutDroppedSamples() throws {
        let engine = SourceEngine(rollingSeconds: 1)
        engine.ingest(Self.block(0))
        engine.ingest(Self.block(1_500))
        try engine.startRecording(baseURL: directory.appendingPathComponent("gap"), context: context, channel: 0,
                                  fromBufferSeconds: 1)
        try engine.stopRecording()
        let data = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .first { $0.pathExtension == "sigmf-data" }
        let size = try XCTUnwrap(data.flatMap { try? FileManager.default.attributesOfItem(atPath: $0.path)[.size] as? Int })
        XCTAssertEqual(size, 2_000 * 8)
        let meta = try String(contentsOf: data!.deletingPathExtension().appendingPathExtension("sigmf-meta"), encoding: .utf8)
        XCTAssertTrue(meta.contains(IQRecorder.droppedSamplesKey))
    }

    /// A disk that pauses costs nothing until the queue is full; past that
    /// the recording notes a gap and goes on.
    func testAPausedDiskQueuesThenLeavesAGap() throws {
        let recorder = try IQRecorder(baseURL: directory.appendingPathComponent("slow"), context: context, channel: 0)
        let queue = RecordingQueue(recorder: recorder, limit: 3_000)
        queue.queue.suspend()
        for i in 0 ..< 5 { XCTAssertNil(queue.append(Self.block(i * 1_000))) }
        XCTAssertEqual(queue.waiting, 3_000)
        XCTAssertEqual(queue.skipped, 2_000)
        XCTAssertEqual(queue.duration, 3_000 / 2e6, accuracy: 1e-12)
        queue.queue.resume()
        queue.queue.sync {}
        XCTAssertEqual(queue.waiting, 0)
        XCTAssertNil(queue.append(Self.block(5_000)))
        try queue.finish()
        let recording = try SigMFRecording(url: directory.appendingPathComponent("slow.sigmf-meta"))
        XCTAssertEqual(recording.sampleCount, 4_000)
        XCTAssertEqual(recording.metadata.captures.last?[IQRecorder.droppedSamplesKey]?.intValue, 2_000)
    }

    /// Ending takes the recording off the stream at once; the file is whole
    /// after the returned work has run.
    func testEndingLeavesTheRestForLater() throws {
        let engine = SourceEngine(rollingSeconds: 1)
        try engine.startRecording(baseURL: directory.appendingPathComponent("end"), context: context, channel: 0, fromBufferSeconds: nil)
        engine.ingest(Self.block(0))
        let finish = engine.endRecording()
        engine.ingest(Self.block(1_000))
        XCTAssertFalse(engine.waitForEndedRecordings(seconds: 0.01))
        try finish()
        XCTAssertTrue(engine.waitForEndedRecordings(seconds: 0.01))
        XCTAssertEqual(try SigMFRecording(url: directory.appendingPathComponent("end.sigmf-meta")).sampleCount, 1_000)
        XCTAssertEqual(engine.recordingBacklog(), 0)
    }

    func testRecordingStopsOnANewRate() throws {
        let engine = SourceEngine(rollingSeconds: 1)
        engine.ingest(Self.block(0))
        try engine.startRecording(baseURL: directory.appendingPathComponent("live"), context: context, channel: 0,
                                  fromBufferSeconds: nil)
        engine.ingest(Self.block(1_000))
        engine.ingest(Self.block(2_000, rate: 1e6))
        XCTAssertTrue(engine.waitForEndedRecordings(seconds: 10))
        XCTAssertEqual(engine.status().recorderProblem, "Recording stopped: the sample rate changed.")
    }

    /// The recording's start time comes from the stream's time anchor
    /// (sample 9,999 at t = 2,000 s), counted back to the first sample
    /// written, not from the clock.
    func testRecordingFromTheBufferTakesItsTimeFromTheStream() throws {
        let engine = SourceEngine(rollingSeconds: 1)
        for i in 0 ..< 10 {
            var block = Self.block(i * 1_000)
            if i == 9 {
                block.tags = [StreamTag(sampleIndex: 9_999, .time(TimeAnchor(sampleIndex: 9_999, time: 2_000, sampleRate: 2e6,
                                                                              uncertainty: 0.01, source: .hostClock)))]
            }
            engine.ingest(block)
        }
        try engine.startRecording(baseURL: directory.appendingPathComponent("timed"), context: context, channel: 0,
                                  fromBufferSeconds: 0.001, now: Date(timeIntervalSince1970: 5_000))
        try engine.stopRecording()
        let meta = directory.appendingPathComponent("timed.sigmf-meta")
        let recording = try SigMFRecording(url: meta)
        let start = try XCTUnwrap(recording.metadata.startDate).timeIntervalSince1970
        // First sample written is 8,000: 1,999 samples before the anchor.
        XCTAssertEqual(start, 2_000 - 1_999 / 2e6, accuracy: 1e-3)
    }

    /// What came between the press of Record and Stop is in the file, also
    /// when the buffer was still being written at the stop.
    func testStoppingWhileTheBufferIsWrittenKeepsWhatCameBefore() throws {
        let engine = SourceEngine(rollingSeconds: 1)
        for i in 0 ..< 100 { engine.ingest(Self.block(i * 1_000)) }
        // Samples and the stop come while the first 100,000 are written.
        engine.bufferPieceWritten = {
            for i in 100 ..< 110 { engine.ingest(Self.block(i * 1_000)) }
            try? engine.stopRecording()
            for i in 110 ..< 120 { engine.ingest(Self.block(i * 1_000)) }
        }
        try engine.startRecording(baseURL: directory.appendingPathComponent("tail"), context: context, channel: 0,
                                  fromBufferSeconds: 1)
        XCTAssertEqual(try SigMFRecording(url: directory.appendingPathComponent("tail.sigmf-meta")).sampleCount, 110_000)
    }

    /// Stop pressed before the thread that writes the buffer got going: the
    /// file ends at the stop, and nothing records on.
    func testStoppingBeforeTheWritingBeginsEndsTheRecording() throws {
        let engine = SourceEngine(rollingSeconds: 1)
        for i in 0 ..< 10 { engine.ingest(Self.block(i * 1_000)) }
        let start = engine.announceRecording(channel: 0)
        engine.ingest(Self.block(10_000))
        try engine.stopRecording()
        engine.ingest(Self.block(11_000))
        // Another one, started since, is left alone.
        try engine.startRecording(baseURL: directory.appendingPathComponent("next"), context: context, channel: 0, fromBufferSeconds: nil)
        try engine.startRecording(baseURL: directory.appendingPathComponent("late"), context: context, channel: 0,
                                  fromBufferSeconds: 0.002, announced: start)
        engine.ingest(Self.block(12_000))
        try engine.stopRecording()
        XCTAssertTrue(engine.waitForEndedRecordings(seconds: 1))
        let late = try SigMFRecording(url: directory.appendingPathComponent("late.sigmf-meta"))
        XCTAssertEqual(late.sampleCount, 4_000)
        XCTAssertEqual(try SigMFRecording(url: directory.appendingPathComponent("next.sigmf-meta")).sampleCount, 1_000)
    }

    /// Stopping while a long buffer is still being written ends the
    /// recording: it never goes live afterwards.
    func testStoppingWhileTheBufferIsWrittenEndsTheRecording() throws {
        let engine = SourceEngine(rollingSeconds: 1)
        for i in 0 ..< 400 { engine.ingest(Self.block(i * 1_000)) }
        let started = expectation(description: "start returned")
        DispatchQueue.global().async { [context, directory] in
            try? engine.startRecording(baseURL: directory!.appendingPathComponent("long"), context: context, channel: 0,
                                       fromBufferSeconds: 1)
            started.fulfill()
        }
        // Keep the stream flowing meanwhile, and stop once the recording
        // exists (so the stop comes after the start, while or after the
        // buffer is written).
        let file = directory.appendingPathComponent("long.sigmf-data").path
        var i = 400
        while !FileManager.default.fileExists(atPath: file) {
            engine.ingest(Self.block(i * 1_000))
            i += 1
        }
        try engine.stopRecording()
        for _ in 0 ..< 5 {
            engine.ingest(Self.block(i * 1_000))
            i += 1
        }
        wait(for: [started], timeout: 10)
        let before = try XCTUnwrap(FileManager.default.attributesOfItem(
            atPath: directory.appendingPathComponent("long.sigmf-data").path)[.size] as? Int)
        for j in i ..< i + 10 { engine.ingest(Self.block(j * 1_000)) }
        let after = try XCTUnwrap(FileManager.default.attributesOfItem(
            atPath: directory.appendingPathComponent("long.sigmf-data").path)[.size] as? Int)
        XCTAssertEqual(before, after)
        XCTAssertEqual(engine.status().recordedSeconds, 0)
        XCTAssertNil(engine.status().recorderProblem)
    }

    /// A new buffer length while slices are read on other threads: every
    /// slice still shows the right samples.
    func testResizingWhileReading() {
        let engine = SourceEngine(rollingSeconds: 0.05)
        for i in 0 ..< 100 { engine.ingest(Self.block(i * 1_000)) }
        let stop = ManagedAtomicFlag()
        let readers = DispatchGroup()
        for _ in 0 ..< 3 {
            DispatchQueue.global().async(group: readers) {
                while !stop.isSet {
                    guard let range = engine.sampleRange(channel: 0), range.count > 1_000,
                          let slice = engine.slice(channel: 0, range: (range.upperBound - 1_000) ..< range.upperBound) else { continue }
                    for n in stride(from: 0, to: slice.count, by: 97) {
                        let expected = Float((slice.startIndex + n) % 1_000) / 1_000
                        if abs(slice.samples[2 * n] - expected) > 1e-3 { XCTFail("sample \(slice.startIndex + n)"); return }
                    }
                }
            }
        }
        var index = 100_000
        for step in 0 ..< 40 {
            engine.setRollingDuration(step % 2 == 0 ? 0.02 : 0.08)
            for _ in 0 ..< 5 {
                engine.ingest(Self.block(index))
                index += 1_000
            }
        }
        stop.set()
        readers.wait()
        XCTAssertEqual(engine.sampleRange(channel: 0)?.upperBound, index)
    }

    /// A slice that ends inside a gap still counts the dropped samples it
    /// covers (the gap's tag sits after the slice's end).
    func testSliceEndingInAGapCountsItsMissingSamples() {
        let engine = SourceEngine(rollingSeconds: 1)
        engine.ingest(Self.block(0))
        engine.ingest(Self.block(1_500))
        XCTAssertEqual(engine.slice(channel: 0, range: 0 ..< 1_200)?.missingSamples, 200)
        XCTAssertEqual(engine.slice(channel: 0, range: 1_100 ..< 2_000)?.missingSamples, 400)
    }

    func testMemoryLimitFollowsTheMac() {
        let gb: UInt64 = 1 << 30
        XCTAssertEqual(SourceEngine.memoryLimitPerTuner(physicalMemory: 48 * gb), SourceEngine.maximumBufferBytes)
        XCTAssertEqual(SourceEngine.memoryLimitPerTuner(physicalMemory: 8 * gb), Int(Double(8 * gb) * 0.175))
        XCTAssertEqual(SourceEngine.memoryLimitPerTuner(physicalMemory: 16 * gb), Int(Double(16 * gb) * 0.175))
    }

    /// A new source format starts the rings again in that format, and the
    /// memory limit then holds twice the samples for 8-bit storage.
    func testStorageChangeStartsAgainInTheNewFormat() {
        let engine = SourceEngine(rollingSeconds: 1, storage: .int16, maximumBytesPerTuner: 4_000_000)
        engine.ingest(Self.block(0))
        XCTAssertEqual(engine.ring(channel: 0)?.storage, .int16)
        XCTAssertEqual(engine.capacity(sampleRate: 2e6), 1_000_000)
        engine.setStorage(.int8)
        XCTAssertEqual(engine.capacity(sampleRate: 2e6), 2_000_000)
        engine.ingest(Self.block(1_000))
        XCTAssertEqual(engine.ring(channel: 0)?.storage, .int8)
        XCTAssertEqual(engine.sampleRange(channel: 0), 1_000 ..< 2_000)
        XCTAssertEqual(SampleStorage.fitting(datatype: SigMFDatatype("ci8")!), .int8)
        XCTAssertEqual(SampleStorage.fitting(datatype: SigMFDatatype("ci16_le")!), .int16)
        XCTAssertEqual(SampleStorage.fitting(datatype: SigMFDatatype("cf32_le")!), .float32)
        XCTAssertEqual(SampleStorage.fitting(adcBits: 0), .float32)
    }

    // MARK: Spectrum lines

    private static func tone(_ start: Int, count: Int, rate: Double, offset: Double) -> IQBlock {
        var samples = [Float](repeating: 0, count: 2 * count)
        for n in 0 ..< count {
            let phase = 2 * Double.pi * offset * Double(start + n) / rate
            samples[2 * n] = Float(0.5 * cos(phase))
            samples[2 * n + 1] = Float(0.5 * sin(phase))
        }
        return IQBlock(samples: samples, sampleRate: rate, centerFrequency: 100e6, startIndex: start)
    }

    func testLinesGoBySamplesAndShowTheTone() {
        let rate = 1.024e6
        let lines = SpectrumLineMaker(config: .init(fftSize: 1_024, window: .blackmanHarris, averaging: 1, rowsPerSecond: 32))
        var rows: [WaterfallRow] = []
        var now = ContinuousClock.now
        // One second in 64 blocks, each a full line apart in time.
        for b in 0 ..< 64 {
            now += .seconds(1)
            rows += lines.process(Self.tone(b * 16_384, count: 16_384, rate: rate, offset: 128e3), now: now)
        }
        XCTAssertEqual(rows.count, 32, accuracy: 1)
        let row = try! XCTUnwrap(rows.last)
        XCTAssertEqual(row.powerDB.count, 1_024)
        XCTAssertEqual(row.centerFrequency, 100e6)
        let peak = row.powerDB.indices.max { row.powerDB[$0] < row.powerDB[$1] }!
        // Bin 1 kHz wide, centre at bin 512: +128 kHz is bin 640.
        XCTAssertEqual(peak, 640, accuracy: 1)
        // A new FFT size gives longer lines.
        lines.update(.init(fftSize: 2_048, window: .blackmanHarris, averaging: 1, rowsPerSecond: 32))
        var more: [WaterfallRow] = []
        for b in 64 ..< 80 {
            now += .seconds(1)
            more += lines.process(Self.tone(b * 16_384, count: 16_384, rate: rate, offset: 128e3), now: now)
        }
        XCTAssertEqual(more.last?.powerDB.count, 2_048)
    }

    func testFastPlaybackDoesNotMakeLinesFaster() {
        let rate = 1.024e6
        let lines = SpectrumLineMaker(config: .init(fftSize: 1_024, window: .blackmanHarris, averaging: 1, rowsPerSecond: 32,
                                                    paceToClock: true))
        let now = ContinuousClock.now
        var rows = 0
        // Ten seconds of signal all at once: one line, the rest wait.
        for b in 0 ..< 640 { rows += lines.process(Self.tone(b * 16_384, count: 16_384, rate: rate, offset: 0), now: now).count }
        XCTAssertEqual(rows, 1)
    }

    // MARK: Private bands

    func testRecordingFromTheBufferStartsAfterAPrivateBand() throws {
        let engine = SourceEngine(rollingSeconds: 1)
        engine.ingest(Self.block(0))
        engine.ingest(Self.block(1_000, frequency: 881e6))
        engine.ingest(Self.block(2_000, frequency: 11e6))
        engine.ingest(Self.block(3_000, frequency: 11e6))
        let url = directory.appendingPathComponent("after")
        try engine.startRecording(baseURL: url, context: context, channel: 0, fromBufferSeconds: 1)
        try engine.stopRecording()
        let recording = try SigMFRecording(url: url.appendingPathExtension("sigmf-meta"))
        XCTAssertEqual(recording.sampleCount, 2_000)
        XCTAssertEqual(recording.metadata.captures.first?["core:frequency"]?.doubleValue, 11e6)
        // The buffer itself still holds the private stretch, for measuring.
        XCTAssertEqual(engine.sampleRange(channel: 0), 0 ..< 4_000)
    }

    func testRecordingFromTheBufferIsRefusedInAPrivateBand() throws {
        let engine = SourceEngine(rollingSeconds: 1)
        engine.ingest(Self.block(0))
        engine.ingest(Self.block(1_000, frequency: 881e6))
        let url = directory.appendingPathComponent("refused")
        XCTAssertThrowsError(try engine.startRecording(baseURL: url, context: context, channel: 0, fromBufferSeconds: 1)) {
            XCTAssertTrue($0 is PrivacyBlock)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path + ".sigmf-data"))
    }

    func testLiveRecordingStopsAtAPrivateBand() throws {
        let engine = SourceEngine(rollingSeconds: 1)
        engine.ingest(Self.block(0))
        let url = directory.appendingPathComponent("live")
        try engine.startRecording(baseURL: url, context: context, channel: 0, fromBufferSeconds: nil)
        engine.ingest(Self.block(1_000))
        engine.ingest(Self.block(2_000, frequency: 881e6))
        engine.ingest(Self.block(3_000))
        XCTAssertTrue(engine.waitForEndedRecordings(seconds: 10))
        XCTAssertTrue(engine.status().recorderProblem?.contains("private band") == true)
        XCTAssertEqual(try SigMFRecording(url: url.appendingPathExtension("sigmf-meta")).sampleCount, 1_000)
    }

    /// Live, a burst of blocks (after a hiccup) still makes one line per
    /// stretch of samples.
    func testLiveBurstKeepsOneLinePerStretch() {
        let rate = 1.024e6
        let lines = SpectrumLineMaker(config: .init(fftSize: 1_024, window: .blackmanHarris, averaging: 1, rowsPerSecond: 32))
        let now = ContinuousClock.now
        var rows = 0
        // One second all at once: 32 lines.
        for b in 0 ..< 64 { rows += lines.process(Self.tone(b * 16_384, count: 16_384, rate: rate, offset: 0), now: now).count }
        XCTAssertEqual(rows, 32, accuracy: 1)
    }
}

/// A flag set once from one thread and read from others.
private final class ManagedAtomicFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}

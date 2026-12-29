// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore
import SIGINTProfiles
@testable import SIGINTSources
import XCTest

final class IQRecorderTests: XCTestCase {
    private var directory: URL!
    private let settings = ReceiverSettings(sampleRate: 2e6, centerFrequencyHz: 10e6, inputName: "Tuner 1 Hi-Z",
                                            modeName: "single tuner", gain: .fixed(dB: 40))

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func block(_ start: Int, count: Int = 1_000, frequency: Double = 10e6, channel: Int = 0, rate: Double = 2e6) -> IQBlock {
        var samples = [Float](repeating: 0, count: 2 * count)
        for n in 0 ..< count { samples[2 * n] = Float(start + n) }
        return IQBlock(samples: samples, sampleRate: rate, centerFrequency: frequency, startIndex: start, channel: channel)
    }

    private var context: RecordingContext {
        let antenna = AntennaProfile(id: "wire", name: "Random wire", type: .randomWire,
                                     usableRange: FrequencyRange(lowerHz: 100e3, upperHz: 30e6),
                                     site: AntennaSite(note: "test site"))
        return RecordingContext(receiver: .rspduo, settings: settings, antenna: antenna)
    }

    func testRecordsSamplesWithProfiles() throws {
        let recorder = try IQRecorder(baseURL: directory.appendingPathComponent("plain"), context: context)
        XCTAssertEqual(try recorder.append(block(0)), .written)
        XCTAssertEqual(try recorder.append(block(1_000)), .written)
        XCTAssertEqual(try recorder.append(block(0, channel: 1)), .otherChannel)
        XCTAssertEqual(recorder.duration, 0.001)
        let recording = try recorder.finish()

        XCTAssertEqual(recording.sampleCount, 2_000)
        XCTAssertEqual(recording.metadata.captures.count, 1)
        let stored = ProfileMetadata.read(from: recording.metadata)
        XCTAssertEqual(stored.receiver?.id, "sdrplay-rspduo")
        XCTAssertEqual(stored.settings, settings)
        XCTAssertNotNil(stored.antenna)
        XCTAssertNil(stored.antenna?.site, "the antenna site is private by default")
        XCTAssertEqual(recording.metadata.global["core:recorder"]?.stringValue, IQRecorder.recorderName)

        let samples = try SigMFSampleReader(recording: recording).readRaw(at: 1_999, count: 1)
        XCTAssertEqual(samples.withUnsafeBytes { $0.load(as: Float.self) }, 1_999)
    }

    func testGapsAndRetunesStartNewSegments() throws {
        let recorder = try IQRecorder(baseURL: directory.appendingPathComponent("segments"), context: context)
        try recorder.append(block(0))
        try recorder.append(block(1_500))            // 500 samples dropped
        try recorder.append(block(2_500, frequency: 10.5e6))
        var louder = settings
        louder.centerFrequencyHz = 10.5e6
        louder.gain = .fixed(dB: 30)
        XCTAssertTrue(try recorder.settingsChanged(louder))
        try recorder.append(block(3_500, frequency: 10.5e6))
        XCTAssertEqual(try recorder.append(block(4_500, rate: 6e6)), .needsNewFile)
        let recording = try recorder.finish()

        XCTAssertEqual(recorder.droppedSamples, 500)
        let captures = recording.metadata.captures
        let starts: [Int64?] = captures.map { (capture: [String: JSONValue]) -> Int64? in capture["core:sample_start"]?.intValue }
        XCTAssertEqual(starts, [0, 1_000, 2_000, 3_000])
        XCTAssertEqual(captures[1][IQRecorder.droppedSamplesKey]?.intValue, 500)
        XCTAssertEqual(captures[2]["core:frequency"]?.doubleValue, 10.5e6)
        XCTAssertNotNil(captures[3][ProfileMetadata.receiverSettingsKey])
        XCTAssertEqual(recording.sampleCount, 4_000)
    }

    func testRollingBufferKeepsTheLastSeconds() throws {
        // 2.5 ms of buffer at 2 MS/s is 5,000 samples: the last five blocks.
        var buffer = RollingIQBuffer(duration: 0.0025)
        for i in 0 ..< 10 { buffer.append(block(i * 1_000)) }
        buffer.append(block(0, channel: 1))
        XCTAssertEqual(buffer.blocks(channel: 0).map(\.startIndex), [5_000, 6_000, 7_000, 8_000, 9_000])
        XCTAssertEqual(buffer.bufferedDuration(channel: 0), 0.0025)
        XCTAssertEqual(buffer.blocks(channel: 1).count, 1)

        let now = Date(timeIntervalSince1970: 1_000)
        let recorder = try buffer.startRecording(baseURL: directory.appendingPathComponent("rolling"), context: context,
                                                 seconds: 0.001, now: now)
        try recorder.append(block(10_000))
        let recording = try recorder.finish()
        XCTAssertEqual(recording.sampleCount, 3_000)
        let first = try SigMFSampleReader(recording: recording).readRaw(at: 0, count: 1)
        XCTAssertEqual(first.withUnsafeBytes { $0.load(as: Float.self) }, 8_000)

        // A restart (sample index going back) empties the channel.
        buffer.append(block(0))
        XCTAssertEqual(buffer.blocks(channel: 0).count, 1)
    }

    func testMemoryLimitShortensTheBuffer() {
        let buffer = RollingIQBuffer(duration: 30, maximumBytesPerChannel: 8_000_000)
        XCTAssertEqual(buffer.capacity(sampleRate: 10e6), 1_000_000)
        XCTAssertEqual(buffer.capacity(sampleRate: 1_000), 30_000)
    }
    private func smallBlock(_ start: Int, count: Int = 1_000, frequency: Double = 10e6) -> IQBlock {
        var samples = [Float](repeating: 0, count: 2 * count)
        for n in 0 ..< count {
            samples[2 * n] = Float((start + n) % 1_000) / 1_000
            samples[2 * n + 1] = -0.5
        }
        return IQBlock(samples: samples, sampleRate: 2e6, centerFrequency: frequency, startIndex: start)
    }

    func testInt16StorageHalvesMemoryAndRoundTrips() {
        var buffer = RollingIQBuffer(duration: 30, maximumBytesPerChannel: 8_000_000, storage: .int16)
        XCTAssertEqual(buffer.capacity(sampleRate: 10e6), 2_000_000)
        XCTAssertEqual(buffer.reach(sampleRate: 10e6), 0.2, accuracy: 1e-12)
        XCTAssertEqual(RollingIQBuffer.estimatedBytes(seconds: 30, sampleRate: 2e6), 240_000_000)
        buffer.append(smallBlock(0))
        let back = buffer.blocks(channel: 0)[0]
        XCTAssertEqual(back.samples[2 * 123], 0.123, accuracy: 1 / 32_767)
        XCTAssertEqual(back.samples[1], -0.5, accuracy: 1 / 32_767)
        // Beyond full scale is clipped.
        buffer.append(IQBlock(samples: [3, -3], sampleRate: 2e6, centerFrequency: 10e6, startIndex: 1_000))
        XCTAssertEqual(buffer.blocks(channel: 0)[1].samples, [1, -1])
    }

    func testSliceFillsGapsAndReportsWhatIsTooOld() throws {
        var buffer = RollingIQBuffer(duration: 0.002, storage: .int16) // 4,000 samples
        for start in [0, 1_000, 2_000, 4_000, 5_000] { buffer.append(smallBlock(start)) } // 3,000 to 4,000 dropped
        XCTAssertEqual(buffer.sampleRange(channel: 0), 1_000 ..< 6_000)
        let slice = try XCTUnwrap(buffer.slice(channel: 0, range: 500 ..< 4_500))
        XCTAssertEqual(slice.startIndex, 1_000)
        XCTAssertEqual(slice.count, 3_500)
        XCTAssertEqual(slice.tooOldSamples, 500)
        XCTAssertEqual(slice.missingSamples, 1_000)
        XCTAssertFalse(slice.retuned)
        XCTAssertEqual(slice.samples[2 * 1_500], 0.5, accuracy: 1e-4) // sample 2,500
        XCTAssertEqual(slice.samples[2 * 2_500], 0) // sample 3,500, dropped
        XCTAssertNil(buffer.slice(channel: 0, range: 0 ..< 900))
        XCTAssertNil(buffer.slice(channel: 1, range: 0 ..< 900))

        // After a retune only the newest tuning is returned.
        buffer.append(smallBlock(6_000, frequency: 11e6))
        let retuned = try XCTUnwrap(buffer.slice(channel: 0, range: 4_000 ..< 7_000))
        XCTAssertTrue(retuned.retuned)
        XCTAssertEqual(retuned.startIndex, 6_000)
        XCTAssertEqual(retuned.centerFrequency, 11e6)
    }

    func testLongBufferAgesOutInBatchesAndStillSlicesExactly() {
        // 100 samples per block, 1,000 samples per second, 5 s kept: 50 blocks.
        var buffer = RollingIQBuffer(duration: 5, storage: .int16)
        func block(_ n: Int) -> IQBlock {
            var samples = [Float](repeating: 0, count: 200)
            for i in 0 ..< 100 { samples[2 * i] = Float((n * 100 + i) % 1_000) / 1_000 }
            return IQBlock(samples: samples, sampleRate: 1_000, centerFrequency: 1e6, startIndex: n * 100)
        }
        for n in 0 ..< 5_000 { buffer.append(block(n)) }
        XCTAssertEqual(buffer.sampleRange(channel: 0), 495_000 ..< 500_000)
        XCTAssertEqual(buffer.blocks(channel: 0).count, 50)
        XCTAssertEqual(buffer.bufferedDuration(channel: 0), 5, accuracy: 1e-9)
        let slice = buffer.slice(channel: 0, range: 497_050 ..< 497_250)
        XCTAssertEqual(slice?.count, 200)
        XCTAssertEqual(slice?.missingSamples, 0)
        XCTAssertEqual(slice.map { Double($0.samples[0]) } ?? -1, 0.05, accuracy: 1e-4)
        XCTAssertEqual(buffer.slice(channel: 0, range: 1_000 ..< 497_000)?.tooOldSamples, 494_000)
        XCTAssertEqual(buffer.blocks(channel: 0, from: 499_800).map(\.startIndex), [499_800, 499_900])
    }

    // MARK: Private bands

    private func exists(_ name: String) -> Bool {
        FileManager.default.fileExists(atPath: directory.appendingPathComponent(name + ".sigmf-data").path)
    }

    func testRefusesASpanThatTouchesAPrivateBand() throws {
        var paging = context
        // 2 MS/s around 928.5 MHz reaches 929.5 MHz; paging starts at 929.
        paging.settings.centerFrequencyHz = 928.5e6
        XCTAssertThrowsError(try IQRecorder(baseURL: directory.appendingPathComponent("no"), context: paging)) { error in
            let block = error as? PrivacyBlock
            XCTAssertEqual(block?.band.name, "900 MHz paging")
            XCTAssertEqual(block?.clearCenter, 928e6)
        }
        XCTAssertFalse(exists("no"), "no file is made")
        // Moved to the center it suggests, the same width is fine.
        paging.settings.centerFrequencyHz = 928e6
        XCTAssertNoThrow(try IQRecorder(baseURL: directory.appendingPathComponent("yes"), context: paging))
    }

    func testRetuneIntoAPrivateBandKeepsWhatWasRecorded() throws {
        for byBlock in [true, false] {
            let name = "retune-\(byBlock)"
            let recorder = try IQRecorder(baseURL: directory.appendingPathComponent(name), context: context)
            try recorder.append(block(0))
            if byBlock {
                XCTAssertThrowsError(try recorder.append(block(1_000, frequency: 881e6))) { XCTAssertTrue($0 is PrivacyBlock) }
            } else {
                var tuned = settings
                tuned.centerFrequencyHz = 881e6
                XCTAssertThrowsError(try recorder.settingsChanged(tuned)) { XCTAssertTrue($0 is PrivacyBlock) }
            }
            let kept = try SigMFRecording(url: directory.appendingPathComponent(name + ".sigmf-meta"))
            XCTAssertEqual(kept.sampleCount, 1_000)
            XCTAssertEqual(kept.metadata.captures.count, 1)
        }
    }

    func testLiftingTheRecordingBlock() throws {
        var lifted = context
        lifted.settings.centerFrequencyHz = 881e6
        lifted.policy.blocksRecording = false
        XCTAssertNoThrow(try IQRecorder(baseURL: directory.appendingPathComponent("lifted"), context: lifted))
    }
}

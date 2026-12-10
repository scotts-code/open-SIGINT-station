// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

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
}

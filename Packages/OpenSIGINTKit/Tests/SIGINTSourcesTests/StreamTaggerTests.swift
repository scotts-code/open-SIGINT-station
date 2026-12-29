// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore
import SIGINTProfiles
@testable import SIGINTSources
import XCTest

final class StreamTaggerTests: XCTestCase {
    private let settings = ReceiverSettings(sampleRate: 1e6, centerFrequencyHz: 10e6, inputName: "Tuner 1 Hi-Z",
                                            modeName: "single tuner", gain: .fixed(dB: 40))

    private func kinds(_ tags: [StreamTag]) -> [StreamTag.Kind] {
        tags.map(\.kind).filter { if case .time = $0 { return false } else { return true } }
    }

    private func anchors(_ tags: [StreamTag]) -> [TimeAnchor] {
        tags.compactMap { if case .time(let anchor) = $0.kind { return anchor } else { return nil } }
    }

    func testFirstBlockStartsTheStreamWithATimeAnchor() {
        let tagger = StreamTagger()
        let now = Date(timeIntervalSince1970: 5_000)
        let tags = tagger.tags(channel: 0, startIndex: 0, count: 20_000, centerFrequency: 10e6, sampleRate: 1e6, now: now)
        XCTAssertEqual(kinds(tags), [.streamStart])
        let anchor = try? XCTUnwrap(anchors(tags).first)
        XCTAssertEqual(anchor?.sampleIndex, 19_999)
        XCTAssertEqual(anchor?.time, 5_000)
        XCTAssertTrue(tags.allSatisfy { $0.sampleIndex == 0 })
    }

    func testRetuneRateAndGapsAreTagged() {
        let tagger = StreamTagger()
        _ = tagger.tags(channel: 0, startIndex: 0, count: 1_000, centerFrequency: 10e6, sampleRate: 1e6)
        XCTAssertEqual(kinds(tagger.tags(channel: 0, startIndex: 1_000, count: 1_000, centerFrequency: 10e6, sampleRate: 1e6)), [])
        XCTAssertEqual(kinds(tagger.tags(channel: 0, startIndex: 2_000, count: 1_000, centerFrequency: 14e6, sampleRate: 1e6)),
                       [.retune(centerFrequencyHz: 14e6)])
        XCTAssertEqual(kinds(tagger.tags(channel: 0, startIndex: 3_500, count: 1_000, centerFrequency: 14e6, sampleRate: 2e6)),
                       [.samplesDropped(500), .sampleRate(2e6)])
    }

    func testTimeAnchorsComeAboutOncePerInterval() {
        let tagger = StreamTagger(anchorInterval: 1)
        var anchorCount = 0
        // 5 s of 20 ms blocks at 1 MS/s.
        for k in 0 ..< 250 {
            let tags = tagger.tags(channel: 0, startIndex: k * 20_000, count: 20_000, centerFrequency: 10e6, sampleRate: 1e6)
            anchorCount += anchors(tags).count
        }
        XCTAssertTrue((4 ... 6).contains(anchorCount), "\(anchorCount) anchors in 5 s")
    }

    func testSettingChangesAndHardwareEventsGoOnTheNextBlockOfTheirChannel() {
        let tagger = StreamTagger()
        var second = settings
        second.inputName = "Tuner 2 50 ohm"
        tagger.noteSettings([settings, second])
        _ = tagger.tags(channel: 0, startIndex: 0, count: 100, centerFrequency: 10e6, sampleRate: 1e6)
        _ = tagger.tags(channel: 1, startIndex: 0, count: 100, centerFrequency: 10e6, sampleRate: 1e6)

        var changed = settings
        changed.gain = .fixed(dB: 20)
        changed.driverOptions = ["sdrplay.lnaState": 3]
        changed.centerFrequencyHz = 11e6
        tagger.noteSettings([changed, second])
        tagger.noteOverload(channel: 1, true)
        tagger.noteReferenceLock(channel: 0, true)

        XCTAssertEqual(kinds(tagger.tags(channel: 0, startIndex: 100, count: 100, centerFrequency: 11e6, sampleRate: 1e6)),
                       [.retune(centerFrequencyHz: 11e6), .settingsChanged("gain 20 dB, sdrplay.lnaState 3"), .referenceLock(true)])
        XCTAssertEqual(kinds(tagger.tags(channel: 1, startIndex: 100, count: 100, centerFrequency: 10e6, sampleRate: 1e6)),
                       [.overload(true)])
        XCTAssertEqual(kinds(tagger.tags(channel: 1, startIndex: 200, count: 100, centerFrequency: 10e6, sampleRate: 1e6)), [])
    }

    func testInputChangeIsItsOwnTag() {
        let tagger = StreamTagger()
        tagger.noteSettings([settings])
        _ = tagger.tags(channel: 0, startIndex: 0, count: 100, centerFrequency: 10e6, sampleRate: 1e6)
        var moved = settings
        moved.inputName = "Tuner 1 50 ohm"
        tagger.noteSettings([moved])
        XCTAssertEqual(kinds(tagger.tags(channel: 0, startIndex: 100, count: 100, centerFrequency: 10e6, sampleRate: 1e6)),
                       [.input("Tuner 1 50 ohm")])
    }

    func testResetStartsANewStream() {
        let tagger = StreamTagger()
        _ = tagger.tags(channel: 0, startIndex: 0, count: 100, centerFrequency: 10e6, sampleRate: 1e6)
        tagger.reset()
        XCTAssertEqual(kinds(tagger.tags(channel: 0, startIndex: 900, count: 100, centerFrequency: 10e6, sampleRate: 1e6)),
                       [.streamStart])
    }

    func testSimulatedReceiverTagsItsBlocks() async throws {
        var single = settings
        single.sampleRate = 2e6
        let receiver = try SimulatedReceiver(settings: [single], pacing: .accelerated(20))
        defer { receiver.close() }
        let stream = receiver.makeBlockStream()
        var seen: [StreamTag.Kind] = []
        var blocks = 0
        for await block in stream {
            blocks += 1
            seen += block.tags.map(\.kind)
            if blocks == 2 { try receiver.tune(to: 10.5e6) }
            if seen.contains(.retune(centerFrequencyHz: 10.5e6)) || blocks > 200 { break }
        }
        XCTAssertEqual(seen.first, .streamStart)
        XCTAssertTrue(seen.contains { if case .time = $0 { return true } else { return false } })
        XCTAssertTrue(seen.contains(.retune(centerFrequencyHz: 10.5e6)))
    }

    func testRecordingPlaybackStartsWithTheRecordingsTime() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let base = directory.appendingPathComponent("tagged")
        try Data([UInt8](repeating: 128, count: 2 * 50_000)).write(to: base.appendingPathExtension("sigmf-data"))
        let metadata = SigMFMetadata(
            global: ["core:datatype": .string("cu8"), "core:sample_rate": .double(1e6), "core:version": "1.2.0"],
            captures: [["core:sample_start": 0, "core:frequency": 100_000_000,
                        "core:datetime": .string("2026-12-17T12:00:00Z")]]
        )
        try metadata.encoded().write(to: base.appendingPathExtension("sigmf-meta"))
        let source = try FileSource(recording: try SigMFRecording(url: base.appendingPathExtension("sigmf-meta")))
        source.loops = false
        source.speed = 8
        let stream = source.makeBlockStream()
        source.play()
        var first: IQBlock?
        for await block in stream {
            if first == nil { first = block } else {
                XCTAssertEqual(block.tags, [], "only the first block is tagged")
                break
            }
        }
        source.stop()
        let tags = try XCTUnwrap(first?.tags)
        XCTAssertEqual(tags.first?.kind, .streamStart)
        let anchor = try XCTUnwrap(anchors(tags).first)
        XCTAssertEqual(anchor.source, .recording)
        XCTAssertEqual(anchor.sampleIndex, 0)
        XCTAssertEqual(anchor.date, ISO8601DateFormatter().date(from: "2026-12-17T12:00:00Z"))
    }
}

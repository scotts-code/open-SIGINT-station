// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
@testable import SIGINTCore
import XCTest

/// The core engine refactor's shared types: IDs, stream time and tags, and
/// station commands.
final class StationContractTests: XCTestCase {
    func testTimeAnchorMapsSamplesAndTimes() {
        let anchor = TimeAnchor(sampleIndex: 1_000, time: 1_700_000_000, sampleRate: 2e6, uncertainty: 1e-6, source: .gpsPPS)
        XCTAssertEqual(anchor.time(ofSample: 3_000), 1_700_000_000.001, accuracy: 1e-9)
        XCTAssertEqual(anchor.time(ofSample: 0), 1_700_000_000 - 0.0005, accuracy: 1e-9)
        XCTAssertEqual(anchor.sampleIndex(at: 1_700_000_000.001), 3_000)
    }

    func testHostClockAnchorCoversTheBlock() {
        let now = Date(timeIntervalSince1970: 1_000)
        let anchor = TimeAnchor.hostClock(lastSampleIndex: 19_999, sampleRate: 1e6, blockCount: 20_000, latency: 0.01, now: now)
        XCTAssertEqual(anchor.time, 1_000)
        XCTAssertEqual(anchor.uncertainty, 0.03, accuracy: 1e-12)
        XCTAssertEqual(anchor.source, .hostClock)
    }

    func testTimeSourcesAreOrderedWorstToBest() {
        XCTAssertLessThan(TimeSource.hostClock, .ntp)
        XCTAssertLessThan(TimeSource.ntp, .gpsPPS)
        XCTAssertEqual(TimeSource.allCases.max(), .gpsPPS)
    }

    func testTagsRoundTripThroughJSON() throws {
        let anchor = TimeAnchor(sampleIndex: 5, time: 10, sampleRate: 1e6, uncertainty: 0.01, source: .ntp)
        let tags: [StreamTag] = [
            StreamTag(sampleIndex: 0, .streamStart),
            StreamTag(sampleIndex: 1, .retune(centerFrequencyHz: 14.074e6)),
            StreamTag(sampleIndex: 2, .sampleRate(2e6)),
            StreamTag(sampleIndex: 3, .settingsChanged("gain 20 dB")),
            StreamTag(sampleIndex: 4, .input("Antenna B")),
            StreamTag(sampleIndex: 5, .overload(true)),
            StreamTag(sampleIndex: 6, .referenceLock(false)),
            StreamTag(sampleIndex: 7, .samplesDropped(512)),
            StreamTag(sampleIndex: 8, .time(anchor)),
        ]
        let data = try JSONEncoder().encode(tags)
        XCTAssertEqual(try JSONDecoder().decode([StreamTag].self, from: data), tags)
    }

    func testIQBlockTagsDefaultToEmpty() {
        let block = IQBlock(samples: [0, 0], sampleRate: 1, centerFrequency: nil, startIndex: 0)
        XCTAssertTrue(block.tags.isEmpty)
    }

    func testIDsEncodeAsPlainStrings() throws {
        let tuner = TunerRef(source: SourceID("rspduo-a"), tuner: 1)
        let json = String(decoding: try JSONEncoder().encode(tuner), as: UTF8.self)
        XCTAssertTrue(json.contains("\"source\":\"rspduo-a\""), json)
        XCTAssertEqual(try JSONDecoder().decode(TunerRef.self, from: Data(json.utf8)), tuner)
        XCTAssertEqual(tuner.description, "rspduo-a/1")
        XCTAssertNotEqual(SourceID.make(), SourceID.make())
    }

    func testCommandsRoundTripAndDescribeThemselves() throws {
        let tuner = TunerRef(source: SourceID("hackrf"), tuner: 0)
        let channel = ChannelID("ft8")
        let spec = ChannelSpec(tuner: tuner, centerFrequencyHz: 14.074e6, bandwidthHz: 3_000, outputRate: 12_000)
        let commands: [StationCommand] = [
            .tune(tuner, centerFrequencyHz: 14.1e6),
            .setSampleRate(tuner, 2e6),
            .startRecording(tuner, fromBufferSeconds: 30),
            .stopRecording(tuner),
            .openChannel(channel, spec),
            .updateChannel(channel, spec),
            .closeChannel(channel),
        ]
        let envelopes = commands.map { CommandEnvelope($0, origin: .workflow) }
        let data = try JSONEncoder().encode(envelopes)
        XCTAssertEqual(try JSONDecoder().decode([CommandEnvelope].self, from: data), envelopes)
        for command in commands { XCTAssertFalse(command.summary.isEmpty) }
        XCTAssertEqual(StationCommand.tune(tuner, centerFrequencyHz: 1).steeredTuner, tuner)
        XCTAssertNil(StationCommand.closeChannel(channel).steeredTuner)
        XCTAssertTrue(StationCommand.startRecording(tuner, fromBufferSeconds: 30).summary.contains("30 s"))
    }
}

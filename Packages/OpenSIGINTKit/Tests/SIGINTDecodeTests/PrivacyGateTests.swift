// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore
import SIGINTDecode
import XCTest

/// A decoder that only counts how often it ran.
final class CountingDecoder: SignalDecoder, @unchecked Sendable {
    let descriptor: DecoderDescriptor
    private let lock = NSLock()
    private var _runs = 0
    var runs: Int { lock.lock(); defer { lock.unlock() }; return _runs }

    init(id: String, modes: [String]) {
        descriptor = DecoderDescriptor(id: id, name: id, modes: modes, minimumSampleRate: 1_000, summary: "test")
    }

    func decode(_ input: DecoderInput, clearance: DecodeClearance) throws -> [DecodedMessage] {
        lock.lock(); _runs += 1; lock.unlock()
        return [DecodedMessage(decoderID: descriptor.id, timeOffset: 0, frequencyHz: input.lowerHz, snrDB: nil, text: "ok")]
    }
}

final class PrivacyGateTests: XCTestCase {
    func block(at hz: Double?, rate: Double = 48_000) -> IQBlock {
        IQBlock(samples: [Float](repeating: 0, count: 2 * 1024), sampleRate: rate, centerFrequency: hz, startIndex: 0)
    }

    func testAllowedBandRuns() throws {
        let d = CountingDecoder(id: "ft8", modes: ["ft8", "amateur"])
        let registry = DecoderRegistry(decoders: [d])
        let input = try XCTUnwrap(DecoderInput(block: block(at: 14.074e6)))
        XCTAssertEqual(registry.run("ft8", on: input).messages.count, 1)
        XCTAssertEqual(d.runs, 1)
    }

    func testBlockedBandNeverRuns() throws {
        let d = CountingDecoder(id: "fm", modes: ["fm-voice"])
        let registry = DecoderRegistry(decoders: [d])
        let input = try XCTUnwrap(DecoderInput(block: block(at: 881.5e6, rate: 1e6)))
        guard case let .blocked(reasons) = registry.run("fm", on: input) else { return XCTFail("not blocked") }
        XCTAssertTrue(reasons.joined().contains("800 MHz cellular downlink"), reasons.description)
        XCTAssertEqual(d.runs, 0)

        // A capture that only touches the band edge is blocked too.
        let edge = DecoderInput(block: block(at: 868.6e6, rate: 1e6), lowerHz: 868.1e6, upperHz: 869.1e6)
        guard case .blocked = registry.run("fm", on: edge) else { return XCTFail("edge not blocked") }
        XCTAssertEqual(d.runs, 0)
    }

    func testBlockedModeNeverRunsAnywhere() throws {
        let d = CountingDecoder(id: "pager", modes: ["pocsag", "paging"])
        let registry = DecoderRegistry(decoders: [d])
        let input = try XCTUnwrap(DecoderInput(block: block(at: 152.0e6)))
        guard case let .blocked(reasons) = registry.run("pager", on: input) else { return XCTFail("not blocked") }
        XCTAssertTrue(reasons.first?.contains("paging") == true)
        XCTAssertEqual(d.runs, 0)
    }

    func testUnknownFrequencyIsBlocked() {
        let d = CountingDecoder(id: "ft8", modes: ["ft8"])
        let registry = DecoderRegistry(decoders: [d])
        XCTAssertNil(DecoderInput(block: block(at: nil)))
        XCTAssertFalse(PrivacyPolicy.usDefault.check(d.descriptor, lowerHz: nil, upperHz: nil).isAllowed)
        XCTAssertEqual(d.runs, 0)
        if case .unknownDecoder = registry.run("nope", on: DecoderInput(block: block(at: 1e6), lowerHz: 0, upperHz: 1)) {} else {
            XCTFail("expected unknown decoder")
        }
    }

    func testRecordingCheckAndPolicyFile() throws {
        let p = PrivacyPolicy.usDefault
        XCTAssertTrue(p.checkRecording(lowerHz: 14e6, upperHz: 14.35e6).isAllowed)
        XCTAssertTrue(p.checkRecording(lowerHz: 902e6, upperHz: 928e6).isAllowed, "LoRa band must stay open")
        XCTAssertFalse(p.checkRecording(lowerHz: 1.92e9, upperHz: 1.921e9).isAllowed)
        XCTAssertEqual(try PrivacyPolicy.load(from: p.jsonData()), p)
        // Every default band is well formed.
        for b in p.blockedBands { XCTAssertLessThan(b.lowerHz, b.upperHz, b.name) }
    }

    func testSampleRateTooLow() throws {
        let d = CountingDecoder(id: "ft8", modes: ["ft8"])
        let registry = DecoderRegistry(decoders: [d])
        let input = try XCTUnwrap(DecoderInput(block: block(at: 14.074e6, rate: 500)))
        guard case .failed = registry.run("ft8", on: input) else { return XCTFail("expected failure") }
        XCTAssertEqual(d.runs, 0)
    }

    func testRecordingAndListeningBlocksLiftSeparatelyFromDecoding() throws {
        var p = PrivacyPolicy.usDefault
        XCTAssertTrue(p.blocksRecording && p.blocksListening, "both are on by default")
        XCTAssertThrowsError(try p.requireRecordable(centerFrequency: 881e6, sampleRate: 2e6))
        XCTAssertNotNil(p.listeningBlock(lowerHz: 881e6, upperHz: 881.01e6))
        XCTAssertNoThrow(try p.requireRecordable(centerFrequency: nil, sampleRate: 2e6))

        p.blocksRecording = false
        p.blocksListening = false
        XCTAssertNoThrow(try p.requireRecordable(centerFrequency: 881e6, sampleRate: 2e6))
        XCTAssertNil(p.listeningBlock(lowerHz: 881e6, upperHz: 881.01e6))
        let voice = CountingDecoder(id: "fm", modes: ["fm-voice"]).descriptor
        XCTAssertFalse(p.check(voice, lowerHz: 881e6, upperHz: 881.01e6).isAllowed, "decoding stays blocked")
        XCTAssertEqual(try PrivacyPolicy.load(from: p.jsonData()), p)
    }

    func testPolicyFileWithoutTheSwitchesBlocksBoth() throws {
        let p = try PrivacyPolicy.load(from: Data(#"{"blockedBands": [], "blockedModes": []}"#.utf8))
        XCTAssertTrue(p.blocksRecording && p.blocksListening)
    }

    func testSuggestedCenterIsClear() throws {
        let p = PrivacyPolicy.usDefault
        for (center, rate) in [(50.1e6, 2e6), (881e6, 8e6), (1_925e6, 10e6), (698e6, 2e6), (930e6, 2.048e6)] {
            var refusal: PrivacyBlock?
            do { try p.requireRecordable(centerFrequency: center, sampleRate: rate) } catch { refusal = error as? PrivacyBlock }
            let clear = try XCTUnwrap(refusal?.clearCenter, "no suggestion at \(center)")
            XCTAssertNoThrow(try p.requireRecordable(centerFrequency: clear, sampleRate: rate))
        }
    }
}

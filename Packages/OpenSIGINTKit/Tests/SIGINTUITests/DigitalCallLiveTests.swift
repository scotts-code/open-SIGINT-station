// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
@testable import SIGINTDecode
import SIGINTMesh
@testable import SIGINTOperations
@testable import SIGINTUI
import XCTest

/// Live P25 and System Fusion: one line a call.
@MainActor
final class DigitalCallLiveTests: XCTestCase {
    private let rate = 48_000.0, listen = 145.67e6
    private let clear = P25Codec.Protection(startingValue: [UInt8](repeating: 0, count: 9), cipher: 0x80, key: 0)
    private let aes = P25Codec.Protection(startingValue: [UInt8](repeating: 7, count: 9), cipher: 0x84, key: 2)

    /// Feeds a signal to the live decoder in pieces, as a receiver does.
    private func lines(_ iq: [Float], times: Int = 1, _ turnOn: WritableKeyPath<DecoderSettings, Bool>) -> DecoderController {
        var settings = DecoderSettings()
        settings[keyPath: turnOn] = true
        let registry = DecoderRegistry.station(keyring: MeshtasticKeyring())
        let plan = DecoderPlan.make(settings: settings, centerHz: listen, sampleRate: rate, listenHz: listen, registry: registry)
        XCTAssertEqual(plan.jobs.count, 1)
        let controller = DecoderController(directory: nil)
        for _ in 0 ..< times {
            let pipeline = DecoderPipeline(plan: plan, registry: registry, centerHz: listen, sampleRate: rate,
                                           timeBase: DecoderTimeBase(referenceIndex: 0, referenceTime: 1_000, sampleRate: rate))
            let chunk = 2 * 12_000
            for start in stride(from: 0, to: iq.count, by: chunk) {
                controller.runner.apply(pipeline.ingest(Array(iq[start ..< min(start + chunk, iq.count)]), startIndex: start / 2) ?? [])
            }
            controller.runner.apply(pipeline.finish())
        }
        return controller
    }

    func testEveryP25CallIsOneLine() async {
        let group = P25Codec.Call(target: .group(9), radio: 77, emergency: false)
        let bits = P25Modulator.bits(nac: 0x293, call: group, protection: clear, superframes: 9)
            + P25Modulator.bits(nac: 0x293, call: group, protection: aes, superframes: 4)
        let iq = P25Modulator.waveform(bits: bits, sampleRate: rate, startTime: 0.5, duration: 6)
        // Twice: a recording that loops is listed once.
        let log = lines(iq, times: 2, \.p25Live)
        XCTAssertEqual(log.entries.map(\.text), ["Radio 77, to talkgroup 9, not encrypted, network 293",
                                                 "Radio 77, to talkgroup 9, ENCRYPTED with AES-256 (84), key number 0002, network 293"])
        XCTAssertEqual(log.entries.first?.fields["seconds"].flatMap(Double.init) ?? 0, 3.32, accuracy: 0.02)
        XCTAssertEqual(log.entries.first?.time.timeIntervalSince1970 ?? 0, 1_000.5, accuracy: 0.01)
        XCTAssertEqual(log.entries.first?.shownSource, "P25")
    }

    func testAP25CallJoinedLateSaysWhatItLearns() async {
        let call = P25Codec.Call(target: .group(9), radio: 77, emergency: true)
        let bits = P25Modulator.bits(nac: 0x293, call: call, protection: aes, superframes: 8, header: false)
        let log = lines(P25Modulator.waveform(bits: bits, sampleRate: rate, duration: 3.2), \.p25Live)
        XCTAssertEqual(log.entries.map(\.text), ["EMERGENCY: Radio 77, to talkgroup 9, ENCRYPTED with AES-256 (84), key number 0002, network 293"])
    }

    func testEveryFusionTransmissionIsOneLine() async {
        let first = FusionModulator.bits(names: ["", "N0CALL", "N0CALL-RPT", "N0CALL-RPT"], frames: 40)
        let second = FusionModulator.bits(names: ["", "N1CALL", "N0CALL-RPT", "N0CALL-RPT"], frames: 12)
        let iq = FusionModulator.waveform(bits: first + second, sampleRate: rate, startTime: 0.3, duration: 6.5)
        let log = lines(iq, times: 2, \.fusionLive)
        XCTAssertEqual(log.entries.map(\.text), ["N0CALL to everyone, via N0CALL-RPT", "N1CALL to everyone, via N0CALL-RPT"])
        XCTAssertEqual(log.entries.first?.fields["seconds"].flatMap(Double.init) ?? 0, 4.2, accuracy: 0.05)
    }

    func testAPauseOrAnotherRadioStartsANewLine() async {
        func piece(_ at: Double, _ fields: [String: String]) -> DecodeLogEntry {
            let all = ["kind": "call", "nac": "293", "until": String(at + 0.18)].merging(fields) { _, new in new }
            return DecodeLogEntry(id: 0, time: Date(timeIntervalSince1970: at), decoderID: P25Decoder.id, source: "P25 155 MHz", frequencyHz: 155e6,
                                  text: P25Decoder.text(all), fields: all)
        }
        var lines: [DecodeLogEntry] = []
        for new in [piece(0, ["encryption": "encrypted", "cipher": "84", "key": "0001"]), piece(0.18, ["radio": "1", "encryption": "unknown"]),
                    piece(0.36, ["radio": "2"]), piece(0.54, ["radio": "2"]), piece(2, ["radio": "2"]), piece(2.18, ["radio": "2", "start": "true"])]
            where !DigitalCallLines.join(new, into: &lines) { lines.append(new) }
        XCTAssertEqual(lines.map { Int(($0.time.timeIntervalSince1970 * 100).rounded()) }, [0, 36, 200, 218])
        XCTAssertEqual(lines[0].text, "Radio 1, ENCRYPTED with AES-256 (84), key number 0001, network 293")
        // A whole call from a box stays a line of its own, however often it is decoded.
        var box = piece(0, ["radio": "1"])
        box.fields["until"] = nil
        XCTAssertFalse(DigitalCallLines.join(box, into: &lines))
    }

    func testP25NeedsNoAmateurBandAndFusionDoes() async {
        let registry = DecoderRegistry.station(keyring: MeshtasticKeyring())
        var settings = DecoderSettings()
        (settings.p25Live, settings.fusionLive) = (true, true)
        let plan = DecoderPlan.make(settings: settings, centerHz: 155e6, sampleRate: 2e6, listenHz: 155.2e6, registry: registry)
        XCTAssertEqual(plan.jobs.map(\.label), ["P25 155.200 MHz"])
        XCTAssertEqual(plan.blocked.first?.reasons, ["System Fusion is decoded only inside the amateur bands"])
    }

    func testDecodeSelection() async {
        let call = P25Codec.Call(target: .radio(42), radio: 77, emergency: false)
        let bits = P25Modulator.bits(nac: 0x293, call: call, protection: clear, superframes: 2)
        let iq = P25Modulator.waveform(bits: bits, offsetHz: 40_000, sampleRate: 250_000, startTime: 0.1, duration: 1.1)
        let registry = DecoderRegistry.station(keyring: MeshtasticKeyring())
        // The box is narrower than the signal and a little off it.
        func result(_ id: String) -> (outcome: DecodeOutcome, text: String) {
            DecodeOnce.decodeBox(registry: registry, decoderID: id, samples: iq, sampleRate: 250_000, captureCenter: 146e6,
                                        lowerHz: 146.037e6, upperHz: 146.042e6, startTime: 0)
        }
        XCTAssertEqual(result(P25Decoder.id).outcome.messages.map(\.text), ["Radio 77, to radio 42, not encrypted, network 293"])
        XCTAssertEqual(result(P25Decoder.id).text, "P25 Phase 1: read 1 message in this box.")
        XCTAssertEqual(result(FusionDecoder.id).text, "No System Fusion found in this box. The box must take in at least 1 second of the signal.")
    }

    func testStatusLine() async {
        var job = DecodeJobStatus(id: "p25@1", label: "P25 155.200 MHz")
        job.lastWindow = Date()
        XCTAssertEqual(job.text { _ in "" }, "listening, no P25 signal now")
        (job.lastCount, job.total) = (2, 1)
        XCTAssertEqual(job.text { _ in "" }, "P25 signal, reading it, 1 listed")
    }
}
#endif

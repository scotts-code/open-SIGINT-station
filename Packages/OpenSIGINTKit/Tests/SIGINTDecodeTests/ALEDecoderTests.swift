// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore
@testable import SIGINTDecode
import XCTest

/// Station addresses read from synthetic ALE between made-up stations.
final class ALEDecoderTests: XCTestCase {
    typealias M = HFModemTestSignal
    private let registry = DecoderRegistry(decoders: [ALEDecoder()])

    private func decode(_ block: IQBlock) throws -> [DecodedMessage] {
        let fc = HFTestSignal.center
        let outcome = registry.run("ale", on: DecoderInput(block: block, lowerHz: fc - 1_125, upperHz: fc + 1_125))
        guard case let .decoded(messages) = outcome else {
            XCTFail("\(outcome)")
            return []
        }
        return messages
    }

    private func word(_ kind: ALEWord.Kind, _ text: String) -> ALEWord { ALEWord(kind: kind, characters: Array(text.utf8)) }

    /// Every two code words of the Golay (24,12) code differ in at least 8
    /// bits, which only the right generator gives.
    func testTheCodeCorrectsThreeErrors() {
        for data in 1 ..< 4_096 as Range<UInt32> { XCTAssertGreaterThanOrEqual(ALEWord.golay(data).nonzeroBitCount, 8) }
        XCTAssertEqual(ALEWord.correct(ALEWord.golay(0xA5C) ^ 0x80_1001)?.data, 0xA5C)
        XCTAssertEqual(ALEWord.correct(ALEWord.golay(0xA5C) ^ 0x80_1001)?.errors, 3)
        XCTAssertNil(ALEWord.correct(ALEWord.golay(0xA5C) ^ 0x80_1011))
    }

    func testASoundingNamesItsStation() throws {
        let block = HFTestSignal.capture(seconds: 6, snr: 3) { _ in M.ale(from: "TESTONE", rate: HFTestSignal.rate) }
        let message = try XCTUnwrap(decode(block).first)
        XCTAssertEqual(message.text, "Sounding from TESTONE")
        XCTAssertEqual(message.fields["sender"], "TESTONE")
        XCTAssertEqual(message.frequencyHz, HFTestSignal.center - 875, accuracy: 10)
        // Six words of 392 ms in the middle of 6 s.
        XCTAssertEqual(message.timeOffset, 1.824, accuracy: 0.02)
    }

    func testACallAndItsAnswerAreTwoTransmissions() throws {
        let rate = HFTestSignal.rate, gap = [Float](repeating: 0, count: Int(2 * 0.7 * rate) / 2 * 2)
        let block = HFTestSignal.capture(seconds: 12, snr: 6) { _ in
            var wave = M.ale(to: "BRAVO2", from: "ALPHA1", rate: rate)
            wave += gap
            wave += M.ale(to: "ALPHA1", from: "BRAVO2", times: 1, rate: rate, offset: 40)
            return wave
        }
        XCTAssertEqual(try decode(block).map(\.text), ["Call to BRAVO2 from ALPHA1", "Call to ALPHA1 from BRAVO2"])
    }

    /// A message is noted, never shown, and its words are not taken for an
    /// address.
    func testAMessageIsNotShown() throws {
        var words: [ALEWord] = M.address(.to, "BRAVO2")
        words += [word(.command, "ABC"), word(.data, "SEC"), word(.rep, "RET")]
        words += M.address(.thisIs, "ALPHA1")
        let block = HFTestSignal.capture(seconds: 6, snr: 10) { _ in M.ale(words, rate: HFTestSignal.rate) }
        let message = try XCTUnwrap(decode(block).first)
        XCTAssertEqual(message.text, "Call to BRAVO2 from ALPHA1")
        XCTAssertEqual(message.fields["other"], "commands or text, not shown")
        XCTAssertFalse("\(message)".contains("SEC") || "\(message)".contains("RET") || "\(message)".contains("ABC"))
    }

    func testScrambledAddressesAreNotGuessed() throws {
        let words = (0 ..< 8).map { ALEWord(kind: $0 % 2 == 0 ? .thisIs : .data, characters: [UInt8(3 + $0), 33, 126]) }
        let block = HFTestSignal.capture(seconds: 6, snr: 10) { _ in M.ale(words, rate: HFTestSignal.rate) }
        let message = try XCTUnwrap(decode(block).first)
        XCTAssertEqual(message.fields["addresses"], "none")
        XCTAssertNil(message.fields["sender"])
    }

    func testOtherSignalsGiveNoAddress() throws {
        for (name, make) in RecognitionTests.others {
            XCTAssertTrue(try decode(HFTestSignal.capture(seconds: 6, snr: 25, signal: make)).isEmpty, name)
        }
        // Eight tones and repeats as in ALE, but words outside the code.
        let random = HFTestSignal.capture(seconds: 6, snr: 25) { HFTestSignal.ale(words: 12, rng: &$0) }
        XCTAssertTrue(try decode(random).isEmpty)
    }

    func testAddressesArePutTogetherFromWords() {
        func read(_ words: [ALEWord?], then more: [ALEWord?] = []) -> ALEAddresses { ALEAddresses(words + more) }
        // Scanning call: first words only, then the whole address.
        var call: [ALEWord?] = [word(.to, "BRA"), word(.to, "BRA")]
        call += M.address(.to, "BRAVO2")
        call += M.address(.thisIs, "ALPHA1")
        XCTAssertEqual(read(call).summary, "Call to BRAVO2 from ALPHA1")
        // A group call alternates to and rep.
        XCTAssertEqual(read([word(.to, "ONE"), word(.rep, "TWO"), word(.thisWas, "SIX")]).summary, "Call to ONE, TWO from SIX")
        // A lost word leaves an address open at the end.
        XCTAssertEqual(read([word(.thisIs, "ALP"), nil]).summary, "Sounding from ALP…")
        XCTAssertEqual(read([word(.thisIs, "ALP"), nil], then: M.address(.thisIs, "ALPHA1")).summary, "Sounding from ALPHA1")
        XCTAssertEqual(read(M.address(.thisIs, "TESTONE"), then: [nil]).summary, "Sounding from TESTONE")
        // Heard from the middle on: not a sounding.
        XCTAssertEqual(read([word(.rep, "XYZ")], then: M.address(.thisIs, "ALPHA1")).summary, "Transmission from ALPHA1, start not read")
        XCTAssertEqual(read([nil], then: M.address(.thisIs, "ALPHA1")).summary, "Transmission from ALPHA1, start not read")
        XCTAssertEqual(read([word(.to, "@?@"), word(.thisIs, "SIX")]).summary, "Call to all stations from SIX")
        XCTAssertTrue(read([word(.data, "ABC"), nil]).isEmpty)
    }

    func testPrivateBandsAreNotRead() {
        let block = IQBlock(samples: [Float](repeating: 0, count: 16_000), sampleRate: 8_000, centerFrequency: 880e6, startIndex: 0)
        guard case .blocked = registry.run("ale", on: DecoderInput(block: block, lowerHz: 880e6 - 1_125, upperHz: 880e6 + 1_125)) else {
            return XCTFail("not blocked")
        }
    }
}

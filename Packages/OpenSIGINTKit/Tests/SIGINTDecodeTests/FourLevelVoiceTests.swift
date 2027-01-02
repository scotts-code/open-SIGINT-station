// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import SIGINTCore
@testable import SIGINTDecode
import XCTest

/// P25 Phase 1 and System Fusion, on made-up signals.
final class FourLevelVoiceTests: XCTestCase {
    private let clear = P25Codec.Protection(startingValue: [UInt8](repeating: 0, count: 9), cipher: 0x80, key: 0)
    private let aes = P25Codec.Protection(startingValue: [1, 2, 3, 4, 5, 6, 7, 8, 0], cipher: 0x84, key: 0x1234)
    private let group = P25Codec.Call(target: .group(4_660), radio: 1_234_567, emergency: false)
    private let names = ["**********", "N0CALL", "N0CALL-RPT", "N0CALL-RPT"]
    private let p25Center = 155_000_000.0, fusionCenter = 146_500_000.0

    /// Adds repeatable Gaussian noise; the signal-to-noise ratio is in 6.25 kHz.
    private func noisy(_ iq: [Float], rate: Double = 48_000, snrDB: Double, seed: UInt64 = 1) -> [Float] {
        var state = seed &* 0x9E37_79B9_7F4A_7C15 | 1
        func uniform() -> Double {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            return (Double(state >> 11) + 0.5) / 9_007_199_254_740_992
        }
        let sigma = (rate / 6_250 * pow(10, -snrDB / 10) / 2).squareRoot()
        return iq.map { x in
            let radius: Double = (-2 * log(uniform())).squareRoot()
            return x + Float(sigma * radius * cos(2 * Double.pi * uniform()))
        }
    }

    private func decode(_ iq: [Float], rate: Double = 48_000, width: Double = 12_500, center: Double, with decoder: any SignalDecoder) -> DecodeOutcome {
        let block = IQBlock(samples: iq, sampleRate: rate, centerFrequency: center, startIndex: 0)
        let input = DecoderInput(block: block, lowerHz: center - width / 2, upperHz: center + width / 2, startTime: nil)
        return DecoderRegistry(decoders: [decoder]).run(decoder.descriptor.id, on: input)
    }

    private func messages(_ outcome: DecodeOutcome, file: StaticString = #filePath, line: UInt = #line) -> [DecodedMessage] {
        guard case let .decoded(list) = outcome else {
            XCTFail("\(outcome)", file: file, line: line)
            return []
        }
        return list
    }

    private func p25(_ protection: P25Codec.Protection? = nil, call: P25Codec.Call? = nil, superframes: Int = 2, header: Bool = true,
                     offsetHz: Double = 0, rate: Double = 48_000, snrDB: Double = 25, seed: UInt64 = 1) -> [Float] {
        let bits = P25Modulator.bits(nac: 0x293, call: call ?? group, protection: protection ?? clear, superframes: superframes, header: header)
        return noisy(P25Modulator.waveform(bits: bits, offsetHz: offsetHz, sampleRate: rate, startTime: 0.2, duration: 0.5 + 0.36 * Double(superframes)),
                     rate: rate, snrDB: snrDB, seed: seed)
    }

    private func fusion(_ names: [String]? = nil, call: UInt8 = 0, mode: FusionCodec.FrameInfo.Mode = .voiceAndData2, frames: Int = 5,
                        header: Bool = true, stepHz: Double = 900, offsetHz: Double = 0, rate: Double = 48_000, snrDB: Double = 25,
                        seed: UInt64 = 1) -> [Float] {
        let bits = FusionModulator.bits(names: names ?? self.names, call: call, mode: mode, frames: frames, header: header)
        return noisy(FusionModulator.waveform(bits: bits, stepHz: stepHz, offsetHz: offsetHz, sampleRate: rate, startTime: 0.2,
                                              duration: 0.6 + 0.1 * Double(frames)), rate: rate, snrDB: snrDB, seed: seed)
    }

    // MARK: Codes

    func testP25CodesPutErrorsRight() throws {
        let id = P25Codec.identifier(nac: 0x293, unit: .voice1)
        XCTAssertEqual(id & 1, 0)
        let read = try XCTUnwrap(P25Codec.readIdentifier(id ^ 0x8001_0010_0000_4002))
        XCTAssertEqual(read.nac, 0x293)
        XCTAssertEqual(read.unit, .voice1)
        XCTAssertEqual(read.errors, 5)
        for (count, check) in [(20, 16), (12, 12), (16, 8)] {
            let sent = P25ReedSolomon.encode((0 ..< count).map { UInt8($0 * 7 % 64) }, check: check)
            XCTAssertEqual(sent.count, count + check)
            for errors in 0 ... check / 2 {
                var word = sent
                for e in 0 ..< errors { word[e * 2 + 1] ^= UInt8(e + 9) }
                XCTAssertEqual(P25ReedSolomon.correct(&word, check: check), errors)
                XCTAssertEqual(word, sent)
            }
        }
    }

    func testGolayAndFusionCodes() throws {
        let word = GolayC75.encode(0xABC)
        XCTAssertEqual(GolayC75.decode(word ^ 0x80_1001)?.data, 0xABC)
        XCTAssertNil(GolayC75.decode(word ^ 0x80_1003))
        // The first bytes of the whitening sequence in the published standard.
        XCTAssertEqual(BitField.bytes(Array(FusionCodec.whitening.prefix(64))), [0x93, 0xD7, 0x51, 0x21, 0x9C, 0x2F, 0x6C, 0xD0])
        let info = FusionCodec.FrameInfo(part: .communication, call: 3, number: 5, mode: .voiceAndData1)
        var soft = info.coded.map { $0 == 1 ? Float(1) : -1 }
        for i in stride(from: 3, to: soft.count, by: 14) { soft[i] = -soft[i] }
        XCTAssertEqual(FusionCodec.FrameInfo(soft: soft), info)
        let block = Array("N0CALL    ".utf8)
        XCTAssertEqual(FusionCodec.readBlock(FusionCodec.codeBlock(block).map { $0 == 1 ? 1 : -1 }), block)
    }

    // MARK: P25

    func testReadsAClearCall() throws {
        let list = messages(decode(p25(), center: p25Center, with: P25Decoder()))
        XCTAssertEqual(list.map(\.text), ["Radio 1234567, to talkgroup 4660, not encrypted, network 293"])
        let message = try XCTUnwrap(list.first)
        XCTAssertEqual(message.encryption, EncryptionDetails(state: .clear, cipherNumber: 0x80))
        XCTAssertEqual(message.timeOffset, 0.2, accuracy: 0.001)
        XCTAssertEqual(message.fields["seconds"].flatMap(Double.init) ?? 0, 0.8, accuracy: 0.01)
        XCTAssertEqual(message.snrDB ?? 0, 25, accuracy: 3)
    }

    func testReadsAnEncryptedCallAndNeverItsVoice() throws {
        for header in [true, false] {
            let message = try XCTUnwrap(messages(decode(p25(aes, header: header), center: p25Center, with: P25Decoder())).first)
            XCTAssertEqual(message.text, "Radio 1234567, to talkgroup 4660, ENCRYPTED with AES-256 (84), key number 1234, network 293")
            XCTAssertEqual(message.encryption, EncryptionDetails(state: .encrypted, cipherNumber: 0x84, cipherName: "AES-256", keyNumber: 0x1234,
                                                                 startingValue: Data(aes.startingValue)))
        }
        // A cipher number without a certain name is shown as it is.
        let other = P25Codec.Protection(startingValue: aes.startingValue, cipher: 0xB7, key: 1)
        let message = try XCTUnwrap(messages(decode(p25(other), center: p25Center, with: P25Decoder())).first)
        XCTAssertTrue(message.text.contains("ENCRYPTED with cipher B7, key number 0001"), message.text)
    }

    func testReadsAnEmergencyCallBetweenRadios() {
        let call = P25Codec.Call(target: .radio(42), radio: 7, emergency: true)
        XCTAssertEqual(messages(decode(p25(call: call), center: p25Center, with: P25Decoder())).map(\.text),
                       ["EMERGENCY: Radio 7, to radio 42, not encrypted, network 293"])
    }

    func testLinkControlThatIsNotAPlainCallIsLeftAlone() {
        XCTAssertNil(P25Codec.Call(linkControl: [0x80, 0, 0, 0, 0, 1, 0, 0, 2]), "encrypted")
        XCTAssertNil(P25Codec.Call(linkControl: [0x42, 0, 0, 0, 0, 1, 0, 0, 2]), "other talkgroups")
        XCTAssertNil(P25Codec.Call(linkControl: [0x03, 0x90, 0, 0, 0, 1, 0, 0, 2]), "a maker's own")
        XCTAssertEqual(P25Codec.Call(linkControl: [0, 0x90, 0x80, 0, 0, 1, 0, 0, 2])?.emergency, false)
    }

    func testTwoCallsAndAControlChannelAreKeptApart() {
        let second = P25Codec.Call(target: .group(9), radio: 77, emergency: false)
        let bits = P25Modulator.bits(nac: 0x293, call: group, protection: clear, superframes: 1)
            + P25Modulator.bits(nac: 0x293, call: second, protection: aes, superframes: 1)
            + (0 ..< 3).flatMap { _ in P25Modulator.frame(0x293, .control, [UInt8](repeating: 1, count: 196)) }
        let iq = noisy(P25Modulator.waveform(bits: bits, sampleRate: 48_000, startTime: 0.1, duration: 1.4), snrDB: 25)
        XCTAssertEqual(messages(decode(iq, center: p25Center, with: P25Decoder())).map(\.text), [
            "Radio 1234567, to talkgroup 4660, not encrypted, network 293",
            "Radio 77, to talkgroup 9, ENCRYPTED with AES-256 (84), key number 1234, network 293",
            "Control channel, network 293",
        ])
    }

    func testP25OffFrequencyInvertedAndInAWideBand() {
        for offset in [-1_200.0, 1_200] {
            let list = messages(decode(p25(offsetHz: offset), center: p25Center, with: P25Decoder()))
            XCTAssertEqual(list.map { $0.fields["radio"] }, ["1234567"], "\(offset) Hz")
            XCTAssertEqual(list.first?.frequencyHz ?? 0, p25Center + offset, accuracy: 100)
        }
        var mirrored = p25()
        for i in stride(from: 1, to: mirrored.count, by: 2) { mirrored[i] = -mirrored[i] }
        XCTAssertEqual(messages(decode(mirrored, center: p25Center, with: P25Decoder())).count, 1)
        let wide = p25(offsetHz: 30_000, rate: 250_000)
        XCTAssertEqual(messages(decode(wide, rate: 250_000, width: 100_000, center: p25Center, with: P25Decoder())).map { $0.fields["radio"] }, ["1234567"])
    }

    /// Down to this level every call is read right; below it nothing wrong is said.
    func testP25InNoise() {
        for seed in 1 ... 3 as ClosedRange<UInt64> {
            let list = messages(decode(p25(aes, snrDB: 9, seed: seed), center: p25Center, with: P25Decoder()))
            XCTAssertEqual(list.map { $0.fields["radio"] }, ["1234567"])
            XCTAssertEqual(list.map { $0.encryption?.state }, [.encrypted])
        }
        for (seed, snr) in [(1, 7.0), (2, 6), (3, 5), (4, 4)] as [(UInt64, Double)] {
            for message in messages(decode(p25(aes, snrDB: snr, seed: seed), center: p25Center, with: P25Decoder())) {
                XCTAssertNotEqual(message.encryption?.state, .clear)
                XCTAssertTrue([nil, "1234567"].contains(message.fields["radio"]), message.text)
                XCTAssertTrue([nil, "4660"].contains(message.fields["talkgroup"]), message.text)
            }
        }
    }

    func testNoiseAndOtherSignalsGiveNothing() {
        let silence = noisy([Float](repeating: 0, count: 2 * 96_000), snrDB: 0)
        XCTAssertEqual(messages(decode(silence, center: p25Center, with: P25Decoder())), [])
        XCTAssertEqual(messages(decode(silence, center: fusionCenter, with: FusionDecoder())), [])
        XCTAssertEqual(messages(decode(fusion(), center: p25Center, with: P25Decoder())), [])
        XCTAssertEqual(messages(decode(p25(), center: fusionCenter, with: FusionDecoder())), [])
    }

    // MARK: System Fusion

    func testReadsFusionCallSigns() throws {
        for mode in [FusionCodec.FrameInfo.Mode.voiceAndData2, .voiceAndData1, .fullVoice] {
            let list = messages(decode(fusion(mode: mode), center: fusionCenter, with: FusionDecoder()))
            XCTAssertEqual(list.map(\.text), ["N0CALL to everyone, via N0CALL-RPT"], "\(mode)")
            XCTAssertNil(try XCTUnwrap(list.first).encryption, "System Fusion has no marker to check")
            XCTAssertEqual(list.first?.fields["seconds"], "0.70")
        }
    }

    func testJoinsAFusionCallAfterItsStart() {
        let list = messages(decode(fusion(frames: 9, header: false), center: fusionCenter, with: FusionDecoder()))
        XCTAssertEqual(list.map(\.text), ["N0CALL to everyone, via N0CALL-RPT"])
    }

    func testFusionCallsToOneStation() {
        let one = messages(decode(fusion(["N1CALL", "N0CALL", "", ""], call: 3), center: fusionCenter, with: FusionDecoder()))
        XCTAssertEqual(one.map(\.text), ["N0CALL to N1CALL"])
        let byID = messages(decode(fusion(["*****ABCDE", "N0CALL", "N0CALL-D", "N0CALL-U"], call: 1), center: fusionCenter, with: FusionDecoder()))
        XCTAssertEqual(byID.map(\.text), ["N0CALL to everyone, via N0CALL-U and N0CALL-D"])
        XCTAssertEqual(byID.first?.fields["radioID"], "ABCDE")
    }

    func testFusionNarrowOffFrequencyAndInNoise() {
        for (step, offset, snr) in [(450.0, 0.0, 20.0), (900, -1_000, 20), (900, 1_000, 9)] {
            let list = messages(decode(fusion(stepHz: step, offsetHz: offset, snrDB: snr), center: fusionCenter, with: FusionDecoder()))
            XCTAssertEqual(list.map { $0.fields["caller"] }, ["N0CALL"], "\(step) \(offset) \(snr)")
            XCTAssertEqual(list.first?.frequencyHz ?? 0, fusionCenter + offset, accuracy: 100)
        }
    }

    func testFusionStaysInTheAmateurBandsUnlessAsked() {
        guard case .blocked = decode(fusion(), center: 148_000_000 + 375_000, with: FusionDecoder()) else {
            return XCTFail("decoded outside the amateur bands")
        }
    }
}

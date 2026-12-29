// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import SIGINTCore
@testable import SIGINTDecode
import XCTest

final class DStarTests: XCTestCase {
    private let header = DStarHeader(caller: "N0CALL", callerNote: "TEST", called: "CQCQCQ", departureRepeater: "N0CALL B",
                                     destinationRepeater: "N0CALL G")
    private let center = 145_670_000.0

    /// Repeatable Gaussian noise with `power` in the whole sample rate.
    private func noise(_ count: Int, power: Double, seed: UInt64 = 1) -> [Float] {
        var state = seed &* 0x9E37_79B9_7F4A_7C15 | 1
        func uniform() -> Double {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            return (Double(state >> 11) + 0.5) / 9_007_199_254_740_992
        }
        let sigma = (power / 2).squareRoot()
        var out = [Float](repeating: 0, count: 2 * count)
        for i in out.indices {
            let radius: Double = (-2 * log(uniform())).squareRoot()
            let angle: Double = 2 * Double.pi * uniform()
            out[i] = Float(sigma * radius * cos(angle))
        }
        return out
    }

    /// Signal-to-noise ratio is in 6.25 kHz.
    private func signal(message: String? = "HELLO FROM THE TEST", data: [UInt8] = [], superframes: Int = 2, offsetHz: Double = 0,
                        rate: Double = 48_000, snrDB: Double = 25, duration: Double = 1.6, seed: UInt64 = 1) -> [Float] {
        var iq = DStarModulator.waveform(header: header, message: message, data: data, superframes: superframes, offsetHz: offsetHz,
                                         sampleRate: rate, startTime: 0.3, duration: duration)
        let n = noise(iq.count / 2, power: rate / 6_250 * pow(10, -snrDB / 10), seed: seed)
        for i in iq.indices { iq[i] += n[i] }
        return iq
    }

    private func decode(_ iq: [Float], rate: Double = 48_000, width: Double = 12_500, decoder: DStarDecoder = DStarDecoder(),
                        center: Double? = nil) -> DecodeOutcome {
        let f = center ?? self.center
        let block = IQBlock(samples: iq, sampleRate: rate, centerFrequency: f, startIndex: 0)
        let input = DecoderInput(block: block, lowerHz: f - width / 2, upperHz: f + width / 2, startTime: nil)
        return DecoderRegistry(decoders: [decoder]).run(DStarDecoder.id, on: input)
    }

    private func messages(_ outcome: DecodeOutcome, file: StaticString = #filePath, line: UInt = #line) -> [DecodedMessage] {
        guard case let .decoded(list) = outcome else {
            XCTFail("\(outcome)", file: file, line: line)
            return []
        }
        return list
    }

    func testCRCMatchesTheStandardCheckValue() {
        // CRC-16/X-25 of "123456789".
        XCTAssertEqual(DStarCodec.crc("123456789".utf8), 0x906E)
    }

    func testHeaderSurvivesBitErrors() throws {
        var soft = DStarCodec.encodeHeader(header).map { $0 == 1 ? Float(1) : -1 }
        for i in stride(from: 5, to: soft.count, by: 40) { soft[i] = -soft[i] }
        let (read, corrected) = try XCTUnwrap(DStarCodec.decodeHeader(soft))
        XCTAssertEqual(read, header)
        XCTAssertEqual(corrected, 17.0 / 660, accuracy: 1e-9)
    }

    func testReadsHeaderAndMessage() {
        let list = messages(decode(signal()))
        XCTAssertEqual(list.map(\.text), ["N0CALL/TEST to CQCQCQ, via N0CALL B and N0CALL G", "N0CALL: \"HELLO FROM THE TEST\""])
        XCTAssertEqual(list.first?.fields["caller"], "N0CALL")
        XCTAssertEqual(list.first?.fields["bitErrorRate"], "0.0000")
        // The sync ends 64 bits after the start of the signal, 13 ms.
        XCTAssertEqual(list.first?.timeOffset ?? 0, 0.31, accuracy: 0.01)
    }

    func testOffTuneAndInvertedSpectrum() {
        for offset in [-1_500.0, 1_500] {
            let list = messages(decode(signal(offsetHz: offset)))
            XCTAssertEqual(list.count, 2, "\(offset) Hz")
            XCTAssertEqual(list.first?.frequencyHz ?? 0, center + offset, accuracy: 150)
        }
        var mirrored = signal(offsetHz: 400)
        for i in stride(from: 1, to: mirrored.count, by: 2) { mirrored[i] = -mirrored[i] }
        XCTAssertEqual(messages(decode(mirrored)).count, 2)
    }

    func testWeakSignal() {
        let found = (1 ... 4).filter { seed in
            messages(decode(signal(message: nil, superframes: 1, snrDB: 10, duration: 1.2, seed: UInt64(seed)))).first?.fields["caller"] == "N0CALL"
        }
        XCTAssertGreaterThanOrEqual(found.count, 3)
    }

    func testReadsASignalTooWeakForTheFirstReceiver() {
        // The message is in one superframe only, so what is shown must be right or left out.
        var read = 0, readBefore = 0
        for seed in 1 ... 4 {
            let iq = signal(superframes: 2, offsetHz: -1_700, snrDB: 3, duration: 1.6, seed: UInt64(seed))
            var first = DStarReceiver(iq: iq)
            if !first.run().isEmpty { readBefore += 1 }
            let list = messages(decode(iq))
            if list.first?.fields["caller"] == "N0CALL" { read += 1 }
            XCTAssertEqual(list.first?.frequencyHz ?? center - 1_700, center - 1_700, accuracy: 5)
            for m in list where m.fields["kind"] == "message" && m.fields["unsure"] == nil {
                XCTAssertEqual(m.fields["message"], "HELLO FROM THE TEST")
            }
        }
        XCTAssertGreaterThanOrEqual(read, 3)
        XCTAssertLessThanOrEqual(readBefore, 1)
    }

    func testAWeakMessageIsPutTogetherFromItsCopies() {
        // The same message in every superframe.
        let bytes = DStarCodec.messageBlocks("HELLO FROM THE TEST")
        XCTAssertEqual(bytes.count, 4)
        var found = 0
        for seed in 1 ... 3 {
            var iq = DStarModulator.waveform(header: header, message: "HELLO FROM THE TEST", superframes: 5, repeatsMessage: true,
                                             sampleRate: 48_000, startTime: 0.3, duration: 3)
            let n = noise(iq.count / 2, power: 48_000 / 6_250 * pow(10, -0.35), seed: UInt64(seed))
            for i in iq.indices { iq[i] += n[i] }
            if messages(decode(iq)).contains(where: { $0.fields["message"] == "HELLO FROM THE TEST" }) { found += 1 }
        }
        XCTAssertGreaterThanOrEqual(found, 2)
    }

    func testAWeakMessageMarksWhatIsInDoubt() {
        // Two copies near the limit: letters may be missing, but hardly any shown is wrong.
        let text = Array("HELLO FROM THE TEST")
        var shown = 0, wrong = 0, missing = 0
        for seed in 1 ... 6 {
            var iq = DStarModulator.waveform(header: header, message: String(text), superframes: 2, repeatsMessage: true,
                                             sampleRate: 48_000, startTime: 0.3, duration: 1.7)
            let n = noise(iq.count / 2, power: 48_000 / 6_250 * pow(10, -0.25), seed: UInt64(seed))
            for i in iq.indices { iq[i] += n[i] }
            for m in messages(decode(iq)) where m.fields["kind"] == "message" {
                for (a, b) in zip(m.fields["message"] ?? "", text) {
                    if a == "?" { missing += 1 } else if a == b { shown += 1 } else { wrong += 1 }
                }
                if m.fields["message"]?.contains("?") == true { XCTAssertEqual(m.fields["unsure"], "true") }
            }
        }
        XCTAssertGreaterThan(shown, 40)
        XCTAssertGreaterThan(missing, 0)
        XCTAssertLessThanOrEqual(Double(wrong), 0.05 * Double(shown), "\(wrong) wrong of \(shown), \(missing) missing")
    }

    func testSNR() throws {
        for snr in [3.0, 10, 20] {
            let list = messages(decode(signal(offsetHz: 1_000, snrDB: snr)))
            XCTAssertEqual(try XCTUnwrap(list.first?.snrDB, "\(snr) dB"), snr, accuracy: 1.5)
        }
    }

    func testHearsASignalItCannotRead() {
        func hears(_ iq: [Float]) -> Bool {
            let block = IQBlock(samples: iq, sampleRate: 48_000, centerFrequency: center, startIndex: 0)
            return DStarDecoder.hearsSignal(DecoderInput(block: block, lowerHz: center - 6_250, upperHz: center + 6_250, startTime: nil))
        }
        XCTAssertTrue(hears(signal(snrDB: 0)))
        for seed in 1 ... 5 { XCTAssertFalse(hears(noise(120_000, power: 1, seed: UInt64(seed)))) }
        // A steady carrier has one line when squared, not two.
        var carrier = noise(120_000, power: 0.1)
        for k in 0 ..< 120_000 {
            carrier[2 * k] += Float(cos(0.05 * Double(k)))
            carrier[2 * k + 1] += Float(sin(0.05 * Double(k)))
        }
        XCTAssertFalse(hears(carrier))
    }

    func testNothingInNoise() {
        XCTAssertEqual(messages(decode(noise(240_000, power: 1, seed: 7))).count, 0)
    }

    func testReadsTheHeaderWhenTheStartWasMissed() {
        let iq = signal(superframes: 5, duration: 3)
        let list = messages(decode(Array(iq[(2 * 24_000)...])))
        XCTAssertEqual(list.first?.fields["late"], "true")
        XCTAssertEqual(list.first?.fields["caller"], "N0CALL")
    }

    func testReadsSlowData() {
        let text = "This is slow data sent beside the voice, long enough for two superframes."
        let list = messages(decode(signal(data: Array(text.utf8), superframes: 4, duration: 2.8)))
        let data = list.filter { $0.fields["kind"] == "data" }
        XCTAssertEqual(data.count, 2)
        XCTAssertEqual(data.map(\.text).joined(), text)
        XCTAssertEqual(DStarDecoder.dataText(hex: data.compactMap { $0.fields["hex"] }.joined()), text)
        XCTAssertEqual(DStarDecoder.dataText([0, 1, 2, 200]), "4 bytes of data")
    }

    func testFindsTheSignalInAWideBox() {
        let list = messages(decode(signal(offsetHz: 22_000, rate: 96_000), rate: 96_000, width: 80_000))
        XCTAssertEqual(list.count, 2)
        XCTAssertEqual(list.first?.frequencyHz ?? 0, center + 22_000, accuracy: 300)
    }

    func testBandsAndTheMARSAndCAPSwitch() {
        let empty = [Float](repeating: 0, count: 9_600)
        let both = DStarDecoder(marsAndCAP: true)
        func allowed(_ mhz: Double, _ decoder: DStarDecoder) -> Bool {
            if case .decoded = decode(empty, decoder: decoder, center: mhz * 1e6) { return true }
            return false
        }
        for mhz in [145.67, 446.0, 1_283.0] { XCTAssertTrue(allowed(mhz, DStarDecoder()), "\(mhz)") }
        for mhz in [143.9, 148.15] {
            XCTAssertFalse(allowed(mhz, DStarDecoder()), "\(mhz)")
            XCTAssertTrue(allowed(mhz, both), "\(mhz)")
        }
        // Outside both, and in the cellular blocklist.
        for mhz in [155.0, 462.6, 880.0] { XCTAssertFalse(allowed(mhz, both), "\(mhz)") }
    }
}

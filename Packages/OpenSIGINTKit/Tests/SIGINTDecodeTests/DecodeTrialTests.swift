// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore
@testable import SIGINTDecode
import XCTest

/// Trying a decoder on one signal: what it reports when it works, and which
/// reason it gives when it does not. Sync matches measured when written:
/// noise alone reached 9 of 21 symbols (FT8) and 0.13 (WSPR), other strong
/// signals 6 of 21 and 0.25; the weakest decodes had 13 of 21 and 0.28.
final class DecodeTrialTests: XCTestCase {
    private let center = 7.0755e6
    private let registry = DecoderRegistry(decoders: [FT8Decoder(), WSPRDecoder()])
    private let beacon = WSPRCodec.Message(callsign: "K1ABC", locator: "FN42", powerDBm: 37)

    private func attempt(_ id: String, _ block: IQBlock, halfWidth: Double) throws -> DecodeTrial {
        let outcome = registry.attempt(id, on: DecoderInput(block: block, lowerHz: center - halfWidth, upperHz: center + halfWidth))
        guard case let .tried(trial) = outcome else {
            XCTFail("\(outcome)")
            throw CancellationError()
        }
        return trial
    }

    private func ft8(snr: Double?, seed: UInt64 = 1) throws -> IQBlock {
        try FT8TestSignal.capture(rate: 6_400, centerHz: center, signals: snr.map { [("CQ K1ABC FN42", center - 22, $0, 0.5)] } ?? [],
                                  seed: seed)
    }

    /// A carrier that switches between two frequencies, on top of noise.
    private func twoTone(snr: Double, shift: Double, perSecond: Double, seconds: Double, rate: Double) throws -> IQBlock {
        var rng = LCG(seed: 9)
        let n = Int(seconds * rate), sigma = (rate / 2_500 / 2).squareRoot(), amplitude = pow(10, snr / 20)
        var iq = [Float](repeating: 0, count: 2 * n)
        var phase = 0.0, high = false, next = 0
        for i in 0 ..< n {
            if i >= next {
                high = rng.next() > 0.5
                next += Int(rate / perSecond)
            }
            phase += 2 * Double.pi * (high ? shift / 2 : -shift / 2) / rate
            iq[2 * i] = Float(amplitude * cos(phase) + sigma * rng.gaussian())
            iq[2 * i + 1] = Float(amplitude * sin(phase) + sigma * rng.gaussian())
        }
        return IQBlock(samples: iq, sampleRate: rate, centerFrequency: center, startIndex: 0)
    }

    func testAStrongFT8SignalDecodesWithoutErrors() throws {
        let trial = try attempt("ft8", ft8(snr: -5), halfWidth: 50)
        XCTAssertEqual(trial.verdict, .decoded)
        XCTAssertEqual(trial.messages.map(\.text), ["CQ K1ABC FN42"])
        XCTAssertEqual(trial.bitErrorRate, 0)
        XCTAssertEqual(trial.receivedBits, 174)
        XCTAssertEqual(try XCTUnwrap(trial.snrDB), -5, accuracy: 1)
    }

    func testAWeakFT8SignalReportsCorrectedBits() throws {
        let trial = try attempt("ft8", ft8(snr: -17, seed: 3), halfWidth: 50)
        XCTAssertEqual(trial.verdict, .decoded)
        let rate = try XCTUnwrap(trial.bitErrorRate)
        XCTAssertGreaterThan(rate, 0.01)
        XCTAssertLessThan(rate, 0.2)
    }

    func testTheExpectedErrorRateMatchesWhatIsReceived() throws {
        // Mean of 5 seeds at the weakest reliable level, against the curve.
        var received = 0.0, expected = 0.0
        for seed in 1 ... 5 as ClosedRange<UInt64> {
            let trial = try attempt("ft8", ft8(snr: -17, seed: seed), halfWidth: 50)
            received += try XCTUnwrap(trial.bitErrorRate) / 5
            expected += try XCTUnwrap(trial.expectedBitErrorRate) / 5
        }
        XCTAssertEqual(received / expected, 1, accuracy: 0.5, "received \(received), expected \(expected)")
        // Two tones: half of exp(-Es / 2 N0).
        XCTAssertEqual(DecodeTrial.expectedErrorRate(tones: 2, symbolSeconds: 1, snrDB: 10 * log10(4.0 / 2500)), 0.5 * exp(-2), accuracy: 1e-9)
    }

    func testNoiseIsTooWeakNotTheWrongProtocol() throws {
        for seed in 1 ... 5 as ClosedRange<UInt64> {
            XCTAssertEqual(try attempt("ft8", ft8(snr: nil, seed: seed), halfWidth: 50).verdict, .tooWeak, "seed \(seed)")
        }
        let quiet = try WSPRDecoderTests.capture(rate: 375, centerHz: center, signals: [], seed: 2)
        XCTAssertEqual(try attempt("wspr", quiet, halfWidth: 10).verdict, .tooWeak)
    }

    func testAnotherStrongSignalHasNoSync() throws {
        let carrier = try twoTone(snr: 5, shift: 0, perSecond: 1, seconds: 15, rate: 6_400)
        XCTAssertEqual(try attempt("ft8", carrier, halfWidth: 50).verdict, .noSync)
        let teletype = try twoTone(snr: 5, shift: 25, perSecond: 6.25, seconds: 15, rate: 6_400)
        XCTAssertEqual(try attempt("ft8", teletype, halfWidth: 50).verdict, .noSync)
        let slow = try twoTone(snr: 0, shift: 3, perSecond: 1.4648, seconds: 115, rate: 375)
        XCTAssertEqual(try attempt("wspr", slow, halfWidth: 10).verdict, .noSync)
    }

    func testPartOfATransmissionIsTooShort() throws {
        var block = try ft8(snr: -5)
        block = IQBlock(samples: Array(block.samples[0 ..< 2 * 6 * 6_400]), sampleRate: 6_400, centerFrequency: center, startIndex: 0)
        let trial = try attempt("ft8", block, halfWidth: 50)
        XCTAssertEqual(trial.verdict, .tooShort)
        XCTAssertEqual(trial.heardSeconds, 6, accuracy: 0.01)
        XCTAssertEqual(trial.neededSeconds, 12.64, accuracy: 0.01)
    }

    func testAWSPRBeaconReportsItsErrors() throws {
        let block = try WSPRDecoderTests.capture(rate: 375, centerHz: center, signals: [(beacon, center - 2.2, -26)], seed: 1)
        let trial = try attempt("wspr", block, halfWidth: 10)
        XCTAssertEqual(trial.messages.map(\.text), [beacon.text])
        XCTAssertGreaterThan(try XCTUnwrap(trial.correctedBits), 0)
        XCTAssertLessThan(try XCTUnwrap(trial.bitErrorRate), 0.15)
    }

    func testSyncWithoutADecodeMeansTooManyErrors() {
        let trial = DecodeTrial(decoderID: "ft8", bestSync: 0.7, clearSync: 0.6, snrDB: -20, neededSNRDB: -17, heardSeconds: 15, neededSeconds: 12.64)
        XCTAssertEqual(trial.verdict, .tooManyErrors)
    }

    func testThePrivacyPolicyStopsATrial() {
        let block = IQBlock(samples: [Float](repeating: 0, count: 200), sampleRate: 6_400, centerFrequency: 880e6, startIndex: 0)
        let outcome = registry.attempt("ft8", on: DecoderInput(block: block, lowerHz: 880e6 - 50, upperHz: 880e6 + 50))
        guard case .blocked = outcome else { return XCTFail("\(outcome)") }
    }
}

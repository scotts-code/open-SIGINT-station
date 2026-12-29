// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore
import SIGINTDecode
import SIGINTMeasure
import SIGINTSources
@testable import SIGINTUI
import XCTest

/// Trying a decoder on a boxed signal in a wide capture, and the words the
/// inspector shows for each outcome.
final class SignalTrialTests: XCTestCase {
    private let registry = DecoderRegistry(decoders: [FT8Decoder(), WSPRDecoder()])
    private let rate = 48_000.0
    private let center = 14.08e6
    private let signal = 14.0755e6

    /// 16 s with one FT8 transmission from 1 s, in light noise.
    private func capture() throws -> [Float] {
        let tones = FT8Codec.tones(for: try FT8Message.pack("CQ K1ABC FN42"))
        var iq = FT8Modulator.waveform(tones: tones, baseHz: signal - 22 - center, sampleRate: rate, amplitude: 0.1, startTime: 1,
                                       duration: 16)
        var generator = SystemRandomNumberGenerator()
        for i in iq.indices { iq[i] += Float.random(in: -0.05 ... 0.05, using: &generator) }
        return iq
    }

    private func attempt(_ iq: [Float], box: ClosedRange<Double>, at frequency: Double? = nil) -> SignalTrial {
        let rate = self.rate, center = self.center
        return SignalTrial.run(registry: registry, decoderID: "ft8", centerHz: frequency ?? signal, measuredWidth: nil,
                               samples: Int(box.lowerBound * rate) ..< Int(box.upperBound * rate), buffered: 0 ..< iq.count / 2,
                               sampleRate: rate) { range in
            RollingIQBuffer.Slice(samples: Array(iq[(2 * range.lowerBound) ..< (2 * range.upperBound)]), sampleRate: rate,
                                  centerFrequency: center, startIndex: range.lowerBound, channel: 0, missingSamples: 0, tooOldSamples: 0,
                                  retuned: false)
        }
    }

    func testABoxOverPartOfATransmissionStillDecodes() throws {
        let trial = attempt(try capture(), box: 5 ... 8)
        XCTAssertTrue(trial.succeeded, trial.headline)
        XCTAssertEqual(trial.headline, "Decoded as FT8.")
        guard case let .tried(result) = trial.outcome else { return XCTFail("not tried") }
        XCTAssertEqual(result.messages.map(\.text), ["CQ K1ABC FN42"])
        XCTAssertTrue(trial.details.contains { $0.hasPrefix("Bit error rate about 0.0%") }, "\(trial.details)")
        XCTAssertEqual(trial.clippedShare, 0)
    }

    func testAnEmptyFrequencyIsTooWeak() throws {
        let trial = attempt(try capture(), box: 5 ... 8, at: signal + 6_000)
        XCTAssertEqual(trial.headline, "Too weak for the FT8 decoder.")
    }

    func testACellularFrequencyIsNotDecoded() throws {
        let trial = attempt([0, 0, 0, 0], box: 0 ... 0.00004, at: 880e6)
        guard case .blocked = trial.outcome else { return XCTFail(trial.headline) }
        XCTAssertTrue(trial.headline.contains("identified only"))
    }

    private func words(_ trial: DecodeTrial, width: MeasuredValue? = nil, clipped: Double = 0) -> SignalTrial {
        SignalTrial(decoderName: "FT8", outcome: .tried(trial), nominalWidthHz: 50, measuredWidth: width, clippedShare: clipped)
    }

    func testEachFailureNamesItsLikelyCause() {
        var trial = DecodeTrial(decoderID: "ft8", bestSync: 0.2, clearSync: 0.6, snrDB: 5, neededSNRDB: -17, heardSeconds: 15,
                                neededSeconds: 12.64)
        XCTAssertTrue(words(trial).headline.hasPrefix("Probably not FT8"))
        let wide = words(trial, width: MeasuredValue(400, uncertainty: 10, unit: .hertz), clipped: 0.01)
        XCTAssertTrue(wide.details.contains { $0.contains("much wider than FT8") }, "\(wide.details)")
        XCTAssertTrue(wide.details.contains { $0.contains("overloaded") })
        XCTAssertFalse(words(trial, width: MeasuredValue(55, uncertainty: 3, unit: .hertz)).details.contains { $0.contains("wider") })

        trial.bestSync = 0.8
        XCTAssertTrue(words(trial).headline.hasPrefix("Looks like FT8"))
        XCTAssertTrue(words(trial).details.contains { $0.contains("interference") })

        trial.heardSeconds = 6
        XCTAssertEqual(words(trial).headline, "Too short: 6.0 s was captured and one FT8 transmission takes 12.6 s.")
    }

    func testMoreErrorsThanNoiseExplainsAreFlagged() {
        let message = DecodedMessage(decoderID: "ft8", timeOffset: 0, frequencyHz: signal, snrDB: 0, text: "TEST")
        var trial = DecodeTrial(decoderID: "ft8", messages: [message], clearSync: 0.6, correctedBits: 12, receivedBits: 174, snrDB: 0,
                                neededSNRDB: -17, heardSeconds: 15, neededSeconds: 12.64)
        trial.expectedBitErrorRate = 0.0001
        XCTAssertTrue(words(trial).details.contains { $0.contains("worse than the noise explains") })
        trial.expectedBitErrorRate = 0.05
        XCTAssertFalse(words(trial).details.contains { $0.contains("worse than") })
    }
}

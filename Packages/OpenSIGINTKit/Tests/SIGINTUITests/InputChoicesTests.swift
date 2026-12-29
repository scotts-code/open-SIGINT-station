// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import SIGINTProfiles
@testable import SIGINTUI
import XCTest

final class InputChoicesTests: XCTestCase {
    func testRSPduoSingleTunerShowsAllThreeInputsWithTuners() {
        let choices = InputChoices.make(profile: .rspduo, channel: 0, isDual: false, frequencyHz: 10e6)
        XCTAssertEqual(choices.map(\.name), ["Tuner 1 50 ohm", "Tuner 1 Hi-Z", "Tuner 2 50 ohm"])
        XCTAssertEqual(choices.map(\.title), ["50 Ω", "Hi-Z", "50 Ω"])
        XCTAssertEqual(choices.map(\.tuner), ["Tuner 1", "Tuner 1", "Tuner 2"])
        XCTAssertTrue(choices.allSatisfy(\.isAvailable))
        XCTAssertEqual(choices[1].summary, "1 kHz to 30 MHz · 1 kΩ")
        XCTAssertEqual(choices[2].notes, "Bias-T available on this input")
    }

    func testHiZGreysOutAbove30MHz() {
        let choices = InputChoices.make(profile: .rspduo, channel: 0, isDual: false, frequencyHz: 100e6)
        XCTAssertEqual(choices.map(\.limit), [nil, "to 30 MHz", nil])
        XCTAssertFalse(choices[1].isAvailable)
    }

    func testDualTunerShowsOnlyEachTunersInputs() {
        let first = InputChoices.make(profile: .rspduo, channel: 0, isDual: true, frequencyHz: 10e6)
        XCTAssertEqual(first.map(\.name), ["Tuner 1 50 ohm", "Tuner 1 Hi-Z"])
        XCTAssertEqual(first.map(\.tuner), [nil, nil])
        let second = InputChoices.make(profile: .rspduo, channel: 1, isDual: true, frequencyHz: 10e6)
        XCTAssertEqual(second.map(\.name), ["Tuner 2 50 ohm"])
    }

    func testSingleInputReceiverAndLowerLimit() {
        let choices = InputChoices.make(profile: .hackrfOne, channel: 0, isDual: false, frequencyHz: 500e3)
        XCTAssertEqual(choices.map(\.title), ["ANTENNA"])
        XCTAssertNil(choices[0].tuner)
        XCTAssertEqual(choices[0].limit, "from 1 MHz")
    }

    func testUnknownFrequencyLeavesEveryInputAvailable() {
        let choices = InputChoices.make(profile: .rspduo, channel: 0, isDual: false, frequencyHz: nil)
        XCTAssertTrue(choices.allSatisfy(\.isAvailable))
    }
}

// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
@testable import SIGINTUI
import XCTest

final class RecordingLabelTests: XCTestCase {
    private let eastern = TimeZone(identifier: "America/New_York")!
    private let english = Locale(identifier: "en_US_POSIX")

    func testIQNameShowsLocalTimeAndFrequency() throws {
        let parsed = try XCTUnwrap(RecordingLabel.parse("rec_20261222T044347Z_7150kHz"))
        XCTAssertEqual(parsed.frequencyHz, 7.15e6)
        let text = RecordingLabel.text(fileName: "rec_20261222T044347Z_7150kHz", isRecording: false,
                                       timeZone: eastern, locale: english)
        XCTAssertTrue(text.hasPrefix("Last saved: "), text)
        XCTAssertTrue(text.contains("11:43:47"), text)
        XCTAssertTrue(text.hasSuffix(" · 7.15 MHz"), text)
    }

    func testAudioNameWhileRecording() {
        let text = RecordingLabel.text(fileName: "audio_20261222T044312Z_7150.000kHz_USB.wav", isRecording: true,
                                       timeZone: eastern, locale: english)
        XCTAssertTrue(text.hasPrefix("Recording since "), text)
        XCTAssertTrue(text.contains("11:43:12"), text)
        XCTAssertTrue(text.hasSuffix(" · 7.15 MHz"), text)
    }

    func testTwoRecordingsSecondsApartDiffer() {
        let a = RecordingLabel.text(fileName: "rec_20261222T044312Z_7150kHz", isRecording: false, timeZone: eastern, locale: english)
        let b = RecordingLabel.text(fileName: "rec_20261222T044347Z_7150kHz", isRecording: false, timeZone: eastern, locale: english)
        XCTAssertNotEqual(a, b)
    }

    func testOtherNamesFallBack() {
        XCTAssertEqual(RecordingLabel.text(fileName: "my capture", isRecording: false), "my capture")
        XCTAssertNil(RecordingLabel.parse("rec_unknown"))
        XCTAssertNil(RecordingLabel.parse("rec_20261222T044347Z_unknown")?.frequencyHz)
    }
}

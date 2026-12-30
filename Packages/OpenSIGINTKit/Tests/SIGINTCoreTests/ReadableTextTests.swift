// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import SIGINTCore
import XCTest

/// Annotation comments shown on the waterfall, with readable numbers.
final class ReadableTextTests: XCTestCase {
    func testCompactFrequencies() {
        XCTAssertEqual(FrequencyFormatting.compact(hertz: -20_000), "-20 kHz")
        XCTAssertEqual(FrequencyFormatting.compact(hertz: 6_880_000), "6.88 MHz")
        XCTAssertEqual(FrequencyFormatting.compact(hertz: 86), "86 Hz")
        XCTAssertEqual(FrequencyFormatting.compact(hertz: 14_199_000), "14.199 MHz")
        XCTAssertEqual(FrequencyFormatting.compact(hertz: 0), "0 Hz")
        XCTAssertEqual(FrequencyFormatting.trimmedNumber(86.0), "86")
        XCTAssertEqual(FrequencyFormatting.trimmedNumber(-0.25), "-0.25")
    }

    func testReadableComment() {
        let raw = "sweep at -20000.0 Hz offset, -50.0 dBFS; SNR 10.0 dB (full band); "
            + "sweep 80000 Hz wide at 6880000.0 Hz/s, 86.000 sweeps/s"
        XCTAssertEqual(FrequencyFormatting.readable(raw),
                       "sweep at -20 kHz offset, -50 dBFS; SNR 10 dB (full band); sweep 80 kHz wide at 6.88 MHz/s, 86 sweeps/s")
        // Words with digits, times and plain integers stay as they are.
        XCTAssertEqual(FrequencyFormatting.readable("SF7 at 23:01:20, 3 copies"), "SF7 at 23:01:20, 3 copies")
        XCTAssertEqual(FrequencyFormatting.readable("PW 1.500 us"), "PW 1.5 us")
    }

    func testHoverTextShowsTheWholeCommentOneClauseALine() {
        let item = RecordingAnnotation(sampleStart: 0, sampleCount: 10, lowerFrequency: 13.94e6, upperFrequency: 14.02e6,
                                       label: "FMCW", comment: "sweep at -20000.0 Hz offset, -50.0 dBFS; SNR 10.0 dB (full band); "
                                           + "PW 12.000 us; mean PRI 1000.000 us; circular scan, period 4.000 s")
        XCTAssertEqual(item.hoverText, """
            FMCW
            sweep at -20 kHz offset, -50 dBFS
            SNR 10 dB (full band)
            PW 12 us
            mean PRI 1000 us
            circular scan, period 4 s
            13.940 MHz – 14.020 MHz
            """)
    }
}

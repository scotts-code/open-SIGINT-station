// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

@testable import SIGINTDisplay
import XCTest

final class SpectrumPeaksTests: XCTestCase {
    /// 1000 bins of 100 Hz from 0 to 100 kHz, noise at -100 dB.
    private func spectrum(_ levels: [Int: Float]) -> [Float] {
        var bins = [Float](repeating: -100, count: 1_000)
        for (index, level) in levels { bins[index] = level }
        return bins
    }

    func testFindsPeaksInFrequencyOrder() {
        let bins = spectrum([200: -60, 500: -50, 800: -70])
        let peaks = SpectrumPeaks.peaks(in: bins, span: 0 ... 100_000)
        XCTAssertEqual(peaks.count, 3)
        XCTAssertEqual(peaks[0], 20_050, accuracy: 1)
        XCTAssertEqual(peaks[1], 50_050, accuracy: 1)
        XCTAssertEqual(peaks[2], 80_050, accuracy: 1)
        XCTAssertEqual(SpectrumPeaks.highest(in: bins, span: 0 ... 100_000) ?? 0, 50_050, accuracy: 1)
        // Limited to what is on screen.
        XCTAssertEqual(SpectrumPeaks.highest(in: bins, span: 0 ... 100_000, within: 60_000 ... 100_000) ?? 0, 80_050, accuracy: 1)
    }

    func testRipplesOnOneSignalCountOnce() {
        // A wide signal with 2 dB ripples on top: one peak, at its strongest bin.
        var levels: [Int: Float] = [:]
        for i in 400 ... 440 { levels[i] = i % 4 == 0 ? -58 : -60 }
        levels[420] = -55
        let peaks = SpectrumPeaks.peaks(in: spectrum(levels), span: 0 ... 100_000)
        XCTAssertEqual(peaks.count, 1)
        XCTAssertEqual(peaks[0], 42_050, accuracy: 1)
    }

    func testNextPeakLeftAndRight() {
        let bins = spectrum([200: -60, 500: -50, 800: -70])
        let span = 0.0 ... 100_000.0
        XCTAssertEqual(SpectrumPeaks.next(in: bins, span: span, from: 50_050, direction: .right) ?? 0, 80_050, accuracy: 1)
        XCTAssertEqual(SpectrumPeaks.next(in: bins, span: span, from: 50_050, direction: .left) ?? 0, 20_050, accuracy: 1)
        XCTAssertNil(SpectrumPeaks.next(in: bins, span: span, from: 80_050, direction: .right))
        XCTAssertNil(SpectrumPeaks.peaks(in: spectrum([500: -95]), span: span).first)
    }

    func testSignalLevelsPeakAverageAndBandPower() throws {
        // A flat 10-bin signal at -60 dB: peak and average both -60, band
        // power 10 bins / ENBW 2 = +7 dB over one bin.
        var levels: [Int: Float] = [:]
        for i in 500 ..< 510 { levels[i] = -60 }
        levels[504] = -50
        let bins = spectrum(levels)
        let signal = try XCTUnwrap(SpectrumLevels.signal(near: 50_300, tolerance: 500, in: bins, span: 0 ... 100_000, enbwBins: 2))
        XCTAssertEqual(signal.peakDB, -50, accuracy: 0.01)
        XCTAssertEqual(signal.lowerHz, 50_000, accuracy: 1)
        XCTAssertEqual(signal.upperHz, 51_000, accuracy: 1)
        XCTAssertEqual(signal.noiseDB, -100, accuracy: 0.01)
        let sum = 9 * pow(10, -6.0) + pow(10, -5.0)
        XCTAssertEqual(signal.averageDB, 10 * log10(sum / 10), accuracy: 0.01)
        XCTAssertEqual(signal.bandPowerDB, 10 * log10(sum / 2), accuracy: 0.01)
        XCTAssertNil(SpectrumLevels.signal(near: 20_000, tolerance: 500, in: bins, span: 0 ... 100_000, enbwBins: 2))

        let band = try XCTUnwrap(SpectrumLevels.band(40_000 ... 60_000, in: bins, span: 0 ... 100_000, enbwBins: 2))
        XCTAssertEqual(band.peakDB, -50, accuracy: 0.01)
        XCTAssertEqual(band.peakHz, 50_450, accuracy: 1)
        XCTAssertGreaterThan(band.averageDB, -100)
        XCTAssertLessThan(band.averageDB, signal.averageDB)
    }
}

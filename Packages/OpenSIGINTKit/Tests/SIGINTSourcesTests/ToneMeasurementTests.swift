// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTAnalysis
import SIGINTProfiles
import XCTest

/// The guided calibration's tone reading against the real spectrum
/// analyzer: a tone of known power reads right wherever it falls between
/// bins, for each window.
final class ToneMeasurementTests: XCTestCase {
    func testToneOfKnownPowerReadsRight() throws {
        let size = 4096
        let rate = 2e6
        for window in [SpectrumWindow.blackmanHarris, .hann, .flatTop] {
            for fraction in [0.0, 0.25, 0.5] {
                let analyzer = try XCTUnwrap(SpectrumAnalyzer(size: size, window: window))
                let toneOffset = (100 + fraction) * rate / Double(size)
                let amplitude = 0.1 // -20 dBFS
                var samples = [Float](repeating: 0, count: 2 * size)
                for n in 0..<size {
                    let phase = 2 * Double.pi * toneOffset * Double(n) / rate
                    samples[2 * n] = Float(amplitude * cos(phase))
                    samples[2 * n + 1] = Float(amplitude * sin(phase))
                }
                let spectrum = try XCTUnwrap(analyzer.process(samples))
                let result = try XCTUnwrap(ToneMeasurement.measure(powerDB: spectrum, centerHz: 50e6, sampleRate: rate,
                                                                   toneHz: 50e6 + toneOffset, enbwBins: window.enbwBins(size: size)))
                XCTAssertEqual(result.powerDBFS, -20, accuracy: 0.1, "\(window.name), \(fraction) bin")
            }
        }
    }
}

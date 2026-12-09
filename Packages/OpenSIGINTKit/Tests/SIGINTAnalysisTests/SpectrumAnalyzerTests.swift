// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

import CDSPCore
import Foundation
@testable import SIGINTAnalysis
import XCTest

final class SpectrumAnalyzerTests: XCTestCase {
    /// A complex tone of amplitude `amplitude` at `bin` bins from the centre.
    private func tone(bin: Int, size: Int, amplitude: Float = 1, frames: Int = 1) -> [Float] {
        (0 ..< size * frames).flatMap { i -> [Float] in
            let phase = 2 * Double.pi * Double(bin) * Double(i) / Double(size)
            return [amplitude * Float(cos(phase)), amplitude * Float(sin(phase))]
        }
    }

    func testUsesAccelerateOnApplePlatforms() {
        #if canImport(Accelerate)
        XCTAssertTrue(SpectrumAnalyzer.usesAccelerate)
        #endif
    }

    func testRejectsUnsupportedSizes() {
        XCTAssertNil(SpectrumAnalyzer(size: 1000, window: .hann))
        XCTAssertNotNil(SpectrumAnalyzer(size: 1024, window: .hann))
    }

    func testFullScaleToneReadsZeroDBFSInTheRightBin() throws {
        let size = 1024
        for window in SpectrumWindow.allCases {
            let analyzer = try XCTUnwrap(SpectrumAnalyzer(size: size, window: window))
            for bin in [-300, -1, 0, 37, 400] {
                analyzer.reset()
                let spectrum = try XCTUnwrap(analyzer.process(tone(bin: bin, size: size)))
                let peak = spectrum.indices.max { spectrum[$0] < spectrum[$1] }!
                XCTAssertEqual(peak, size / 2 + bin, "\(window.name), bin \(bin)")
                XCTAssertEqual(spectrum[peak], 0, accuracy: 0.01, "\(window.name), bin \(bin)")
            }
        }
    }

    func testHalfAmplitudeReadsMinusSixDB() throws {
        let analyzer = try XCTUnwrap(SpectrumAnalyzer(size: 2048, window: .blackmanHarris))
        let spectrum = try XCTUnwrap(analyzer.process(tone(bin: 100, size: 2048, amplitude: 0.5)))
        XCTAssertEqual(spectrum[1024 + 100], -6.0206, accuracy: 0.01)
    }

    func testBuffersPartialFrames() throws {
        let size = 256
        let analyzer = try XCTUnwrap(SpectrumAnalyzer(size: size, window: .hann))
        let samples = tone(bin: 10, size: size, frames: 2)
        XCTAssertNil(analyzer.process(Array(samples[0 ..< 200])))
        XCTAssertNotNil(analyzer.process(Array(samples[200 ..< 600])))
    }

    func testBinOffsets() throws {
        let analyzer = try XCTUnwrap(SpectrumAnalyzer(size: 1024, window: .hann))
        XCTAssertEqual(analyzer.binOffset(512, sampleRate: 1_024_000), 0)
        XCTAssertEqual(analyzer.binOffset(0, sampleRate: 1_024_000), -512_000)
        XCTAssertEqual(analyzer.binOffset(513, sampleRate: 1_024_000), 1000)
    }

    func testWindowNoiseBandwidth() {
        XCTAssertEqual(SpectrumWindow.rectangular.enbwBins(size: 1024), 1, accuracy: 1e-9)
        XCTAssertEqual(SpectrumWindow.hann.enbwBins(size: 1024), 1.5, accuracy: 1e-6)
        XCTAssertEqual(SpectrumWindow.blackmanHarris.enbwBins(size: 1024), 2.0044, accuracy: 1e-3)
    }
}

// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import CDSPCore
import Foundation
@testable import SIGINTAnalysis
import XCTest

final class SpectrumAnalyzerTests: XCTestCase {
    /// A complex tone of amplitude `amplitude` at `bin` bins from the center.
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

    // MARK: Display lines

    func testLineIsTheMeanOfItsFrames() throws {
        let size = 1024
        let analyzer = try XCTUnwrap(SpectrumAnalyzer(size: size, window: .hann))
        // One frame of a full-scale tone and one of silence: half the power.
        analyzer.accumulate(tone(bin: 10, size: size) + [Float](repeating: 0, count: 2 * size))
        XCTAssertEqual(analyzer.framesWaiting, 2)
        let line = try XCTUnwrap(analyzer.takeLine())
        XCTAssertEqual(line[size / 2 + 10], -3.01, accuracy: 0.02)
        XCTAssertNil(analyzer.takeLine(), "no new frame")
    }

    func testLineAveragingKeepsTheFrameByFrameTimeConstant() throws {
        let size = 1024
        let analyzer = try XCTUnwrap(SpectrumAnalyzer(size: size, window: .hann))
        analyzer.averaging = 0.5
        analyzer.accumulate(tone(bin: 10, size: size))
        _ = try XCTUnwrap(analyzer.takeLine())
        // Two silent frames in one line weigh as two frames would one by
        // one: 0.25 of the tone's power is left.
        analyzer.accumulate([Float](repeating: 0, count: 4 * size))
        let line = try XCTUnwrap(analyzer.takeLine())
        XCTAssertEqual(line[size / 2 + 10], -6.02, accuracy: 0.02)
    }

    func testFramingSpreadsTheSameFramesOverEveryLine() {
        // 2 MS/s at 30 lines/s: 66,667 samples a line.
        let perLine = 2e6 / 30
        XCTAssertEqual(SpectrumAnalyzer.framing(samplesPerLine: perLine, size: 16_384).frames, 4)
        XCTAssertEqual(SpectrumAnalyzer.framing(samplesPerLine: perLine, size: 65_536).frames, 1)
        XCTAssertEqual(SpectrumAnalyzer.framing(samplesPerLine: perLine, size: 2_048).frames, 33)
        XCTAssertEqual(SpectrumAnalyzer.framing(samplesPerLine: perLine, size: 16_384).hop, perLine / 4, accuracy: 1e-9)
        XCTAssertEqual(SpectrumAnalyzer.framing(samplesPerLine: 500, size: 1_024).frames, 1)
    }

    func testLinesHoldTheSameFramesWhateverTheBlockSize() throws {
        // Blocks of 40,000 samples (as the RSPduo sends at 2 MS/s) into
        // lines of 66,667 samples, 16k FFT: every line has 4 frames.
        let analyzer = try XCTUnwrap(SpectrumAnalyzer(size: 16_384, window: .blackmanHarris))
        let framing = SpectrumAnalyzer.framing(samplesPerLine: 2e6 / 30, size: 16_384)
        analyzer.hop = framing.hop
        var consumed = 0
        var lineEnds: [Int] = []
        for _ in 0 ..< 30 {
            consumed += 40_000
            analyzer.accumulate([Float](repeating: 0.001, count: 80_000), limit: framing.frames)
            while analyzer.framesWaiting >= framing.frames {
                XCTAssertEqual(analyzer.framesWaiting, framing.frames)
                XCTAssertNotNil(analyzer.takeLine())
                lineEnds.append(consumed - analyzer.pendingSamples)
                analyzer.accumulate([], limit: framing.frames)
            }
        }
        // 1.2 MS in 66,667-sample lines, evenly spaced (the last frame of
        // the 18th ends just inside the 1.2 MS).
        XCTAssertEqual(lineEnds.count, 18)
        let steps = zip(lineEnds.dropFirst(), lineEnds).map { $0 - $1 }
        for step in steps { XCTAssertEqual(Double(step), 2e6 / 30, accuracy: 2) }
    }
}

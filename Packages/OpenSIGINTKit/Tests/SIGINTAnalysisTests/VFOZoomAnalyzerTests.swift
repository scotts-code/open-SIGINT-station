// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
@testable import SIGINTAnalysis
import SIGINTCore
import XCTest

final class VFOZoomAnalyzerTests: XCTestCase {
    private let rate = 2_000_000.0
    private let center = 10_000_000.0

    /// Blocks of complex tones (absolute frequency, amplitude), in order.
    private func blocks(_ tones: [(Double, Float)], seconds: Double, blockSize: Int = 65_536) -> [IQBlock] {
        let total = Int(seconds * rate)
        var result: [IQBlock] = []
        var start = 0
        while start < total {
            let count = min(blockSize, total - start)
            var samples = [Float](repeating: 0, count: 2 * count)
            for (frequency, amplitude) in tones {
                let w = 2 * Double.pi * (frequency - center) / rate
                for k in 0 ..< count {
                    let phase = w * Double(start + k)
                    samples[2 * k] += amplitude * Float(cos(phase))
                    samples[2 * k + 1] += amplitude * Float(sin(phase))
                }
            }
            result.append(IQBlock(samples: samples, sampleRate: rate, centerFrequency: center, startIndex: start))
            start += count
        }
        return result
    }

    private func lastRow(_ analyzer: VFOZoomAnalyzer, _ blocks: [IQBlock], vfo: Double, span: Double) -> VFOZoomRow? {
        var last: VFOZoomRow?
        for block in blocks {
            if let row = analyzer.process(block, vfo: vfo, span: span).last { last = row }
        }
        return last
    }

    func testToneNearTheVFOLandsInTheRightBin() throws {
        let vfo = 10_002_000.0
        let tone = vfo + 5_000
        let analyzer = VFOZoomAnalyzer()
        let row = try XCTUnwrap(lastRow(analyzer, blocks([(tone, 0.5)], seconds: 0.3), vfo: vfo, span: 50_000))
        XCTAssertEqual(row.centerFrequency, vfo)
        XCTAssertEqual(row.span, 50_000, accuracy: 100)
        XCTAssertEqual(analyzer.currentDecimation, 32)
        XCTAssertEqual(analyzer.fftSize, 2_048)
        XCTAssertLessThan(row.binWidth, 40, "much finer than the main display's 488 Hz bins")
        let peak = row.powerDB.indices.max { row.powerDB[$0] < row.powerDB[$1] }!
        XCTAssertEqual(row.frequency(ofBin: peak), tone, accuracy: row.binWidth)
        // Amplitude 0.5 is -6 dBFS; the filter has unity gain in the passband.
        XCTAssertEqual(row.powerDB[peak], -6, accuracy: 1)
    }

    func testStrongToneOutsideTheSpanIsFilteredOut() throws {
        let vfo = 10_002_000.0
        // 120 kHz away would alias into the 62.5 kS/s output without the filter.
        let analyzer = VFOZoomAnalyzer()
        let row = try XCTUnwrap(lastRow(analyzer, blocks([(vfo + 120_000, 1)], seconds: 0.3), vfo: vfo, span: 50_000))
        XCTAssertLessThan(row.powerDB.max() ?? 0, -60)
    }

    func testFollowsTheVFOAndSpan() throws {
        let analyzer = VFOZoomAnalyzer()
        let input = blocks([(10_100_000, 0.5)], seconds: 0.3)
        let first = try XCTUnwrap(lastRow(analyzer, input, vfo: 10_098_000, span: 10_000))
        XCTAssertEqual(first.span, 10_000, accuracy: 50)
        let peak = first.powerDB.indices.max { first.powerDB[$0] < first.powerDB[$1] }!
        XCTAssertEqual(first.frequency(ofBin: peak), 10_100_000, accuracy: first.binWidth)
        let wide = try XCTUnwrap(lastRow(analyzer, input, vfo: 10_000_000, span: 4_000_000))
        XCTAssertEqual(analyzer.currentDecimation, 1)
        XCTAssertEqual(wide.span, rate, accuracy: 1, "a span wider than the capture shows the capture")
    }

    func testAutoSpan() {
        XCTAssertEqual(VFOZoomAnalyzer.autoSpan(bandwidth: 2_700, sampleRate: rate), 25_000)
        XCTAssertEqual(VFOZoomAnalyzer.autoSpan(bandwidth: 500, sampleRate: rate), 10_000)
        XCTAssertEqual(VFOZoomAnalyzer.autoSpan(bandwidth: 12_500, sampleRate: rate), 50_000)
        XCTAssertEqual(VFOZoomAnalyzer.autoSpan(bandwidth: 180_000, sampleRate: rate), 1_000_000)
        XCTAssertEqual(VFOZoomAnalyzer.autoSpan(bandwidth: 180_000, sampleRate: 500_000), 500_000)
    }

    func testLowPassHasUnityGainAtZero() {
        let taps = VFOZoomAnalyzer.lowPass(decimation: 32)
        XCTAssertEqual(taps.count % 2, 1)
        XCTAssertEqual(Double(taps.reduce(0, +)), 1, accuracy: 1e-5)
    }
}

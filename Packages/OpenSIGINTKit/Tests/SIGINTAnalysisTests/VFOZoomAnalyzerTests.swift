// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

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

    func testKnowsHowLongAgoTheLastLineEnded() {
        let zoom = VFOZoomAnalyzer()
        var ends: [Double] = []
        for block in 0 ..< 50 {
            let start = block * 4_000
            let samples = [Float](repeating: 0.001, count: 8_000)
            let rows = zoom.process(IQBlock(samples: samples, sampleRate: 200_000, centerFrequency: 7e6, startIndex: start),
                                    vfo: 7e6, span: 10_000)
            if !rows.isEmpty { ends.append(Double(start + 4_000) / 200_000 - zoom.secondsSinceLine) }
        }
        XCTAssertGreaterThan(ends.count, 10)
        // 20 ms blocks, but the lines end as far apart as one FFT is long.
        let gaps = zip(ends.dropFirst(), ends).map { $0 - $1 }
        let line = Double((zoom.fftSize ?? 0) * zoom.currentDecimation) / 200_000
        for gap in gaps { XCTAssertEqual(gap, line, accuracy: 0.001) }
    }

    func testAutoSpan() {
        XCTAssertEqual(VFOZoomAnalyzer.autoSpan(bandwidth: 2_700, sampleRate: rate), 25_000)
        XCTAssertEqual(VFOZoomAnalyzer.autoSpan(bandwidth: 500, sampleRate: rate), 10_000)
        XCTAssertEqual(VFOZoomAnalyzer.autoSpan(bandwidth: 12_500, sampleRate: rate), 50_000)
        XCTAssertEqual(VFOZoomAnalyzer.autoSpan(bandwidth: 180_000, sampleRate: rate), 1_000_000)
        XCTAssertEqual(VFOZoomAnalyzer.autoSpan(bandwidth: 180_000, sampleRate: 500_000), 500_000)
    }

    func testAutoSpanKeepsItsScaleWhileTheFilterFits() {
        // USB 1.7 kHz starts at 10 kHz; widening to 2.7 kHz used to jump to 25 kHz.
        let start = VFOZoomAnalyzer.autoSpan(bandwidth: 1_700, sampleRate: rate, keeping: nil)
        XCTAssertEqual(start, 10_000)
        XCTAssertEqual(VFOZoomAnalyzer.autoSpan(bandwidth: 2_700, sampleRate: rate, keeping: start), 10_000)
        XCTAssertEqual(VFOZoomAnalyzer.autoSpan(bandwidth: 500, sampleRate: rate, keeping: start), 10_000, "CW")
        // The passband no longer fits with room: pick again.
        XCTAssertEqual(VFOZoomAnalyzer.autoSpan(bandwidth: 12_500, sampleRate: rate, keeping: start), 50_000)
        // A sliver in a wide span: pick again.
        XCTAssertEqual(VFOZoomAnalyzer.autoSpan(bandwidth: 2_400, sampleRate: rate, keeping: 1_000_000), 10_000)
        // Never more than the capture.
        XCTAssertEqual(VFOZoomAnalyzer.autoSpan(bandwidth: 180_000, sampleRate: 500_000, keeping: 1_000_000), 500_000)
    }

    func testResampledLinesKeepTheirFrequencies() {
        // 100 bins of 100 Hz around 7 MHz, a carrier in bin 70 (7.002050 MHz).
        var power = [Float](repeating: -100, count: 100)
        power[70] = -40
        let row = VFOZoomRow(powerDB: power, centerFrequency: 7_000_000, span: 10_000)
        // Same axis: unchanged.
        XCTAssertEqual(row.resampled(axisCenter: 7_000_000, axisSpan: 10_000, columns: 100), power)
        // Twice as wide: the line fills the middle half, carrier kept at its frequency.
        let wide = row.resampled(axisCenter: 7_000_000, axisSpan: 20_000, columns: 100)
        XCTAssertEqual(wide[10], VFOZoomRow.noData)
        XCTAssertEqual(wide[90], VFOZoomRow.noData)
        let peak = wide.indices.max { wide[$0] < wide[$1] }!
        XCTAssertEqual(peak, 60, "7.002050 MHz on a 20 kHz axis of 200 Hz columns")
        XCTAssertEqual(wide[peak], -40)
        // Narrower and moved (VFO tuned up 1 kHz): bins repeat, carrier still there.
        let narrow = row.resampled(axisCenter: 7_001_000, axisSpan: 5_000, columns: 100)
        let narrowPeak = narrow.indices.filter { narrow[$0] == -40 }
        XCTAssertEqual(narrowPeak, [70, 71], "7.002000-7.002100 MHz on 50 Hz columns from 6.9985 MHz")
    }

    func testLowPassHasUnityGainAtZero() {
        let taps = VFOZoomAnalyzer.lowPass(decimation: 32)
        XCTAssertEqual(taps.count % 2, 1)
        XCTAssertEqual(Double(taps.reduce(0, +)), 1, accuracy: 1e-5)
    }

    func testBinsBeyondTheCaptureAreBlank() {
        // VFO 1 kHz inside the low edge of a 2 MHz capture at 100 MHz, 1 MHz shown.
        var bins = [Float](repeating: -50, count: 100)
        VFOZoomAnalyzer.blankOutsideCapture(&bins, vfo: 99.001e6, span: 1e6, center: 100e6, sampleRate: 2e6)
        // Bins below 99 MHz (the first half less 1 kHz) are blank.
        XCTAssertEqual(bins[0], VFOZoomRow.noData)
        XCTAssertEqual(bins[48], VFOZoomRow.noData)
        XCTAssertEqual(bins[50], -50)
        XCTAssertEqual(bins[99], -50)
    }

    /// The zoom is fed the listening channel, already centered on the VFO:
    /// with the real capture's edges given, what lies beyond them is blank,
    /// with the VFO on an edge and past it, at either end.
    func testChannelBlocksBlankBeyondTheRealCapture() {
        let capture = (center - rate / 2) ... (center + rate / 2)
        for (vfo, side) in [(capture.upperBound, 1.0), (capture.upperBound + 100_000, 1.0),
                            (capture.lowerBound, -1.0), (capture.lowerBound - 100_000, -1.0)] {
            // A 500 kHz channel around the VFO with a tone 150 kHz beyond
            // the edge (as the far edge wraps around in a real channel).
            let channelRate = 500_000.0
            let tone = vfo + side * 150_000
            var samples = [Float](repeating: 0, count: 2 * 65_536)
            let w = 2 * Double.pi * (tone - vfo) / channelRate
            for k in 0 ..< 65_536 {
                samples[2 * k] = Float(cos(w * Double(k)))
                samples[2 * k + 1] = Float(sin(w * Double(k)))
            }
            let analyzer = VFOZoomAnalyzer()
            var row: VFOZoomRow?
            for n in 0 ..< 4 {
                let block = IQBlock(samples: samples, sampleRate: channelRate, centerFrequency: vfo, startIndex: n * 65_536)
                if let made = analyzer.process(block, vfo: vfo, span: 400_000, capture: capture).last { row = made }
            }
            let line = try! XCTUnwrap(row)
            for index in line.powerDB.indices {
                let f = line.frequency(ofBin: index)
                if !capture.contains(f) {
                    XCTAssertEqual(line.powerDB[index], VFOZoomRow.noData, "beyond the capture at \(f) Hz, VFO \(vfo)")
                }
            }
            // Inside the capture there is something drawn.
            XCTAssertTrue(line.powerDB.indices.contains { capture.contains(line.frequency(ofBin: $0)) && line.powerDB[$0] > VFOZoomRow.noData }
                          || !line.powerDB.indices.contains { capture.contains(line.frequency(ofBin: $0)) })
        }
    }
}

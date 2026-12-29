// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore
import SIGINTDisplay
@testable import SIGINTStation
import XCTest

final class ZoomDetailMakerTests: XCTestCase {
    private static let center = 14.175e6
    private static let rate = 2e6

    /// Tones (hertz from the center, amplitude), continuous across blocks.
    private func block(_ start: Int, count: Int = 40_000, tones: [(Double, Double)], center: Double = center,
                       rate: Double = rate) -> IQBlock {
        var samples = [Float](repeating: 0, count: 2 * count)
        for n in 0 ..< count {
            var i = 1e-6 * Double((n &* 7_919 &+ start) % 101 - 50), q = 0.0
            for (offset, amplitude) in tones {
                let turns = (offset / rate * Double(start + n)).truncatingRemainder(dividingBy: 1)
                i += amplitude * cos(2 * .pi * turns)
                q += amplitude * sin(2 * .pi * turns)
            }
            samples[2 * n] = Float(i)
            samples[2 * n + 1] = Float(q)
        }
        return IQBlock(samples: samples, sampleRate: rate, centerFrequency: center, startIndex: start)
    }

    private func level(_ detail: WaterfallDetail, near frequency: Double) -> (peak: Float, at: Double) {
        var best: (Float, Double) = (-.infinity, 0)
        for (i, value) in detail.powerDB.enumerated() {
            let f = detail.span.lowerBound + (Double(i) + 0.5) * detail.binWidth
            if abs(f - frequency) < 200, value > best.0 { best = (value, f) }
        }
        return best
    }

    /// Two carriers 200 Hz apart, less than half a bin of the display's own
    /// FFT, come apart, at the right place and level, and a strong signal
    /// outside the view does not fold into it.
    func testSeparatesCloseCarriersAtTheRightLevelAndPlace() throws {
        let config = SpectrumLineMaker.Config(averaging: 1)
        let lines = SpectrumLineMaker(config: config)
        let maker = ZoomDetailMaker()
        let view = 14.1782e6 ... 14.1918e6 // middle 14.185: 10 kHz off center
        let tones = [(9_000.0, 0.01), (9_200.0, 0.01), (-61_234.0, 0.5), (150_000.0, 0.3)]
        var last: WaterfallDetail?
        for i in 0 ..< 10 {
            let block = block(i * 40_000, tones: tones)
            for row in maker.addDetail(to: lines.process(block), block: block, visible: view, config: config) { last = row.detail }
        }
        let detail = try XCTUnwrap(last)
        XCTAssertLessThanOrEqual(detail.binWidth, 17)
        XCTAssertLessThan(detail.span.lowerBound, view.lowerBound)
        for offset in [9_000.0, 9_200.0] {
            let found = level(detail, near: Self.center + offset)
            XCTAssertEqual(found.peak, -40, accuracy: 1)
        }
        let peak = level(detail, near: Self.center + 8_950)
        XCTAssertEqual(peak.at, Self.center + 9_000, accuracy: detail.binWidth)
        let middle = detail.powerDB.enumerated().filter {
            abs(detail.span.lowerBound + (Double($0.offset) + 0.5) * detail.binWidth - Self.center - 9_100) < 20
        }.map(\.element)
        XCTAssertLessThan(try XCTUnwrap(middle.max()), -80)
        // Nothing else in the view: the strong signals outside are gone.
        for (i, value) in detail.powerDB.enumerated() {
            let f = detail.span.lowerBound + (Double(i) + 0.5) * detail.binWidth
            guard view.contains(f), abs(f - Self.center - 9_100) > 400 else { continue }
            XCTAssertLessThan(value, -90, "\(f)")
        }
    }

    /// Every line after the first few has a fine part, through zoom steps
    /// and pans: a new analysis takes over without a break.
    func testZoomStepsLeaveNoGap() {
        let config = SpectrumLineMaker.Config()
        let lines = SpectrumLineMaker(config: config)
        let maker = ZoomDetailMaker()
        var width = 200_000.0
        var plans = Set<Double>()
        var missing = 0, made = 0
        for i in 0 ..< 110 {
            if i > 12 { width = max(width / 1.15, 8_000) }
            let view = (Self.center + 1_000 - width / 2) ... (Self.center + 1_000 + width / 2)
            let block = block(i * 10_000, count: 10_000, tones: [(1_000, 0.01)])
            for row in maker.addDetail(to: lines.process(block), block: block, visible: view, config: config) where i > 12 {
                made += 1
                if row.detail == nil { missing += 1 }
            }
            if let plan = maker.plan { plans.insert(plan.binWidth) }
        }
        XCTAssertGreaterThan(made, 5)
        XCTAssertEqual(missing, 0)
        XCTAssertGreaterThan(plans.count, 1, "it did change analysis on the way")
        XCTAssertLessThan(maker.plan?.binWidth ?? .infinity, 8_000 / 500, "and settled on one for the last view")
    }

    func testLinesAreUntouchedAndDetailStopsWhenZoomedOut() {
        let config = SpectrumLineMaker.Config()
        let plain = SpectrumLineMaker(config: config), lines = SpectrumLineMaker(config: config)
        let maker = ZoomDetailMaker()
        for i in 0 ..< 6 {
            let block = block(i * 40_000, tones: [(5_000, 0.1)])
            let visible = i < 4 ? 14.17e6 ... 14.18e6 : nil
            let expected = plain.process(block)
            var rows = maker.addDetail(to: lines.process(block), block: block, visible: visible, config: config)
            if i >= 4 { XCTAssertTrue(rows.allSatisfy { $0.detail == nil }) }
            for k in rows.indices { rows[k].detail = nil }
            XCTAssertEqual(rows, expected)
        }
        XCTAssertNil(maker.plan)
    }

    /// Straight after a retune the view may not be on the new capture yet.
    func testFollowsARetune() throws {
        let config = SpectrumLineMaker.Config(averaging: 1)
        let lines = SpectrumLineMaker(config: config)
        let maker = ZoomDetailMaker()
        var last: WaterfallDetail?
        func run(_ i: Int, center: Double, visible: ClosedRange<Double>, tone: Double) {
            let block = block(i * 40_000, tones: [(tone, 0.1)], center: center)
            for row in maker.addDetail(to: lines.process(block), block: block, visible: visible, config: config) { last = row.detail }
        }
        for i in 0 ..< 12 { run(i, center: 14.175e6, visible: 14.17e6 ... 14.18e6, tone: 0) }
        XCTAssertNotNil(last)
        for i in 12 ... 13 { run(i, center: 7.1e6, visible: 14.17e6 ... 14.18e6, tone: 2_000) }
        XCTAssertNil(last)
        for i in 14 ..< 26 { run(i, center: 7.1e6, visible: 7.097e6 ... 7.107e6, tone: 2_000) }
        XCTAssertEqual(level(try XCTUnwrap(last), near: 7.102e6).peak, -20, accuracy: 1)
    }
}

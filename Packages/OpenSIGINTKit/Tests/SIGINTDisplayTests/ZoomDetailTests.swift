// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

@testable import SIGINTDisplay
import XCTest

final class ZoomDetailTests: XCTestCase {
    private func plan(_ low: Double, _ high: Double, center: Double = 14.175e6, rate: Double = 2e6, base: Int = 4_096) -> ZoomDetailPlan? {
        ZoomDetailPlan(visible: low ... high, captureCenter: center, sampleRate: rate, baseFFTSize: base)
    }

    func testNoPlanWhenTheOwnBinsAreFineEnough() {
        XCTAssertNil(plan(13.175e6, 15.175e6))
        XCTAssertNil(plan(14.0e6, 14.35e6 + 0.1e6), "450 kHz holds 900 bins of 488 Hz")
        XCTAssertNil(plan(14.1682e6, 14.1818e6, base: 131_072), "15 Hz bins already")
        XCTAssertNil(plan(20e6, 20.01e6), "off the capture")
    }

    func testAZoomTo14KilohertzGetsFineBins() throws {
        let plan = try XCTUnwrap(plan(14.1682e6, 14.1818e6))
        XCTAssertLessThanOrEqual(plan.binWidth, 13_600 / 800)
        XCTAssertLessThanOrEqual(Double(plan.fftSize) / plan.outputRate, ZoomDetailPlan.longestFrame)
        XCTAssertLessThanOrEqual(plan.fftSize, 8_192, "a small FFT at a low rate, not a huge one")
        XCTAssertLessThan(plan.span.lowerBound, 14.1682e6)
        XCTAssertGreaterThan(plan.span.upperBound, 14.1818e6)
        // What is shown stays inside the part the filter passes.
        XCTAssertLessThanOrEqual(plan.span.upperBound - plan.span.lowerBound, plan.outputRate / 2 + 1)
    }

    func testEveryZoomStaysCheapAndWithinTheFrameLimit() {
        for rate in [250e3, 2e6, 10e6, 20e6] {
            var width = rate
            while width > 100 {
                if let plan = plan(100e6 - width / 2, 100e6 + width / 2, center: 100e6, rate: rate) {
                    XCTAssertLessThanOrEqual(plan.fftSize, 8_192, "\(rate) \(width)")
                    XCTAssertLessThanOrEqual(Double(plan.fftSize) / plan.outputRate, ZoomDetailPlan.longestFrame + 1e-9)
                    XCTAssertLessThan(plan.binWidth, rate / 4_096)
                    XCTAssertTrue(plan.serves(visible: (100e6 - width / 2) ... (100e6 + width / 2), baseFFTSize: 4_096))
                }
                width /= 1.3
            }
        }
    }

    func testSmallPansAndZoomStepsKeepThePlan() throws {
        let plan = try XCTUnwrap(plan(14.170e6, 14.180e6))
        XCTAssertTrue(plan.serves(visible: 14.172e6 ... 14.182e6, baseFFTSize: 4_096))
        XCTAssertTrue(plan.serves(visible: 14.169e6 ... 14.181e6, baseFFTSize: 4_096))
        XCTAssertTrue(plan.serves(visible: 14.171e6 ... 14.179e6, baseFFTSize: 4_096))
        XCTAssertFalse(plan.serves(visible: 14.176e6 ... 14.186e6, baseFFTSize: 4_096), "panned off its edge")
        XCTAssertFalse(plan.serves(visible: 14.16e6 ... 14.19e6, baseFFTSize: 4_096), "zoomed out past it")
        XCTAssertFalse(plan.serves(visible: 14.170e6 ... 14.180e6, baseFFTSize: 262_144), "own bins now fine enough")
    }

    func testAViewAtTheEdgeOfTheCaptureShowsNothingBeyondIt() throws {
        let plan = try XCTUnwrap(plan(13.175e6, 13.185e6))
        XCTAssertEqual(plan.span.lowerBound, 13.175e6)
    }

    func testOverlayMatchesTheNoiseOnBothSides() {
        let coarse = DisplayScale(floorDB: -100, ceilingDB: -40)
        let fine = DisplayScale(floorDB: -115, ceilingDB: -40)
        var row: [Float] = [-100, -40, -90, -300]
        HistoryDetail.overlay([-300, -300, -112, -300], on: &row, from: coarse, to: fine, matchingScales: true)
        XCTAssertEqual(row, [-115, -40, -112, -300])
        row = [-100, -40, -90, -300]
        HistoryDetail.overlay([-300, -300, -112, -300], on: &row, from: coarse, to: fine, matchingScales: false)
        XCTAssertEqual(row, [-100, -40, -112, -300])
    }

    func testDetailShowsOnlyWhereItFillsTheView() {
        let detail = HistoryDetail(span: 100 ... 200, levels: [1, 2], floorDB: -100, ceilingDB: 0)
        XCTAssertTrue(detail.shows(in: 120 ... 180))
        XCTAssertTrue(detail.shows(in: 150 ... 300))
        XCTAssertFalse(detail.shows(in: 0 ... 1_000))
        XCTAssertFalse(detail.shows(in: 300 ... 350))
    }

    func testTraceOverlayKeepsPeaksAndLeavesTheRest() {
        var columns = [Float](repeating: -50, count: 4)
        WaterfallDetail(powerDB: [-90, -20, -80, -70], span: 10 ... 20).overlay(on: &columns, visible: 10 ... 30)
        XCTAssertEqual(columns, [-20, -70, -50, -50])
    }

    private func line(_ detail: HistoryDetail?) -> HistoryLine {
        var line = HistoryLine(time: 0, sampleIndex: 0, samplesPerLine: 1, centerFrequency: 1_000, sampleRate: 1_000,
                               levels: [10, 10], floorDB: -100, ceilingDB: 0)
        line.detail = detail
        return line
    }

    func testHistoryDropsOldDetailAndKeepsTheLines() {
        let detail = HistoryDetail(span: 900 ... 1_100, levels: [200], floorDB: -100, ceilingDB: 0)
        for capacity in [DisplayHistory.detailLines + 50, DisplayHistory.detailLines + 5] {
            var history = DisplayHistory(capacity: capacity)
            for _ in 0 ..< DisplayHistory.detailLines + 20 { history.append(line(detail)) }
            let newest = history.newestNumber!
            XCTAssertNotNil(history.line(number: newest - DisplayHistory.detailLines + 1)?.detail)
            XCTAssertNotNil(history.line(number: newest - DisplayHistory.detailLines))
            XCTAssertNil(history.line(number: newest - DisplayHistory.detailLines)?.detail)
        }
    }

    func testLevelAndPlacementUseTheDetail() {
        let line = line(HistoryDetail(span: 900 ... 1_100, levels: [100, 200], floorDB: -100, ceilingDB: 0))
        XCTAssertEqual(line.level(at: 1_050, visible: 900 ... 1_100), DisplayHistory.level(byte: 200))
        XCTAssertEqual(line.level(at: 1_050, visible: 500 ... 1_500), DisplayHistory.level(byte: 10))
        XCTAssertEqual(line.placed(followingTuning: false, currentCenter: 1_300).detail?.span, 1_200 ... 1_400)
    }
}

final class ViewSlideTests: XCTestCase {
    /// 10 kHz on screen of a 2 MHz capture at 7 MHz, 1.6 MHz of it clean.
    private func slide(to target: Double, offset: Double = 0, width: Double = 10e3) -> ViewSlide {
        ViewSlide(target: target, receiverCenter: 7e6, viewOffset: offset, viewWidth: width, usableWidth: 1.6e6)
    }

    func testAZoomedViewMovesInsideTheCaptureThenTakesTheReceiverAlong() {
        XCTAssertEqual(slide(to: 7.2e6).receiverCenter, 7e6)
        XCTAssertEqual(slide(to: 7.2e6).viewOffset, 200e3, accuracy: 1e-6)
        XCTAssertEqual(slide(to: 7.8e6).viewOffset, 795e3, accuracy: 1e-6)
        XCTAssertEqual(slide(to: 7.8e6).receiverCenter, 7.005e6, accuracy: 1e-6)
        XCTAssertEqual(slide(to: 6.2e6).receiverCenter, 6.995e6, accuracy: 1e-6)
    }

    func testFullSpanRetunesAtOnce() {
        XCTAssertEqual(slide(to: 7.01e6, width: 2e6).receiverCenter, 7.01e6)
        XCTAssertEqual(slide(to: 7.01e6, width: 2e6).viewOffset, 0)
    }

    /// A view panned into the outer strip isn't pulled back, and can move in.
    func testAViewPastTheCleanPartStaysOrMovesIn() {
        XCTAssertEqual(slide(to: 7.9e6, offset: 900e3).receiverCenter, 7e6)
        XCTAssertEqual(slide(to: 7.85e6, offset: 900e3).receiverCenter, 7e6)
        XCTAssertEqual(slide(to: 7.95e6, offset: 900e3).receiverCenter, 7.05e6, accuracy: 1e-6)
    }
}

final class FrequencyTicksTests: XCTestCase {
    func testLabelsAreEvenAndExactWhenZoomedIn() {
        // The view from Scott's report: labels read 14.171, 14.174, 14.176.
        let ticks = FrequencyTicks(visible: 14.1682e6 ... 14.1818e6, maximumLabels: 8)
        XCTAssertEqual(ticks.step, 2_000)
        XCTAssertEqual(ticks.ticks.compactMap(\.label), ["14.170 MHz", "14.172 MHz", "14.174 MHz", "14.176 MHz", "14.178 MHz", "14.180 MHz"])
        let gaps = zip(ticks.ticks.dropFirst(), ticks.ticks).map { $0.frequency - $1.frequency }
        for gap in gaps { XCTAssertEqual(gap, 1_000, accuracy: 1e-3) }
    }

    func testDecimalsFollowTheStep() {
        XCTAssertEqual(FrequencyTicks(visible: 13.175e6 ... 15.175e6, maximumLabels: 5).ticks.compactMap(\.label),
                       ["13.5 MHz", "14.0 MHz", "14.5 MHz", "15.0 MHz"])
        XCTAssertEqual(FrequencyTicks(visible: 14.17500e6 ... 14.17510e6, maximumLabels: 5).ticks.first?.label, "14.17500 MHz")
        XCTAssertEqual(FrequencyTicks(visible: -1_000 ... 1_000, maximumLabels: 4).ticks.compactMap(\.label),
                       ["-1.0 kHz", "-0.5 kHz", "0.0 kHz", "0.5 kHz", "1.0 kHz"])
        XCTAssertTrue(FrequencyTicks(visible: 5 ... 5, maximumLabels: 5).ticks.isEmpty)
    }
}

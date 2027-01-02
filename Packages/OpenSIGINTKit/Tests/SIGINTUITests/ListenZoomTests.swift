// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import SIGINTAnalysis
import SIGINTAudio
import SIGINTCore
import SIGINTDisplay
import SIGINTProfiles
import SIGINTSources
import SIGINTStation
@testable import SIGINTUI
import XCTest

/// Fine tuning, the passband drag, snapping and the listening zoom's feed.
@MainActor
final class ListenZoomTests: XCTestCase {
    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func makeController() -> StationController {
        let controller = StationController(drivers: [SimulatedReceiverDriver()],
                                           profileDirectory: directory.appendingPathComponent("Profiles"),
                                           recordingsDirectory: directory.appendingPathComponent("Recordings"),
                                           historyRows: 64,
                                           sessionURL: directory.appendingPathComponent("session.json"))
        controller.listenZoom.snapClicks = true
        controller.listenZoom.span = nil
        return controller
    }

    /// A 2 MS/s capture at 7 MHz: 2000 bins of 1 kHz, noise at -100 dB and
    /// a carrier at 7.0503 MHz.
    private func listening(_ controller: StationController) {
        var power = [Float](repeating: -100, count: 2_000)
        power[1_050] = -50
        controller.receive(WaterfallRow(powerDB: power, centerFrequency: 7e6, sampleRate: 2e6, sampleIndex: 0))
        controller.listen(at: 7.05e6)
    }

    func testStepsLandOnTheModeGrid() {
        let controller = makeController()
        listening(controller)
        controller.setDemodMode(.usb)
        controller.setVFO(7_074_330)
        controller.stepVFO(by: 1)
        XCTAssertEqual(controller.audio.demod.vfoFrequency, 7_074_400, accuracy: 0.01)
        controller.stepVFO(by: -3)
        XCTAssertEqual(controller.audio.demod.vfoFrequency, 7_074_100, accuracy: 0.01)
        controller.setDemodMode(.nfm)
        XCTAssertEqual(controller.vfoStep, 2_500)
        controller.stepVFO(by: 10)
        XCTAssertEqual(controller.audio.demod.vfoFrequency, 7_097_500, accuracy: 0.01)
        // Never past the capture's edge.
        controller.stepVFO(by: 10_000)
        XCTAssertEqual(controller.audio.demod.vfoFrequency, 8e6, accuracy: 0.01)
    }

    func testFilterStepsAreRoundAndMove() {
        let controller = makeController()
        listening(controller)
        controller.setDemodMode(.cw)
        controller.setFilterWidth(500)
        controller.stepFilter(by: 1)
        XCTAssertEqual(controller.audio.demod.bandwidth, 560)
        controller.stepFilter(by: -2)
        XCTAssertLessThan(controller.audio.demod.bandwidth, 500)
        for _ in 0 ..< 100 { controller.stepFilter(by: -1) }
        XCTAssertEqual(controller.audio.demod.bandwidth, DemodMode.cw.bandwidthRange.lowerBound)
    }

    func testDraggedPassband() {
        let controller = makeController()
        listening(controller)
        controller.setDemodMode(.am)
        controller.setPassband(from: 7_106_000, to: 7_100_000)
        XCTAssertEqual(controller.audio.demod.vfoFrequency, 7_103_000)
        XCTAssertEqual(controller.audio.demod.bandwidth, 6_000)
        controller.setDemodMode(.usb)
        controller.setPassband(from: 14_000, to: 14_000) // out of the capture: clamped, width at its minimum
        controller.setPassband(from: 7_200_200, to: 7_202_700)
        XCTAssertEqual(controller.audio.demod.vfoFrequency, 7_200_000)
        XCTAssertEqual(controller.audio.demod.bandwidth, 2_500)
        controller.setDemodMode(.lsb)
        controller.setPassband(from: 7_197_300, to: 7_199_800)
        XCTAssertEqual(controller.audio.demod.vfoFrequency, 7_200_000)
    }

    func testClicksSnapToCarriersAndSSBIgnoresThem() {
        let controller = makeController()
        listening(controller)
        controller.setDemodMode(.am)
        controller.clickVFO(at: 7_046_000, tolerance: 8_000)
        XCTAssertEqual(controller.audio.demod.vfoFrequency, 7_050_500, accuracy: 1, "on the carrier's bin")
        controller.listenZoom.snapClicks = false
        controller.clickVFO(at: 7_046_000, tolerance: 8_000)
        XCTAssertEqual(controller.audio.demod.vfoFrequency, 7_046_000)
        controller.listenZoom.snapClicks = true
        controller.setDemodMode(.usb)
        controller.clickVFO(at: 7_046_000, tolerance: 8_000)
        XCTAssertEqual(controller.audio.demod.vfoFrequency, 7_046_000)
        controller.setDemodMode(.am)
        controller.setVFO(7_049_000)
        controller.snapVFOToSignal()
        XCTAssertEqual(controller.audio.demod.vfoFrequency, 7_050_500, accuracy: 1)
        // Already on the carrier: a click inside the passband goes to the
        // exact point instead of snapping back.
        controller.clickVFO(at: 7_051_200, tolerance: 8_000)
        XCTAssertEqual(controller.audio.demod.vfoFrequency, 7_051_200)
        // From there (no longer on it), a click snaps back onto it.
        controller.clickVFO(at: 7_052_000, tolerance: 8_000)
        XCTAssertEqual(controller.audio.demod.vfoFrequency, 7_050_500, accuracy: 1)
        // A click outside the passband still snaps, even when on the carrier.
        controller.clickVFO(at: 7_045_000, tolerance: 8_000)
        XCTAssertEqual(controller.audio.demod.vfoFrequency, 7_050_500, accuracy: 1)
    }

    /// Zoomed in, the finer spectrum places the signal, but a click inside
    /// the signal you're on still goes to the exact point, though the
    /// signal wavers by more than one of the finer bins.
    func testAClickInsideTheSignalGoesToTheExactPointWhenZoomed() {
        let controller = makeController()
        listening(controller)
        controller.setDemodMode(.am)
        controller.setVFO(7_060_000) // off the signal
        controller.zoom(to: 7.03e6 ... 7.07e6)
        /// 1 kHz bins of the whole capture, 10 Hz bins of 7.0 to 7.1 MHz.
        func line(carrier fineBin: Int) {
            var power = [Float](repeating: -100, count: 2_000)
            power[1_050] = -40
            var fine = [Float](repeating: -120, count: 10_000)
            fine[fineBin] = -40
            controller.receive(WaterfallRow(powerDB: power, centerFrequency: 7e6, sampleRate: 2e6, sampleIndex: 0,
                                            detail: WaterfallDetail(powerDB: fine, span: 7.0e6 ... 7.1e6)))
        }
        line(carrier: 5_020)
        controller.clickVFO(at: 7_046_000, tolerance: 8_000)
        XCTAssertEqual(controller.audio.demod.vfoFrequency, 7_050_205, accuracy: 1, "placed by the finer bins")
        line(carrier: 5_026)
        controller.clickVFO(at: 7_051_200, tolerance: 8_000)
        XCTAssertEqual(controller.audio.demod.vfoFrequency, 7_051_200)
        // From there, a click snaps back onto it.
        controller.clickVFO(at: 7_052_000, tolerance: 8_000)
        XCTAssertEqual(controller.audio.demod.vfoFrequency, 7_050_265, accuracy: 1)
    }

    func testSSBClicksLandBesideTheVoice() {
        let controller = makeController()
        var power = [Float](repeating: -100, count: 2_000)
        for bin in 1_100 ..< 1_103 { power[bin] = -60 } // voice 7.100-7.103 MHz
        controller.receive(WaterfallRow(powerDB: power, centerFrequency: 7e6, sampleRate: 2e6, sampleIndex: 0))
        controller.listen(at: 7.05e6)
        controller.setDemodMode(.usb)
        controller.clickVFO(at: 7_101_500, tolerance: 8_000)
        XCTAssertEqual(controller.audio.demod.vfoFrequency, 7_099_700, accuracy: 1, "300 Hz below the voice")
        controller.setDemodMode(.lsb)
        controller.clickVFO(at: 7_101_500, tolerance: 8_000)
        XCTAssertEqual(controller.audio.demod.vfoFrequency, 7_103_300, accuracy: 1, "300 Hz above it")
        // To carrier center looks around the passband's middle and leaves the VFO
        // alone when nothing is there.
        controller.setVFO(7_500_000)
        controller.snapVFOToSignal()
        XCTAssertEqual(controller.audio.demod.vfoFrequency, 7_500_000)
    }

    func testZoomToVFOAndBack() {
        let controller = makeController()
        listening(controller)
        controller.setDemodMode(.nfm)
        XCTAssertFalse(controller.isZoomedOnVFO)
        controller.toggleZoomToVFO()
        XCTAssertTrue(controller.isZoomedOnVFO)
        XCTAssertEqual(controller.viewport.visibleWidth, 100_000, accuracy: 1)
        XCTAssertTrue(controller.viewport.visible.contains(7.05e6))
        controller.toggleZoomToVFO()
        XCTAssertFalse(controller.isZoomed)
    }

    func testFeedKeepsLinesOfAnotherSpan() {
        let feed = VFOZoomFeed()
        feed.append(VFOZoomRow(powerDB: [-90, -80], centerFrequency: 7e6, span: 10_000))
        feed.append(VFOZoomRow(powerDB: [-90, -80, -70, -60], centerFrequency: 7e6, span: 25_000))
        let snapshot = feed.snapshot()
        XCTAssertEqual(snapshot.rows.count, 2, "a filter change no longer blanks the zoom waterfall")
        XCTAssertEqual(snapshot.firstNumber, 0)
        for _ in 0 ..< VFOZoomFeed.depth { feed.append(VFOZoomRow(powerDB: [-90], centerFrequency: 7e6, span: 10_000)) }
        XCTAssertEqual(feed.snapshot().rows.count, VFOZoomFeed.depth)
        XCTAssertEqual(feed.snapshot().firstNumber, 2, "numbers run on as lines age out")
    }

    /// Lines in groups of two every 50 ms, as from an RSPduo on a Mac: the
    /// display, asking 60 times a second, gets them one at a time.
    func testLinesInGroupsAreShownOneByOne() {
        let feed = VFOZoomFeed()
        let line = VFOZoomRow(powerDB: [-90, -80], centerFrequency: 7e6, span: 10_000)
        var made = 0, shown = 0, updates = 0, together = 0
        for tick in 0 ..< 600 {
            let now = 100 + Double(tick) / 60
            while Double(made / 2 + 1) * 0.05 <= Double(tick) / 60 {
                // Two lines, 25 ms of signal each, arrive at the group's end.
                let group = Double(made / 2 + 1) * 0.05
                feed.append(line, time: group - 0.025, now: 100 + group)
                feed.append(line, time: group, now: 100 + group)
                made += 2
            }
            let snapshot = feed.snapshot(now: now)
            let total = snapshot.firstNumber + snapshot.rows.count
            if total > shown { updates += 1 }
            if total > shown + 1 { together += 1 }
            shown = total
        }
        XCTAssertGreaterThanOrEqual(shown, made - 3, "none waits long")
        XCTAssertGreaterThan(updates, 380, "about 40 updates a second, not 20")
        XCTAssertLessThan(together, 10)
    }

    func testTuningShowsTheNewLineAtOnce() {
        let feed = VFOZoomFeed()
        func line(_ center: Double) -> VFOZoomRow { VFOZoomRow(powerDB: [-90, -80], centerFrequency: center, span: 10_000) }
        feed.append(line(7e6), time: 1, now: 11)
        feed.append(line(7e6), time: 1.0, now: 11.1)
        feed.append(line(7e6), time: 1.1, now: 11.1)
        XCTAssertEqual(feed.snapshot(now: 11.1).rows.count, 2, "the newest waits its turn")
        // Another VFO: that line and the ones before it, at once.
        feed.append(line(7.001e6), time: 1.12, now: 11.12)
        XCTAssertEqual(feed.snapshot(now: 11.12).rows.map(\.centerFrequency), [7e6, 7e6, 7e6, 7.001e6])
        // Another stream, its samples counted from zero: nothing gets stuck.
        feed.append(line(7.001e6), time: 1.2, now: 11.12)
        feed.append(line(7.001e6), time: 0.02, now: 12)
        XCTAssertEqual(feed.snapshot(now: 12).rows.count, 6)
        // Another tuner: waiting lines go too.
        feed.append(line(7.001e6), time: 0.04, now: 12)
        feed.clear()
        XCTAssertTrue(feed.snapshot(now: 13).rows.isEmpty)
    }

    func testListeningFollowsTheTunerShown() {
        let controller = makeController()
        listening(controller)
        controller.channelSettings = [ReceiverSettings(sampleRate: 2e6, centerFrequencyHz: 7.15e6),
                                      ReceiverSettings(sampleRate: 2e6, centerFrequencyHz: 420.859e6)]
        controller.setVFO(7.074e6)
        controller.listenZoom.feed.append(VFOZoomRow(powerDB: [-90, -80], centerFrequency: 7.074e6, span: 10_000))
        controller.displayedChannel = 1
        XCTAssertEqual(controller.audio.demod.vfoFrequency, 420.859e6, "outside tuner 2: its middle")
        XCTAssertTrue(controller.listenZoom.feed.snapshot().rows.isEmpty, "tuner 1's zoom lines go")
        controller.setVFO(420.496e6)
        controller.displayedChannel = 0
        XCTAssertEqual(controller.audio.demod.vfoFrequency, 7.074e6, "back where it was on tuner 1")
        controller.displayedChannel = 1
        XCTAssertEqual(controller.audio.demod.vfoFrequency, 420.496e6)
    }

    func testZoomRangeShownOnlyWithADisplay() async throws {
        let controller = makeController()
        listening(controller)
        controller.setDemodMode(.usb)
        controller.setFilterWidth(1_700)
        XCTAssertNil(controller.listenZoomRange)
        controller.listenZoom.feed.displayAppeared()
        defer { controller.listenZoom.feed.displayDisappeared() }
        let range = try XCTUnwrap(controller.listenZoomRange)
        XCTAssertEqual((range.lowerBound + range.upperBound) / 2, controller.audio.demod.vfoFrequency, accuracy: 1)
        XCTAssertEqual(range.upperBound - range.lowerBound, 10_000, accuracy: 1, "USB 1.7 kHz in Auto")
    }

    func testFeedRunsWhileADisplayIsShown() async throws {
        let controller = makeController()
        defer { controller.close() }
        controller.scanReceivers()
        let device = try XCTUnwrap(controller.catalog.first?.devices.first)
        controller.open(device)
        controller.audio.output = .fileOnly
        controller.setAudioEnabled(true)
        let feed = controller.listenZoom.feed
        feed.displayAppeared()
        feed.displayAppeared()
        feed.displayDisappeared()
        XCTAssertTrue(feed.wanted, "one display still open")
        let deadline = Date().addingTimeInterval(10)
        while feed.snapshot().rows.isEmpty || controller.captureRate == 0, Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        let row = try XCTUnwrap(feed.snapshot().rows.last)
        XCTAssertEqual(row.centerFrequency, controller.audio.demod.vfoFrequency)
        let expected = VFOZoomFeedSpan.auto(controller)
        XCTAssertEqual(row.span, expected, accuracy: expected * 0.01)
        feed.displayDisappeared()
        XCTAssertFalse(feed.wanted)
    }

    // MARK: Shared listening channel (station engine step 4)

    private static func tone(_ start: Int, count: Int, rate: Double, center: Double, frequency: Double, amplitude: Float) -> IQBlock {
        var samples = [Float](repeating: 0, count: 2 * count)
        for n in 0 ..< count {
            let phase = 2 * Double.pi * (frequency - center) * Double(start + n) / rate
            samples[2 * n] = amplitude * Float(cos(phase))
            samples[2 * n + 1] = amplitude * Float(sin(phase))
        }
        return IQBlock(samples: samples, sampleRate: rate, centerFrequency: center, startIndex: start)
    }

    func testTimingReadoutSumsTheLastSecond() {
        let timing = ZoomTiming()
        let start = Date()
        XCTAssertEqual(timing.text(now: start), "Timing: measuring…")
        for k in 0 ..< 50 { timing.block(dropped: k == 10, work: 0.002, lines: k % 2) }
        for _ in 0 ..< 25 { timing.picture(seconds: 0.001) }
        timing.mainThreadTick(gap: 0.040)
        let text = timing.text(now: start.addingTimeInterval(1))
        XCTAssertTrue(text.contains("engine 25 lines/s, 1 blocks skipped"), text)
        XCTAssertTrue(text.contains("work 2.0 ms/block"), text)
        XCTAssertTrue(text.contains("screen 25 pictures/s, 1.0 ms"), text)
        XCTAssertTrue(text.contains("longest main-thread wait 40.0 ms"), text)
    }

    func testListenChannelIsWideEnoughForTheDemodulatorAndTheZoom() {
        let wfm = ListenChannelShape(mode: .wfm, zoomSpan: nil, captureRate: 2e6)
        XCTAssertGreaterThanOrEqual(wfm.minimumRate, 240_000)
        XCTAssertGreaterThanOrEqual(wfm.bandwidth, 200_000)
        let zoomed = ListenChannelShape(mode: .usb, zoomSpan: 100_000, captureRate: 2e6)
        XCTAssertEqual(zoomed.bandwidth, 100_000)
        XCTAssertEqual(zoomed.minimumRate, 125_000)
        // Never more than the capture.
        XCTAssertEqual(ListenChannelShape(mode: .usb, zoomSpan: 1e6, captureRate: 500_000).minimumRate, 500_000)
    }

    /// Through the shared channel, the demodulator hears an AM carrier at
    /// the same level as from the whole capture, and the zoom shows it in
    /// the right place.
    func testListeningThroughTheChannelMatchesTheCapture() {
        let rate = 2e6, center = 10e6, vfo = 10.3e6
        let settings = DemodSettings(mode: .am, vfoFrequency: vfo)
        let wide = AudioDemodulator(settings: settings)
        let narrow = AudioDemodulator(settings: settings)
        let shape = ListenChannelShape(mode: .am, zoomSpan: 50_000, captureRate: rate)
        let tap = ChannelTap(centerFrequency: vfo, bandwidth: shape.bandwidth, minimumRate: shape.minimumRate)
        let zoom = VFOZoomAnalyzer()
        var rows: [VFOZoomRow] = []
        for b in 0 ..< 40 {
            let block = Self.tone(b * 50_000, count: 50_000, rate: rate, center: center, frequency: vfo + 2_000, amplitude: 0.1)
            _ = wide.process(block)
            let chunk = tap.process(block)!
            _ = narrow.process(chunk.block)
            rows += zoom.process(chunk.block, vfo: vfo, span: 50_000)
        }
        XCTAssertLessThan(tap.outputRate, rate / 4, "the channel runs at a lower rate")
        XCTAssertEqual(narrow.levelDB, wide.levelDB, accuracy: 0.5)
        let row = try! XCTUnwrap(rows.last)
        let peak = row.powerDB.indices.max { row.powerDB[$0] < row.powerDB[$1] }!
        XCTAssertEqual(row.frequency(ofBin: peak), vfo + 2_000, accuracy: 2 * row.binWidth)
    }}

/// The span the feed should compute for the controller's settings.
@MainActor
private enum VFOZoomFeedSpan {
    static func auto(_ controller: StationController) -> Double {
        controller.listenZoom.feed.span(for: controller.audio.demod, sampleRate: controller.captureRate)
    }

}
#endif

// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import Observation
import SIGINTCore
import SIGINTDetect
@testable import SIGINTDisplay
import SIGINTMeasure
import SIGINTSources
import SIGINTStation
@testable import SIGINTUI
import XCTest

@MainActor
final class InterferenceControllerTests: XCTestCase {
    private static let rate = 500_000.0
    private static let center = 7.1e6

    /// Noise with lines every 8 kHz, and a voice-like signal 3 kHz wide at
    /// 7.164 MHz that has a comb line inside it.
    private static func samples(count: Int, comb: Double, voice: Double = 0, noise: Double = 0.003, seed: UInt64 = 1) -> [Float] {
        var state = seed
        func uniform() -> Double {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(state >> 11) / Double(1 << 53)
        }
        // Tones at multiples of 8 kHz from the center repeat every 125
        // samples; 7.1 MHz is 4 kHz off a multiple of 8 kHz.
        var pattern = [(Double, Double)](repeating: (0, 0), count: 125)
        for k in -28 ... 28 where k != 0 {
            let phase = 2 * Double.pi * uniform()
            for n in 0 ..< 125 {
                let a = 2 * Double.pi * Double(k * n * 2 % 125) / 125 + phase
                pattern[n].0 += comb * cos(a)
                pattern[n].1 += comb * sin(a)
            }
        }
        var out = [Float](repeating: 0, count: 2 * count)
        var vi = 0.0, vq = 0.0
        for n in 0 ..< count {
            let r = noise * (-log(max(uniform(), 1e-12))).squareRoot(), t = 2 * Double.pi * uniform()
            var i = r * cos(t) + pattern[n % 125].0, q = r * sin(t) + pattern[n % 125].1
            if voice > 0 {
                // Low-passed noise, moved to +64 kHz.
                vi += 0.015 * (uniform() - 0.5 - vi)
                vq += 0.015 * (uniform() - 0.5 - vq)
                let a = 2 * Double.pi * Double(n * 16 % 125) / 125
                i += voice * (vi * cos(a) - vq * sin(a))
                q += voice * (vi * sin(a) + vq * cos(a))
            }
            out[2 * n] = Float(i)
            out[2 * n + 1] = Float(q)
        }
        return out
    }

    private func capture(_ samples: [Float]) -> SourceEngine {
        let engine = SourceEngine(rollingSeconds: 10)
        feed(engine, samples, from: 0)
        return engine
    }

    private func feed(_ engine: SourceEngine, _ samples: [Float], from start: Int, center: Double = 7.1e6) {
        engine.ingest(IQBlock(samples: samples, sampleRate: Self.rate, centerFrequency: center, startIndex: start))
    }

    private func request(_ capture: SourceEngine, own: (String, ReceiverOwnLines)? = nil) -> InterferenceEngine.Request {
        .init(capture: capture, channel: 0, usableWidth: 450_000, receiverPPM: 0.5, own: own.map { (receiver: $0.0, lines: $0.1) })
    }

    private func carrier(_ id: Int, _ frequency: Double, width: Double = 1_000) -> TrackedCarrier {
        TrackedCarrier(id: id, slotID: id, frequency: (frequency - width / 2) ... (frequency + width / 2), firstSeen: 0, lastSeen: 1,
                       peakLevelDB: -60, snrDB: 20, status: .new, isOn: true)
    }

    private func station() throws -> StationController {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("interference-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return StationController(drivers: [SimulatedReceiverDriver()], profileDirectory: url.appendingPathComponent("Profiles"),
                                 recordingsDirectory: url.appendingPathComponent("Recordings"), historyRows: 64,
                                 sessionURL: url.appendingPathComponent("session.json"))
    }

    func testFindsACombInTheBufferAndSortsCarriers() async throws {
        let capture = capture(Self.samples(count: 1_200_000, comb: 0.001, voice: 0.15))
        let carriers = [carrier(1, 7.132e6), carrier(2, 7.164e6, width: 4_000), carrier(3, 7.140e6)]
        let live = await InterferenceEngine().live(request(capture), following: [], carriers: carriers)
        let result = try XCTUnwrap(live)
        XCTAssertEqual(result.found.combs.count, 1)
        let comb = try XCTUnwrap(result.found.combs.first)
        XCTAssertEqual(comb.spacing.value, 8_000, accuracy: 1)
        XCTAssertEqual(comb.alignment, .shifted, "7.1 MHz is not a multiple of 8 kHz")
        XCTAssertEqual(result.members, [1: comb.anchor, 3: comb.anchor], "the voice signal has a line inside it but is not one")
    }

    private func comb(_ spacing: Double, from start: Double, count: Int, chance: Double = -30) -> SpectralComb {
        let lines = (0 ..< count).map { SpectralLine(frequency: start + Double($0) * spacing, levelDB: -90, heightDB: 8) }
        return SpectralComb(spacing: MeasuredValue(spacing, uncertainty: 1, unit: .hertz), anchor: lines[count / 2].frequency, lines: lines,
                            expectedLines: count, log10Chance: chance, alignment: .shifted)
    }

    private func pass(_ combs: [SpectralComb], heights: Int, members: [Int: Double] = [:]) -> InterferenceEngine.LiveResult {
        var found = CombFinder.Result()
        found.combs = combs
        return .init(tuning: .init(center: 103.2e6, sampleRate: 2e6, channel: 0), range: 102.35e6 ... 104.05e6, binWidth: 30.5, found: found,
                     heights: [Float?](repeating: 5, count: heights), members: members)
    }

    /// Passes that see different subsets of one comb must not pile up rows.
    func testSubsetsOfACombStayOneRow() throws {
        let interference = try station().interference
        let start = 102.40231e6
        interference.apply(pass([comb(48_000, from: start, count: 12)], heights: 0), now: 0)
        let id = try XCTUnwrap(interference.combs.first?.id)
        interference.apply(pass([comb(64_000, from: start, count: 12)], heights: 1), now: 5)
        XCTAssertEqual(interference.combs.map(\.id), [id], "3:4, with the lines of both on one 16 kHz grid")
        interference.apply(pass([comb(8_000, from: start, count: 150)], heights: 2), now: 10)
        XCTAssertEqual(interference.combs.map(\.id), [id])
        XCTAssertEqual(interference.combs.first?.comb.spacing.value, 8_000)
        for (k, spacing) in [72_000.0, 120_000, 8_000, 96_000, 40_000].enumerated() {
            let part = comb(spacing, from: start + 8_000 * Double(k), count: 10)
            interference.apply(pass([part], heights: 1, members: [7: part.anchor]), now: 15 + 5 * Double(k))
            XCTAssertEqual(interference.combs.map(\.id), [id], "\(spacing)")
            XCTAssertEqual(interference.combOfCarrier, [7: id])
        }
        XCTAssertEqual(interference.combs.first?.comb.spacing.value ?? 0, 8_000, accuracy: 1)
        // Its lines still read above the floor, but it isn't found any more.
        interference.apply(pass([], heights: 1), now: 200)
        XCTAssertEqual(interference.combs, [])
    }

    /// Which of its shifted sets leads can differ from pass to pass; it is
    /// one row all the same, and its level stays that of one set.
    func testShiftedSetsStayOneRow() throws {
        let interference = try station().interference
        let one = comb(8_000, from: 102.402e6, count: 150), two = comb(8_000, from: 102.4046e6, count: 90, chance: -20)
        interference.apply(pass(SpectralComb.grouped([one, two]), heights: 0), now: 0)
        let id = try XCTUnwrap(interference.combs.first?.id)
        let third = comb(7_999, from: 102.6071e6, count: 30, chance: -15)
        let passes = [SpectralComb.grouped([two, one]), [two], [third], SpectralComb.grouped([third, two, one])]
        for (k, found) in passes.enumerated() {
            interference.apply(pass(found, heights: 1, members: [7: found[0].anchor]), now: 5 + 5 * Double(k))
            XCTAssertEqual(interference.combs.map(\.id), [id], "pass \(k)")
            XCTAssertEqual(interference.combOfCarrier, [7: id], "pass \(k)")
            XCTAssertEqual(interference.combs.first?.comb.anchor, k == 0 || k == 3 ? one.anchor : interference.combs.first?.comb.anchor)
        }
    }

    func testANamedSourceIsRecognizedAgain() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("interference-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let first = InterferenceController(directory: url)
        first.apply(pass([comb(16_000, from: 7.002e6, count: 60)], heights: 0), now: 0)
        let id = try XCTUnwrap(first.combs.first?.id)
        first.name(id, "  ")
        XCTAssertEqual(first.namedSources, [])
        first.name(id, " LED light ")
        XCTAssertEqual(first.namedSources.map(\.name), ["LED light"])
        // Followed as it drifts, it is still the light.
        for k in 1 ... 6 { first.apply(pass([comb(16_000 + 12 * Double(k), from: 7.002e6, count: 60)], heights: 1), now: 5 * Double(k)) }
        first.name(id, "led light")
        XCTAssertEqual(first.namedSources.count, 1, "the same source again")

        // Another day, other frequencies.
        let second = InterferenceController(directory: url)
        XCTAssertEqual(second.namedSources, first.namedSources)
        second.apply(pass([comb(15_990, from: 7.0071e6, count: 60), comb(66_660, from: 7.01e6, count: 20)], heights: 0), now: 0)
        XCTAssertEqual(second.combs.map { InterferenceFormat.looksLike(second.sources(like: $0.comb)) }, ["Looks like “LED light”", nil])
        let light = try XCTUnwrap(second.namedSources.first)
        XCTAssertTrue(second.isHeard(light))

        second.rename(light.id, "Desk lamp")
        XCTAssertEqual(InterferenceController(directory: url).namedSources.map(\.name), ["Desk lamp"])
        second.removeSource(light.id)
        XCTAssertEqual(second.sources(like: second.combs[0].comb), [])
        XCTAssertEqual(InterferenceController(directory: url).namedSources, [])
    }

    /// A source whose rate wanders has its lines elsewhere at every pass.
    func testACombWhoseLinesMoveIsNotGone() throws {
        let interference = try station().interference
        for k in 0 ..< 12 {
            // The lines are no longer where the last pass left them.
            let found = comb(16_004 + 4 * sin(Double(k)), from: 6.4e6 + 700 * sin(1.7 * Double(k)), count: 90)
            var result = pass([found], heights: interference.combs.count)
            result.heights = interference.combs.map { _ in 0 }
            result.newHeights = [found.anchor: 10]
            interference.apply(result, now: 5 * Double(k))
            XCTAssertEqual(interference.combs.count, 1)
            XCTAssertEqual(interference.combs.first?.isPresent, true)
            XCTAssertEqual(interference.combs.first?.heightDB ?? 0, 10, accuracy: 0.01)
            if k == 3 { interference.setReference() }
        }
        XCTAssertEqual(interference.combs.first?.changeDB ?? 9, 0, accuracy: 0.01)
    }

    func testACombBeingReadStaysListed() throws {
        let interference = try station().interference
        interference.apply(pass([comb(37_000, from: 102.5e6, count: 20)], heights: 0), now: 0)
        let id = try XCTUnwrap(interference.combs.first?.id)
        interference.hold(id)
        interference.apply(pass([], heights: 1), now: 300)
        XCTAssertEqual(interference.combs.map(\.id), [id])
        interference.release(id)
        interference.apply(pass([], heights: 1), now: 305)
        XCTAssertEqual(interference.combs, [])
    }

    /// Rows and marks that come and go close an open submenu.
    func testCombsWaitWhileAMenuIsOpen() async throws {
        let station = try station(), interference = station.interference
        interference.apply(pass([comb(37_000, from: 102.5e6, count: 20)], heights: 0), now: 0)
        interference.menuIsOpen = { true }
        await interference.step(now: 5)
        XCTAssertEqual(interference.combs.count, 1, "no source runs, so a pass would have cleared the list")
        interference.menuIsOpen = { false }
        await interference.step(now: 10)
        XCTAssertEqual(interference.combs, [])
    }

    func testEitherHalfOfTheSurveyCanBeRedone() async throws {
        let station = try station(), interference = station.interference
        station.scanReceivers()
        station.open(try XCTUnwrap(station.catalog.flatMap(\.devices).first))
        defer { station.close() }
        func half(_ floor: Float, center: Double = 7.15e6) -> Result<SiteNoiseMeasurement, InterferenceEngine.Failure> {
            let levels = (0 ..< 4_096).map { floor + Float($0 * 7_919 % 13) / 13 }
            let spectrum = AveragedSpectrum(levelsDB: levels, lowestFrequency: center - 1e6, binWidth: 488.28125, averages: 64)
            return .success(SiteNoiseMeasurement(spectrum: spectrum, range: (center - 0.9e6) ... (center + 0.9e6), centerFrequency: center,
                                                 sampleRate: 2e6, conditions: interference.conditions(station) ?? ""))
        }
        interference.finish(.connected, half(-90))
        XCTAssertNil(interference.survey.report)
        interference.finish(.unplugged, half(-100))
        XCTAssertEqual(interference.survey.report?.floorRiseDB ?? 0, 10, accuracy: 0.1)
        interference.finish(.connected, half(-95))
        XCTAssertEqual(interference.survey.report?.floorRiseDB ?? 0, 5, accuracy: 0.1)
        interference.finish(.unplugged, half(-98))
        XCTAssertEqual(interference.survey.report?.floorRiseDB ?? 0, 3, accuracy: 0.1)
        XCTAssertTrue(interference.survey.isDone(.connected) && interference.survey.isDone(.unplugged))

        // Both redone at a new gain, in either order: the first is kept, the
        // old half and the old report don't count any more, and the second
        // completes the survey.
        for (k, order) in [[SiteNoiseSurveyState.Half.unplugged, .connected], [.connected, .unplugged]].enumerated() {
            station.updateSettings(forChannel: 0) { $0.gain = .fixed(dB: 30 + Double(k)) }
            interference.survey.problem = nil
            interference.finish(order[0], half(-90))
            XCTAssertNil(interference.survey.report)
            XCTAssertTrue(interference.survey.isDone(order[0]))
            XCTAssertFalse(interference.survey.isDone(order[1]))
            XCTAssertNotNil(interference.survey.problem)
            interference.survey.problem = nil  // as when a measurement starts
            interference.finish(order[1], half(-90))
            XCTAssertNotNil(interference.survey.report)
            XCTAssertNil(interference.survey.outdated)
            XCTAssertNil(interference.survey.problem)
            XCTAssertEqual(interference.survey.connected?.conditions, interference.survey.unplugged?.conditions)
        }

        interference.finish(.connected, half(-95, center: 8.75e6))
        XCTAssertNil(interference.survey.report)
        XCTAssertEqual(interference.survey.outdated, .unplugged)
        XCTAssertNotNil(interference.survey.problem)

        // A notch changes what is measured too (this one is for the Hi-Z input).
        let before = interference.conditions(station)
        station.updateSettings(forChannel: 0) { $0.driverOptions = ["sdrplay.amNotch": 1] }
        XCTAssertNotEqual(interference.conditions(station), before)
    }

    func testReportNameHasFrequencyAndTime() throws {
        let zone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        XCTAssertEqual(SiteNoiseText.reportName(center: 7.15e6, date: Date(timeIntervalSince1970: 1_798_423_260), timeZone: zone),
                       "Site noise survey 7.150 MHz 2026-12-28 0201.txt")
    }

    func testAnUnsureCombNeedsASecondPass() throws {
        let interference = try station().interference
        let weak = comb(37_000, from: 102.5e6, count: 6, chance: -5)
        interference.apply(pass([weak], heights: 0), now: 0)
        XCTAssertEqual(interference.combs, [])
        interference.apply(pass([], heights: 0), now: 5)
        interference.apply(pass([weak], heights: 0), now: 10)
        XCTAssertEqual(interference.combs, [], "seen twice, but not in a row")
        interference.apply(pass([weak], heights: 0), now: 15)
        XCTAssertEqual(interference.combs.count, 1)
    }

    /// Everything the menu bar reads, group by group. Add what a new menu
    /// item reads here: a value that follows the live signal would rebuild
    /// open menus and close their submenus.
    private func menuReads(_ s: StationController) -> [(String, @MainActor () -> Void)] {
        [
            ("File", { _ = (s.analysisToContinue?.name, s.askToSaveAnalysisOnQuit, s.isRecording, s.receiver == nil, s.isRecordingAudio) }),
            ("View", { _ = (s.canZoomBack, s.isZoomed, s.displayChoices.autoScale, s.displayChoices.showPeakHold) }),
            ("Receiver", { _ = (s.catalog.count, s.sourceName, s.needsManualRestart, s.keepAwakeWhileStreaming, s.rollingBufferSeconds) }),
            ("Band", { for group in BandPlan.groups { for band in BandPlan.presets(in: group) { _ = s.canTune(band) } } }),
            ("Listen", { _ = (s.audio.enabled, s.audio.muted, s.audio.demod.mode, s.isZoomedOnVFO, s.defaultFilterText, s.isFilterAtDefault) }),
            ("Listen Zoom", { _ = (s.listenZoom.snapClicks, s.listenZoom.folded, s.listenZoom.poppedOut) }),
            ("Analysis", { _ = (s.analysisBand.mode, s.selection == nil, s.markers.count, s.markerRange, s.canAnalyzeSelectionAsRadar) }),
            ("Peak Search", { _ = s.displayChoices.snapMarkersToPeaks }),
            ("Measurement Bar", { _ = (s.markerPair, s.displayChoices.showMarkerBar, s.measurementBars.isEmpty) }),
            ("Detection", { _ = s.historySettings }),
            ("Propagation", { _ = s.propagation.settings }),
            ("Scan", { _ = (s.scanStatus.isRunning, s.scanning.unavailableReason, s.displayedSettings == nil) }),
            ("Chirp Finder", { _ = (s.chirps.settings, s.chirps.isSearchingRecording) }),
            ("Interference", { _ = s.interference.settings }),
            ("Radar", { _ = (s.canAnalyzeRecentAsRadar, s.radar.isWorking, s.radar.analysis == nil, s.radar.canSaveClip) }),
            ("Calibration", { _ = (s.shadeStopbands, s.levelPlane) }),
            ("Monitor", { _ = (s.monitorSettings, s.monitorSessions.isEmpty, s.lastSummaryURL) }),
            ("Decode", { _ = (s.decoders.settings, s.decoders.selectionDecoders.count, s.decoders.isDecodingRecording) }),
        ]
    }

    func testLiveSignalDoesNotRebuildMenus() async throws {
        final class Changed: @unchecked Sendable { var groups: Set<String> = [] }
        let station = try station()
        station.scanReceivers()
        station.open(try XCTUnwrap(station.catalog.flatMap(\.devices).first))
        defer { station.close() }
        for _ in 0 ..< 200 where station.spectrum.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertFalse(station.spectrum.isEmpty)
        station.setAudioEnabled(true)
        station.addMarkerAtNextPeak()
        station.addMarkerAtNextPeak()
        try await Task.sleep(for: .seconds(1))
        let changed = Changed()
        for (name, read) in menuReads(station) {
            withObservationTracking { read() } onChange: { changed.groups.insert(name) }
        }
        for i in 0 ..< 90 {
            station.waterfall.scale.floorDB = -120 + Float(i % 7)
            try await Task.sleep(for: .milliseconds(33))
        }
        XCTAssertEqual(changed.groups, [])
    }

    /// Auto range moves the level scale many times a second. The menu bar
    /// must not depend on it, or open menus lose their highlight.
    func testAutoRangeDoesNotTouchWhatMenusRead() throws {
        final class Count: @unchecked Sendable { var value = 0 }
        let station = try station(), menu = Count(), all = Count()
        withObservationTracking { _ = station.displayChoices.autoScale } onChange: { menu.value += 1 }
        withObservationTracking { _ = station.waterfall.autoScale } onChange: { all.value += 1 }
        for i in 1 ... 20 { station.waterfall.scale.floorDB = -120 + Float(i) }
        XCTAssertEqual(menu.value, 0)
        XCTAssertEqual(all.value, 1, "reading waterfall itself does see the scale move")
        station.waterfall.autoScale.toggle()
        XCTAssertEqual(menu.value, 1)
        XCTAssertEqual(station.displayChoices.autoScale, station.waterfall.autoScale)
    }

    func testFollowsACombThatFadesAndClearsOnRetune() async throws {
        let station = try station()
        let interference = station.interference
        let engine = InterferenceEngine()
        let loudResult = await engine.live(request(capture(Self.samples(count: 1_200_000, comb: 0.001))), following: [],
                                           carriers: [carrier(1, 7.132e6)])
        let loud = try XCTUnwrap(loudResult)
        interference.apply(loud, now: 100)
        XCTAssertEqual(interference.combs.count, 1)
        let id = try XCTUnwrap(interference.combs.first?.id)
        XCTAssertEqual(interference.ungrouped([carrier(1, 7.132e6), carrier(9, 7.05e6)]).map(\.id), [9])
        XCTAssertEqual(interference.groupedCombs.map(\.id), [id])
        interference.settings.groupCarriers = false
        XCTAssertEqual(interference.ungrouped([carrier(1, 7.132e6)]).count, 1)
        interference.settings.groupCarriers = true
        interference.setReference()

        // The source is switched off: the comb stays listed, with its change.
        let quietResult = await engine.live(request(capture(Self.samples(count: 1_200_000, comb: 0, seed: 2))),
                                            following: interference.combs.map(\.comb), carriers: [])
        let quiet = try XCTUnwrap(quietResult)
        XCTAssertEqual(quiet.found.combs, [])
        interference.apply(quiet, now: 295)
        XCTAssertEqual(interference.combs.first?.isPresent, true, "one pass alone can miss it")
        interference.apply(quiet, now: 300)
        let gone = try XCTUnwrap(interference.combs.first)
        XCTAssertEqual(gone.id, id)
        XCTAssertFalse(gone.isPresent)
        XCTAssertLessThan(try XCTUnwrap(gone.changeDB), -10)
        // Without a reference it is dropped after a minute.
        interference.clearReference()
        interference.apply(quiet, now: 301)
        XCTAssertEqual(interference.combs, [])

        interference.apply(loud, now: 400)
        var moved = quiet
        moved.tuning.center = 14e6
        interference.apply(moved, now: 405)
        XCTAssertEqual(interference.combs, [])
    }

    func testSurveyMeasuresNewSamplesOnlyAndStopsOnARetune() async throws {
        let engine = InterferenceEngine()
        let source = capture(Self.samples(count: 100_000, comb: 0.01))
        let quiet = Self.samples(count: 600_000, comb: 0, seed: 3)
        let request = request(source)
        async let measuring = engine.survey(request, seconds: 1, conditions: "a") { _ in }
        try await Task.sleep(for: .milliseconds(100))
        feed(source, quiet, from: 100_000)
        let measurement = try await measuring.get()
        XCTAssertEqual(measurement.combs, [], "the comb was only in the samples from before")
        XCTAssertGreaterThanOrEqual(measurement.spectrum.averages, 16)

        async let interrupted = engine.survey(request, seconds: 1, conditions: "a") { _ in }
        try await Task.sleep(for: .milliseconds(100))
        feed(source, Array(quiet.prefix(200_000)), from: 700_000, center: 7.2e6)
        let result = await interrupted
        XCTAssertEqual(result, .failure(.retuned))
    }

    func testReceiverOwnLinesAreMarkedNotCombed() async throws {
        let capture = capture(Self.samples(count: 1_200_000, comb: 0.001))
        var own = ReceiverOwnLines()
        let lines = (-28 ... 28).map { SpectralLine(frequency: 7.1e6 + Double($0) * 8_000, levelDB: -60, heightDB: 20) }
        own.learn(lines, receiver: "duo", tunedTo: Self.center, sampleRate: Self.rate)
        let live = await InterferenceEngine().live(request(capture, own: ("duo", own)), following: [], carriers: [carrier(1, 7.132e6)])
        let result = try XCTUnwrap(live)
        XCTAssertEqual(result.found.combs, [])
        XCTAssertEqual(result.ownCarriers, [1])
        XCTAssertEqual(result.members, [:])
    }

    func testSurveyNeedsAReceiverAndFixedGain() async throws {
        let station = try station()
        XCTAssertEqual(station.interference.surveyObstacle, .noReceiver)
        station.interference.measureConnected()
        XCTAssertNil(station.interference.survey.measuring)
    }

    func testSettingsAreKept() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("interference-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let first = InterferenceController(directory: url)
        XCTAssertTrue(first.settings.findCombs)
        first.settings.showMarks = false
        XCTAssertFalse(InterferenceController(directory: url).settings.showMarks)
    }

    func testSpacingShowsOnlyMeasuredDigits() async {
        func comb(_ spacing: Double, _ error: Double) -> SpectralComb {
            SpectralComb(spacing: MeasuredValue(spacing, uncertainty: error, unit: .hertz), anchor: 0, lines: [], expectedLines: 0,
                         log10Chance: -9, alignment: .unknown)
        }
        XCTAssertEqual(InterferenceFormat.title(comb(8_000.02, 0.05)), "8.000 kHz comb")
        XCTAssertEqual(InterferenceFormat.title(comb(259_213, 12)), "259.2 kHz comb")
        XCTAssertEqual(InterferenceFormat.title(comb(259_213, 300)), "259 kHz comb")
    }
}
#endif

// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import SIGINTCore
import SIGINTDetect
import SIGINTMeasure
import SIGINTProfiles
import SIGINTRadar
@testable import SIGINTSources
import SIGINTSynthesis
@testable import SIGINTUI
import XCTest

/// The Radar Analysis window's controller, driven with the simulated
/// receiver (its pulsed signal at 10.45 MHz: 1 ms pulses every 20 ms).
@MainActor
final class RadarWorkspaceTests: XCTestCase {
    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    /// The simulated receiver at a quarter of real time. GitHub's Macs lose
    /// samples of a debug build at full speed, and pulses with them.
    private struct UnhurriedDriver: ReceiverDriver {
        let inner = SimulatedReceiverDriver()
        var name: String { inner.name }
        var unavailableReason: String? { nil }
        func devices() throws -> [ReceiverDeviceInfo] { try inner.devices() }
        func open(_ device: ReceiverDeviceInfo, settings: [ReceiverSettings], profile: ReceiverProfile?) throws -> any ReceiverSource {
            try SimulatedReceiver(profile: profile ?? inner.profile, deviceName: device.name, settings: settings, emitters: inner.emitters,
                                  pacing: .accelerated(0.25))
        }
    }

    private func makeController(driver: any ReceiverDriver = SimulatedReceiverDriver()) -> StationController {
        StationController(drivers: [driver],
                          profileDirectory: directory.appendingPathComponent("Profiles"),
                          recordingsDirectory: directory.appendingPathComponent("Recordings"),
                          historyRows: 64,
                          sessionURL: directory.appendingPathComponent("session.json"))
    }

    func testWithoutSignalItSaysWhy() async {
        let controller = makeController()
        XCTAssertFalse(controller.canAnalyzeSelectionAsRadar)
        XCTAssertFalse(controller.canAnalyzeRecentAsRadar)
        await controller.analyzeSelectionAsRadar()
        XCTAssertEqual(controller.radar.problem, "Draw a box on the waterfall first.")
        await controller.analyzeRecentAsRadar()
        XCTAssertTrue(controller.radar.problem?.contains("No raw signal") ?? false)
        XCTAssertNil(controller.radar.analysis)
        XCTAssertNil(controller.exportRadarAnalysis())
    }

    func testAnalyzesTheNewestSignalInTheBandAndSavesThePulseTable() async throws {
        let controller = makeController(driver: UnhurriedDriver())
        controller.scanReceivers()
        let device = try XCTUnwrap(controller.catalog.first?.devices.first)
        controller.open(device)
        defer { controller.close() }
        // Wait for a second of raw signal with (almost) nothing dropped.
        // The buffer's range spans gaps, so its length alone isn't enough:
        // a slow runner can drop a third of the first second, which leaves
        // too few pulses to find (seen on Linux CI).
        let second = 2_000_000
        var missing = second
        let deadline = Date().addingTimeInterval(60)
        controller.analysisBand.mode = .manual(lower: 10.40e6, upper: 10.50e6)
        controller.radar.recentSeconds = 1
        while true {
            if let range = controller.bufferedSamples, range.count >= second,
               let slice = controller.capture.slice(channel: controller.displayedChannel,
                                                    range: (range.upperBound - second) ..< range.upperBound) {
                missing = slice.missingSamples
                if missing <= second / 100 {
                    await controller.analyzeRecentAsRadar()
                    // The analysis takes the newest second when it starts, and
                    // a slow runner can drop samples in that one too.
                    let note = controller.radar.analysis?.notes.first { $0.contains("samples the receiver dropped") }
                    missing = note.flatMap { Int($0.prefix { $0.isNumber }) } ?? 0
                    if missing <= second / 100 { break }
                }
            }
            guard Date() < deadline else {
                return XCTFail("no second of raw signal arrived without drops (\(missing) samples missing in the newest second)")
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        controller.close()
        let analysis = try XCTUnwrap(controller.radar.analysis, controller.radar.problem ?? "")
        XCTAssertTrue(controller.radar.sourceDescription.hasPrefix("Last 1.0 s"), controller.radar.sourceDescription)
        let pulsed = try XCTUnwrap(analysis.emitters.first { $0.kind == .pulsed }, analysis.notes.joined(separator: "; "))
        XCTAssertEqual(pulsed.frequency ?? 0, 10.45e6, accuracy: 5e3)
        let pri = try XCTUnwrap(pulsed.report.pulses?.pri.meanPRI.value)
        XCTAssertEqual(pri.value, 0.02, accuracy: 0.0005)
        XCTAssertEqual(controller.radar.selectedEmitter?.id, analysis.emitters.first?.id)

        let csv = try XCTUnwrap(controller.exportRadarAnalysis())
        let text = try String(contentsOf: csv, encoding: .utf8)
        XCTAssertTrue(text.hasPrefix("pulse_id,emitter_id,toa_s,pw_s"))
        XCTAssertGreaterThan(text.split(separator: "\n").count, 10)
        let base = csv.deletingPathExtension()
        let table = try JSONDecoder().decode(PulseTableDescription.self,
                                             from: Data(contentsOf: base.appendingPathExtension("json")))
        XCTAssertEqual(table.table, csv.lastPathComponent)
        XCTAssertNil(table.recording, "a live signal has no recording")
        let start = try XCTUnwrap(table.start)
        XCTAssertEqual(start.source, .hostClock)
        XCTAssertEqual(Double(start.wholeSeconds), Date().timeIntervalSince1970, accuracy: 120)
        let observations = try JSONDecoder().decode([SignalObservation].self,
                                                    from: Data(contentsOf: base.appendingPathExtension("observations.json")))
        XCTAssertEqual(observations.count, analysis.emitters.count)
        let observed = try XCTUnwrap(observations.first { $0.emitterID == pulsed.id })
        XCTAssertEqual(observed.characteristics[.pri]?.number ?? 0, 0.02, accuracy: 0.0005)
        XCTAssertEqual(table.levelPlane, nil, "the simulated receiver has no level calibration")
        XCTAssertEqual(controller.radar.lastExport, csv)

        controller.radar.clear()
        XCTAssertNil(controller.radar.analysis)
    }

    /// A box from before a recording looped has no raw signal left. The
    /// window must say that, not ask for a box that is there.
    func testABoxFromBeforeTheRecordingWasMovedBackSaysWhy() async throws {
        var metadata = SigMFMetadata()
        metadata.version = SigMFMetadata.specVersion
        metadata.datatypeString = "cf32_le"
        metadata.sampleRate = 48_000
        metadata.captures = [["core:sample_start": .int(0), "core:frequency": .double(10e6)]]
        let base = directory.appendingPathComponent("loop")
        try metadata.encoded().write(to: base.appendingPathExtension("sigmf-meta"))
        let samples = [Float](repeating: 0.1, count: 2 * 9_600)
        try samples.withUnsafeBytes { try Data($0).write(to: base.appendingPathExtension("sigmf-data")) }
        let controller = makeController()
        defer { controller.close() }
        controller.openRecording(url: base.appendingPathExtension("sigmf-meta"))
        XCTAssertNil(controller.errorMessage)
        controller.fileSource?.loops = true

        let deadline = Date().addingTimeInterval(20)
        while controller.displayHistory.count < 1 {
            guard Date() < deadline else { return XCTFail("no lines arrived") }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(controller.hasRawSignal)
        XCTAssertTrue(controller.canAnalyzeRecentAsRadar, "without a selection")
        let line = try XCTUnwrap(controller.displayHistory.newestNumber)
        controller.selectRegion(fromLine: line, toLine: line, frequencies: 9.99e6, 10.01e6)
        let session = try XCTUnwrap(controller.displayHistory.line(number: line)).session
        let source = try XCTUnwrap(controller.fileSource)
        while controller.streamSession == session {
            guard Date() < deadline else { return XCTFail("the recording did not start over") }
            // Back to the start, whenever it has got past it.
            if source.status.position > 8_000 { source.seek(toSample: 0) }
            try await Task.sleep(for: .milliseconds(5))
        }
        guard controller.displayHistory.line(number: line) != nil else { return XCTFail("the line has left the history") }
        XCTAssertTrue(controller.canAnalyzeSelectionAsRadar, "the box is still there")
        // The box has its own copy of the signal, so the loop does no harm.
        await controller.holdTask?.value
        await controller.analyzeSelectionAsRadar()
        XCTAssertNotNil(controller.radar.analysis, controller.radar.problem ?? "")
        // Without the copy (no memory for it), it says why it can't.
        controller.releaseHeldSignals()
        await controller.analyzeSelectionAsRadar()
        let problem = try XCTUnwrap(controller.radar.problem)
        XCTAssertTrue(problem.contains("started over"), problem)
        XCTAssertTrue(problem.contains("newer signal"), problem)
        // So do the tool bar, the menus and the quit window, for a box drawn
        // on that part now.
        controller.selectRegion(fromLine: line, toLine: line, frequencies: 9.98e6, 10.02e6)
        await controller.holdTask?.value
        let empty = try XCTUnwrap(controller.activeSelection)
        let drawing = controller.drawingSummary(of: empty.region)
        XCTAssertTrue(drawing.hasSuffix("no raw signal"), drawing)
        let summary = controller.signalSummary(of: empty)
        XCTAssertTrue(summary.contains("no raw signal") && summary.contains("moved back"), summary)
        XCTAssertTrue(controller.menuTitle(of: empty).contains("no raw signal"))
        XCTAssertEqual(controller.savingDetail(empty), "no raw signal to save")
        XCTAssertFalse(controller.selectionsWorthSaving.contains { $0.id == empty.id })
        controller.close()
        XCTAssertFalse(controller.hasRawSignal)
        XCTAssertFalse(controller.canAnalyzeRecentAsRadar)
    }

    /// One of the radar scene's four radars boxed: the only one listed is
    /// number 1, and the inspector gives it the same type name.
    func testABoxedRadarIsNumberOneAndNamedTheSameInTheInspector() throws {
        let rate = 2e6, center = 100e6
        let samples = Array(try SynthRenderer.render(ScenePresets.radar()).samples.prefix(2 * Int(rate)))
        let accuracy = ProfileAccuracy(receiver: .conservativeDefault(sampleRate: rate),
                                       settings: ReceiverSettings(sampleRate: rate, centerFrequencyHz: center))
        let box = 99.65e6 ... 99.95e6
        let analysis = try RadarAnalyzer().analyze(samples: samples, sampleRate: rate, centerFrequency: center,
                                                   band: AnalysisBand(mode: .manual(lower: box.lowerBound, upper: box.upperBound)),
                                                   usableBandwidth: 1.5e6, accuracy: accuracy).get()
        XCTAssertEqual(analysis.emitters.map(\.id), [1])
        let ids = (analysis.emitters.map(\.report) + analysis.otherReports).map(\.id)
        XCTAssertEqual(Set(ids).count, ids.count)
        let radar = try XCTUnwrap(analysis.emitters.first)
        XCTAssertEqual(radar.kind.name, "pulsed radar")
        let rows = RegionMeasurement.rows(radar.report, duration: 1)
        XCTAssertEqual(rows.first { $0.name == "Shape" }?.value, "pulsed radar")
        XCTAssertEqual(rows.first?.signal, "Signal 1 (pulsed radar)")
        let power = try XCTUnwrap(rows.first { $0.name == "Power" })
        XCTAssertTrue(power.value.hasSuffix(" dBFS"), power.value)
        XCTAssertTrue(power.uncertainty.hasSuffix(" dB"), power.uncertainty)
    }

    func testResultsOfAnEarlierRequestAreLabeled() async throws {
        let radar = makeController().radar
        XCTAssertEqual(radar.title, "No radar analysis yet")
        radar.analysis = RadarAnalysis(emitters: [], pulses: [], otherReports: [], band: 0 ... 1, time: 0 ... 1, sampleRate: 1,
                                       clippingChecked: false, notes: [])
        radar.sourceDescription = "Selection: A"
        XCTAssertEqual(radar.title, "Selection: A")
        radar.requestDescription = "Selection: B"
        let running = Task { await radar.run { Self.endless() } }
        while !radar.isWorking { await Task.yield() }
        XCTAssertEqual(radar.title, "Earlier result: Selection: A")
        radar.stop()
        _ = await running.value
        XCTAssertEqual(radar.title, "Earlier result: Selection: A")
        radar.clear()
        XCTAssertEqual(radar.title, "No radar analysis yet")
    }

    /// Work that only ends when it is stopped, and what it returns then.
    private nonisolated static func endless() -> Result<RadarAnalysis, AnalysisBand.Problem> {
        let deadline = Date().addingTimeInterval(30)
        while !Task.isCancelled, Date() < deadline { usleep(1000) }
        return Task.isCancelled ? .failure(.emptyBand) : .failure(.emptyTimeWindow)
    }

    func testStopEndsARunningAnalysis() async throws {
        let radar = makeController().radar
        let running = Task { await radar.run { Self.endless() } }
        while !radar.isWorking { await Task.yield() }
        XCTAssertNotNil(radar.workStarted)
        radar.stop()
        XCTAssertFalse(radar.isWorking, "the window is free at once")
        XCTAssertNil(radar.workStarted)
        XCTAssertEqual(radar.problem, "Stopped before it finished.")
        let result = await running.value
        XCTAssertNil(result, "a stopped analysis publishes nothing")
    }

    func testAStoppedAnalysisDoesNotDisturbTheNextOne() async throws {
        let radar = makeController().radar
        let first = Task { await radar.run { Self.endless() } }
        while !radar.isWorking { await Task.yield() }
        radar.stop()
        let second = Task { await radar.run { Self.endless() } }
        while !radar.isWorking { await Task.yield() }
        let stopped = await first.value
        XCTAssertNil(stopped)
        XCTAssertTrue(radar.isWorking, "the first one ending late leaves the second running")
        XCTAssertNil(radar.problem)
        radar.stop()
        let alsoStopped = await second.value
        XCTAssertNil(alsoStopped)
        let finished = await radar.run { .failure(.emptyBand) }
        XCTAssertNotNil(finished)
        XCTAssertFalse(radar.isWorking)
    }

    func testClosingTheLastWindowStopsTheAnalysis() async throws {
        let radar = makeController().radar
        radar.windowOpened()
        radar.windowOpened()
        let running = Task { await radar.run { Self.endless() } }
        while !radar.isWorking { await Task.yield() }
        radar.windowClosed()
        XCTAssertTrue(radar.isWorking, "another radar window is still open")
        radar.windowClosed()
        XCTAssertFalse(radar.isWorking)
        let result = await running.value
        XCTAssertNil(result)
    }

    /// Label an analysis, save it as a clip, open the clip and score the
    /// same analysis against the labels read back from it.
    func testLabelsSaveAsAClipAndScoreAgainstIt() async throws {
        var scene = ScenePresets.radar()
        scene.emitters = scene.emitters.filter { $0.id == "dwell" }
        scene.duration = 0.05
        let rendered = try SynthRenderer.render(scene)
        let accuracy = ProfileAccuracy(receiver: .synthetic(sampleRate: scene.sampleRate),
                                       settings: ReceiverSettings(sampleRate: scene.sampleRate, centerFrequencyHz: scene.centerFrequencyHz))
        let analysis = try RadarAnalyzer().analyze(samples: rendered.samples, sampleRate: scene.sampleRate,
                                                   centerFrequency: scene.centerFrequencyHz, accuracy: accuracy).get()
        let emitter = try XCTUnwrap(analysis.emitters.first { $0.kind == .pulsed })
        XCTAssertEqual(emitter.intrapulse?.verdict.name, "Barker-13")

        let controller = makeController()
        defer { controller.close() }
        let radar = controller.radar
        radar.analysis = analysis
        radar.analyzedSlice = RollingIQBuffer.Slice(samples: rendered.samples, sampleRate: scene.sampleRate,
                                                    centerFrequency: scene.centerFrequencyHz, startIndex: 0, channel: 0,
                                                    missingSamples: 0, tooOldSamples: 0, retuned: false)
        radar.analyzedStartIndex = 0
        XCTAssertFalse(radar.canSaveClip, "nothing to save before labeling starts")
        radar.startLabeling()
        var labels = try XCTUnwrap(radar.labels)
        let first = try XCTUnwrap(labels.pulses(of: emitter.id).first)
        labels.setState(.rejected, pulses: [first.id])
        labels.confirmAll(emitter: emitter.id)
        labels.emitters[0].name = "Barker test radar"
        radar.labels = labels

        let url = try XCTUnwrap(controller.saveLabeledClip(), controller.errorMessage ?? "")
        let recording = try SigMFRecording(url: url)
        XCTAssertEqual(recording.sampleCount, rendered.samples.count / 2)
        let read = try XCTUnwrap(RadarLabelSet(metadata: recording.metadata))
        XCTAssertEqual(read.emitters.first?.name, "Barker test radar")
        XCTAssertEqual(read.emitters.first?.intrapulse, "Barker-13")
        XCTAssertEqual(read.pulses.count, labels.pulses.count)
        XCTAssertEqual(read.pulses.filter { $0.state == .rejected }.count, 1)

        controller.openRecording(url: url)
        XCTAssertTrue(controller.canScoreAgainstRecordingLabels)
        let score = try XCTUnwrap(controller.scoreAgainstRecordingLabels())
        let row = try XCTUnwrap(score.emitters.first)
        XCTAssertEqual(row.found, row.labeled, "the analysis the labels came from finds every labeled pulse")
        XCTAssertEqual(score.knownFalsePulses, 1, "the rejected pulse is still detected")
        XCTAssertEqual(row.intrapulseAgrees, true)

        // An export names the recording and counts from its own samples and
        // start time, also after it looped.
        var looped = try XCTUnwrap(radar.analyzedSlice)
        looped.startIndex = recording.sampleCount + 1000
        let context = controller.radarExportContext(for: analysis, slice: looped)
        XCTAssertEqual(context.recording?.file, url.lastPathComponent)
        XCTAssertEqual(context.recording?.start, 1000)
        let recorded = try XCTUnwrap(recording.metadata.startDate).timeIntervalSince1970
        let start = try XCTUnwrap(context.start)
        XCTAssertEqual(start.source, .recording)
        XCTAssertEqual(Double(start.wholeSeconds) - recorded + start.fraction, 1000 / scene.sampleRate, accuracy: 1e-6)

        // The file name has the signal's frequency, though no receiver is open.
        radar.captureCenter = scene.centerFrequencyHz
        let csv = try XCTUnwrap(controller.exportRadarAnalysis())
        XCTAssertTrue(csv.lastPathComponent.hasSuffix(String(format: "_%.0fkHz.csv", scene.centerFrequencyHz / 1e3)), csv.lastPathComponent)
    }
}
#endif

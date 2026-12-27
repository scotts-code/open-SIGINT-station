// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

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

    private func makeController() -> StationController {
        StationController(drivers: [SimulatedReceiverDriver()],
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
        let controller = makeController()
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
        while true {
            if let range = controller.bufferedSamples, range.count >= second,
               let slice = controller.capture.slice(channel: controller.displayedChannel,
                                                    range: (range.upperBound - second) ..< range.upperBound) {
                missing = slice.missingSamples
                if missing <= second / 100 { break }
            }
            guard Date() < deadline else {
                return XCTFail("no second of raw signal arrived without drops (\(missing) samples missing in the newest second)")
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        controller.analysisBand.mode = .manual(lower: 10.40e6, upper: 10.50e6)
        controller.radar.recentSeconds = 1
        await controller.analyzeRecentAsRadar()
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

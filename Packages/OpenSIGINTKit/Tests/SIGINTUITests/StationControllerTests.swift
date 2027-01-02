// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import SIGINTAudio
import SIGINTCore
import SIGINTDisplay
import SIGINTMeasure
@testable import SIGINTOperations
import SIGINTProfiles
import SIGINTSources
@testable import SIGINTUI
import XCTest

/// Drives the station screen's controller with the simulated receiver, as
/// the app would, without any UI.
@MainActor
final class StationControllerTests: XCTestCase {
    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func makeController(drivers: [any ReceiverDriver] = [SimulatedReceiverDriver()]) -> StationController {
        StationController(drivers: drivers,
                          profileDirectory: directory.appendingPathComponent("Profiles"),
                          recordingsDirectory: directory.appendingPathComponent("Recordings"),
                          historyRows: 64,
                          sessionURL: directory.appendingPathComponent("session.json"))
    }

    /// Waits up to `timeout` seconds for `condition`.
    /// `what` tells, when it takes longer, what it waited for.
    private func wait(_ timeout: Double = 5, for what: @autoclosure () -> String = "", until condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else { return XCTFail("timed out after \(timeout) s \(what())") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private func openSimulated(_ controller: StationController) throws {
        controller.scanReceivers()
        let device = try XCTUnwrap(controller.catalog.first?.devices.first)
        controller.open(device)
        XCTAssertNil(controller.errorMessage)
    }

    func testLiveWaterfallFromTheSimulatedReceiver() async throws {
        let controller = makeController()
        try openSimulated(controller)
        XCTAssertEqual(controller.channelSettings.first?.inputName, "Tuner 1 Hi-Z")
        XCTAssertEqual(controller.channelSettings.first?.gain, .fixed(dB: 40))

        try await wait { controller.history.count >= 5 }
        XCTAssertEqual(controller.captureCenter, 10e6)
        XCTAssertEqual(controller.captureRate, 2e6)
        XCTAssertEqual(controller.spectrum.count, 4_096)
        XCTAssertEqual(controller.viewport.visible, 9e6 ... 11e6)

        // Retuning moves the display and starts a fresh waterfall.
        controller.tune(to: 9.7e6)
        try await wait { controller.captureCenter == 9.7e6 && controller.history.count >= 2 }
        XCTAssertEqual(controller.viewport.visible, 8.7e6 ... 10.7e6)
        controller.close()
        XCTAssertNil(controller.receiver)
    }

    /// Where a stopped recording is on its way into its file.
    private func savingState(_ controller: StationController, atStop backlog: Double) -> String {
        "for the recording to be saved: "
            + (controller.recordingStart == nil ? "the buffer is written" : "still writing the buffer")
            + String(format: ", %.3f s waited for the disk at the stop", backlog)
            + ", files: " + ((try? FileManager.default.contentsOfDirectory(atPath: directory.appendingPathComponent("Recordings").path)) ?? [])
                .sorted().joined(separator: ", ")
            + ", error: " + (controller.errorMessage ?? "none")
    }

    func testRecordingWritesProfilesAndAntenna() async throws {
        let controller = makeController()
        let wire = AntennaProfile(id: "wire", name: "Random wire", type: .randomWire,
                                  usableRange: FrequencyRange(lowerHz: 100e3, upperHz: 30e6))
        controller.saveAntenna(wire)
        try openSimulated(controller)
        controller.switchAntenna(to: "wire")
        XCTAssertEqual(controller.activeAntenna?.id, "wire")

        try await wait { controller.history.count >= 3 }
        controller.recordFromBuffer(seconds: 0.05)
        XCTAssertTrue(controller.isRecording)
        // Live samples after the 100,000 from the buffer, however slow the Mac is.
        try await wait { controller.capture.status().recordedSeconds > 0.05 }
        let backlog = controller.capture.recordingBacklog()
        controller.stopRecording()
        // On a slow disk the end of the file is written after the call,
        // and a busy Mac takes its time over that.
        try await wait(60, for: savingState(controller, atStop: backlog)) { controller.savedRecording != nil }
        let url = try XCTUnwrap(controller.savedRecording)
        let recording = try SigMFRecording(url: url.appendingPathExtension("sigmf-meta"))
        XCTAssertGreaterThan(recording.sampleCount, 100_000)
        let stored = ProfileMetadata.read(from: recording.metadata)
        XCTAssertEqual(stored.antenna?.id, "wire")
        XCTAssertEqual(stored.settings?.inputName, "Tuner 1 Hi-Z")
        controller.close()
    }

    /// Stop before the buffer is being written, while it is, and after: each
    /// time the file is noted once it is whole, and nothing records on.
    func testEveryStopLeavesASavedRecording() async throws {
        let controller = makeController()
        try openSimulated(controller)
        defer { controller.close() }
        var rounds = [0, 2, 10, 40, 150, 400], again = 0
        while let milliseconds = rounds.first {
            try await wait(60) { (controller.capture.sampleRange(channel: 0)?.count ?? 0) > 2_000_000 }
            let stream = controller.streamSession
            controller.recordFromBuffer(seconds: 1)
            XCTAssertTrue(controller.isRecording, controller.errorMessage ?? "")
            if milliseconds > 0 { try await Task.sleep(for: .milliseconds(milliseconds)) }
            let backlog = controller.capture.recordingBacklog()
            controller.stopRecording()
            try await wait(60, for: savingState(controller, atStop: backlog)) { controller.savedRecording != nil }
            let url = try XCTUnwrap(controller.savedRecording)
            let recording = try SigMFRecording(url: url.appendingPathExtension("sigmf-meta"))
            // File names go by the second.
            try await Task.sleep(for: .milliseconds(1_100))
            // On a computer that stood still for 3 s the receiver was started
            // again, which empties the buffer: that stop is tried again.
            if controller.streamSession != stream, again < 5 {
                again += 1
                continue
            }
            rounds.removeFirst()
            XCTAssertGreaterThanOrEqual(recording.sampleCount, 2_000_000, "stopped after \(milliseconds) ms")
            XCTAssertNil(controller.errorMessage)
            XCTAssertEqual(controller.capture.status().recordedSeconds, 0)
        }
    }

    func testAnalysisBandNotes() async throws {
        let controller = makeController()
        let whip = AntennaProfile(id: "whip", name: "VHF whip", type: .whip,
                                  usableRange: FrequencyRange(lowerHz: 50e6, upperHz: 500e6))
        controller.saveAntenna(whip)
        try openSimulated(controller)
        controller.switchAntenna(to: "whip")
        try await wait { controller.captureRate > 0 }

        controller.analysisBand = AnalysisBand(mode: .manual(lower: 9.9e6, upper: 10.1e6))
        XCTAssertTrue(controller.analysisBandNotes.contains { $0.contains("VHF whip") || $0.lowercased().contains("antenna") },
                      "\(controller.analysisBandNotes)")
        controller.analysisBand = AnalysisBand(mode: .manual(lower: 20e6, upper: 21e6))
        XCTAssertTrue(controller.analysisBandNotes.contains { $0.contains("outside") })
        controller.close()
    }

    func testDualTunerShowsEitherChannel() async throws {
        let controller = makeController()
        try openSimulated(controller)
        controller.setDualTuner(true)
        XCTAssertNil(controller.errorMessage)
        XCTAssertEqual(controller.channelSettings.count, 2)
        XCTAssertEqual(controller.channelSettings[1].inputName, "Tuner 2 50 ohm")
        controller.channelSettings[1].centerFrequencyHz = 145e6
        controller.applyReceiverSettings()
        controller.displayedChannel = 1
        try await wait { controller.captureCenter == 145e6 }
        XCTAssertEqual(controller.captureRate, 2e6)
        controller.setDualTuner(false)
        XCTAssertEqual(controller.channelSettings.count, 1)
        XCTAssertEqual(controller.displayedChannel, 0)
        controller.close()
    }

    func testTunerTwoStartsWhereItWasLastTime() async throws {
        let controller = makeController()
        try openSimulated(controller)
        defer { controller.close() }
        // First time: Tuner 2 starts on Tuner 1's frequency.
        controller.setDualTuner(true)
        let first = try XCTUnwrap(controller.channelSettings.first?.centerFrequencyHz)
        XCTAssertEqual(controller.channelSettings[1].centerFrequencyHz, first)
        controller.updateSettings(forChannel: 1) {
            $0.centerFrequencyHz = 145e6
            $0.gain = .fixed(dB: 33)
        }
        let firstGain = controller.channelSettings[0].gain
        controller.setDualTuner(false)
        controller.setDualTuner(true)
        XCTAssertEqual(controller.channelSettings[1].centerFrequencyHz, 145e6)
        XCTAssertEqual(controller.channelSettings[1].gain, .fixed(dB: 33), "Tuner 2 keeps its own gain")
        XCTAssertEqual(controller.channelSettings[0].gain, firstGain)
        XCTAssertEqual(controller.channelSettings[1].inputName, "Tuner 2 50 ohm")
        XCTAssertEqual(controller.channelSettings[0].centerFrequencyHz, first)
        XCTAssertNil(controller.errorMessage)
    }

    func testTurningDualOffKeepsTheShownTuner() async throws {
        let controller = makeController()
        try openSimulated(controller)
        defer { controller.close() }
        controller.setDualTuner(true)
        let first = controller.channelSettings[0]
        controller.updateSettings(forChannel: 1) {
            $0.centerFrequencyHz = 145e6
            $0.gain = .fixed(dB: 33)
        }
        controller.displayedChannel = 1
        controller.setDualTuner(false)
        XCTAssertEqual(controller.channelSettings.count, 1)
        XCTAssertEqual(controller.channelSettings[0].centerFrequencyHz, 145e6)
        XCTAssertEqual(controller.channelSettings[0].gain, .fixed(dB: 33))
        XCTAssertEqual(controller.channelSettings[0].inputName, "Tuner 2 50 ohm")
        // On again: tuner 2 stays as it is, tuner 1 comes back.
        controller.setDualTuner(true)
        XCTAssertEqual(controller.channelSettings[1].centerFrequencyHz, 145e6)
        XCTAssertEqual(controller.channelSettings[1].inputName, "Tuner 2 50 ohm")
        XCTAssertEqual(controller.channelSettings[0].centerFrequencyHz, first.centerFrequencyHz)
        XCTAssertEqual(controller.channelSettings[0].gain, first.gain)
        XCTAssertEqual(controller.displayedChannel, 1)
        XCTAssertNil(controller.errorMessage)
    }

    func testTurningDualOffGoesBackToTheSingleTunerRate() async throws {
        let controller = makeController()
        try openSimulated(controller)
        defer { controller.close() }
        // With either tuner shown when dual goes off.
        for (rate, shown) in [(6e6, 0), (8e6, 1)] {
            controller.updateSettings(forChannel: 0, restart: true) { $0.sampleRate = rate }
            controller.setDualTuner(true)
            XCTAssertEqual(controller.channelSettings.map(\.sampleRate), [2e6, 2e6])
            controller.displayedChannel = shown
            controller.setDualTuner(false)
            XCTAssertEqual(controller.channelSettings.map(\.sampleRate), [rate])
            XCTAssertEqual(controller.receiver?.channelSettings.first?.sampleRate, rate)
            XCTAssertNil(controller.errorMessage)
        }
    }

    func testTheSingleTunerRateSurvivesQuittingWithBothTunersOn() async throws {
        let before = makeController()
        try openSimulated(before)
        before.updateSettings(forChannel: 0, restart: true) { $0.sampleRate = 6e6 }
        before.setDualTuner(true)
        before.saveSession()
        before.close()

        let after = makeController()
        try openSimulated(after)
        defer { after.close() }
        XCTAssertEqual(after.channelSettings.map(\.sampleRate), [2e6, 2e6])
        after.setDualTuner(false)
        XCTAssertEqual(after.channelSettings.map(\.sampleRate), [6e6])
        XCTAssertNil(after.errorMessage)
    }

    func testTheOtherTunerSurvivesQuittingWithDualOff() async throws {
        // Quit with either tuner running alone: the other one comes back.
        for shown in [0, 1] {
            let before = makeController()
            try openSimulated(before)
            if before.channelSettings.count == 1 { before.setDualTuner(true) }
            before.updateSettings(forChannel: 0) {
                $0.centerFrequencyHz = 7.1e6
                $0.gain = .fixed(dB: 35)
            }
            before.updateSettings(forChannel: 1) {
                $0.centerFrequencyHz = 145e6
                $0.gain = .fixed(dB: 33)
            }
            before.displayedChannel = shown
            before.setDualTuner(false)
            before.saveSession()
            before.close()

            let after = makeController()
            try openSimulated(after)
            XCTAssertEqual(after.channelSettings.map(\.centerFrequencyHz), [shown == 0 ? 7.1e6 : 145e6])
            after.setDualTuner(true)
            XCTAssertEqual(after.channelSettings.map(\.centerFrequencyHz), [7.1e6, 145e6])
            XCTAssertEqual(after.channelSettings.map(\.gain), [.fixed(dB: 35), .fixed(dB: 33)])
            XCTAssertEqual(after.displayedChannel, shown)
            XCTAssertNil(after.errorMessage)
            after.close()
        }
    }

    func testWithBothTunersTheGainGoesOutOnceTheSliderRests() async throws {
        let controller = makeController()
        try openSimulated(controller)
        defer { controller.close() }
        controller.setDualTuner(true)
        for _ in 0 ..< 100 where controller.gainSendRunning { try await Task.sleep(for: .milliseconds(10)) }
        let before = controller.receiver?.channelSettings.first?.gain
        // A drag: a step every 50 ms for 400 ms. A busy machine can stretch
        // the steps past the app's 150 ms, so the rest is longer here.
        controller.dualGainQuiet = .seconds(5)
        for dB in stride(from: 20.0, through: 27.0, by: 1) {
            controller.updateSettings(forChannel: 0) { $0.gain = .fixed(dB: dB) }
            XCTAssertTrue(controller.gainApplying)
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(controller.receiver?.channelSettings.first?.gain, before,
                       "nothing goes out while the slider moves")
        for _ in 0 ..< 3000 where controller.gainSendRunning { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(controller.gainApplying)
        XCTAssertEqual(controller.receiver?.channelSettings.first?.gain, .fixed(dB: 27))
        XCTAssertNil(controller.errorMessage)
    }

    func testATunerSwitchDuringAGainSendIsNotUndone() async throws {
        let controller = makeController()
        try openSimulated(controller)
        defer { controller.close() }
        controller.setDualTuner(true)
        for dB in stride(from: 20.0, through: 30.0, by: 1) {
            controller.updateSettings(forChannel: 0) { $0.gain = .fixed(dB: dB) }
        }
        XCTAssertTrue(controller.gainSendRunning)
        // While the send waits between steps: back to one tuner.
        controller.setDualTuner(false)
        XCTAssertEqual(controller.channelSettings.count, 1)
        for _ in 0 ..< 100 where controller.gainSendRunning { try await Task.sleep(for: .milliseconds(10)) }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertFalse(controller.gainSendRunning)
        XCTAssertEqual(controller.receiver?.channelSettings, controller.channelSettings,
                       "the send must not put the two-tuner settings back")
        XCTAssertNil(controller.errorMessage)
    }

    func testRecordingPlaysThroughTheSameWaterfall() async throws {
        // Record a little live signal, then replay it as the source.
        let controller = makeController()
        try openSimulated(controller)
        try await wait { controller.history.count >= 2 }
        controller.startRecording()
        try await Task.sleep(for: .milliseconds(150))
        controller.stopRecording()
        // On a slow disk the end of the file is written after the call.
        try await wait { controller.savedRecording != nil }
        let url = try XCTUnwrap(controller.savedRecording).appendingPathExtension("sigmf-meta")
        controller.close()

        controller.openRecording(url: url)
        XCTAssertNil(controller.errorMessage)
        XCTAssertNotNil(controller.fileSource)
        try await wait { controller.history.count >= 1 }
        XCTAssertEqual(controller.captureCenter, 10e6)
        XCTAssertEqual(controller.activeProfile?.id, "sdrplay-rspduo")
        controller.close()
    }

    func testRawIQFileAsksThenOpensAndReopensWithoutAsking() async throws {
        let url = directory.appendingPathComponent("weather_433.92MHz.cu8")
        try Data(repeating: 128, count: 2 * 24_000).write(to: url)
        let controller = makeController()
        defer { controller.close() }

        controller.openRecording(url: url)
        XCTAssertNil(controller.fileSource, "waits for the user to confirm")
        var draft = try XCTUnwrap(controller.pendingRawImport)
        XCTAssertEqual(draft.description.datatype, .cu8)
        XCTAssertEqual(draft.description.centerFrequency ?? 0, 433.92e6, accuracy: 1)
        XCTAssertNil(draft.description.sampleRate)
        draft.description.sampleRate = 48_000
        controller.finishRawImport(draft)
        XCTAssertNil(controller.errorMessage)
        XCTAssertNil(controller.pendingRawImport)
        XCTAssertEqual(controller.fileSource?.recording.sampleCount, 24_000)
        try await wait { controller.history.count >= 1 }
        XCTAssertEqual(controller.captureCenter ?? 0, 433.92e6, accuracy: 1)
        controller.close()

        controller.openRecording(url: url)
        XCTAssertNil(controller.pendingRawImport, "the saved description is used")
        XCTAssertEqual(controller.fileSource?.recording.sampleRate, 48_000)
    }

    func testRecordingAnnotationsBecomeWaterfallBoxes() async throws {
        var metadata = SigMFMetadata()
        metadata.version = SigMFMetadata.specVersion
        metadata.datatypeString = "cf32_le"
        metadata.sampleRate = 48_000
        metadata.captures = [["core:sample_start": .int(0), "core:frequency": .double(315e6)]]
        metadata.annotations = [["core:sample_start": .int(0), "core:sample_count": .int(48_000),
                                 "core:label": .string("whole file")]]
        let base = directory.appendingPathComponent("annotated")
        try metadata.encoded().write(to: base.appendingPathExtension("sigmf-meta"))
        try Data(count: 48_000 * 8).write(to: base.appendingPathExtension("sigmf-data"))

        let controller = makeController()
        defer { controller.close() }
        controller.openRecording(url: base.appendingPathExtension("sigmf-meta"))
        XCTAssertEqual(controller.recordingAnnotations?.items.first?.label, "whole file")
        try await wait { controller.history.count >= 2 }
        let boxes = controller.annotationBoxes()
        XCTAssertFalse(boxes.isEmpty)
        XCTAssertEqual(boxes.first?.index, 0)
        controller.historySettings.showRecordingAnnotations = false
        XCTAssertTrue(controller.annotationBoxes().isEmpty)
    }

    func testSettingsAccessAfterStopIsSafe() async throws {
        // The input picker read channel 0 after Stop had emptied the list.
        let controller = makeController()
        try openSimulated(controller)
        XCTAssertNotNil(controller.settings(forChannel: 0))
        controller.stop()
        XCTAssertNil(controller.settings(forChannel: 0))
        controller.updateSettings(forChannel: 0) { $0.inputName = "Tuner 1 50 ohm" }
        XCTAssertTrue(controller.channelSettings.isEmpty)
    }

    func testPrivateBandsAreNotRecordedOrHeard() async throws {
        let controller = makeController()
        // A made-up band the simulated receiver can tune to.
        controller.privacyPolicy.blockedBands.append(BlockedBand(name: "test band", lowerHz: 14.0e6, upperHz: 14.1e6, reason: "test"))
        try openSimulated(controller)
        try await wait { controller.history.count >= 3 }
        controller.audio.output = .fileOnly
        controller.setAudioEnabled(true)
        XCTAssertNil(controller.listeningBlock)

        controller.tune(to: 14.05e6)
        try await wait { controller.captureCenter == 14.05e6 && controller.history.count >= 3 }
        controller.startRecording()
        XCTAssertFalse(controller.isRecording)
        XCTAssertTrue(controller.errorMessage?.contains("private band") == true, controller.errorMessage ?? "no message")
        // By the Record button and in the message bar, once, with the center to use.
        XCTAssertEqual(controller.recordingProblem?.message, controller.errorMessage)
        XCTAssertEqual(controller.messages.count, 1)
        XCTAssertTrue(controller.messages.first?.contains("Center on 13.000 MHz") == true, controller.messages.first ?? "no message")
        controller.dismissMessages()
        XCTAssertTrue(controller.messages.isEmpty)

        controller.setVFO(14.05e6)
        XCTAssertNotNil(controller.listeningBlock)
        controller.startAudioRecording()
        XCTAssertFalse(controller.isRecordingAudio)

        // Only the filter's width counts when listening: 14.2 MHz is heard
        // though the capture also covers the private band.
        controller.setVFO(14.2e6)
        XCTAssertNil(controller.listeningBlock)
        controller.close()
    }

    func testRecordingMessagesClearWhenTheyNoLongerApply() async throws {
        let controller = makeController()
        controller.privacyPolicy.blockedBands.append(BlockedBand(name: "test band", lowerHz: 14.0e6, upperHz: 14.1e6, reason: "test"))
        try openSimulated(controller)
        defer { controller.close() }
        try await wait { controller.history.count >= 3 }

        // Refused, then retuned as advised: the refusal goes.
        controller.tune(to: 14.05e6)
        controller.startRecording()
        XCTAssertEqual(controller.recordingProblem?.endedRecording, false)
        controller.tune(to: 10e6)
        XCTAssertNil(controller.recordingProblem)

        // A recording stopped by a retune: the reason outlasts more retunes,
        // as when dragging the tuner, until the next recording starts.
        try await wait { controller.captureCenter == 10e6 }
        controller.startRecording()
        XCTAssertTrue(controller.isRecording)
        controller.tune(to: 14.05e6)
        try await wait { !controller.isRecording }
        controller.tune(to: 10e6)
        XCTAssertEqual(controller.recordingProblem?.endedRecording, true)
        XCTAssertEqual(controller.messages.count, 1)
        // File names go by the second.
        try await Task.sleep(for: .milliseconds(1_100))
        try await wait { controller.captureCenter == 10e6 }
        controller.startRecording()
        XCTAssertTrue(controller.isRecording, controller.errorMessage ?? "")
        XCTAssertNil(controller.recordingProblem)
        controller.stopRecording()
    }

    /// Everything that writes raw signal from the buffer in the background.
    func testBufferSavesAreRefusedInAPrivateBand() async throws {
        let controller = makeController()
        controller.privacyPolicy.blockedBands.append(BlockedBand(name: "test band", lowerHz: 9.99e6, upperHz: 10.01e6, reason: "test"))
        try openSimulated(controller)
        defer { controller.close() }
        try await wait { controller.history.count >= 3 }

        controller.recordFromBuffer(seconds: 0.05)
        try await wait { controller.recordingStart == nil }
        XCTAssertFalse(controller.isRecording)
        XCTAssertEqual(controller.recordingProblem?.endedRecording, false)
        XCTAssertNil(controller.lastRecording)
        XCTAssertNil(controller.savedRecording)
        // Stopped before the refusal came back: still nothing to show or count.
        controller.recordFromBuffer(seconds: 0.05)
        controller.stopRecording()
        try await wait { controller.recordingStart == nil }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertNil(controller.savedRecording)
        XCTAssertNil(controller.sessionRecordings.summary)
        controller.dismissMessages()

        // A carrier in the band keeps its picture only; one beside it, still
        // inside the capture, is saved whole.
        let newest = try XCTUnwrap(controller.displayHistory.newest)
        let range = try XCTUnwrap(controller.capture.sampleRange(channel: 0))
        func save(_ id: Int, _ frequency: Double) {
            controller.detections.carrierInfo[id] = CarrierInfo()
            controller.detections.write(PendingCarrierSave(
                carrierID: id, channel: 0, samples: range, sampleRate: newest.sampleRate,
                frequency: (frequency - 500) ... (frequency + 500), time: (newest.time - 5) ... (newest.time + 1), label: "test",
                iq: true, image: true), from: controller.capture, on: controller)
        }
        save(9_001, 10e6)
        save(9_002, 10.1e6)
        try await wait { controller.carrierInfo[9_001]?.saved != nil && controller.carrierInfo[9_002]?.saved != nil }
        let blocked = try XCTUnwrap(controller.carrierInfo[9_001]?.saved)
        let allowed = try XCTUnwrap(controller.carrierInfo[9_002]?.saved)
        XCTAssertTrue(FileManager.default.fileExists(atPath: blocked.appendingPathExtension("png").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: blocked.path + ".sigmf-data"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: allowed.path + ".sigmf-data"))
        XCTAssertTrue(controller.messages.isEmpty, "background saves raise no error")
    }

    func testListeningFollowsARetuneOutOfAPrivateBand() async throws {
        let controller = makeController()
        controller.privacyPolicy.blockedBands.append(BlockedBand(name: "test band", lowerHz: 14.0e6, upperHz: 14.1e6, reason: "test"))
        try openSimulated(controller)
        defer { controller.close() }
        try await wait { controller.captureRate > 0 }
        controller.audio.output = .fileOnly
        controller.setAudioEnabled(true)
        controller.tune(to: 14.05e6)
        XCTAssertEqual(controller.audio.demod.vfoFrequency, 14.05e6, "the old VFO is outside the new span")
        XCTAssertNotNil(controller.listeningBlock)
        try await wait { controller.captureCenter == 14.05e6 && controller.audioLevelDB <= -200 }

        // Heard again with no toggling.
        controller.tune(to: 10e6)
        XCTAssertEqual(controller.audio.demod.vfoFrequency, 10e6)
        XCTAssertNil(controller.listeningBlock)
        try await wait { controller.captureCenter == 10e6 && controller.audioLevelDB > -200 }

        // A VFO still inside the span stays; sliding out moves it along.
        controller.setVFO(10.2e6)
        controller.tune(to: 10.1e6)
        XCTAssertEqual(controller.audio.demod.vfoFrequency, 10.2e6)
        let rate = try XCTUnwrap(controller.displayedSettings?.sampleRate)
        controller.slideTuner(by: 2 * rate)
        XCTAssertEqual(controller.audio.demod.vfoFrequency, 10.2e6 + 2 * rate, accuracy: 1)

        // Off, the VFO is left alone until Listen is turned on.
        controller.setAudioEnabled(false)
        controller.tune(to: 5e6)
        XCTAssertEqual(controller.audio.demod.vfoFrequency, 10.2e6 + 2 * rate, accuracy: 1)
    }

    func testRecordedSpanIsTheWholeCapture() throws {
        let controller = makeController()
        XCTAssertNil(controller.recordedSpan)
        try openSimulated(controller)
        defer { controller.close() }
        controller.updateSettings(forChannel: 0) { $0.sampleRate = 2e6 }
        controller.tune(to: 10e6)
        XCTAssertEqual(controller.recordedSpan, "9.000 to 11.000 MHz")
    }

    /// The display stops altogether, and the sound goes on.
    func testABusyDisplayDoesNotBreakTheSound() async throws {
        let controller = makeController()
        // The display takes one block and stays on it until the test ends.
        let gate = DispatchSemaphore(value: 0), blocks = LockedBox(0)
        controller.beforeDisplayBlock = {
            blocks.value += 1
            gate.wait()
            gate.signal()
        }
        try openSimulated(controller)
        defer {
            gate.signal()
            controller.close()
        }
        // The held display keeps one of Swift's few shared threads, so this
        // waits without them. GitHub's Macs run a debug build slower than
        // real time: nothing here depends on how fast the sound is made.
        func wait(_ condition: () -> Bool) -> Bool {
            let deadline = Date().addingTimeInterval(60)
            while !condition() {
                guard Date() < deadline else { return false }
                Thread.sleep(forTimeInterval: 0.01)
            }
            return true
        }
        XCTAssertTrue(wait { blocks.value > 0 && controller.capture.sampleRange(channel: 0) != nil })
        let rate = try XCTUnwrap(controller.displayedSettings?.sampleRate)
        let heard = controller.audioTotals.received, sample = try XCTUnwrap(controller.capture.sampleRange(channel: 0)?.upperBound)
        controller.audio.output = .fileOnly
        controller.setAudioEnabled(true)
        /// Seconds of the stream so far, and what became of them.
        func seconds() -> (stream: Double, sound: Double, skipped: Double) {
            let sound = Double(controller.audioTotals.received - heard) / 48_000
            let skipped = Double(controller.skippedSoundSamples) / rate
            return (Double((controller.capture.sampleRange(channel: 0)?.upperBound ?? sample) - sample) / rate, sound, skipped)
        }
        XCTAssertTrue(wait { seconds().sound >= 1.5 }, "\(seconds())")
        // Every sample is played, counted as skipped, or among the 2 s the
        // sound may trail. That nothing is skipped when the sound keeps up
        // is tested in SoundPathTests, where no clock is involved.
        XCTAssertTrue(wait { let now = seconds(); return now.stream - now.sound - now.skipped < 2.25 }, "\(seconds())")
        XCTAssertEqual(blocks.value, 1, "the display was held all along")
    }

    func testListeningWritesAWAVFile() async throws {
        let controller = makeController()
        try openSimulated(controller)
        try await wait { controller.captureRate > 0 }
        controller.audio.output = .fileOnly
        controller.setAudioEnabled(true)
        XCTAssertEqual(controller.audio.demod.vfoFrequency, 10e6, "VFO starts in the middle of the capture")
        controller.setDemodMode(.usb)
        XCTAssertEqual(controller.audio.demod.bandwidth, 2_700)
        controller.startAudioRecording()
        XCTAssertTrue(controller.isRecordingAudio)
        try await wait { controller.audioRecordingSeconds > 0.2 }
        XCTAssertGreaterThan(controller.audioLevelDB, -200)
        controller.stopAudioRecording()
        let url = try XCTUnwrap(controller.lastAudioRecording)
        XCTAssertEqual(url.pathExtension, "wav")
        let size = try XCTUnwrap(try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int)
        XCTAssertGreaterThan(size, 44 + 2 * 9_600)
        // Mode switches remember each mode's filter width.
        controller.setFilterWidth(2_000)
        controller.setDemodMode(.am)
        controller.setDemodMode(.usb)
        XCTAssertEqual(controller.audio.demod.bandwidth, 2_000)
        controller.close()
    }

    func testSessionComesBackAfterRelaunch() async throws {
        let first = makeController()
        try openSimulated(first)
        first.tune(to: 7.2e6)
        first.waterfall.fftSize = 8_192
        first.setDemodMode(.lsb)
        first.saveSession()
        first.close()

        let second = makeController()
        XCTAssertEqual(second.waterfall.fftSize, 8_192)
        XCTAssertEqual(second.audio.demod.mode, .lsb)
        XCTAssertFalse(second.audio.enabled, "audio stays off until asked for")
        second.scanReceivers()
        XCTAssertTrue(second.reopenLastReceiver())
        XCTAssertEqual(second.channelSettings.first?.centerFrequencyHz, 7.2e6)
        second.stop()

        // After Stop it is not reopened at launch, but its settings are kept.
        let third = makeController()
        third.scanReceivers()
        XCTAssertFalse(third.reopenLastReceiver())
        let device = try XCTUnwrap(third.catalog.first?.devices.first)
        third.open(device)
        XCTAssertEqual(third.channelSettings.first?.centerFrequencyHz, 7.2e6)
        third.close()
    }

    func testBandMenuAndBandStep() async throws {
        let controller = makeController()
        try openSimulated(controller)
        let forty = try XCTUnwrap(BandPlan.presets.first { $0.name == "40 m" })
        controller.setAudioEnabled(true)
        controller.tune(toBand: forty)
        XCTAssertEqual(controller.channelSettings.first?.centerFrequencyHz, 7.15e6)
        XCTAssertEqual(controller.audio.demod.mode, .lsb)
        XCTAssertEqual(controller.audio.demod.vfoFrequency, 7.15e6)
        XCTAssertEqual(controller.currentBand?.name, "40 m")

        let width = controller.usableWidth
        XCTAssertGreaterThan(width, 1e6)
        XCTAssertLessThan(width, 2e6)
        controller.stepBand(1)
        XCTAssertEqual(controller.channelSettings.first?.centerFrequencyHz ?? 0, 7.15e6 + width, accuracy: 1)
        XCTAssertEqual(controller.audio.demod.vfoFrequency, 7.15e6 + width, accuracy: 1, "VFO moved along once outside the capture")
        controller.stepBand(-1)
        XCTAssertEqual(controller.channelSettings.first?.centerFrequencyHz ?? 0, 7.15e6, accuracy: 1)

        // A band wider than the capture starts at its lower end.
        let fm = try XCTUnwrap(BandPlan.presets.first { $0.name == "FM broadcast" })
        XCTAssertEqual(BandPlan.tuningCenter(for: fm, usableWidth: width), 88e6 + width / 2)
        // LW at 2 MS/s: centered at 1 MHz so the span starts at 0 Hz, not
        // around its own center at 216.5 kHz with negative frequencies.
        let lw = try XCTUnwrap(BandPlan.presets.first { $0.name == "LW" })
        XCTAssertEqual(BandPlan.tuningCenter(for: lw, usableWidth: width, captureWidth: 2e6), 1e6)
        XCTAssertEqual(BandPlan.tuningCenter(for: fm, usableWidth: width, captureWidth: 2e6), 88e6 + width / 2)

        controller.saveCurrentAsBand(named: "Test span")
        XCTAssertEqual(controller.userBands.map(\.name), ["Test span"])
        controller.removeUserBand(controller.userBands[0])
        XCTAssertTrue(controller.userBands.isEmpty)
        controller.close()
    }

    func testTimersAndEventLog() async throws {
        let controller = makeController()
        XCTAssertEqual(controller.visibleTimers, [.stream, .sinceChange])
        XCTAssertNil(controller.elapsed(.stream))
        try openSimulated(controller)
        XCTAssertNotNil(controller.elapsed(.stream))
        XCTAssertNil(controller.elapsed(.bandDwell), "no band set")
        controller.analysisBand = AnalysisBand(mode: .manual(lower: 9.9e6, upper: 10.1e6))
        XCTAssertEqual(controller.elapsed(.bandDwell) ?? -1, 0, accuracy: 0.5)
        XCTAssertEqual(controller.elapsed(.sinceChange) ?? -1, 0, accuracy: 0.5)
        controller.tune(to: 9.5e6)
        controller.close()
        XCTAssertNil(controller.elapsed(.stream))
        let text = controller.events.text()
        XCTAssertTrue(text.contains("Session started"))
        XCTAssertTrue(text.contains("Opened"))
        XCTAssertTrue(text.contains("Analysis band"))
        XCTAssertTrue(text.contains("Receiver: 9.5"), text)
        XCTAssertTrue(text.contains("Stopped"))
        let file = try XCTUnwrap(controller.events.fileURL)
        let written = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(written.contains("Session started"), "the log is written as it happens")
        XCTAssertEqual(StationTimer.format(3_725), "1:02:05")
        XCTAssertEqual(StationTimer.format(65), "01:05")
    }

    func testTimersAreRemembered() async throws {
        let first = makeController()
        first.visibleTimers = [.session]
        first.saveSession()
        let second = makeController()
        XCTAssertEqual(second.visibleTimers, [.session])
    }

    func testPointerSetsFollowModifiers() async throws {
        XCTAssertEqual(PointerSet([]), .navigate)
        XCTAssertEqual(PointerSet(.shift), .analyze)
        XCTAssertEqual(PointerSet(.option), .measure)
        XCTAssertEqual(PointerSet([.command, .shift]), .view)
        XCTAssertEqual(PointerSet([.option, .shift]), .measure)
        for set in PointerSet.allCases { XCTAssertFalse(set.legend.isEmpty) }
        XCTAssertNil(PointerSet.navigate.badge)
        XCTAssertEqual(PointerSet.analyze.badge?.title, "⇧ ANALYZE")
        XCTAssertNotNil(PointerSet.measure.badge)
        XCTAssertNotNil(PointerSet.view.badge)
    }

    func testMarkersMoveRenameAndPickReference() async throws {
        let controller = makeController()
        let a = controller.placeMarker(MeasureMarker(frequency: 10e6))
        let b = controller.placeMarker(MeasureMarker(frequency: 10.002e6))
        let c = controller.placeMarker(MeasureMarker(frequency: 10.005e6))
        XCTAssertEqual(controller.markerRange, 10.002e6 ... 10.005e6)
        XCTAssertEqual(controller.markerSpan, 10e6 ... 10.005e6)

        // Dragging a marker makes it the one measured to.
        controller.moveMarker(id: a.id, to: 9.999e6)
        XCTAssertEqual(controller.marker(id: a.id)?.frequency, 9.999e6)
        XCTAssertEqual(controller.markerPair?.other.id, a.id)
        XCTAssertEqual(controller.markerPair?.reference.id, b.id)

        // A chosen reference is kept whichever marker moves.
        controller.setReferenceMarker(c.id)
        controller.moveMarker(id: b.id, to: 10.001e6)
        XCTAssertEqual(controller.markerPair?.reference.id, c.id)
        XCTAssertEqual(controller.markerPair?.other.id, b.id)
        XCTAssertEqual(controller.markerRange, 10.001e6 ... 10.005e6)

        controller.renameMarker(id: c.id, to: "  WWV  ")
        XCTAssertEqual(controller.marker(id: c.id)?.name, "WWV")
        controller.renameMarker(id: c.id, to: " ")
        XCTAssertEqual(controller.marker(id: c.id)?.name, "WWV")
        XCTAssertTrue(controller.markerReadout?.hasPrefix("B−WWV ") ?? false)

        // Freed letters are reused; removing the reference falls back.
        controller.removeMarker(id: a.id)
        XCTAssertEqual(controller.placeMarker(MeasureMarker(frequency: 10.01e6)).name, "A")
        controller.removeMarker(id: c.id)
        XCTAssertNil(controller.referenceMarkerID)
        XCTAssertNotNil(controller.markerPair)
    }

    func testMarkersSetBandsAndZones() async throws {
        let controller = makeController()
        controller.placeMarker(MeasureMarker(frequency: 7.040e6))
        controller.setAnalysisBandFromMarkers()
        XCTAssertEqual(controller.analysisBand.mode, .auto, "one marker is not a band")
        controller.placeMarker(MeasureMarker(frequency: 7.030e6))
        controller.setAnalysisBandFromMarkers()
        XCTAssertEqual(controller.analysisBand.mode, .manual(lower: 7.030e6, upper: 7.040e6))
        controller.addMarkersAsBackgroundZone()
        XCTAssertEqual(controller.historySettings.backgroundZones.last, 7.030e6 ... 7.040e6)
    }

    func testLockedMarkersSurviveClearButNotRelaunch() async throws {
        do {
            let controller = makeController()
            let kept = controller.placeMarker(MeasureMarker(frequency: 14.074e6))
            controller.placeMarker(MeasureMarker(frequency: 14.080e6))
            controller.renameMarker(id: kept.id, to: "FT8")
            controller.setMarkerLocked(id: kept.id, true)
            controller.clearMarkers()
            XCTAssertEqual(controller.markers.map(\.name), ["FT8"], "clearing keeps locked markers")
            controller.saveSession()
        }
        // Markers come back only through saved analyses, not every launch.
        XCTAssertTrue(makeController().markers.isEmpty)
    }

    func testMarkersMeasureDifferences() async throws {
        let controller = makeController()
        controller.receive(WaterfallRow(powerDB: [Float](repeating: -100, count: 64), centerFrequency: 7e6, sampleRate: 2e6, sampleIndex: 2_000_000))
        controller.receive(WaterfallRow(powerDB: [Float](repeating: -100, count: 64), centerFrequency: 7e6, sampleRate: 2e6, sampleIndex: 3_000_000))
        // 64 history rows: the top line is the newest (1.5 s), the next the older (1.0 s).
        controller.placeWaterfallMarker(frequency: 7.0e6, fraction: 0)
        controller.placeWaterfallMarker(frequency: 7.0016e6, fraction: 1.5 / 64)
        XCTAssertEqual(controller.markers.map(\.name), ["A", "B"])
        XCTAssertEqual(controller.markerReadout, "B−A Δf +1.600 kHz · Δt 500.0 ms")
        // A third marker is added, not a new pair; the readout compares the newest two.
        controller.placeSpectrumMarker(frequency: 7.1e6)
        XCTAssertEqual(controller.markers.map(\.name), ["A", "B", "C"])
        XCTAssertEqual(controller.markerReadout, "C−B Δf +98.400 kHz")
        controller.clearMarkers()
        XCTAssertTrue(controller.markers.isEmpty)
        XCTAssertEqual(StationController.copyText(frequency: 7_074_500), "7.074500 MHz")
    }

    func testListenHereTurnsAudioOn() async throws {
        let controller = makeController()
        controller.receive(row(center: 7e6))
        controller.listen(at: 7.1e6)
        XCTAssertTrue(controller.audio.enabled)
        XCTAssertEqual(controller.audio.demod.vfoFrequency, 7.1e6)
        controller.setAudioEnabled(false)
    }

    private func row(center: Double, rate: Double = 2e6) -> WaterfallRow {
        WaterfallRow(powerDB: [Float](repeating: -100, count: 64), centerFrequency: center, sampleRate: rate, sampleIndex: 0)
    }

    func testZoomBackAndFullSpan() async throws {
        let controller = makeController()
        controller.receive(row(center: 7e6))
        XCTAssertFalse(controller.isZoomed)
        let start = Date()
        controller.zoom(to: 7.0e6 ... 7.2e6, now: start)
        XCTAssertTrue(controller.isZoomed)
        // A pinch or scroll run counts as one step.
        controller.zoom(by: 2, around: 7.1e6, now: start.addingTimeInterval(0.1))
        controller.zoom(by: 2, around: 7.1e6, now: start.addingTimeInterval(0.2))
        controller.zoom(by: 1.5, around: 7.1e6, now: start.addingTimeInterval(2))
        XCTAssertEqual(controller.zoomHistory.count, 2)
        controller.zoomBack()
        XCTAssertEqual(controller.viewport.visibleWidth, 50e3, accuracy: 1)
        controller.zoomToFullSpan()
        XCTAssertFalse(controller.isZoomed)
        controller.zoomBack()
        XCTAssertEqual(controller.viewport.visibleWidth, 50e3, accuracy: 1)
        XCTAssertTrue(controller.describeVisible().hasSuffix("MHz"))
    }

    func testZoomButtonsCenterOnWhatYouAreWorkingOn() async throws {
        let controller = makeController()
        controller.receive(row(center: 7e6))
        controller.zoom(by: 2)
        XCTAssertEqual(controller.viewport.visible.lowerBound, 6.5e6, accuracy: 1)
        controller.analysisBand.mode = .manual(lower: 7.2e6, upper: 7.3e6)
        controller.zoom(by: 2)
        let middle = (controller.viewport.visible.lowerBound + controller.viewport.visible.upperBound) / 2
        XCTAssertEqual(middle, 7.25e6, accuracy: 1)
        // Near an edge, the view stays inside the capture.
        controller.zoom(by: 0.25)
        XCTAssertFalse(controller.isZoomed)
    }

    func testRetuneKeepsOrResetsZoom() async throws {
        let controller = makeController()
        controller.receive(row(center: 7e6))
        controller.zoom(to: 7.05e6 ... 7.15e6)
        // A small retune keeps the zoom and moves with the tuner.
        controller.receive(row(center: 7.5e6))
        XCTAssertEqual(controller.viewport.visibleWidth, 100e3, accuracy: 1)
        XCTAssertEqual(controller.viewport.visible.lowerBound, 7.55e6, accuracy: 1)
        // A jump far away shows the full span; Zoom Back restores the width.
        controller.analysisBand.mode = .manual(lower: 7.5e6, upper: 7.6e6)
        controller.receive(row(center: 14e6))
        XCTAssertFalse(controller.isZoomed)
        XCTAssertEqual(controller.analysisBand.mode, .auto)
        controller.zoomBack()
        XCTAssertEqual(controller.viewport.visibleWidth, 100e3, accuracy: 1)
        XCTAssertTrue(controller.viewport.span.contains(controller.viewport.visible.lowerBound))
    }

    func testSleepReleasesAndWakeReopensTheReceiver() async throws {
        let controller = makeController()
        try openSimulated(controller)
        controller.tune(to: 7.1e6)
        try await wait { controller.captureCenter == 7.1e6 }
        controller.systemWillSleep()
        XCTAssertNil(controller.receiver)
        controller.systemDidWake()
        try await wait(8) { controller.receiver != nil && controller.captureCenter == 7.1e6 }
        XCTAssertEqual(controller.channelSettings.first?.centerFrequencyHz, 7.1e6)
        let log = controller.events.text()
        XCTAssertTrue(log.contains("System going to sleep: releasing"))
        XCTAssertTrue(log.contains("Reopened"))
        controller.close()
    }

    func testRestartReopensTheReceiver() async throws {
        let controller = makeController()
        try openSimulated(controller)
        try await wait { controller.captureRate > 0 }
        controller.restartAfterStall()
        XCTAssertNil(controller.receiver)
        try await wait(8) { controller.receiver != nil }
        XCTAssertTrue(controller.events.text().contains("Reopened"))
        controller.close()
    }

    /// The service is found sick at the first Restart and well at the second,
    /// with the app running all along.
    func testRestartWorksAgainAfterTheDriverRefused() async throws {
        let driver = SickDriver()
        let controller = makeController(drivers: [driver])
        try openSimulated(controller)
        controller.tune(to: 7.1e6)
        try await wait { controller.captureCenter == 7.1e6 }
        driver.setSick(true)
        controller.restartAfterStall()
        try await wait(8) { controller.errorMessage == SickDriver.message }
        XCTAssertNil(controller.receiver)
        XCTAssertTrue(controller.needsManualRestart, "the message bar offers Restart")
        driver.setSick(false)
        controller.restartAfterStall()
        XCTAssertNil(controller.errorMessage)
        try await wait(8) { controller.receiver != nil && controller.captureCenter == 7.1e6 }
        XCTAssertFalse(controller.needsManualRestart)
        XCTAssertNil(controller.errorMessage)
        controller.close()
    }

    func testKeepAwakeIsRemembered() async throws {
        let first = makeController()
        first.keepAwakeWhileStreaming = true
        first.saveSession()
        XCTAssertTrue(makeController().keepAwakeWhileStreaming)
    }

    func testFoldedSectionsShowKeyValuesAndAreRemembered() async throws {
        let first = makeController()
        first.analysisBand.mode = .manual(lower: 7.0e6, upper: 7.3e6)
        let band = try XCTUnwrap(first.summary(for: .analysisBand))
        XCTAssertTrue(band.contains("7.000") && band.contains("7.300"), band)
        XCTAssertEqual(first.summary(for: .audio), "Off")
        XCTAssertEqual(first.summary(for: .source), "None")
        XCTAssertEqual(SidebarSection.recording.title, "Raw Signal")
        XCTAssertEqual(SidebarSection.recording.rawValue, "recording", "saved sessions name a folded section by this")
        first.historySettings.iqSeconds = 30
        XCTAssertEqual(first.summary(for: .recording), "raw 30 s")
        XCTAssertEqual(first.summary(for: .waterfall), first.historySettings.depth.name + " · 30 lines/s")
        first.toggleCollapsed(.analysisBand)
        first.toggleCollapsed(.display)
        XCTAssertTrue(first.isCollapsed(.analysisBand))
        first.saveSession()
        let second = makeController()
        XCTAssertEqual(second.collapsedSections, [.analysisBand, .display])
        second.setAllCollapsed(false)
        XCTAssertTrue(second.collapsedSections.isEmpty)
        for section in SidebarSection.allCases { XCTAssertFalse(section.title.isEmpty) }
    }

    func testEverySidebarSectionIsUnderOneTab() async {
        let placed = SidebarTab.allCases.flatMap(\.sections)
        XCTAssertEqual(Set(placed), Set(SidebarSection.allCases), "a section under no tab cannot be reached")
        XCTAssertEqual(placed.count, Set(placed).count, "a section shows under one tab only")
    }

    func testTheSidebarTabIsRemembered() async {
        let first = makeController()
        XCTAssertEqual(first.sidebarTab, .radio)
        first.sidebarTab = .signals
        first.saveSession()
        XCTAssertEqual(makeController().sidebarTab, .signals)
    }

    func testAppVersionText() async throws {
        let version = AppVersion(info: ["CFBundleShortVersionString": "0.1.0", "CFBundleVersion": "142", "OSSGitCommit": "a1b2c3d"])
        XCTAssertEqual(version.text, "0.1.0 (build 142 · a1b2c3d)")
        XCTAssertEqual(AppVersion(info: [:]).buildText, "build 0")
        XCTAssertTrue(makeController().events.text().contains("Session started: open-SIGINT-station"))
    }

    func testStartingSettingsForOtherProfiles() async throws {
        let settings = StationController.startingSettings(for: .conservativeDefault(sampleRate: 2.4e6))
        XCTAssertEqual(settings.first?.sampleRate, 2.4e6)
        XCTAssertEqual(settings.first?.inputName, "Input")
    }
}

/// A simulated receiver whose driver can refuse to be used, as the SDRplay
/// driver does while its service is sick.
private final class SickDriver: ReceiverDriver, @unchecked Sendable {
    static let message = "The service stopped responding."
    let name = "Simulated"
    private let inner = SimulatedReceiverDriver()
    private let lock = NSLock()
    private var sick = false
    func setSick(_ value: Bool) { lock.withLock { sick = value } }
    private func check() throws {
        if lock.withLock({ sick }) { throw ReceiverError.driverUnavailable(Self.message) }
    }

    var unavailableReason: String? { nil }
    func resetConnection() throws { try check() }
    func devices() throws -> [ReceiverDeviceInfo] {
        try check()
        return try inner.devices()
    }
    func open(_ device: ReceiverDeviceInfo, settings: [ReceiverSettings], profile: ReceiverProfile?) throws -> any ReceiverSource {
        try check()
        return try inner.open(device, settings: settings, profile: profile)
    }
}
#endif

// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import SIGINTCore
import SIGINTMeasure
import SIGINTProfiles
import SIGINTSources
@testable import SIGINTUI
import XCTest

@MainActor
final class SignalCheckTests: XCTestCase {
    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("check-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: directory) }

    private func makeStation(_ emitters: [SimulatedEmitter] = SimulatedEmitter.clockScene) -> StationController {
        StationController(drivers: [SimulatedReceiverDriver(emitters: emitters)], profileDirectory: directory.appendingPathComponent("Profiles"),
                          recordingsDirectory: directory.appendingPathComponent("Recordings"), historyRows: 64,
                          sessionURL: directory.appendingPathComponent("Session/session.json"))
    }

    private func wait(_ timeout: Double = 20, until condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else { return XCTFail("timed out") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private func open(_ station: StationController, at center: Double) async throws {
        station.scanReceivers()
        station.open(try XCTUnwrap(station.catalog.first?.devices.first))
        // The high-impedance input it opens with stops at 30 MHz.
        station.updateSettings(forChannel: 0) {
            $0.inputName = "Tuner 1 50 ohm"
            $0.centerFrequencyHz = center
        }
        XCTAssertNil(station.errorMessage)
        try await wait { station.captureCenter == center && station.history.count >= 2 }
    }

    private func tune(_ station: StationController, _ center: Double) async throws {
        station.tune(to: center)
        try await wait { station.captureCenter == center && station.history.count >= 2 }
    }

    private func check(_ station: StationController, _ frequency: Double) async throws -> SignalCheckController.Outcome {
        let marker = station.placeSpectrumMarker(frequency: frequency)
        station.signalCheck.check(marker: marker.id)
        await station.signalCheck.finish()
        return try XCTUnwrap(station.signalCheck.outcome)
    }

    private func finding(_ outcome: SignalCheckController.Outcome) throws -> SignalCheckController.Finding {
        guard case .found(let finding) = outcome else {
            XCTFail("\(outcome)")
            throw CancellationError()
        }
        return finding
    }

    /// A comb is judged by several lines: any one of them could be taken for
    /// its neighbor.
    func testChecksAWholeComb() async throws {
        let center = 222.8e6
        // Strongest in the middle, as a smeared clock looks.
        func comb(_ start: Double, _ multiple: Int?) -> [SimulatedEmitter] {
            (0 ..< 9).map { k in
                SimulatedEmitter(name: "line \(k)", frequencyHz: start + 33_750 * Double(k), levelDBFS: -40 - 3 * abs(Double(k) - 4),
                                 falseMultiple: multiple)
            }
        }
        for (start, multiple, kind) in [(222.95e6, nil, .real), (-500_000, 0, .fixed), (3 * center - 4e5, 3, .oscillatorMultiple(3))]
            as [(Double, Int?, TuningResponse.Kind)] {
            let station = makeStation(comb(start, multiple))
            defer { station.close() }
            try await open(station, at: center)
            for _ in 0 ..< 60 where station.interference.combs.isEmpty {
                await station.interference.step()
                try await Task.sleep(for: .milliseconds(100))
            }
            let item = try XCTUnwrap(station.interference.combs.first)
            XCTAssertEqual(item.comb.spacing.value, 33_750, accuracy: 20)
            station.signalCheck.check(comb: item.id)
            await station.signalCheck.finish()
            let finding = try finding(try XCTUnwrap(station.signalCheck.outcome))
            XCTAssertEqual(finding.response.kind, kind)
            XCTAssertGreaterThanOrEqual(finding.agreeing?.0 ?? 0, 4)
            XCTAssertEqual(station.interference.combs.first?.origin, finding.verdict, "kept with the comb")
            XCTAssertEqual(station.displayedSettings?.centerFrequencyHz, center, "back where it was")
        }
    }

    func testTellsTheKindsApart() async throws {
        let center = 222.8e6
        let station = makeStation([
            SimulatedEmitter(name: "real", frequencyHz: 223.1e6, levelDBFS: -40),
            SimulatedEmitter(name: "mirror", frequencyHz: 223.05e6, levelDBFS: -40, falseMultiple: 1),
            SimulatedEmitter(name: "fixed", frequencyHz: -150_000, levelDBFS: -40, falseMultiple: 0),
            SimulatedEmitter(name: "copy", frequencyHz: 1_560e6, levelDBFS: -40, falseMultiple: 7),
            SimulatedEmitter(name: "outside", frequencyHz: 3 * center - 1e5, levelDBFS: -40, falseMultiple: 3),
        ])
        defer { station.close() }
        try await open(station, at: center)

        let real = try finding(try await check(station, 223.1e6))
        XCTAssertEqual(real.response.kind, .real)
        XCTAssertFalse(real.verdict.isFalse)
        XCTAssertNil(real.pattern)
        XCTAssertEqual(real.sightings.count, 2, "one small move settles it")
        XCTAssertLessThan(abs(real.sightings[1].center - center), 12_000)
        XCTAssertEqual(station.displayedSettings?.centerFrequencyHz, center, "back where it was")

        let mirror = try finding(try await check(station, center - 250_000))
        XCTAssertEqual(mirror.response.kind, .mirror)
        XCTAssertTrue(mirror.verdict.explanation.contains("223.050 MHz"), mirror.verdict.explanation)

        let fixed = try finding(try await check(station, center + 150_000))
        XCTAssertEqual(fixed.response.kind, .fixed)

        // 7 × 222.8 - 1560 MHz is 400 kHz below the center.
        let copy = try finding(try await check(station, center - 400_000))
        XCTAssertEqual(copy.response.kind, .oscillatorMultiple(7))
        XCTAssertTrue(copy.verdict.explanation.contains("65 × 24 MHz"), copy.verdict.explanation)
        XCTAssertEqual(copy.pattern?.multiple, 7)
        XCTAssertEqual(copy.measuredMultiple, 7, accuracy: 0.02)

        let outside = try finding(try await check(station, center + 100_000))
        XCTAssertEqual(outside.response.kind, .oscillatorMultiple(3))
        XCTAssertNil(outside.pattern, "not the receiver's own clock")

        let nothing = try await check(station, center + 500_000)
        XCTAssertEqual(nothing, .unsure(SignalVerdict.text(.noLine)))
        XCTAssertEqual(station.displayedSettings?.centerFrequencyHz, center)
    }

    func testASavedPatternLabelsTheOtherLines() async throws {
        let station = makeStation()
        defer { station.close() }
        try await open(station, at: 222.8e6)
        _ = try finding(try await check(station, 222.4e6))
        XCTAssertTrue(station.interference.patterns.isEmpty, "nothing is saved without asking")
        station.signalCheck.savePattern()
        await station.signalCheck.finish()
        let confirmed = try finding(try XCTUnwrap(station.signalCheck.outcome))
        XCTAssertEqual(confirmed.sightings.count, 3)
        XCTAssertGreaterThan(abs(confirmed.sightings[2].center - 222.8e6), 100_000)
        XCTAssertEqual(station.interference.patterns.count, 1)
        XCTAssertEqual(station.displayedSettings?.centerFrequencyHz, 222.8e6)

        // At another tuning the next multiple of the clock is found by itself,
        // also with the comb finder off. The real carrier gets no label.
        station.interference.settings.findCombs = false
        try await tune(station, 226.3e6)
        // The first passes may still hold too few samples from this tuning, and
        // the lines of the last one are kept, not shown, until one succeeds.
        for _ in 0 ..< 100 where station.interference.madeLines.isEmpty || station.interference.madeLinesCenter != 226.3e6 {
            await station.interference.step()
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertEqual(station.interference.madeLines.map(\.clockMultiple), [66])
        XCTAssertEqual(station.interference.madeLines.first?.frequency ?? 0, 226.4e6, accuracy: 100)
        XCTAssertTrue(station.interference.combs.isEmpty)

        // It is there after a restart, and can be deleted.
        let again = InterferenceController(directory: directory.appendingPathComponent("Session").deletingLastPathComponent())
        let other = InterferenceController(directory: directory.appendingPathComponent("Session"))
        XCTAssertEqual(again.ownLines.patterns.count + other.ownLines.patterns.count, 1)
        station.interference.delete(try XCTUnwrap(station.interference.patterns.first))
        XCTAssertTrue(station.interference.patterns.isEmpty)
        XCTAssertTrue(station.interference.madeLines.isEmpty)
    }

    func testAChangeByHandEndsTheCheckAndIsKept() async throws {
        let station = makeStation()
        defer { station.close() }
        try await open(station, at: 222.8e6)
        let marker = station.placeSpectrumMarker(frequency: 223.1e6)

        station.signalCheck.seconds = 2
        station.signalCheck.check(marker: marker.id)
        try await wait { station.displayedSettings?.centerFrequencyHz != 222.8e6 }
        station.tune(to: 224e6)
        XCTAssertFalse(station.signalCheck.isRunning)
        XCTAssertEqual(station.displayedSettings?.centerFrequencyHz, 224e6)

        // Another setting changed: the center goes back, the change stays.
        try await tune(station, 222.8e6)
        station.signalCheck.check(marker: marker.id)
        try await wait { station.displayedSettings?.centerFrequencyHz != 222.8e6 }
        station.updateSettings(forChannel: 0) { $0.gain = .fixed(dB: 45) }
        XCTAssertFalse(station.signalCheck.isRunning)
        XCTAssertEqual(station.displayedSettings?.centerFrequencyHz, 222.8e6)
        XCTAssertEqual(station.displayedSettings?.gain, .fixed(dB: 45))
        XCTAssertEqual(station.receiver?.channelSettings.first?.centerFrequencyHz, 222.8e6)

        station.signalCheck.check(marker: marker.id)
        try await wait { station.displayedSettings?.centerFrequencyHz != 222.8e6 }
        station.signalCheck.cancel()
        XCTAssertEqual(station.receiver?.channelSettings.first?.centerFrequencyHz, 222.8e6)
        guard case .stopped = station.signalCheck.outcome else { return XCTFail("stopped") }
    }

    /// Right after a move there and back, samples from before it still
    /// arrive. They have the center the check waits for, but end too soon.
    func testSamplesFromBeforeAMoveThereAndBackDoNotEndACheck() async throws {
        let station = StationController(drivers: [LateDriver()], profileDirectory: directory.appendingPathComponent("Profiles"),
                                        recordingsDirectory: directory.appendingPathComponent("Recordings"), historyRows: 64,
                                        sessionURL: directory.appendingPathComponent("Session/session.json"))
        defer { station.close() }
        try await open(station, at: 222.8e6)
        station.tune(to: 222.81e6)
        try await Task.sleep(for: .milliseconds(200))
        station.tune(to: 222.8e6)
        _ = try finding(try await check(station, 223.1e6))
    }

    func testListeningStaysPutThroughACheck() async throws {
        let station = makeStation()
        defer { station.close() }
        try await open(station, at: 222.8e6)
        station.listen(at: 223.1e6)
        let vfo = station.audio.demod.vfoFrequency
        _ = try finding(try await check(station, 223.1e6))
        XCTAssertEqual(station.audio.demod.vfoFrequency, vfo)
        XCTAssertEqual(station.displayedSettings?.centerFrequencyHz, 222.8e6)
    }

    /// Nothing on the input: only what the receiver makes.
    func testBirdieHunt() async throws {
        let station = makeStation(SimulatedEmitter.clockScene.filter { $0.falseMultiple != nil } + [
            SimulatedEmitter(name: "steady", frequencyHz: 224e6, levelDBFS: -40),
            SimulatedEmitter(name: "fixed", frequencyHz: -300_000, levelDBFS: -40, falseMultiple: 0),
        ])
        defer { station.close() }
        try await open(station, at: 222.8e6)
        station.signalCheck.startHunt(222e6 ... 227e6)
        XCTAssertTrue(station.signalCheck.isHunting)
        await station.signalCheck.finish()
        let hunt = try XCTUnwrap(station.signalCheck.hunt)
        XCTAssertTrue(hunt.finished, hunt.problem ?? "")
        XCTAssertNil(hunt.problem)
        XCTAssertEqual(station.displayedSettings?.centerFrequencyHz, 222.8e6)
        XCTAssertEqual(hunt.result.patterns.map(\.multiple), [7])
        XCTAssertEqual(hunt.result.steady.count, 1)
        XCTAssertEqual(hunt.result.steady.first?.frequency ?? 0, 224e6, accuracy: 50)
        XCTAssertGreaterThan(hunt.result.fixed, 0)
        XCTAssertTrue(station.interference.patterns.isEmpty, "nothing is kept without asking")

        station.signalCheck.saveHunt()
        XCTAssertEqual(station.interference.patterns.count, 1)
        try await tune(station, 224.3e6)
        for _ in 0 ..< 100 where station.interference.madeLines.isEmpty || station.interference.madeLinesCenter != 224.3e6 {
            await station.interference.step()
            try await Task.sleep(for: .milliseconds(100))
        }
        let steady = station.interference.madeLines.filter { $0.pattern == nil }
        XCTAssertEqual(steady.count, 1)
        XCTAssertEqual(steady.first?.frequency ?? 0, 224e6, accuracy: 100)

        // Stopped half way: back where it was, and nothing saved by itself.
        station.signalCheck.startHunt(150e6 ... 200e6)
        try await wait { station.displayedSettings?.centerFrequencyHz != 224.3e6 }
        XCTAssertEqual(station.selfTest.unavailableReason, "Stop the birdie hunt first.")
        station.signalCheck.cancel()
        XCTAssertNil(station.selfTest.unavailableReason)
        XCTAssertEqual(station.displayedSettings?.centerFrequencyHz, 224.3e6)
        XCTAssertEqual(station.signalCheck.hunt?.finished, false)
    }

    func testHuntSteps() async throws {
        let centers = BirdieHunt.centers(100e6 ... 110e6, limits: 1e3 ... 2e9, usableWidth: 1.5e6)
        XCTAssertEqual(centers.first, 100.6e6)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(centers.last) + 0.75e6, 110e6)
        for (a, b) in zip(centers, centers.dropFirst()) { XCTAssertLessThanOrEqual(b - a, 1.2e6 + 1) }
        XCTAssertTrue(BirdieHunt.centers(100e6 ... 110e6, limits: 1e3 ... 30e6, usableWidth: 1.5e6).isEmpty)
    }

    func testReceiverFollowsListenSitsOutACheck() async throws {
        let station = makeStation()
        defer {
            // Saved in the shared defaults: later tests expect it off.
            station.listenZoom.receiverFollowsListen = false
            station.close()
        }
        try await open(station, at: 222.8e6)
        station.listenZoom.receiverFollowsListen = true
        station.listen(at: 223.1e6)
        let vfo = station.audio.demod.vfoFrequency
        let center = try XCTUnwrap(station.displayedSettings?.centerFrequencyHz)
        let marker = station.placeSpectrumMarker(frequency: 223.1e6)
        station.signalCheck.check(marker: marker.id)
        var moved = Set<Double>()
        while station.signalCheck.isRunning {
            moved.insert(station.audio.demod.vfoFrequency)
            try await Task.sleep(for: .milliseconds(5))
        }
        _ = try finding(try XCTUnwrap(station.signalCheck.outcome))
        XCTAssertEqual(moved, [vfo])
        // Check Signal's retunes neither carry Listen along nor bring a
        // retune of their own; the receiver goes back where it was.
        XCTAssertEqual(station.audio.demod.vfoFrequency, vfo)
        XCTAssertEqual(station.displayedSettings?.centerFrequencyHz, center)
    }

    func testNeedsAReceiver() async throws {
        let station = makeStation()
        let marker = station.placeMarker(MeasureMarker(frequency: 1e6))
        station.signalCheck.check(marker: marker.id)
        XCTAssertEqual(station.signalCheck.outcome, .stopped(SignalCheckController.Obstacle.noReceiver.text))
    }

    /// The way done by hand: mark, retune, mark again.
    func testTwoMarksFromDifferentTunings() async throws {
        let station = makeStation()
        defer { station.close() }
        try await open(station, at: 222.8e6)
        let first = station.placeSpectrumMarker(frequency: 222.4e6)
        XCTAssertEqual(first.tuning?.centerHz, 222.8e6)
        let near = station.placeSpectrumMarker(frequency: 222.5e6)
        XCTAssertNil(station.movement(from: first, to: near), "one tuning says nothing")
        try await tune(station, 222.9e6)
        let second = station.placeSpectrumMarker(frequency: 223.2e6)
        let movement = try XCTUnwrap(station.movement(from: first, to: second))
        XCTAssertEqual(movement.verdict?.isFalse, true)
        XCTAssertTrue(movement.verdict?.explanation.contains("65 × 24 MHz") == true, movement.verdict?.explanation ?? "")
        let odd = station.placeSpectrumMarker(frequency: 222.45e6)
        XCTAssertNil(try XCTUnwrap(station.movement(from: first, to: odd)).verdict, "half a multiple")
        // Marks from tunings that don't overlap are two signals.
        let far = MeasureMarker(frequency: 9.914863e6, tuning: MarkerTuning(centerHz: 9.982051e6, sampleRateHz: 2e6, resolutionHz: 244))
        XCTAssertNil(station.movement(from: first, to: far))
        // A typed frequency isn't a sighting.
        station.setMarkerFrequency(id: second.id, to: 223.1e6)
        XCTAssertNil(station.marker(id: second.id)?.tuning)
    }

    func testMarkerTuningInAnalysisFiles() async throws {
        let old = #"{"frequencyHz": 7074000, "name": "FT8", "pinned": true}"#
        let marker = try JSONDecoder().decode(AnalysisSession.Marker.self, from: Data(old.utf8))
        XCTAssertNil(marker.tuning)
        XCTAssertTrue(marker.locked)
        let new = AnalysisSession.Marker(name: "A", frequencyHz: 1, locked: false,
                                         tuning: MarkerTuning(centerHz: 2, sampleRateHz: 3, resolutionHz: 4))
        XCTAssertEqual(try JSONDecoder().decode(AnalysisSession.Marker.self, from: JSONEncoder().encode(new)), new)
    }
}

/// A simulated receiver whose samples arrive late, as on a busy computer.
private struct LateDriver: ReceiverDriver {
    let name = "Simulated"
    let inner = SimulatedReceiverDriver(emitters: SimulatedEmitter.clockScene)
    var unavailableReason: String? { nil }
    func devices() throws -> [ReceiverDeviceInfo] { try inner.devices() }
    func open(_ device: ReceiverDeviceInfo, settings: [ReceiverSettings], profile: ReceiverProfile?) throws -> any ReceiverSource {
        LateReceiver(inner: try inner.open(device, settings: settings, profile: profile))
    }
}

private final class LateReceiver: ReceiverSource, @unchecked Sendable {
    let inner: any ReceiverSource
    init(inner: any ReceiverSource) { self.inner = inner }

    var profile: ReceiverProfile { inner.profile }
    var info: SignalSourceInfo { inner.info }
    var state: ReceiverState { inner.state }
    var channelSettings: [ReceiverSettings] { inner.channelSettings }
    func apply(_ settings: [ReceiverSettings]) throws { try inner.apply(settings) }
    func stop() { inner.stop() }
    func close() { inner.close() }

    func makeBlockStream() -> AsyncStream<IQBlock> {
        let blocks = inner.makeBlockStream()
        let (waiting, put) = AsyncStream<(IQBlock, ContinuousClock.Instant)>.makeStream()
        Task.detached {
            for await block in blocks { put.yield((block, .now + .milliseconds(500))) }
            put.finish()
        }
        return AsyncStream { continuation in
            let task = Task.detached {
                for await (block, due) in waiting {
                    try? await Task.sleep(until: due, clock: .continuous)
                    continuation.yield(block)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
#endif

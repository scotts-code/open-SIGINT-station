// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import SIGINTCore
import SIGINTDetect
import SIGINTStation
import SIGINTSynthesis
@testable import SIGINTUI
import XCTest

@MainActor
final class ChirpControllerTests: XCTestCase {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("chirps-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// One 100 kHz/s sounder crossing 9.75 to 10.25 MHz from second 2.
    private static func scene(offset: Double = 0) -> SynthScene {
        SynthScene(sampleRate: 500_000, centerFrequencyHz: 10e6 + offset, duration: 8, noisePowerDBFS: -40, emitters: [
            .sweep(SweepSpec(id: "sounder", startOffsetHz: -240_000, stopOffsetHz: 240_000, repetitionHz: 1 / 4.8, level: .snr(-15),
                             startTime: 2, endTime: 6.8)),
        ])
    }

    private static func sighting(_ minute: Double) -> ChirpSighting {
        ChirpSighting(zeroTime: 1_800_000_000 + minute * 60 + 7, rate: 100_000, lowestHz: 5.05e6, highestHz: 8.1e6, lowestIsLimit: true,
                      highestIsLimit: false, snrDB: 3.2, score: 20)
    }

    func testEngineTimesAChirpFromTheLiveBuffer() async throws {
        let scene = Self.scene()
        var stream = try SceneStream(scene: scene)
        let capture = SourceEngine(rollingSeconds: 20)
        let engine = ChirpEngine()
        let t0 = 1_800_000_000.0
        var index = 0
        var sightings: [ChirpSighting] = []
        var log = ChirpLog()
        func feed(_ samples: [Float], center: Double) async {
            capture.ingest(IQBlock(samples: samples, sampleRate: scene.sampleRate, centerFrequency: center, startIndex: index))
            index += samples.count / 2
            // The clock is read up to 60 ms after the samples arrive.
            let late = Double(index / 65_536 % 4) * 0.02
            let result = await engine.step(capture: capture, channel: 0, settings: ChirpFinderSettings(searchOtherRates: false),
                                           usableHalfWidth: nil, now: t0 + Double(index) / scene.sampleRate + late)
            sightings += result.sightings
            for stretch in result.listened { log.listened(stretch) }
            XCTAssertNil(result.problem)
        }
        while index < 3_000_000, let block = stream.next(maxSamples: 65_536) { await feed(block, center: 10e6) }
        XCTAssertEqual(sightings, [], "still on its way up")
        // A retune ends the search: what was heard is reported.
        await feed([Float](repeating: 0.001, count: 131_072), center: 11e6)
        XCTAssertEqual(sightings.count, 1)
        let chirp = try XCTUnwrap(sightings.first)
        XCTAssertEqual(chirp.time(atHz: 9.76e6), t0 + 2, accuracy: 0.03)
        XCTAssertEqual(log.listening.map(\.lowHz), [9.775e6, 10.775e6], "one for each tuning")
        let stretch = try XCTUnwrap(log.listening.first)
        XCTAssertEqual(stretch.end - stretch.start, 5.9, accuracy: 0.2)
        XCTAssertTrue(chirp.highestIsLimit)
    }

    /// A block's worth of samples lost by the receiver in mid-sweep doesn't
    /// move what comes after it, so the sweep is still followed.
    func testLostSamplesDoNotBreakASweep() async throws {
        let scene = Self.scene()
        var stream = try SceneStream(scene: scene)
        let capture = SourceEngine(rollingSeconds: 20)
        let engine = ChirpEngine()
        var index = 0
        var sightings: [ChirpSighting] = []
        func step() async {
            sightings += await engine.step(capture: capture, channel: 0, settings: ChirpFinderSettings(searchOtherRates: false),
                                           usableHalfWidth: nil, now: Double(index) / scene.sampleRate).sightings
        }
        while index < 3_000_000, let block = stream.next(maxSamples: 65_536) {
            // The first one starts the search; one at second 4.2 is lost.
            if index / 65_536 != 32 {
                capture.ingest(IQBlock(samples: block, sampleRate: scene.sampleRate, centerFrequency: 10e6, startIndex: index))
            }
            index += block.count / 2
            await step()
        }
        capture.ingest(IQBlock(samples: [Float](repeating: 0.001, count: 131_072), sampleRate: scene.sampleRate, centerFrequency: 11e6,
                               startIndex: index))
        index += 65_536
        await step()
        XCTAssertEqual(sightings.count, 1)
        XCTAssertEqual(sightings.first?.time(atHz: 9.76e6) ?? 0, 2, accuracy: 0.03)
    }

    /// Samples that came in after the last look and before a retune are
    /// searched too.
    func testSamplesJustBeforeARetuneAreSearched() async {
        let capture = SourceEngine(rollingSeconds: 20), engine = ChirpEngine()
        let rate = 500_000.0, second = [Float](repeating: 0.001, count: 1_000_000)
        func ingest(_ at: Int, center: Double) {
            capture.ingest(IQBlock(samples: second, sampleRate: rate, centerFrequency: center, startIndex: at * 500_000))
        }
        func step(_ now: Double) async -> ChirpEngine.StepResult {
            await engine.step(capture: capture, channel: 0, settings: ChirpFinderSettings(searchOtherRates: false), usableHalfWidth: nil, now: now)
        }
        ingest(0, center: 10e6)
        _ = await step(1)
        ingest(1, center: 10e6)
        ingest(2, center: 10e6)
        ingest(3, center: 11e6)
        let listened = await step(4).listened
        XCTAssertEqual(listened.map(\.lowHz), [9.775e6, 10.775e6])
        XCTAssertEqual(listened.map { $0.end - $0.start }, [2, 1], "seconds on each tuning")
    }

    /// A step ends also when the receiver is retuned meanwhile and its
    /// samples come in faster than this computer searches them.
    func testAStepEndsWhenRetunedMeanwhile() async {
        let capture = SourceEngine(rollingSeconds: 20), engine = ChirpEngine()
        let samples = [Float](repeating: 0.001, count: 200_000)
        func ingest(_ at: Int, center: Double) {
            capture.ingest(IQBlock(samples: samples, sampleRate: 500_000, centerFrequency: center, startIndex: at * 100_000))
        }
        func step() async -> ChirpEngine.StepResult {
            await engine.step(capture: capture, channel: 0, settings: ChirpFinderSettings(searchOtherRates: false), usableHalfWidth: nil, now: 1)
        }
        ingest(0, center: 10e6)
        _ = await step()
        for i in 1 ..< 40 { ingest(i, center: 10e6) }
        let long = Task { await step() }
        // Retuned while the eight seconds above are searched.
        try? await Task.sleep(for: .milliseconds(5))
        let done = Flag()
        let waiting = Task { _ = await long.value; done.set() }
        let deadline = Date().addingTimeInterval(10)
        var at = 40
        while !done.isSet, Date() < deadline {
            ingest(at, center: 11e6)
            at += 1
            await Task.yield()
        }
        XCTAssertTrue(done.isSet, "the step went on with samples that came in after it began")
        await waiting.value
    }

    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        var isSet: Bool { lock.withLock { value } }
        func set() { lock.withLock { value = true } }
    }

    func testRecordingSearch() async throws {
        let directory = try folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("sounder")
        try SynthRenderer.write(Self.scene(), to: url, options: SynthWriteOptions(startDate: Date(timeIntervalSince1970: 1_800_000_000)))
        let result = try ChirpRecordingSearch.run(url: url.appendingPathExtension("sigmf-meta"),
                                                  settings: ChirpFinderSettings(searchOtherRates: false)) { _ in }
        XCTAssertTrue(result.hasTime)
        XCTAssertEqual(result.log.sightings.count, 1)
        XCTAssertEqual(result.log.sightings.first?.time(atHz: 9.76e6) ?? 0, 1_800_000_002, accuracy: 0.005)
        XCTAssertEqual(result.log.listening.count, 1)
    }

    func testLogIsKeptAndSorted() async throws {
        let directory = try folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let controller = ChirpController(directory: directory)
        XCTAssertFalse(controller.settings.live, "off until turned on")
        controller.apply(ChirpEngine.StepResult(sightings: [Self.sighting(10)]))
        controller.apply(ChirpEngine.StepResult(sightings: [Self.sighting(0), Self.sighting(5)]))
        XCTAssertEqual(controller.log.sightings.map(\.zeroTime), [0, 5, 10].map { Self.sighting($0).zeroTime })
        XCTAssertEqual(controller.sounders.map(\.repeatMinutes), [5])
        XCTAssertEqual(controller.shownSightings.first, Self.sighting(10), "newest first")
        XCTAssertNil(controller.addRate(kHzPerSecond: 80))
        XCTAssertNotNil(controller.addRate(kHzPerSecond: 0))
        // The log is written off the main actor.
        await controller.finishSaving()
        let again = ChirpController(directory: directory)
        XCTAssertEqual(again.log, controller.log)
        XCTAssertEqual(again.sounders, controller.sounders)
        XCTAssertTrue(again.settings.finder.rates.contains(80_000))
    }

    func testSavesLandInOrder() async throws {
        let directory = try folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        for round in 0 ..< 20 {
            let controller = ChirpController(directory: directory)
            controller.clearLog()
            for i in 0 ..< 10 { controller.apply(ChirpEngine.StepResult(sightings: [Self.sighting(Double(i))])) }
            await controller.finishSaving()
            XCTAssertEqual(ChirpController(directory: directory).log.sightings.count, 10, "round \(round)")
        }
    }

    func testListeningStretchesJoin() async {
        var log = ChirpLog()
        log.listened(ChirpListening(start: 0, end: 1, lowHz: 1, highHz: 2))
        log.listened(ChirpListening(start: 1.05, end: 2, lowHz: 1, highHz: 2))
        XCTAssertEqual(log.listening, [ChirpListening(start: 0, end: 2, lowHz: 1, highHz: 2)])
        log.listened(ChirpListening(start: 2, end: 3, lowHz: 5, highHz: 6))
        log.listened(ChirpListening(start: 60, end: 61, lowHz: 5, highHz: 6))
        XCTAssertEqual(log.listening.count, 3)
    }

    func testTextAndCSV() async {
        let s = Self.sighting(0)
        XCTAssertEqual(ChirpFormat.heard(s), "≤ 5.05 to 8.10 MHz")
        XCTAssertEqual(ChirpFormat.rate(100_000), "100 kHz/s")
        XCTAssertEqual(ChirpFormat.rate(500_008.4), "500 kHz/s")
        XCTAssertEqual(ChirpFormat.rate(80_270), "80.3 kHz/s")
        XCTAssertEqual(ChirpFormat.offset(178.54), "2:58.5")
        XCTAssertEqual(ChirpFormat.offset(59.97), "1:00.0")
        let controller = ChirpController(directory: nil)
        controller.apply(ChirpEngine.StepResult(sightings: [s]))
        let lines = controller.csv().split(separator: "\n")
        XCTAssertEqual(lines.count, 2)
        XCTAssertEqual(lines[0].split(separator: ",").count, 9)
        XCTAssertTrue(lines[1].hasSuffix("100000.0,5050000,1,8100000,0,3.2,20.0"), String(lines[1]))
        controller.clearLog()
        XCTAssertEqual(controller.shownSightings, [])
    }
}
#endif

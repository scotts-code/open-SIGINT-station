// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import SIGINTCore
@testable import SIGINTDisplay
@testable import SIGINTOperations
import SIGINTProfiles
import SIGINTSources
import SIGINTStation
import XCTest

/// Events and carriers on a stand-in station: no receiver, no window.
@MainActor
final class DetectionRunnerTests: XCTestCase {
    private nonisolated static let rate = 48_000.0
    private nonisolated static let center = 10e6
    private nonisolated static let tone = 10.005e6
    private nonisolated static let start = 800_000_000.0

    /// A steady tone, held from sample 0 up to `end`.
    private struct Tone: BufferedSignal {
        var end: Int
        var center = DetectionRunnerTests.center

        func sampleRange(channel: Int) -> Range<Int>? { end > 0 ? 0 ..< end : nil }

        func slice(channel: Int, range: Range<Int>) -> RollingIQBuffer.Slice? {
            let held = range.clamped(to: 0 ..< end)
            guard !held.isEmpty else { return nil }
            let step = 2 * Double.pi * (DetectionRunnerTests.tone - DetectionRunnerTests.center) / DetectionRunnerTests.rate
            var samples = [Float]()
            samples.reserveCapacity(2 * held.count)
            for i in held {
                samples.append(Float(0.3 * cos(step * Double(i))))
                samples.append(Float(0.3 * sin(step * Double(i))))
            }
            return RollingIQBuffer.Slice(samples: samples, sampleRate: DetectionRunnerTests.rate, centerFrequency: center,
                                         startIndex: held.lowerBound, channel: channel, missingSamples: 0, tooOldSamples: 0, retuned: false)
        }

        func timeAnchor(channel: Int, near index: Int) -> TimeAnchor? { nil }
    }

    private final class Station: DetectionStation {
        var displayedChannel = 0
        var signal = Tone(end: 0)
        var bufferedSignal: any BufferedSignal { signal }
        var newestDetectionLine: DetectionLine?
        var oldestLineNumber: Int? = 0
        var playedSampleCount: Int?
        var scanRecordTag: CarrierScanContext?
        let directory: URL
        var changes: [(id: Int, measured: Bool)] = []
        var pictures: [ClosedRange<Double>] = []
        var logged: [String] = []
        var problems: [String] = []
        var eventNumber = 0

        init(directory: URL) { self.directory = directory }

        func carrierChanged(_ carrier: TrackedCarrier, measured: Bool) { changes.append((carrier.id, measured)) }
        func recordingContext(sampleRate: Double) -> RecordingContext {
            RecordingContext(receiver: .conservativeDefault(sampleRate: sampleRate),
                             settings: ReceiverSettings(sampleRate: sampleRate, centerFrequencyHz: signal.center))
        }
        func newEventURL(prefix: String) throws -> URL {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            eventNumber += 1
            return directory.appendingPathComponent("\(prefix)_\(eventNumber)")
        }
        var carrierDataDirectory: URL { directory.appendingPathComponent("Carriers") }
        func checkSaveFolder() {}
        func waterfallPicture(frequency: ClosedRange<Double>, time: ClosedRange<Double>) -> Data? {
            pictures.append(frequency)
            return Data([1])
        }
        func log(_ text: String) { logged.append(text) }
        func showDetectionProblem(_ text: String) { problems.append(text) }
    }

    private var directory: URL!
    private var station: Station!
    private var runner: DetectionRunner!
    private var line = 0

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        station = Station(directory: directory)
        runner = makeRunner()
        line = 0
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func makeRunner() -> DetectionRunner {
        let runner = DetectionRunner(log: CarrierLogStore(directory: directory.appendingPathComponent("Log")),
                                     memory: CarrierMemoryStore(directory: directory.appendingPathComponent("Memory")))
        runner.station = station
        runner.now = { Date(timeIntervalSinceReferenceDate: Self.start) }
        return runner
    }

    /// Ten lines a second, with the tone in them when `on`, and the samples
    /// that go with them.
    private func feed(seconds: Double, on: Bool) {
        var state: UInt64 = 7
        for _ in 0 ..< Int(seconds * 10) {
            line += 1
            var level = [Float](repeating: -100, count: 2_048)
            for i in level.indices {
                state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                level[i] += Float(Double(state >> 11) / Double(1 << 53)) * 6 - 3
            }
            let bin = 1_024 + Int((Self.tone - Self.center) / Self.rate * 2_048)
            if on { for i in bin - 1 ... bin + 1 { level[i] = -60 } }
            let time = Self.start + Double(line) * 0.1
            station.signal.end = line * Int(Self.rate / 10)
            station.newestDetectionLine = DetectionLine(number: line, time: time, sampleIndex: station.signal.end, sampleRate: Self.rate)
            runner.receive(LineAnalysis.Line(powerDB: level, number: line, time: time, sampleIndex: station.signal.end, channel: 0,
                                             centerFrequency: Self.center, sampleRate: Self.rate, linesPerSecond: 10,
                                             usableFraction: nil, detect: false, inventory: true))
        }
        runner.settle()
    }

    private func wait(_ what: String, until condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(60)
        while !condition() {
            guard Date() < deadline else { return XCTFail("timed out: " + what) }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private func event(from first: Int, to last: Int, open: Bool = true) -> SpectrumEvent {
        SpectrumEvent(id: 1, kind: .impulse, channel: 0, startTime: Self.start, endTime: Self.start + 1, firstLine: 1, lastLine: 2,
                      firstSample: first, lastSample: last, sampleRate: Self.rate, frequency: 9.98e6 ... 10.02e6, peakExcessDB: 10,
                      peakLevelDB: -50, isOpen: open, bursts: nil)
    }

    func testACarrierIsListedMeasuredLoggedAndSavedByARule() async throws {
        var settings = DetectionSettings()
        var rule = CarrierSaveRule()
        rule.name = "steady"
        rule.modulations = [.carrier]
        settings.carrierSaveRules = [rule]
        runner.apply(settings)
        station.scanRecordTag = CarrierScanContext(scan: UUID(), step: 2, pass: 1, revisit: false)

        feed(seconds: 3, on: true)
        let carrier = try XCTUnwrap(runner.carriers.first)
        XCTAssertEqual(carrier.centerFrequency, Self.tone, accuracy: 200)
        XCTAssertEqual(runner.recentRecords.map(\.kind), [.on])
        XCTAssertEqual(runner.recentRecords.first?.scan, station.scanRecordTag)
        try await wait("the measurement") { runner.carrierInfo[carrier.id]?.estimate != nil }
        XCTAssertEqual(runner.carrierInfo[carrier.id]?.estimate?.modulation, .carrier)
        XCTAssertEqual(runner.carrierInfo[carrier.id]?.user, "A")
        XCTAssertEqual(station.changes.map(\.measured), [false, true])

        // The rule asked for its data, which waits for one more second.
        runner.runSaves()
        XCTAssertEqual(runner.pendingCarrierSaves.count, 1)
        feed(seconds: 1.1, on: true)
        runner.runSaves()
        XCTAssertTrue(runner.pendingCarrierSaves.isEmpty)
        try await wait("the files") { runner.carrierInfo[carrier.id]?.saved != nil }
        let base = try XCTUnwrap(runner.carrierInfo[carrier.id]?.saved)
        XCTAssertTrue(FileManager.default.fileExists(atPath: base.path + ".sigmf-data"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: base.appendingPathExtension("png").path))
        XCTAssertEqual(station.pictures.count, 1)
        XCTAssertEqual(runner.carrierSaveCount, 1)
        XCTAssertEqual(station.problems, [])

        // Closing ends it, in the log too, on disk as in memory.
        runner.endSession()
        XCTAssertTrue(runner.carriers.isEmpty)
        XCTAssertEqual(runner.recentRecords.map(\.kind), [.on, .off])
        XCTAssertEqual(runner.log.load(from: Self.start, to: Self.start + 60).map(\.kind), [.on, .off])
    }

    func testAnEventIsSavedOnceTheSecondsAfterItArrived() async throws {
        runner.apply({ var s = DetectionSettings(); s.saveEvents = true; return s }())
        let rate = Int(Self.rate)
        station.signal.end = 5 * rate
        station.newestDetectionLine = DetectionLine(number: 50, time: Self.start + 5, sampleIndex: 5 * rate, sampleRate: Self.rate)
        runner.scheduleSave(of: event(from: 4 * rate, to: 4 * rate + 100))
        // Still going on: the same save grows, and its end doesn't start another.
        runner.scheduleSave(of: event(from: 4 * rate, to: 5 * rate, open: false))
        XCTAssertEqual(runner.pendingEventSaves.map(\.samples), [2 * rate ..< 7 * rate])
        runner.runSaves()
        XCTAssertEqual(runner.pendingEventSaves.count, 1)

        station.signal.end = 7 * rate
        station.newestDetectionLine = DetectionLine(number: 70, time: Self.start + 7, sampleIndex: 7 * rate, sampleRate: Self.rate)
        runner.runSaves()
        try await wait("the file") { runner.eventSaveCount == 1 }
        let url = try XCTUnwrap(runner.lastEventSave)
        XCTAssertEqual(url.lastPathComponent, "event-impulse_1")
        let recording = try SigMFRecording(url: url.appendingPathExtension("sigmf-meta"))
        XCTAssertEqual(recording.sampleCount, 5 * rate)
        XCTAssertEqual(try XCTUnwrap(recording.metadata.startDate).timeIntervalSinceReferenceDate, Self.start + 2, accuracy: 0.01)
    }

    func testAPrivateBandIsNotedAndNotSaved() async throws {
        let band = try XCTUnwrap(PrivacyPolicy.usDefault.blockedBands.first)
        station.signal = Tone(end: 480_000, center: (band.lowerHz + band.upperHz) / 2)
        runner.scheduleSave(of: event(from: 200_000, to: 210_000))
        runner.runSaves()
        try await wait("the note") { !station.logged.isEmpty }
        XCTAssertTrue(station.logged[0].hasPrefix("Event not auto-saved."), station.logged[0])
        XCTAssertEqual(station.problems, [])
        XCTAssertEqual(runner.eventSaveCount, 0)
    }

    func testANewSessionDropsWaitingSavesAndEndsCarriers() throws {
        feed(seconds: 3, on: true)
        let carrier = try XCTUnwrap(runner.carriers.first)
        runner.requestSave(of: carrier, iq: true, image: false, label: "saved")
        runner.scheduleSave(of: event(from: 100_000, to: 110_000))
        XCTAssertEqual(runner.pendingCarrierSaves.count, 1)
        XCTAssertEqual(runner.pendingEventSaves.count, 1)
        // Asked for twice, saved once.
        runner.requestSave(of: carrier, iq: true, image: false, label: "saved")
        XCTAssertEqual(runner.pendingCarrierSaves.count, 1)

        runner.beginSession(memoryKey: nil)
        XCTAssertTrue(runner.pendingCarrierSaves.isEmpty)
        XCTAssertTrue(runner.pendingEventSaves.isEmpty)
        XCTAssertTrue(runner.carriers.isEmpty)
        XCTAssertEqual(runner.recentRecords.last?.kind, .off)
    }

    func testAStormOfEventsStopsAtTheHourlyLimit() {
        station.signal.end = 480_000
        runner.eventSaveTimes = Array(repeating: Self.start - 60, count: DetectionSettings.maximumSavesPerHour - 1)
        runner.scheduleSave(of: event(from: 100_000, to: 110_000))
        runner.scheduleSave(of: event(from: 350_000, to: 360_000))
        XCTAssertEqual(runner.pendingEventSaves.count, 2)
        runner.runSaves()
        XCTAssertEqual(station.eventNumber, 1)
        XCTAssertEqual(runner.eventSaveTimes.count, DetectionSettings.maximumSavesPerHour)
    }

    func testTheStorageLimitOnlyDeletesCarrierFiles() async throws {
        runner.apply({ var s = DetectionSettings(); s.carrierStorageLimitMB = 1; return s }())
        let folder = station.carrierDataDirectory
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let old = folder.appendingPathComponent("carrier_old.sigmf-data"), own = folder.appendingPathComponent("notes.txt")
        for (url, age) in [(old, 200.0), (own, 300.0)] {
            try Data(count: 1_100_000).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -age)], ofItemAtPath: url.path)
        }
        feed(seconds: 3, on: true)
        runner.requestSave(of: try XCTUnwrap(runner.carriers.first), iq: false, image: true, label: "saved")
        runner.runSaves()
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: own.path))
    }

    func testCarriersAreRememberedPerReceiver() throws {
        runner.beginSession(memoryKey: "one")
        feed(seconds: 3, on: true)
        let slot = try XCTUnwrap(runner.carriers.first).slotID
        runner.beginSession(memoryKey: "two")
        XCTAssertTrue(runner.slots.isEmpty)

        let next = makeRunner()
        next.beginSession(memoryKey: "one")
        XCTAssertEqual(Array(next.slots.keys), [slot])
        next.forgetMemory()
        XCTAssertTrue(next.slots.isEmpty)
    }
}
#endif

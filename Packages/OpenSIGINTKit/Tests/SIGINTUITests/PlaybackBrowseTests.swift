// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import SIGINTCore
import SIGINTDisplay
import SIGINTSources
import SIGINTStation
@testable import SIGINTUI
import XCTest

/// Dragging the playback slider shows the place it is at, drawn from the file.
@MainActor
final class PlaybackBrowseTests: XCTestCase {
    private static let rate = 48_000.0
    private static let center = 10e6
    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: directory) }

    /// The tone's frequency tells the second it was recorded in.
    private static func tone(atSecond second: Int) -> Double { Double(second % 40 - 20) * 1_000 }

    private func write(seconds: Int) throws -> URL {
        var metadata = SigMFMetadata()
        metadata.version = SigMFMetadata.specVersion
        metadata.datatypeString = "cf32_le"
        metadata.sampleRate = Self.rate
        metadata.captures = [["core:sample_start": .int(0), "core:frequency": .double(Self.center), "core:datetime": "2026-06-01T12:00:00Z"]]
        var samples: [Float] = []
        samples.reserveCapacity(2 * seconds * Int(Self.rate))
        for second in 0 ..< seconds {
            let step = 2 * Double.pi * Self.tone(atSecond: second) / Self.rate
            for n in 0 ..< Int(Self.rate) {
                samples.append(Float(0.3 * cos(step * Double(n))) + Float.random(in: -0.001 ... 0.001))
                samples.append(Float(0.3 * sin(step * Double(n))) + Float.random(in: -0.001 ... 0.001))
            }
        }
        let base = directory.appendingPathComponent("browse")
        try metadata.encoded().write(to: base.appendingPathExtension("sigmf-meta"))
        try samples.withUnsafeBytes { try Data($0).write(to: base.appendingPathExtension("sigmf-data")) }
        return base.appendingPathExtension("sigmf-meta")
    }

    private func open(seconds: Int) throws -> StationController {
        let url = try write(seconds: seconds)
        let controller = StationController(drivers: [], profileDirectory: directory.appendingPathComponent("Profiles"),
                                           recordingsDirectory: directory.appendingPathComponent("Recordings"), historyRows: 64,
                                           sessionURL: directory.appendingPathComponent("session.json"))
        controller.openRecording(url: url)
        XCTAssertNil(controller.errorMessage)
        return controller
    }

    private func wait(_ what: String, seconds: Double = 30, until done: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while !done() {
            guard Date() < deadline else {
                XCTFail("waited for: \(what)")
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    private func strongest(_ levels: [Float]) -> Double {
        let bin = levels.indices.max { levels[$0] < levels[$1] } ?? 0
        return (Double(bin) / Double(levels.count) - 0.5) * Self.rate
    }

    /// Every line on screen shows the tone of the second it says it is from.
    /// Lines over the change of a second, as long as an FFT, are left out.
    private func checkPicture(_ controller: StationController, _ numbers: ClosedRange<Int>, file: StaticString = #filePath, line: UInt = #line) throws {
        for number in numbers {
            let held = try XCTUnwrap(controller.displayHistory.line(number: number), file: file, line: line)
            let end = Double(held.sampleIndex) / Self.rate
            let place = end.truncatingRemainder(dividingBy: 1)
            guard place > 0.3 else { continue }
            XCTAssertEqual(strongest(held.levels.map(Float.init)), Self.tone(atSecond: Int(end)), accuracy: 30, "line \(number) at \(end) s", file: file, line: line)
        }
    }

    private func isDone(_ controller: StationController) -> Bool {
        guard let browse = controller.browse, let newest = controller.displayHistory.newestNumber else { return false }
        return browse.work == nil && newest >= 0
    }

    func testThePictureFollowsTheSliderWhilePaused() async throws {
        let controller = try open(seconds: 60)
        defer { controller.close() }
        try await wait("first lines") { controller.displayHistory.count > 5 }
        controller.toggleFilePlayback()
        try await wait("pause") { controller.fileSource?.status.isPlaying == false }
        try await Task.sleep(for: .milliseconds(200))
        let before = controller.displayHistory.appendedCount
        let position = try XCTUnwrap(controller.fileSource).status.position

        controller.beginBrowsing()
        for second in [40.75, 12.5, 47.9] {
            controller.browse(toFraction: second / 60)
            try await wait("picture at \(second) s") { self.isDone(controller) }
            let newest = try XCTUnwrap(controller.displayHistory.newestNumber)
            let top = try XCTUnwrap(controller.displayHistory.line(number: newest))
            XCTAssertEqual(Double(top.sampleIndex) / Self.rate, second, accuracy: 0.05)
            XCTAssertEqual(strongest(controller.spectrum), Self.tone(atSecond: Int(second)), accuracy: 30)
            XCTAssertEqual(newest - before + 1, controller.linesOnScreen + 1)
            try checkPicture(controller, before ... newest)
            XCTAssertFalse(controller.timeTicks(height: 700, minimumSpacing: 1).isEmpty)
        }
        XCTAssertEqual(controller.fileSource?.status.position, position, "nothing plays while it is held")
        controller.endBrowsing()
        XCTAssertEqual(controller.fileProgress, 47.9 / 60, accuracy: 1e-6, "the slider stays where it was let go")
        try await wait("the move") { controller.browse == nil }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(controller.fileSource?.status.isPlaying, false)
        XCTAssertFalse(controller.isPlayingFile)
        XCTAssertEqual(controller.fileSource?.status.position, Int(47.9 * Self.rate))
        // The same picture, now part of the history, below it the lines from before.
        let newest = try XCTUnwrap(controller.displayHistory.newestNumber)
        try checkPicture(controller, before ... newest)
        XCTAssertEqual(strongest(controller.spectrum), Self.tone(atSecond: 47), accuracy: 30)
        XCTAssertNotEqual(controller.displayHistory.line(number: before)?.session, controller.displayHistory.line(number: before - 1)?.session)
        XCTAssertEqual(controller.playbackJumpLines, [before])
        XCTAssertTrue(controller.settingsChangeNotes[before]?.hasPrefix("recording moved ahead 48 s") ?? false, "\(controller.settingsChangeNotes)")

        // A box there has its raw signal, from the file: never played.
        XCTAssertEqual(controller.oldestLineWithIQ(), controller.displayHistory.oldestNumber)
        XCTAssertNil(controller.firstLineWithoutIQ())
        controller.selectRegion(fromLine: newest - 30, toLine: newest, frequencies: 9.99e6, 10.01e6)
        let box = try XCTUnwrap(controller.activeSelection)
        XCTAssertEqual(box.region.duration, Double(box.region.samples.count) / Self.rate, accuracy: 1e-6)
        XCTAssertEqual(controller.coverage(of: box.region).state, .full)
        let recording = try XCTUnwrap(controller.fileSource?.recording)
        let wanted = try SampleConverter.complexFloats(from: SigMFSampleReader(recording: recording)
            .readRaw(at: box.region.samples.lowerBound, count: box.region.samples.count), datatype: recording.datatype)
        let early = await controller.rawSignal(of: box.region)
        XCTAssertEqual(early?.slice.samples, wanted, "before the box has its copy")
        XCTAssertEqual(early?.slice.startIndex, box.region.samples.lowerBound)
        await controller.holdTask?.value
        let held = try XCTUnwrap(controller.activeSelection?.held)
        XCTAssertEqual(held.ring.indexRange, box.region.samples)
        XCTAssertEqual(held.ring.floats(box.region.samples).samples, wanted)
        let began = Date(timeIntervalSince1970: 1_780_315_200).timeIntervalSinceReferenceDate
        XCTAssertEqual(try XCTUnwrap(early).startTime, began + Double(box.region.samples.lowerBound) / Self.rate, accuracy: 0.001)
        let around = await controller.signalAround(box.region)
        // Decoders get up to 15 s around it, not past the file's ends.
        XCTAssertEqual(around?.indexRange, max(box.region.samples.lowerBound - Int(15 * Self.rate), 0)
            ..< min(box.region.samples.upperBound + Int(15 * Self.rate), recording.sampleCount))
        // Closed, the box still has it.
        controller.close()
        let after = await controller.rawSignal(of: box.region)
        XCTAssertEqual(after?.slice.samples, wanted)
    }

    /// The overview shows each second's tone at its place, highest frequency
    /// first, and says that it only samples the file.
    func testTheOverviewShowsTheWholeRecording() async throws {
        let controller = try open(seconds: 40)
        defer { controller.close() }
        try await wait("the overview") { controller.overview != nil }
        let overview = try XCTUnwrap(controller.overview)
        XCTAssertEqual(overview.rows.count, 32)
        let columns = try XCTUnwrap(overview.rows.first).count
        XCTAssertEqual(columns, 40 * 48_000 / 4_096)
        for second in [2, 11, 27, 38] {
            let column = Int((Double(second) + 0.5) / 40 * Double(columns))
            let strongest = try XCTUnwrap(overview.rows.indices.max { overview.rows[$0][column] < overview.rows[$1][column] })
            let expected = (Self.rate / 2 - Self.tone(atSecond: second)) / Self.rate * 32
            XCTAssertEqual(Double(strongest) + 0.5, expected, accuracy: 1, "second \(second)")
        }
        XCTAssertEqual(overview.title, "Overview")
        XCTAssertFalse(overview.help.contains("missing"))
        let few = try XCTUnwrap(RecordingOverview.make(of: XCTUnwrap(controller.fileSource).recording, columns: 10))
        XCTAssertEqual(few.fraction, 10 * 4 * 4_096 / 1_920_000, accuracy: 1e-9)
        XCTAssertEqual(few.title, "Overview: samples 9% of the file")
        XCTAssertTrue(few.help.contains("short bursts can be missing"))
        XCTAssertGreaterThan(few.levels.upperBound, few.levels.lowerBound + 20)
        controller.close()
        XCTAssertNil(controller.overview)
    }

    /// Reading part of a recording from its file, over the place where it
    /// starts over and over a retune.
    func testPartOfARecordingIsReadFromItsFile() throws {
        var metadata = SigMFMetadata()
        metadata.version = SigMFMetadata.specVersion
        metadata.datatypeString = "ci16_le"
        metadata.sampleRate = Self.rate
        metadata.captures = [["core:sample_start": .int(0), "core:frequency": .double(10e6), "core:datetime": "2026-06-01T12:00:00Z"],
                             ["core:sample_start": .int(700), "core:frequency": .double(11e6)]]
        let base = directory.appendingPathComponent("part")
        try metadata.encoded().write(to: base.appendingPathExtension("sigmf-meta"))
        let values = (0 ..< 2_000).map { Int16($0) }
        try values.withUnsafeBytes { try Data($0).write(to: base.appendingPathExtension("sigmf-data")) }
        let recording = try SigMFRecording(url: base.appendingPathExtension("sigmf-meta"))
        for folder in [nil, directory] {
            let ring = try XCTUnwrap(SampleRing.read(recording, 2_600 ..< 3_300, storage: .int16, inFileAt: folder))
            XCTAssertEqual(ring.isInFile, folder != nil)
            XCTAssertEqual(ring.indexRange, 2_600 ..< 3_300)
            let got = ring.floats(2_600 ..< 3_300).samples
            XCTAssertEqual(got, (2_600 ..< 3_300).flatMap { index -> [Float] in
                let place = index % 1_000
                return [Float(2 * place) / 32_768, Float(2 * place + 1) / 32_768]
            })
            XCTAssertEqual(ring.segments(in: 2_600 ..< 3_300).map(\.startIndex), [2_600, 2_700, 3_000])
            XCTAssertEqual(ring.segments(in: 2_600 ..< 3_300).map(\.centerFrequency), [10e6, 11e6, 10e6])
            XCTAssertEqual(ring.timeAnchor(atOrBefore: 2_999)?.sampleIndex, 2_000)
            XCTAssertEqual(ring.timeAnchor(atOrBefore: 3_299)?.sampleIndex, 3_000)
        }
        // Cut short since it was opened.
        try Data(count: 400).write(to: base.appendingPathExtension("sigmf-data"))
        XCTAssertNil(try SampleRing.read(recording, 50 ..< 300, storage: .int16))
    }

    func testPlayingCarriesOnFromWhereItIsLetGo() async throws {
        let controller = try open(seconds: 60)
        defer { controller.close() }
        try await wait("first lines") { controller.displayHistory.count > 5 }
        for second in [30.0, 10.0] {
            controller.beginBrowsing()
            XCTAssertTrue(controller.isPlayingFile || controller.browse?.playsOn == true)
            controller.browse(toFraction: (second + 5) / 60)
            try await Task.sleep(for: .milliseconds(20))
            controller.browse(toFraction: second / 60)
            controller.endBrowsing()
            try await wait("the move") { controller.browse == nil }
            let drawn = try XCTUnwrap(controller.displayHistory.newestNumber)
            let target = Int(second * Self.rate)
            try await wait("playing on") { (controller.displayHistory.newest?.sampleIndex ?? 0) > target + 24_000 }
            let top = try XCTUnwrap(controller.displayHistory.line(number: drawn)), next = try XCTUnwrap(controller.displayHistory.line(number: drawn + 1))
            XCTAssertEqual(top.session, next.session, "the lines played join the ones drawn")
            XCTAssertLessThanOrEqual(top.sampleIndex, target)
            XCTAssertGreaterThan(next.sampleIndex, target)
            XCTAssertLessThan(next.sampleIndex, target + 12_000)
            let newest = try XCTUnwrap(controller.displayHistory.newestNumber)
            try checkPicture(controller, drawn - 50 ... newest)
            var time = -Double.infinity
            for number in 0 ... newest {
                let line = try XCTUnwrap(controller.displayHistory.line(number: number))
                XCTAssertGreaterThanOrEqual(line.time, time)
                time = line.time
            }
        }
        XCTAssertEqual(controller.playbackJumpLines.count, 2)
        XCTAssertEqual(controller.droppedSamples, 0)
    }

    /// Picked up and let go, held through Space, moved to either end, and
    /// closed while held.
    func testTheEdges() async throws {
        let controller = try open(seconds: 10)
        try await wait("first lines") { controller.displayHistory.count > 5 }
        controller.beginBrowsing()
        controller.endBrowsing()
        XCTAssertNil(controller.browse)
        XCTAssertEqual(controller.fileSource?.status.isPlaying, true)
        XCTAssertTrue(controller.playbackJumpLines.isEmpty)

        controller.beginBrowsing()
        controller.toggleFilePlayback()
        controller.browse(toFraction: 0)
        controller.endBrowsing()
        try await wait("the start") { controller.browse == nil }
        XCTAssertEqual(controller.fileSource?.status.isPlaying, false)
        XCTAssertEqual(controller.fileSource?.status.position, 0)
        controller.toggleFilePlayback()
        try await wait("its first lines") { (controller.displayHistory.newest?.sampleIndex ?? .max) < 96_000 && controller.playbackJumpLines.count == 1 }

        controller.movePlayback(toFraction: 1)
        try await wait("the end") { controller.browse == nil }
        try await wait("the next time round") { (controller.displayHistory.newest?.sampleIndex ?? 0) > 490_000 }

        let count = controller.displayHistory.count
        controller.beginBrowsing()
        controller.browse(toFraction: 0.5)
        try await wait("a picture") { self.isDone(controller) }
        controller.close()
        XCTAssertNil(controller.browse)
        XCTAssertGreaterThanOrEqual(controller.displayHistory.count, count, "the lines from before are back")
    }

    func testDraggingAboutNeverBreaksAnything() async throws {
        let controller = try open(seconds: 6)
        defer { controller.close() }
        controller.audio.enabled = true
        controller.audio.demod.vfoFrequency = 10.006e6
        let end = Date().addingTimeInterval(Double(ProcessInfo.processInfo.environment["JUMP_SECONDS"] ?? "") ?? 4)
        while Date() < end {
            controller.beginBrowsing()
            for _ in 0 ..< Int.random(in: 0 ... 12) {
                controller.browse(toFraction: Double.random(in: -0.1 ... 1.1))
                _ = controller.annotationBoxes()
                _ = controller.timeTicks(height: 400)
                _ = controller.firstLineWithoutIQ()
                controller.updateIntensityTrace()
                if Int.random(in: 0 ..< 10) == 0 { controller.toggleFilePlayback() }
                if Int.random(in: 0 ..< 10) == 0 { controller.zoomIn(at: 10.006e6) }
                if Int.random(in: 0 ..< 20) == 0 { controller.zoomToFullSpan() }
                try await Task.sleep(for: .milliseconds(Int.random(in: 0 ... 30)))
            }
            controller.endBrowsing()
            if Bool.random() { controller.movePlayback(toFraction: Double.random(in: 0 ... 1)) }
            if let newest = controller.displayHistory.newestNumber, Int.random(in: 0 ..< 3) == 0 {
                controller.selectRegion(fromLine: max(newest - 40, 0), toLine: newest, frequencies: 9.99e6, 10.01e6)
            }
            try await Task.sleep(for: .milliseconds(Int.random(in: 0 ... 300)))
        }
        try await wait("the last move") { controller.browse == nil }
        XCTAssertEqual(controller.droppedSamples, 0)
        XCTAssertGreaterThan(controller.displayHistory.count, 0)
    }

    /// Lines made from the file are the ones playing makes.
    func testLinesFromTheFileMatchTheOnesPlayed() async throws {
        let recording = try SigMFRecording(url: try write(seconds: 4))
        let samples = try SampleConverter.complexFloats(from: SigMFSampleReader(recording: recording).readRaw(at: 0, count: recording.sampleCount),
                                                        datatype: recording.datatype)
        for (size, visible) in [(1_024, nil), (4_096, 10.002e6 ... 10.004e6)] as [(Int, ClosedRange<Double>?)] {
            let config = SpectrumLineMaker.Config(fftSize: size, averaging: 0.5, rowsPerSecond: 30)
            let maker = SpectrumLineMaker(config: config), detail = ZoomDetailMaker()
            var played: [WaterfallRow] = []
            for start in stride(from: 0, to: recording.sampleCount, by: 960) {
                let block = IQBlock(samples: Array(samples[(2 * start) ..< (2 * (start + 960))]), sampleRate: Self.rate, centerFrequency: Self.center, startIndex: start)
                played += detail.addDetail(to: maker.process(block), block: block, visible: visible, config: config)
            }
            let lines = try XCTUnwrap(RecordingLines(recording: recording, config: config, visible: visible))
            let last = lines.line(endingBy: recording.sampleCount)
            XCTAssertEqual(last, 119)
            let sharp = try lines.sharp(0 ..< last + 1), quick = try lines.quick(Array(lines.firstLine ... last), whole: last)
            XCTAssertEqual(sharp.map(\.number), Array(lines.firstLine ... last))
            XCTAssertEqual(quick.map(\.number), sharp.map(\.number))
            XCTAssertEqual(quick.last?.full?.powerDB.count, size)
            // Away from the changes of tone, the strongest bin and its level agree.
            for line in sharp where (20 ... 28).contains(line.number % 30) {
                let near = try XCTUnwrap(played.min { abs($0.sampleIndex - line.row.end) < abs($1.sampleIndex - line.row.end) })
                XCTAssertLessThanOrEqual(abs(near.sampleIndex - line.row.end), 1_600)
                let levels = line.row.levels.map { DisplayHistory.level(byte: $0) }
                XCTAssertEqual(strongest(levels), strongest(near.powerDB), accuracy: 1)
                XCTAssertEqual(levels.max() ?? 0, near.powerDB.max() ?? 1, accuracy: 1.5)
                let noise = levels.sorted()[size / 2], playedNoise = near.powerDB.sorted()[size / 2]
                XCTAssertEqual(noise, playedNoise, accuracy: 2)
                XCTAssertEqual(line.row.detailSpan, near.detail?.span)
                XCTAssertEqual(line.row.detailSpan != nil, visible != nil)
            }
        }
    }
}
#endif

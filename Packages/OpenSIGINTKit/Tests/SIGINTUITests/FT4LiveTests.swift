// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import SIGINTCore
import SIGINTDecode
import SIGINTIdentify
import SIGINTMesh
import SIGINTOperations
import SIGINTSources
@testable import SIGINTUI
import XCTest

/// FT4 in the app: the plan, 7.5 s slots, boxes and the log.
@MainActor
final class FT4LiveTests: XCTestCase {
    private let rate = 48_000.0, dial = 14.080e6
    private var center: Double { dial + 10_000 }
    private let registry = DecoderRegistry.station(keyring: MeshtasticKeyring())

    /// Noise with two transmissions in slots one after the other.
    private func samples(seconds: Double = 17) throws -> [Float] {
        var iq = try FT8Scene.samples(rate: rate, centerHz: center, duration: seconds, signals: [])
        for (text, hz, start) in [("CQ K1ABC FN42", 1_000.0, 0.5), ("K1ABC W9XYZ -11", 1_030.0, 8.3)] {
            FT4Codec.add(try FT8Message.pack(text), to: &iq, sampleRate: rate, baseHz: dial + hz - center, startTime: start, amplitude: 1)
        }
        return iq
    }

    func testSettingsAndPlan() async throws {
        XCTAssertFalse(try JSONDecoder().decode(DecoderSettings.self, from: Data(#"{"ft8Live": true}"#.utf8)).ft4Live)
        var settings = DecoderSettings()
        settings.ft4Live = true
        XCTAssertTrue(settings.anyLive)
        XCTAssertTrue(try JSONDecoder().decode(DecoderSettings.self, from: JSONEncoder().encode(settings)).ft4Live)
        let plan = DecoderPlan.make(settings: settings, centerHz: 14.1e6, sampleRate: 2e6, registry: registry)
        XCTAssertEqual(plan.jobs.map(\.label), ["FT4 14.080 MHz"])
        XCTAssertEqual(plan.jobs.first?.timing, .slotted(period: 7.5, preroll: 1, length: 7.5))
        XCTAssertGreaterThanOrEqual(2e6 / Double(plan.jobs.first?.decimation ?? 2_000), 6_000)
    }

    func testTheBandPlanShowsTheSameFrequencies() async {
        let shown = BandPlan.table.channels.filter { $0.label == "FT4" }.map { ($0.megahertz * 1e6).rounded() }
        XCTAssertEqual(shown.sorted(), DecoderFrequencies.ft4Dials.map { $0.rounded() }.sorted())
    }

    func testEverySlotIsReadOnce() async throws {
        var settings = DecoderSettings()
        settings.ft4Live = true
        let iq = try samples()
        let plan = DecoderPlan.make(settings: settings, centerHz: center, sampleRate: rate, registry: registry)
        // A capture that starts 1 s before a slot, 7.5 s after a whole quarter minute.
        let epoch = 1_800_000_007.5
        let pipeline = DecoderPipeline(plan: plan, registry: registry, centerHz: center, sampleRate: rate,
                                       timeBase: DecoderTimeBase(referenceIndex: 0, referenceTime: epoch, sampleRate: rate))
        var events: [DecoderPipelineEvent] = []
        for at in stride(from: 0, to: iq.count / 2, by: 48_000) {
            events += try XCTUnwrap(pipeline.ingest(Array(iq[(2 * at) ..< min(iq.count, 2 * (at + 48_000))]), startIndex: at))
        }
        let controller = DecoderController(directory: nil)
        controller.runner.apply(events)
        XCTAssertEqual(controller.entries.map(\.text), ["CQ K1ABC FN42", "K1ABC W9XYZ -11"])
        XCTAssertEqual(controller.entries.map(\.source), ["FT4 14.080 MHz", "FT4 14.080 MHz"])
        XCTAssertEqual(controller.entries.first?.time.timeIntervalSince1970 ?? 0, epoch + 0.5, accuracy: 0.05)
        XCTAssertEqual(controller.entries.last?.time.timeIntervalSince1970 ?? 0, epoch + 8.3, accuracy: 0.05)
        // The same slots read again, after a decoder was turned on or off.
        controller.runner.apply(events)
        XCTAssertEqual(controller.entries.count, 2)
    }

    /// A recording of a narrow band is read in short pieces, so that none of
    /// its transmissions has left the job's memory when its turn comes.
    func testANarrowRecordingIsReadFromStartToEnd() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let rate = 12_000.0, center = dial + 1_600
        var iq = try FT8Scene.samples(rate: rate, centerHz: center, duration: 45, signals: [])
        let sent = [("CQ K1ABC FN42", 0.5), ("K1ABC W9XYZ -11", 15.5), ("W9XYZ K1ABC R-09", 38.0)]
        for (text, start) in sent {
            FT4Codec.add(try FT8Message.pack(text), to: &iq, sampleRate: rate, baseHz: dial + 1_000 - center, startTime: start, amplitude: 1)
        }
        let writer = try SigMFWriter(baseURL: directory.appendingPathComponent("ft4"), sampleRate: rate, centerFrequency: center,
                                     startDate: Date(timeIntervalSince1970: 1_800_000_000))
        try writer.append(iq)
        _ = try writer.finish()
        let controller = DecoderController(directory: nil)
        controller.decodeRecording(url: directory.appendingPathComponent("ft4.sigmf-meta"))
        for _ in 0 ..< 600 where controller.isDecodingRecording { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(controller.entries.filter { $0.decoderID == "ft4" }.map(\.text), sent.map(\.0), controller.lastResult ?? "")
        XCTAssertEqual(DecoderPlan.pieceLength(sampleRate: 48_000, atMost: 1 << 20), 240_000)
        XCTAssertEqual(DecoderPlan.pieceLength(sampleRate: 2e6, atMost: 1 << 20), 1 << 20)
    }

    /// FT4 bands never take the place of another band.
    func testFT4GivesWayWhenThereAreTooManyBands() async {
        var settings = DecoderSettings()
        settings.ft8Live = true
        settings.wsprLive = true
        func labels(_ most: Int) -> DecoderPlan {
            DecoderPlan.make(settings: settings, centerHz: 5.3e6, sampleRate: 10e6, mostJobs: most, registry: registry)
        }
        let without = labels(DecoderPlan.maximumJobs)
        settings.ft4Live = true
        let with = labels(DecoderPlan.maximumJobs), all = labels(.max)
        XCTAssertEqual(with.jobs.count, DecoderPlan.maximumJobs)
        XCTAssertEqual(with.jobs.filter { $0.decoderID != "ft4" }, without.jobs)
        XCTAssertGreaterThan(all.jobs.count, DecoderPlan.maximumJobs)
        XCTAssertTrue(all.notes.isEmpty)
        XCTAssertTrue(with.notes.contains { $0.contains("Left out: FT4") }, "\(with.notes)")
    }

    /// A station sent as a hash is named in the log once its call was heard,
    /// and reading the same slot again still adds nothing.
    func testAHashedCallIsNamedInTheLog() async throws {
        let controller = DecoderController(directory: nil)
        func heard(_ text: String, _ seconds: Double) throws -> DecoderPipelineEvent {
            let m = try XCTUnwrap(FT8Message.unpack(try FT8Message.pack(text)))
            return .decoded(jobID: "ft8@14074000", [DecodeLogEntry(
                id: 0, time: Date(timeIntervalSince1970: 1_800_000_000 + seconds), decoderID: "ft8", source: "FT8 14.074 MHz",
                frequencyHz: 14.0755e6, snrDB: 0, text: m.text, fields: m.fields)])
        }
        let reply = try heard("<W9XYZ> PJ4/K1ABC RRR", 30)
        controller.runner.apply([reply])
        XCTAssertEqual(controller.entries.map(\.text), ["<...> PJ4/K1ABC RRR"])
        controller.runner.apply([try heard("CQ W9XYZ EN37", 45), reply, try heard("<W9XYZ> PJ4/K1ABC 73", 60)])
        controller.runner.apply([try heard("<W9XYZ> PJ4/K1ABC 73", 60)])
        XCTAssertEqual(controller.entries.map(\.text), ["<...> PJ4/K1ABC RRR", "CQ W9XYZ EN37", "<W9XYZ> PJ4/K1ABC 73"])
    }

    func testAColumnOfFrequenciesKeepsItsDecimals() async {
        XCTAssertEqual([14.076e6, 14.0763e6, 474_200].map(FrequencyLabel.column), ["14.0760 MHz", "14.0763 MHz", "0.4742 MHz"])
        XCTAssertEqual(FrequencyLabel.mhz(14.074e6), "14.074 MHz")
    }

    func testABoxIsRead() async throws {
        XCTAssertTrue(DecoderController(directory: nil).selectionDecoders.contains { $0.id == "ft4" })
        let iq = try samples()
        // A tight box around the first transmission's tones.
        let (outcome, text) = DecodeOnce.decodeBox(registry: registry, decoderID: "ft4", samples: Array(iq[0 ..< 2 * 288_000]), sampleRate: rate,
                                                          captureCenter: center, lowerHz: dial + 995, upperHz: dial + 1_070, startTime: 0)
        XCTAssertEqual(outcome.messages.map(\.text), ["CQ K1ABC FN42"])
        XCTAssertEqual(text, "FT4: read 1 message in this box.")
        let empty = DecodeOnce.decodeBox(registry: registry, decoderID: "ft4", samples: Array(iq[0 ..< 2 * 288_000]), sampleRate: rate,
                                                captureCenter: center, lowerHz: dial + 3_000, upperHz: dial + 3_100, startTime: 0)
        XCTAssertTrue(empty.text.contains("about 5 seconds long"), empty.text)
    }

    func testTheInspectorCanTryIt() async throws {
        XCTAssertEqual(LiveDecoder(rawValue: "ft4")?.name, "FT4")
        let controller = DecoderController(directory: nil)
        controller.turnOn(.ft4)
        XCTAssertTrue(controller.settings.ft4Live)
        controller.settings = DecoderSettings()
        let iq = try samples(seconds: 8)
        let trial = SignalTrial.run(registry: registry, decoderID: "ft4", centerHz: dial + 1_031, measuredWidth: nil, samples: 24_000 ..< 260_000,
                                    buffered: 0 ..< iq.count / 2, sampleRate: rate) { range in
            RollingIQBuffer.Slice(samples: Array(iq[(2 * range.lowerBound) ..< (2 * range.upperBound)]), sampleRate: self.rate,
                                  centerFrequency: self.center, startIndex: range.lowerBound, channel: 0, missingSamples: 0, tooOldSamples: 0,
                                  retuned: false)
        }
        guard case let .tried(result) = trial.outcome else { return XCTFail("\(trial.outcome)") }
        XCTAssertEqual(result.messages.map(\.text), ["CQ K1ABC FN42"])
        XCTAssertEqual(try XCTUnwrap(result.snrDB), 0, accuracy: 2)
    }
}
#endif

// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore
import SIGINTMeasure
import SIGINTRadar
import SIGINTSynthesis
import XCTest

final class RadarLabelTests: XCTestCase {
    /// Labels made from a synthetic scene's ground truth, as a careful
    /// labeler would make them: every pulse, confirmed.
    static func labels(from truth: GroundTruth, sampleRate: Double) -> RadarLabelSet {
        var set = RadarLabelSet(sampleRate: sampleRate)
        for (index, emitter) in truth.emitters.enumerated() where emitter.family == .pulsed {
            let id = index + 1
            set.emitters.append(RadarEmitterLabel(id: id, name: emitter.label, intrapulse: IntrapulseTests.expectedName(emitter.intrapulse),
                                                  confirmed: true))
            for p in emitter.pulses {
                set.pulses.append(RadarPulseLabel(id: set.pulses.count, emitterID: id, timeOfArrival: p.toa, pulseWidth: p.width,
                                                  frequency: p.carrierHz, amplitudeDBFS: p.amplitudeDBFS, state: .confirmed))
            }
        }
        return set
    }

    func testDraftTakesEveryRadarPulseAsDetected() throws {
        let (_, analysis) = try RadarAnalyzerTests.radarScene()
        let draft = RadarLabelSet.draft(from: analysis, start: 2.5)
        XCTAssertEqual(draft.emitters.count, analysis.emitters.filter { $0.kind == .pulsed }.count)
        XCTAssertEqual(draft.pulses.count, analysis.emitters.reduce(0) { $0 + $1.pulses.count })
        XCTAssertTrue(draft.pulses.allSatisfy { $0.state == .detected })
        let first = try XCTUnwrap(analysis.emitters.first?.pulses.first)
        XCTAssertEqual(draft.pulses(of: analysis.emitters[0].id).first?.timeOfArrival ?? 0, 2.5 + first.timeOfArrival, accuracy: 1e-12)
    }

    func testEditing() {
        var set = RadarLabelSet(emitters: [RadarEmitterLabel(id: 1, name: "A")], sampleRate: 1e6)
        let a = set.addPulse(emitter: 1, timeOfArrival: 0.001, pulseWidth: 10e-6, frequency: 1e6)
        let b = set.addPulse(emitter: 1, timeOfArrival: 0.002, pulseWidth: 10e-6, frequency: 1e6)
        set.pulses.append(RadarPulseLabel(id: 9, emitterID: 1, timeOfArrival: 0.003, pulseWidth: 10e-6, frequency: 1e6, state: .detected))
        set.setState(.confirmed, pulses: [a, 9])
        XCTAssertEqual(set.pulses.first { $0.id == a }?.state, .added, "a pulse added by hand stays added")
        XCTAssertEqual(set.pulses.first { $0.id == 9 }?.state, .confirmed)
        set.setState(.rejected, pulses: [b])
        XCTAssertEqual(set.counts()[.rejected], 1)
        set.move(pulses: [9], to: set.nextEmitterID)
        XCTAssertEqual(set.emitters.map(\.id), [1, 2])
        XCTAssertEqual(set.pulses(of: 2).map(\.id), [9])
        set.move(pulses: [9], to: 1)
        set.removeEmptyEmitters()
        XCTAssertEqual(set.emitters.map(\.id), [1])
    }

    func testAnnotationsRoundTripThroughASigMFFile() throws {
        var set = RadarLabelSet(emitters: [RadarEmitterLabel(id: 3, name: "ASR", notes: "seen at dusk", intrapulse: "unmodulated", confirmed: true)],
                                sampleRate: 2e6)
        set.addPulse(emitter: 3, timeOfArrival: 0.0010005, pulseWidth: 1e-6, frequency: 2.8e9, amplitudeDBFS: -20)
        set.pulses.append(RadarPulseLabel(id: 7, emitterID: 3, timeOfArrival: 0.002, pulseWidth: 1e-6, frequency: 2.8e9, state: .confirmed))
        set.pulses.append(RadarPulseLabel(id: 8, emitterID: 3, timeOfArrival: 0.0025, pulseWidth: 1e-6, frequency: 2.8e9, state: .rejected))

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        var global: [String: JSONValue] = [:]
        SigMFMetadata.declareExtension(in: &global, name: SigMFMetadata.projectNamespace, version: SigMFMetadata.projectNamespaceVersion)
        let writer = try SigMFWriter(baseURL: dir.appendingPathComponent("clip"), sampleRate: 2e6, centerFrequency: 2.8e9, extraGlobal: global)
        try writer.append([Float](repeating: 0, count: 2 * 8_000))
        for a in set.annotations(sampleOffset: 100) {
            var fields = a
            let start = Int(fields.removeValue(forKey: "core:sample_start")?.intValue ?? 0)
            let count = Int(fields.removeValue(forKey: "core:sample_count")?.intValue ?? 0)
            writer.annotate(sampleStart: start, sampleCount: count, fields: fields)
        }
        let recording = try writer.finish()

        let read = try XCTUnwrap(RadarLabelSet(metadata: recording.metadata))
        XCTAssertEqual(read.emitters, set.emitters)
        XCTAssertEqual(read.pulses.count, 3)
        let added = try XCTUnwrap(read.pulses.first { $0.state == .added })
        XCTAssertEqual(added.timeOfArrival, 0.0010005 + 100 / 2e6, accuracy: 1e-12, "exact TOA kept, shifted by the offset")
        XCTAssertEqual(added.amplitudeDBFS, -20)
        XCTAssertEqual(read.pulses.first { $0.id == 8 }?.state, .rejected)
        // Any SigMF reader sees boxes: the emitter span and each pulse.
        let boxes = RecordingAnnotations(metadata: recording.metadata, sampleCount: recording.sampleCount)
        XCTAssertEqual(boxes.items.count, 4)
        XCTAssertTrue(boxes.items.contains { $0.label == "ASR" && $0.comment == "seen at dusk" })
        XCTAssertTrue(boxes.items.contains { $0.label == "not a pulse (rejected)" })
        XCTAssertEqual(boxes.items.first { $0.label == "ASR pulse" }?.sampleStart, 100 + 2_001)
        XCTAssertNil(RadarLabelSet(annotations: [["core:sample_start": 0, "core:label": "something else"]], sampleRate: 1))
    }

    /// Two radars of the radar preset with no scan (so every pulse is
    /// above the noise, as a labeler would see them), analyzed once.
    nonisolated(unsafe) static var cached: (SynthScene, RadarAnalysis)?

    static func plainScene() throws -> (SynthScene, RadarAnalysis) {
        if let cached { return cached }
        var scene = ScenePresets.radar()
        scene.emitters = scene.emitters.filter { $0.id == "stagger" || $0.id == "dwell" }
        scene.duration = 0.12
        let result = (scene, try RadarAnalyzerTests.analyze(scene))
        cached = result
        return result
    }

    /// The point of labels: a recording scored the way a synthetic scene
    /// is. Truth-made labels give the same picture as the synthetic
    /// scoring: every pulse found, in one emitter, with small errors.
    func testScoringAnAnalysisAgainstLabels() throws {
        let (scene, analysis) = try Self.plainScene()
        let truth = try SynthRenderer.truth(for: scene)
        let labels = Self.labels(from: truth, sampleRate: scene.sampleRate)
        let score = labels.score(analysis)
        XCTAssertEqual(score.emitters.count, 2)
        for e in score.emitters {
            XCTAssertGreaterThan(e.recall, 0.9, "\(e.name): \(e.found)/\(e.labeled)")
            XCTAssertLessThan(e.toaRMS ?? 1, 1e-6, e.name)
            XCTAssertGreaterThanOrEqual(Double(e.inMainEmitter), 0.95 * Double(e.found), "\(e.name) landed in one analysis emitter")
        }
        let barker = try XCTUnwrap(score.emitters.first { $0.labeledIntrapulse == "Barker-13" })
        XCTAssertEqual(barker.intrapulseAgrees, true, barker.analyzedIntrapulse ?? "-")
        XCTAssertGreaterThan(score.precision, 0.9)
        XCTAssertFalse(score.summary().isEmpty)

        // Reject a real pulse and add a fake one: the score sees both.
        var edited = labels
        let firstID = try XCTUnwrap(edited.pulses(of: 1).first?.id)
        edited.setState(.rejected, pulses: [firstID])
        edited.addPulse(emitter: 1, timeOfArrival: 0.0123456, pulseWidth: 20e-6, frequency: truth.emitters[0].carrierHz)
        let second = edited.score(analysis)
        let one = try XCTUnwrap(second.emitters.first { $0.id == 1 })
        XCTAssertEqual(one.labeled, score.emitters[0].labeled, "one rejected, one added")
        XCTAssertEqual(one.missed, score.emitters[0].missed + 1, "the fake pulse is missed")
        XCTAssertEqual(second.knownFalsePulses, 1, "the rejected pulse was detected")
    }

    func testLabelsRepeatForALoopingRecording() {
        var set = RadarLabelSet(emitters: [RadarEmitterLabel(id: 1, name: "ASR")], sampleRate: 2e6)
        set.pulses = [RadarPulseLabel(id: 1, emitterID: 1, timeOfArrival: 0.5, pulseWidth: 1e-6, frequency: 1e9, state: .confirmed)]
        XCTAssertEqual(set.repeated(every: 2, until: 1.9).pulses.map(\.timeOfArrival), [0.5])
        XCTAssertEqual(set.repeated(every: 2, until: 5).pulses.map(\.timeOfArrival), [0.5, 2.5, 4.5])
    }

    func testScoringUsesTheAnalysisStart() throws {
        let (scene, analysis) = try Self.plainScene()
        var labels = Self.labels(from: try SynthRenderer.truth(for: scene), sampleRate: scene.sampleRate)
        for i in labels.pulses.indices { labels.pulses[i].timeOfArrival += 10 }
        XCTAssertEqual(labels.score(analysis).labeledPulses, 0, "labels outside the analyzed time are not counted")
        XCTAssertGreaterThan(labels.score(analysis, analysisStart: 10).recall, 0.9)
    }
}

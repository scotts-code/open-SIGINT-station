// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import XCTest
import SIGINTCore
@testable import SIGINTSynthesis

final class RendererAndSigMFTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testRenderingIsDeterministicAndIndependentOfBlockSize() throws {
        let scene = ScenePresets.radar()
        var short = scene
        short.duration = 0.05
        let whole = try SynthRenderer.render(short).samples
        XCTAssertEqual(try SynthRenderer.render(short).samples, whole)
        var stream = try SceneStream(scene: short)
        var pieces: [Float] = []
        while let block = stream.next(maxSamples: 997) { pieces += block }
        XCTAssertEqual(pieces, whole)
    }

    func testAddingAnEmitterDoesNotChangeTheNoiseOrTheOthers() throws {
        var a = ScenePresets.comms()
        a.duration = 0.3
        var b = a
        b.emitters.append(.cw(CWSpec(id: "extra", offsetHz: 100_000, level: .dBFS(-90))))
        XCTAssertEqual(try SynthRenderer.truth(for: a).emitters, Array(try SynthRenderer.truth(for: b).emitters.prefix(a.emitters.count)))
        let sa = try SynthRenderer.render(a).samples
        let sb = try SynthRenderer.render(b).samples
        // The extra emitter is 1e-4.5 in amplitude: samples differ by no more.
        for i in stride(from: 0, to: sa.count, by: 101) { XCTAssertEqual(sa[i], sb[i], accuracy: 4e-5) }
    }

    func testEveryPresetRenders() throws {
        for name in ScenePresets.names {
            var scene = try XCTUnwrap(ScenePresets.scene(named: name))
            // Shorter is quicker, but the chirps start seconds apart.
            if name != "chirps" { scene.duration = min(scene.duration, 0.3) }
            let truth = try SynthRenderer.truth(for: scene)
            XCTAssertEqual(truth.emitters.count, scene.emitters.count, name)
        }
        let radar = try SynthRenderer.truth(for: ScenePresets.radar())
        XCTAssertTrue(radar.emitters.allSatisfy { !$0.pulses.isEmpty })
        XCTAssertEqual(try SynthRenderer.truth(for: ScenePresets.lora()).emitters[0].bursts.count, 6)
        XCTAssertNil(ScenePresets.scene(named: "nope"))
    }

    func testSceneJSONRoundTripAndHandWrittenJSON() throws {
        for name in ScenePresets.names {
            let scene = try XCTUnwrap(ScenePresets.scene(named: name, seed: 99))
            XCTAssertEqual(try SynthScene.decode(from: scene.encoded()), scene, name)
        }
        let json = """
        {
          "sampleRate": 1000000, "centerFrequencyHz": 10000000, "duration": 0.1, "seed": 3,
          "noisePowerDBFS": -60,
          "emitters": [
            {"type": "cw", "id": "c", "offsetHz": 1000, "level": {"dBFS": -20}},
            {"type": "pulsed", "id": "p", "offsetHz": -1000, "level": {"snrDB": 30}, "pulseWidth": 1e-5,
             "pri": {"type": "stagger", "levels": [0.001, 0.0012]},
             "scan": {"type": "circular", "period": 0.004, "illuminationTime": 0.001}},
            {"type": "sweep", "id": "s", "startOffsetHz": -100000, "stopOffsetHz": 100000, "repetitionHz": 200, "level": {"dBFS": -30}},
            {"type": "lora", "id": "l", "offsetHz": 200000, "level": {"dBFS": -30}, "packetInterval": 0.04}
          ]
        }
        """
        let scene = try SynthScene.decode(from: Data(json.utf8))
        XCTAssertEqual(scene.emitters.map(\.kind), [.cw, .pulsed, .sweep, .lora])
        guard case .pulsed(let pulsed) = scene.emitters[1], case .circular(_, _, let sidelobe, let first)? = pulsed.scan else {
            return XCTFail("expected a pulsed emitter with a circular scan")
        }
        XCTAssertEqual(sidelobe, -30, "default sidelobe level")
        XCTAssertEqual(first, 0.002, "default first peak at half a period")
        let truth = try SynthRenderer.truth(for: scene)
        XCTAssertEqual(truth.emitter(id: "p")?.snrDB ?? 0, 30, accuracy: 1e-9)
        XCTAssertEqual(truth.emitter(id: "l")?.lora?.spreadingFactor, 7, "default SF")
    }

    func testWritesSigMFWithTruthAnnotations() throws {
        var scene = ScenePresets.radar()
        scene.duration = 0.02
        let base = directory.appendingPathComponent("synthetic_radar")
        let truth = try SynthRenderer.write(scene, to: base, options: SynthWriteOptions(blockSize: 4_096))
        let recording = try SigMFRecording(url: base)
        XCTAssertEqual(recording.sampleCount, scene.sampleCount)
        XCTAssertEqual(recording.datatype, .cf32LE)
        XCTAssertEqual(recording.sampleRate, scene.sampleRate)
        XCTAssertEqual(recording.centerFrequency, scene.centerFrequencyHz)
        XCTAssertEqual(recording.metadata.recorder, SynthRenderer.recorder)
        XCTAssertEqual(recording.metadata.global["oss:synthetic"], .bool(true))
        // The scene is stored and regenerates the same recording.
        let stored = try XCTUnwrap(recording.metadata.global["oss:scene"]).decode(as: SynthScene.self)
        XCTAssertEqual(stored, scene)
        // The extension namespace is declared.
        guard case .array(let extensions)? = recording.metadata.global["core:extensions"] else { return XCTFail("no core:extensions") }
        XCTAssertEqual(extensions.first?["name"]?.stringValue, "oss")
        // One annotation per emitter plus one per pulse.
        let pulseCount = truth.emitters.reduce(0) { $0 + $1.pulses.count }
        XCTAssertEqual(recording.metadata.annotations.count, truth.emitters.count + pulseCount)
        let emitterAnnotation = try XCTUnwrap(recording.metadata.annotations.first { $0["oss:emitter"]?.stringValue == "stagger" && $0["oss:truth"] != nil })
        let summary = try XCTUnwrap(emitterAnnotation["oss:truth"]).decode(as: EmitterTruth.self)
        XCTAssertEqual(summary.priPattern, .stagger(levels: [800e-6, 1000e-6, 1150e-6]))
        XCTAssertTrue(summary.pulses.isEmpty, "pulses are stored as their own annotations")
        // Samples on disk equal the in-memory render.
        let data = try Data(contentsOf: recording.dataURL)
        let onDisk = data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        XCTAssertEqual(onDisk, try SynthRenderer.render(scene).samples)
    }

    func testWriteWithoutPulseAnnotations() throws {
        var scene = ScenePresets.lora()
        scene.duration = 0.3
        let base = directory.appendingPathComponent("lora")
        try SynthRenderer.write(scene, to: base, options: SynthWriteOptions(perPulseAnnotations: false))
        let recording = try SigMFRecording(url: base)
        XCTAssertEqual(recording.metadata.annotations.count, 2)
    }

    func testBlockAsIQBlock() throws {
        let rendered = try SynthRenderer.render(quietScene(emitters: [.cw(CWSpec(id: "c", offsetHz: 0, level: .dBFS(0)))]))
        XCTAssertEqual(rendered.block.count, 10_000)
        XCTAssertEqual(rendered.block.sampleRate, 1_000_000)
    }
}

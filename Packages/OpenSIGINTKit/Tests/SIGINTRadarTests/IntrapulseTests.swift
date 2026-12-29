// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore
import SIGINTMeasure
import SIGINTRadar
import SIGINTSynthesis
import XCTest

final class IntrapulseTests: XCTestCase {
    /// The truth pulses of an emitter as perfect PDWs.
    static func descriptors(_ emitter: EmitterTruth, snrDB: Double = 20) -> [PulseDescriptor] {
        emitter.pulses.map {
            PulseDescriptor(timeOfArrival: $0.toa, pulseWidth: $0.width, frequency: $0.carrierHz, amplitudeDBFS: $0.amplitudeDBFS, snrDB: snrDB)
        }
    }

    /// Expected verdict name for a truth modulation.
    static func expectedName(_ m: IntrapulseModulation?) -> String {
        switch m ?? IntrapulseModulation.none {
        case .none: return "unmodulated"
        case .linearFM: return "LFM"
        case .barker13, .phaseCode: return m?.phaseCode?.name ?? ""
        case .costas(let sequence, _): return "Costas \(sequence.count)"
        }
    }

    func testEveryPresetModulationIsNamedFromPerfectPulseWords() throws {
        let scene = ScenePresets.intrapulse()
        let rendered = try SynthRenderer.render(scene)
        var analyzer = IntrapulseAnalyzer()
        analyzer.maximumPulses = 4
        for emitter in rendered.truth.emitters {
            let report = try XCTUnwrap(analyzer.analyze(pulses: Self.descriptors(emitter), samples: rendered.samples,
                                                        sampleRate: scene.sampleRate, centerFrequency: scene.centerFrequencyHz), emitter.id)
            XCTAssertEqual(report.verdict.name, Self.expectedName(emitter.intrapulse), "\(emitter.id): \(report.verdict.explanation)")
            XCTAssertGreaterThan(report.verdict.fit, 0.85, emitter.id)
            XCTAssertEqual(report.agreeing, report.pulses.count, emitter.id)
        }
    }
}

extension IntrapulseTests {
    static func single(_ modulation: IntrapulseModulation, width: Double, snrDB: Double, sampleRate: Double = 10_000_000,
                       seed: UInt64 = 3) throws -> (SynthScene, RenderedScene) {
        let spec = EmitterSpec.pulsed(PulsedSpec(id: "x", offsetHz: 250_000, level: .snr(snrDB), pulseWidth: width,
                                                 pri: .constant(pri: 500e-6), intrapulse: modulation))
        let scene = SynthScene(sampleRate: sampleRate, centerFrequencyHz: 1e9, duration: 0.004, seed: seed, noisePowerDBFS: -40,
                               emitters: [spec])
        return (scene, try SynthRenderer.render(scene))
    }

    func testCodesAreStillNamedAtLowSNR() throws {
        // 10 dB over the noise of the whole 10 MHz band is about 2 dB per
        // sample in a 1 µs-chip code's 2 MHz; the matched filters still see it.
        for m: IntrapulseModulation in [.phaseCode(PhaseCode(.barker, order: 13)), .phaseCode(PhaseCode(.frank, order: 4)),
                                        .phaseCode(PhaseCode(.p4, order: 32))] {
            let width = Double(m.chipCount ?? 1) * 1e-6
            let (scene, rendered) = try Self.single(m, width: width, snrDB: 10)
            let report = try XCTUnwrap(IntrapulseAnalyzer().analyze(pulses: Self.descriptors(rendered.truth.emitters[0], snrDB: 10),
                                                                    samples: rendered.samples, sampleRate: scene.sampleRate,
                                                                    centerFrequency: scene.centerFrequencyHz))
            XCTAssertEqual(report.verdict.name, Self.expectedName(m), report.verdict.explanation)
            XCTAssertGreaterThanOrEqual(report.agreeing, report.pulses.count - 1, m.name)
        }
    }

    func testSteppedFrequencyIsNotCalledCostas() throws {
        let (scene, rendered) = try Self.single(.costas(sequence: [0, 1, 2, 3, 4, 5], frequencyStepHz: 250_000), width: 24e-6, snrDB: 25)
        let report = try XCTUnwrap(IntrapulseAnalyzer().analyze(pulses: Self.descriptors(rendered.truth.emitters[0]), samples: rendered.samples,
                                                                sampleRate: scene.sampleRate, centerFrequency: scene.centerFrequencyHz))
        XCTAssertEqual(report.verdict.kind, .frequencyHopping, report.verdict.explanation)
        XCTAssertEqual(report.verdict.name, "stepped frequency 6")
        XCTAssertEqual(report.verdict.isCostas, false)
        XCTAssertEqual(report.verdict.hopSequence, [0, 1, 2, 3, 4, 5])
    }

    func testCostasHopOrderIsRecovered() throws {
        let sequence = try XCTUnwrap(CostasArray.welch(prime: 7, root: 3))
        let (scene, rendered) = try Self.single(.costas(sequence: sequence, frequencyStepHz: 250_000), width: 24e-6, snrDB: 20)
        let report = try XCTUnwrap(IntrapulseAnalyzer().analyze(pulses: Self.descriptors(rendered.truth.emitters[0]), samples: rendered.samples,
                                                                sampleRate: scene.sampleRate, centerFrequency: scene.centerFrequencyHz))
        XCTAssertEqual(report.verdict.name, "Costas 6")
        XCTAssertEqual(report.verdict.hopSequence, sequence)
        XCTAssertEqual(report.verdict.chipWidth ?? 0, 4e-6, accuracy: 1e-9)
        let hops = try XCTUnwrap(report.verdict.hopFrequencies)
        for (k, value) in sequence.enumerated() {
            XCTAssertEqual(hops[k] - hops.reduce(0, +) / 6, (Double(value) - 2.5) * 250_000, accuracy: 10_000)
        }
    }

    func testChirpRateAndTracesOfAnLFMPulse() throws {
        let (scene, rendered) = try Self.single(.linearFM(bandwidthHz: -800_000), width: 40e-6, snrDB: 20)
        let report = try XCTUnwrap(IntrapulseAnalyzer().analyze(pulses: Self.descriptors(rendered.truth.emitters[0]), samples: rendered.samples,
                                                                sampleRate: scene.sampleRate, centerFrequency: scene.centerFrequencyHz))
        XCTAssertEqual(report.verdict.name, "LFM")
        XCTAssertEqual(report.verdict.chirpRate ?? 0, -800_000 / 40e-6, accuracy: 0.01 * 800_000 / 40e-6)
        XCTAssertEqual(report.verdict.compressionRatio(pulseWidth: 40e-6) ?? 0, 32, accuracy: 1)
        let traces = report.pulses[0].traces
        XCTAssertEqual(traces.time.count, traces.frequency.count)
        XCTAssertLessThanOrEqual(traces.time.count, 400)
        // Frequency falls through the pulse.
        let firstFifth = traces.frequency.prefix(traces.frequency.count / 5).reduce(0, +) / Double(traces.frequency.count / 5)
        let lastFifth = traces.frequency.suffix(traces.frequency.count / 5).reduce(0, +) / Double(traces.frequency.count / 5)
        XCTAssertGreaterThan(firstFifth - lastFifth, 400_000)
        XCTAssertNotNil(traces.modelFrequency)
    }

    func testAnUnlistedCodeIsCalledUnknown() throws {
        // A random 31-chip binary code (not a Barker): sidelobes no table matches.
        let chips: [Int] = [1, 1, -1, 1, -1, -1, -1, 1, 1, 1, -1, 1, 1, -1, -1, 1, -1, 1, 1, 1, 1, -1, -1, -1, 1, -1, 1, -1, -1, 1, 1]
        let (scene, rendered) = try Self.single(.none, width: 31e-6, snrDB: 25)
        // Apply the code to the plain pulses by hand.
        var samples = rendered.samples
        for pulse in rendered.truth.emitters[0].pulses {
            let start = Int((pulse.toa * scene.sampleRate).rounded(.up))
            for n in start ..< start + 310 where chips[min((n - start) / 10, 30)] < 0 {
                samples[2 * n] = -samples[2 * n]
                samples[2 * n + 1] = -samples[2 * n + 1]
            }
        }
        let report = try XCTUnwrap(IntrapulseAnalyzer().analyze(pulses: Self.descriptors(rendered.truth.emitters[0]), samples: samples,
                                                                sampleRate: scene.sampleRate, centerFrequency: scene.centerFrequencyHz))
        XCTAssertEqual(report.verdict.kind, .unknown, report.verdict.name)
        XCTAssertTrue(report.verdict.explanation.contains("binary phase"), report.verdict.explanation)
    }
}

final class IntrapulsePipelineTests: XCTestCase {
    /// Each radar of the intrapulse preset alone, through the whole radar
    /// analysis: the modulation is named from measured pulse words, not
    /// the truth.
    func testRadarAnalysisNamesEachEmittersModulation() throws {
        let preset = ScenePresets.intrapulse()
        var named: [String] = []
        // Four of the nine, to keep the debug-build test time down; the
        // rest are covered from perfect pulse words above.
        let picks = ["lfm", "barker13", "costas10", "p4-64"]
        let specs = preset.emitters.filter { spec in picks.contains { spec.id == $0 } }
        XCTAssertEqual(specs.count, picks.count)
        for spec in specs {
            var scene = preset
            scene.emitters = [spec]
            // Six pulses: fewer than five don't make a radar.
            scene.duration = 0.006
            let analysis = try RadarAnalyzerTests.analyze(scene)
            let truth = try SynthRenderer.truth(for: scene).emitters[0]
            guard let found = RadarAnalyzerTests.emitter(near: truth.carrierOffsetHz, in: analysis, center: scene.centerFrequencyHz) else {
                XCTFail("\(truth.id): no radar emitter found")
                continue
            }
            let report = try XCTUnwrap(found.intrapulse, truth.id)
            print(truth.id, found.pulses.count, found.pulses.first.map { String(format: "%.1f us", $0.pulseWidth * 1e6) } ?? "",
                  report.verdict.name, String(format: "%.3f", report.verdict.fit), report.notes.first ?? "")
            XCTAssertEqual(report.verdict.name, IntrapulseTests.expectedName(truth.intrapulse), "\(truth.id): \(report.verdict.explanation)")
            XCTAssertGreaterThan(report.verdict.fit, 0.85, truth.id)
            named.append(truth.id)
        }
        XCTAssertEqual(named.count, picks.count)
    }
}

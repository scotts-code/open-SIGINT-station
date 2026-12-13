// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import SIGINTDetect
import SIGINTMeasure
import SIGINTProfiles
import SIGINTRadar
import SIGINTSynthesis
import XCTest

final class RadarAnalyzerTests: XCTestCase {
    static let c = DerivedRadarParameters.speedOfLight

    static func analyze(_ scene: SynthScene, transform: (([Float]) -> [Float])? = nil) throws -> RadarAnalysis {
        let rendered = try SynthRenderer.render(scene)
        let samples = transform?(rendered.samples) ?? rendered.samples
        let accuracy = ProfileAccuracy(receiver: .synthetic(sampleRate: scene.sampleRate),
                                       settings: ReceiverSettings(sampleRate: scene.sampleRate, centerFrequencyHz: scene.centerFrequencyHz))
        return try RadarAnalyzer().analyze(samples: samples, sampleRate: scene.sampleRate, centerFrequency: scene.centerFrequencyHz,
                                           accuracy: accuracy).get()
    }

    static func emitter(near offset: Double, in analysis: RadarAnalysis, center: Double) -> RadarEmitter? {
        analysis.emitters.min { abs(($0.frequency ?? 0) - center - offset) < abs(($1.frequency ?? 0) - center - offset) }
    }

    static func derived(_ name: String, _ emitter: RadarEmitter) -> MeasuredValue? {
        emitter.derived.first { $0.name == name }?.value.value
    }

    /// The radar preset analyzed once and shared: a debug build takes a
    /// while over 2 s of 2 MS/s.
    nonisolated(unsafe) static var radarAnalysis: RadarAnalysis?

    static func radarScene() throws -> (SynthScene, RadarAnalysis) {
        let scene = ScenePresets.radar()
        if let cached = radarAnalysis { return (scene, cached) }
        let analysis = try analyze(scene)
        radarAnalysis = analysis
        return (scene, analysis)
    }

    func testRadarSceneGivesAPulsedEmitterForEachRadarWithItsPulses() throws {
        let (scene, analysis) = try Self.radarScene()
        for offset in [-600_000.0, -200_000, 200_000, 600_000] {
            let e = try XCTUnwrap(Self.emitter(near: offset, in: analysis, center: scene.centerFrequencyHz))
            XCTAssertEqual(e.kind, .pulsed)
            XCTAssertEqual((e.frequency ?? 0) - scene.centerFrequencyHz, offset, accuracy: 2_000)
            XCTAssertGreaterThan(e.pulses.count, 20)
        }
        XCTAssertTrue(analysis.clippingChecked)
        XCTAssertEqual(analysis.clippedPulseCount, 0)
        for e in analysis.emitters {
            XCTAssertEqual(e.pulses.count, e.report.pulses?.pulseCount, "emitter \(e.id) keeps exactly the pulses its report counts")
            XCTAssertEqual(e.pulses.map(\.timeOfArrival), e.pulses.map(\.timeOfArrival).sorted())
            XCTAssertTrue(e.pulses.allSatisfy { $0.clipped == false })
        }
    }

    func testDerivedParametersOfTheScanningSearchRadar() throws {
        let (scene, analysis) = try Self.radarScene()
        let search = try XCTUnwrap(Self.emitter(near: -600_000, in: analysis, center: scene.centerFrequencyHz))
        // Truth: PRI 1 ms, PW 20 us, circular scan 0.5 s, 3 dB illumination 20 ms.
        let range = try XCTUnwrap(Self.derived("Maximum unambiguous range", search))
        XCTAssertEqual(range.unit, .meters)
        XCTAssertTrue(range.agrees(with: Self.c * 1e-3 / 2), "\(range)")
        let resolution = try XCTUnwrap(Self.derived("Range resolution", search))
        XCTAssertTrue(resolution.agrees(with: Self.c * 20e-6 / 2), "\(resolution)")
        let duty = try XCTUnwrap(Self.derived("Duty cycle", search))
        XCTAssertTrue(duty.agrees(with: 2), "\(duty)")
        let rpm = try XCTUnwrap(Self.derived("Rotation rate", search))
        XCTAssertEqual(rpm.value, 120, accuracy: 120 * 0.02)
        let beam = try XCTUnwrap(Self.derived("Horizontal beamwidth", search))
        XCTAssertEqual(beam.unit, .degrees)
        XCTAssertEqual(beam.value, 360 * 0.02 / 0.5, accuracy: 360 * 0.02 / 0.5 * 0.15, "\(beam)")
        let hits = try XCTUnwrap(Self.derived("Pulses per beam dwell", search))
        XCTAssertEqual(hits.value, 20, accuracy: 3)
    }

    func testChirpedPulsesUsePulseCompressionForRangeResolution() throws {
        let (scene, analysis) = try Self.radarScene()
        let chirped = try XCTUnwrap(Self.emitter(near: 200_000, in: analysis, center: scene.centerFrequencyHz))
        let entry = try XCTUnwrap(chirped.derived.first { $0.name == "Range resolution" })
        XCTAssertTrue(entry.basis.contains("pulse compression"), entry.basis)
        // 200 kHz chirp: c / (2 B) = 749.5 m.
        let value = try XCTUnwrap(entry.value.value)
        XCTAssertEqual(value.value, Self.c / (2 * 200_000), accuracy: 0.1 * Self.c / (2 * 200_000), "\(value)")
    }

    func testSweptEmittersGetRangeFiguresFromTheSweep() throws {
        let scene = ScenePresets.overTheHorizon()
        let analysis = try Self.analyze(scene)
        let swept = analysis.emitters.filter { $0.kind == .swept }
        XCTAssertGreaterThanOrEqual(swept.count, 2, analysis.notes.joined(separator: "; "))
        for e in swept {
            let sweep = try XCTUnwrap(e.report.sweep)
            if let span = sweep.span.value {
                let resolution = try XCTUnwrap(Self.derived("Range resolution", e))
                XCTAssertEqual(resolution.value, Self.c / (2 * span.value), accuracy: 1e-6 * resolution.value)
            }
            if let repeatInterval = sweep.repetitionInterval.value {
                let range = try XCTUnwrap(Self.derived("Maximum unambiguous range", e))
                XCTAssertEqual(range.value, Self.c * repeatInterval.value / 2, accuracy: 1e-6 * range.value)
            }
        }
    }

    /// The search radar alone, 32 dB hotter and clamped at full scale as an
    /// ADC would: the top of the main beam clips, its flanks don't.
    func testClippedMainBeamIsMarkedAndLeftOutOfTheAmplitude() throws {
        var scene = ScenePresets.radar()
        scene.emitters = [scene.emitters[0]]
        let analysis = try Self.analyze(scene) { samples in
            samples.map { max(-1, min(1, $0 * 40)) }
        }
        let search = try XCTUnwrap(analysis.emitters.first { $0.kind == .pulsed }, analysis.notes.joined(separator: "; "))
        XCTAssertGreaterThan(search.clippedPulseCount, 0)
        XCTAssertLessThan(search.clippedPulseCount, search.pulses.count / 2)
        XCTAssertEqual(search.report.pulses?.clippedPulses, search.clippedPulseCount)
        XCTAssertTrue(search.report.notes.contains { $0.contains("full scale") }, search.report.notes.joined(separator: "; "))
        XCTAssertTrue(analysis.notes.contains { $0.contains("Lower the gain") })
        // Clipped pulses sit in the main beam: every one is within 30 ms of a beam peak (0.2 s + n * 0.5 s).
        for p in search.pulses where p.clipped == true {
            let phase = (p.timeOfArrival - 0.2).truncatingRemainder(dividingBy: 0.5)
            XCTAssertLessThan(min(abs(phase), 0.5 - abs(phase)), 0.03, "clipped pulse at \(p.timeOfArrival) s")
        }
        // The scan period still holds; the beam's 3 dB width does not, and
        // so no beamwidth is derived from it.
        let scan = try XCTUnwrap(search.report.scan)
        let period = try XCTUnwrap(scan.period.value, scan.explanation)
        XCTAssertEqual(period.value, 0.5, accuracy: 0.025)
        XCTAssertTrue(scan.illuminationTime.reason?.contains("clipped") ?? false, "\(scan.illuminationTime)")
        XCTAssertNil(search.derived.first { $0.name == "Horizontal beamwidth" })
        // The amplitude comes from the unclipped pulses only.
        let amplitude = try XCTUnwrap(search.report.pulses?.amplitude.value)
        let unclippedMax = search.pulses.filter { $0.clipped != true }.map(\.amplitudeDBFS).max() ?? 0
        XCTAssertLessThanOrEqual(amplitude.value, unclippedMax)
    }

    func testFilteredSamplesSkipTheClippingCheck() throws {
        let scene = ScenePresets.basic()
        let rendered = try SynthRenderer.render(scene)
        let accuracy = ProfileAccuracy(receiver: .synthetic(sampleRate: scene.sampleRate),
                                       settings: ReceiverSettings(sampleRate: scene.sampleRate, centerFrequencyHz: scene.centerFrequencyHz))
        let analysis = try RadarAnalyzer().analyze(samples: rendered.samples, sampleRate: scene.sampleRate,
                                                   centerFrequency: scene.centerFrequencyHz, rawSamples: false, accuracy: accuracy).get()
        XCTAssertFalse(analysis.clippingChecked)
        XCTAssertTrue(analysis.pulses.allSatisfy { $0.clipped == nil })
        XCTAssertTrue(analysis.notes.contains { $0.contains("Clipping was not checked") })
    }
}

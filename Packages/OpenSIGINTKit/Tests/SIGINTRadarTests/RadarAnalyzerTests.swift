// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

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

    // MARK: Known truth

    /// One second of the radar preset from `start`, as Analyze Recent takes
    /// it, in a band.
    static func second(from start: Double, of samples: [Float], band: AnalysisBand) throws -> RadarAnalysis {
        let rate = 2e6, center = 100e6
        let first = Int(start * rate), count = Int(rate)
        let accuracy = ProfileAccuracy(receiver: .conservativeDefault(sampleRate: rate),
                                       settings: ReceiverSettings(sampleRate: rate, centerFrequencyHz: center))
        return try RadarAnalyzer().analyze(samples: Array(samples[(2 * first) ..< (2 * (first + count))]), sampleRate: rate,
                                           centerFrequency: center, band: band, usableBandwidth: 1.5e6, accuracy: accuracy).get()
    }

    nonisolated(unsafe) static var radarSamples: [Float]?

    static func radarSceneSamples() throws -> [Float] {
        if let radarSamples { return radarSamples }
        let samples = try SynthRenderer.render(ScenePresets.radar()).samples
        radarSamples = samples
        return samples
    }

    /// Selections of nearly the whole capture, short and long (seen on a
    /// Mac): the four radars of the scene, each once, with its own carrier,
    /// width, PRI pattern and modulation.
    func testTheFourRadarsComeOutRightWhateverTheLength() throws {
        let once = try Self.radarSceneSamples()
        let samples = once + once
        let rate = 2e6, center = 100e6
        let accuracy = ProfileAccuracy(receiver: .conservativeDefault(sampleRate: rate),
                                       settings: ReceiverSettings(sampleRate: rate, centerFrequencyHz: center))
        let truth: [(frequency: Double, width: Double, pattern: SIGINTMeasure.PRIPattern, modulation: String)] = [
            (99.4e6, 20e-6, .constant, "unmodulated"), (99.8e6, 10e-6, .stagger, "unmodulated"),
            (100.2e6, 40e-6, .jitter, "LFM"), (100.6e6, 13e-6, .dwellSwitch, "Barker-13")]
        for (start, seconds) in [(0.6, 0.4), (0.3, 1.8)] {
            let first = Int(start * rate), count = Int(seconds * rate)
            let analysis = try RadarAnalyzer().analyze(
                samples: Array(samples[(2 * first) ..< (2 * (first + count))]), sampleRate: rate, centerFrequency: center,
                band: AnalysisBand(mode: .manual(lower: 99.032e6, upper: 100.954e6)), usableBandwidth: 1.5e6, accuracy: accuracy).get()
            let found = analysis.emitters.map { ($0.frequency ?? 0) / 1e6 }
            XCTAssertEqual(analysis.emitters.count, 4, "\(seconds) s: \(found)")
            for (e, t) in zip(analysis.emitters, truth) {
                XCTAssertEqual(e.frequency ?? 0, t.frequency, accuracy: 3e3, "\(seconds) s")
                if t.frequency != 99.4e6 { XCTAssertNotEqual(e.report.scan?.type, .conical, "\(seconds) s, \(t.frequency)") }
                XCTAssertEqual(e.report.pulses?.pulseWidth.value?.value ?? 0, t.width, accuracy: 0.03 * t.width, "\(seconds) s, \(t.frequency)")
                XCTAssertEqual(e.report.pulses?.pri.pattern, t.pattern, "\(seconds) s, \(t.frequency)")
                XCTAssertEqual(e.intrapulse?.verdict.name, t.modulation, "\(seconds) s, \(t.frequency)")
            }
        }
    }

    /// A band that cuts off the coded radar at 100.6 MHz and the chirp at
    /// 100.2 MHz (seen on a Mac): their edges used to come out as three
    /// radars of their own and to hide the staggered one.
    func testRadarsOutsideTheBandAreNotReportedInIt() throws {
        let samples = try Self.radarSceneSamples()
        for start in [0.0, 0.5] {
            let analysis = try Self.second(from: start, of: samples, band: AnalysisBand(mode: .manual(lower: 99.222e6, upper: 100.066e6)))
            let found = analysis.emitters.map { ($0.frequency ?? 0) / 1e6 }
            XCTAssertEqual(analysis.emitters.count, 2, "\(found)")
            let search = try XCTUnwrap(analysis.emitters.first)
            XCTAssertEqual(search.frequency ?? 0, 99.4e6, accuracy: 2e3)
            XCTAssertEqual(search.report.pulses?.pri.pattern, .constant)
            let stagger = try XCTUnwrap(analysis.emitters.last)
            XCTAssertEqual(stagger.frequency ?? 0, 99.8e6, accuracy: 2e3)
            XCTAssertEqual(stagger.report.scan?.type, .steady)
            XCTAssertEqual(stagger.report.pulses?.pri.pattern, .stagger)
            XCTAssertEqual(stagger.report.pulses?.pri.staggerLevels.count, 3)
            XCTAssertEqual(stagger.report.pulses?.pulseWidth.value?.value ?? 0, 10e-6, accuracy: 0.3e-6)
            let width = analysis.band.upperBound - analysis.band.lowerBound
            for e in analysis.emitters {
                XCTAssertLessThanOrEqual(e.report.bandwidth?.occupied99.value?.value ?? 0, width, "no wider than the band")
            }
        }
    }

    /// A band much narrower than the capture: the other radars lie beyond
    /// the margin that is measured beside it, and still leak in.
    func testRadarsFarOutsideANarrowBandAreNotReportedInIt() throws {
        let analysis = try Self.second(from: 0, of: try Self.radarSceneSamples(),
                                       band: AnalysisBand(mode: .manual(lower: 99.34e6, upper: 99.46e6)))
        XCTAssertEqual(analysis.emitters.count, 1, "\(analysis.emitters.map { ($0.frequency ?? 0) / 1e6 })")
        XCTAssertEqual(analysis.emitters.first?.report.pulses?.pri.meanPRI.value?.value ?? 0, 1e-3, accuracy: 1e-6)
        XCTAssertGreaterThan(analysis.outsidePulses, 50)
        XCTAssertTrue(analysis.notes.contains { $0.contains("outside the band") }, "\(analysis.notes)")
    }

    /// The staggered radar's pulses are too short to stand out in the
    /// spectrogram: it used to be seen only at the edge of its neighbor's
    /// channel, in pieces.
    func testEveryRadarOfTheSceneIsFoundWholeInOneSecond() throws {
        let samples = try Self.radarSceneSamples()
        for start in [0.25, 0.75] {
            let analysis = try Self.second(from: start, of: samples, band: .auto)
            XCTAssertEqual(analysis.emitters.map { $0.report.pulses?.pri.pattern }, [.constant, .stagger, .jitter, .dwellSwitch],
                           "\(analysis.emitters.map { ($0.frequency ?? 0, $0.pulses.count) })")
            XCTAssertLessThan(analysis.outsidePulses, analysis.pulses.count / 20)
        }
    }

    /// A radar in the band whose pulses are only a sample or two long has a
    /// flat spectrum, which must not count as leaking in from outside.
    func testVeryShortPulsesInTheBandAreKept() throws {
        var scene = ScenePresets.radar()
        scene.duration = 1
        scene.emitters = [.pulsed(PulsedSpec(id: "short", label: "short pulses", offsetHz: -200_000, level: .snr(18),
                                             pulseWidth: 1e-6, pri: .constant(pri: 0.7e-3)))]
        let samples = try SynthRenderer.render(scene).samples
        let analysis = try Self.second(from: 0, of: samples, band: AnalysisBand(mode: .manual(lower: 99.4e6, upper: 100.0e6)))
        let radar = try XCTUnwrap(analysis.emitters.max { $0.pulses.count < $1.pulses.count }, "\(analysis.notes)")
        XCTAssertEqual(radar.report.pulses?.pri.meanPRI.value?.value ?? 0, 0.7e-3, accuracy: 1e-6)
        XCTAssertGreaterThan(analysis.emitterPulseCount, 1350, "of 1429")
        // A microsecond in a frame of a millisecond: too weak to measure its
        // bandwidth, unless the pulses are strong and leave some frames free
        // to measure the noise in.
        XCTAssertNil(radar.report.bandwidth?.occupied99.value)
        scene.emitters = [.pulsed(PulsedSpec(id: "short", label: "short pulses", offsetHz: -200_000, level: .snr(45),
                                             pulseWidth: 1e-6, pri: .constant(pri: 5e-3)))]
        let strong = try Self.second(from: 0, of: try SynthRenderer.render(scene).samples,
                                     band: AnalysisBand(mode: .manual(lower: 99.4e6, upper: 100.0e6)))
        let loud = try XCTUnwrap(strong.emitters.max { $0.pulses.count < $1.pulses.count }, "\(strong.notes)")
        let occupied = try XCTUnwrap(loud.report.bandwidth?.occupied99.value, loud.report.bandwidth?.occupied99.reason ?? "")
        XCTAssertEqual(occupied.bound, .atLeast, "it fills the band: \(occupied)")
    }

    /// Clicks at random times are no radar, though a few of many always
    /// line up into something like a pulse train or a sweep.
    func testRandomClicksAreNotRadars() throws {
        // (With these two, some clicks look like a single sweep.)
        for seed in [UInt64(11), 12] {
            let samples = Self.clicks(seed: seed)
            for band in [AnalysisBand.auto, AnalysisBand(mode: .manual(lower: 99.7e6, upper: 100.3e6))] {
                let analysis = try Self.second(from: 0, of: samples, band: band)
                XCTAssertGreaterThan(analysis.pulses.count, 400)
                XCTAssertEqual(analysis.emitters.count, 0, "\(analysis.emitters.map { $0.report.familyReason })")
            }
        }
    }

    /// One second of noise with about 1500 decaying clicks at random times.
    static func clicks(seed: UInt64) -> [Float] {
        var random = SeededRandom(seed: seed, stream: 5)
        let rate = 2e6
        var samples = [Float](repeating: 0, count: 4_000_000)
        for i in samples.indices { samples[i] = Float(7e-4 * random.gaussian()) }
        var time = 0.0
        while true {
            time -= log(max(random.nextUnit(), 1e-12)) / 1500
            let first = Int(time * rate)
            guard first < 1_999_900 else { return samples }
            let level = 0.02 * pow(10, random.nextUnit())
            let step = 2 * Double.pi * 0.8 * (random.nextUnit() - 0.5)
            for k in 0 ..< 40 {
                let t = Double(k)
                let envelope = level * exp(-t / 6)
                samples[2 * (first + k)] += Float(envelope * cos(step * t))
                samples[2 * (first + k) + 1] += Float(envelope * sin(step * t))
            }
        }
    }
}

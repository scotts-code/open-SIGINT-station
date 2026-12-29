// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
@testable import SIGINTSynthesis
import XCTest

/// The receiver model (ADC, clipping, passband, DC offset), volume scans
/// and the 2 to 6 GHz radar presets.
final class MicrowaveRadarTests: XCTestCase {
    // MARK: Receiver model

    func testEightBitSamplesSitOnTheADCGrid() throws {
        var scene = quietScene(emitters: [.cw(CWSpec(id: "c", offsetHz: 12_345, level: .dBFS(-10)))])
        scene.noisePowerDBFS = -45
        scene.receiver = ReceiverModel(adcBits: 8)
        let rendered = try SynthRenderer.render(scene)
        XCTAssertEqual(rendered.clippedValueCount, 0)
        for value in rendered.samples {
            let code = Double(value) * 128
            XCTAssertEqual(code, code.rounded(), accuracy: 1e-4)
            XCTAssertTrue((-128 ... 127).contains(code.rounded()))
        }
        // 8 bits: a step of 1/128, so 2 step^2 / 12 is -48.9 dBFS.
        XCTAssertEqual(rendered.truth.quantizationNoiseDBFS ?? 0, 10 * log10(2.0 / 12 / 128 / 128), accuracy: 1e-9)
        XCTAssertEqual(rendered.truth.receiver, scene.receiver)
    }

    func testClippingHoldsFullScaleAndIsCounted() throws {
        // +6 dBFS: amplitude 2, so I and Q each clip for a third of a cycle.
        var scene = quietScene(emitters: [.cw(CWSpec(id: "c", offsetHz: 1_000, level: .dBFS(6)))])
        scene.receiver = ReceiverModel(adcBits: 8)
        let rendered = try SynthRenderer.render(scene)
        let values = rendered.samples.map(Double.init)
        XCTAssertEqual(values.max() ?? 0, 127.0 / 128, accuracy: 1e-7)
        XCTAssertEqual(values.min() ?? 0, -1, accuracy: 1e-7)
        let fraction = Double(rendered.clippedValueCount) / Double(values.count)
        XCTAssertEqual(fraction, 2.0 / 3, accuracy: 0.02, "|cos| >= 1/2 for two thirds of a cycle")

        // Without quantization, only clipping.
        scene.receiver = ReceiverModel(clipLevel: 0.5)
        let clippedOnly = try SynthRenderer.render(scene).samples.map(Double.init)
        XCTAssertEqual(clippedOnly.max() ?? 0, 0.5, accuracy: 1e-7)
        XCTAssertTrue(clippedOnly.contains { abs($0) > 0.1 && abs($0) < 0.49 }, "unclipped values are not quantized")
    }

    func testDCOffsetAndValidation() throws {
        var scene = quietScene(emitters: [])
        scene.receiver = ReceiverModel(dcOffsetDBFS: -20)
        let rendered = try SynthRenderer.render(scene)
        XCTAssertEqual(meanPower(rendered.samples, 0 ..< 100), 0.01, accuracy: 1e-9)
        XCTAssertEqual(sample(rendered.samples, 5).re, sample(rendered.samples, 5).im)

        for bad in [ReceiverModel(adcBits: 1), ReceiverModel(clipLevel: 0), ReceiverModel(passbandHz: 2e6)] {
            scene.receiver = bad
            XCTAssertThrowsError(try SynthRenderer.truth(for: scene))
        }
    }

    func testPulsesAtFullScaleAreMarkedClipped() throws {
        let scene = MicrowaveRadars.scene(
            centerFrequencyHz: 2.9e9, duration: 0.04, seed: 1,
            emitters: MicrowaveRadars.asr(offsetHz: -4e6, level: .dBFS(6), beamPeakTime: 0.02),
            receiver: .hackRFOne(sampleRate: MicrowaveRadars.sampleRate), description: "test")
        let pulses = try SynthRenderer.truth(for: scene).emitters[0].pulses
        XCTAssertFalse(pulses.isEmpty)
        // Clipped exactly when the pulse's amplitude reaches full scale (0 dBFS).
        for p in pulses { XCTAssertEqual(p.clipped, p.amplitudeDBFS >= 0, "pulse \(p.index)") }
        XCTAssertTrue(pulses.contains { $0.clipped == true })
        XCTAssertTrue(pulses.contains { $0.clipped == false })
        // Without a receiver model nothing is marked.
        var ideal = scene
        ideal.receiver = nil
        XCTAssertTrue(try SynthRenderer.truth(for: ideal).emitters[0].pulses.allSatisfy { $0.clipped == nil })
    }

    // MARK: Sweeps wider than the band

    func testAltimeterIsHeardOnlyWhileItCrossesThePassband() throws {
        let scene = ScenePresets.altimeter(duration: 0.02)
        let truth = try SynthRenderer.truth(for: scene)
        let sweep = try XCTUnwrap(truth.emitters[0].sweep)
        XCTAssertEqual(sweep.bandwidthHz, 132.8e6, accuracy: 1)
        XCTAssertEqual(sweep.repetitionHz, 150)
        // The 15 MHz passband's skirts (5% of its half width) are at 50% amplitude 0.1875 MHz inside.
        XCTAssertEqual(sweep.observedLowerHz ?? 0, 4.3e9 - 7.3125e6, accuracy: 1)
        XCTAssertEqual(sweep.observedUpperHz ?? 0, 4.3e9 + 7.3125e6, accuracy: 1)
        // Triangle: 132.8 MHz in half of 1/150 s.
        XCTAssertEqual(sweep.crossingDuration ?? 0, 14.625e6 / (132.8e6 * 300), accuracy: 1e-9)
        let crossing = 15e6 / (132.8e6 * 300)  // any signal at all

        // Signal is present (well above noise) for two crossings per period.
        var quiet = scene
        quiet.noisePowerDBFS = nil
        quiet.receiver?.adcBits = nil
        quiet.emitters = [MicrowaveRadars.radioAltimeter(level: .dBFS(-20))]
        let samples = try SynthRenderer.render(quiet).samples
        let count = samples.count / 2
        let on = (0 ..< count).filter { magnitude(samples, $0) > 1e-4 }.count
        XCTAssertEqual(Double(on) / Double(count), 2 * crossing * 150, accuracy: 0.01)
        // While on, the frequency stays inside the passband.
        for n in stride(from: 0, to: count - 1, by: 97) where magnitude(samples, n) > 1e-4 && magnitude(samples, n + 1) > 1e-4 {
            XCTAssertLessThanOrEqual(abs(instantaneousFrequency(samples, n, sampleRate: scene.sampleRate)), 7.6e6)
        }

        // Without a passband the sweep is out of band.
        var noReceiver = scene
        noReceiver.receiver = nil
        XCTAssertThrowsError(try SynthRenderer.truth(for: noReceiver))
    }

    // MARK: Volume scans

    func testNEXRADVolumeScan() throws {
        let (cuts, pri) = MicrowaveRadars.nexradVolume()
        XCTAssertEqual(cuts.count, 3 * 2 + 11)
        let volume = cuts.reduce(0.0) { $0 + $1.duration }
        XCTAssertEqual(volume / 60, 4.6, accuracy: 0.1, "VCP 212 takes about 4.6 minutes")
        guard case .dwellSwitch(let dwells) = pri else { return XCTFail("expected dwell-and-switch") }
        for (cut, dwell) in zip(cuts, dwells) {
            XCTAssertEqual(cut.rotationPeriod, dwell.pri * Double(dwell.pulseCount), accuracy: 1e-9)
        }

        // One whole volume plus a little. Truth only, at a lower sample rate
        // (20 MS/s can't hold 4.7 minutes in one scene).
        let scene = SynthScene(sampleRate: 2e6, centerFrequencyHz: 2.9e9, duration: volume + 5, seed: 1, noisePowerDBFS: -40,
                               emitters: [MicrowaveRadars.nexrad(offsetHz: 0, firstPeakTime: 0.5)])
        let e = try SynthRenderer.truth(for: scene).emitters[0]
        let scan = try XCTUnwrap(e.scan)
        XCTAssertEqual(scan.kind, .elevationCuts)
        XCTAssertEqual(scan.cuts?.count, cuts.count + 1, "every cut, and the next volume's first")
        XCTAssertEqual(scan.peakTimes.first ?? 0, 0.5, accuracy: 1e-9)
        XCTAssertEqual(scan.peakTimes.count, cuts.count + 1, "one main-beam pass per rotation, and the next volume's first")
        XCTAssertEqual(scan.peakLevelsDB?.first, 0)
        XCTAssertEqual(scan.peakLevelsDB?[2] ?? 0, -12 * pow(0.4 / 0.925, 2), accuracy: 1e-9, "0.9 deg surveillance cut")
        XCTAssertEqual(scan.illuminationTime ?? 0, 0.925 / 360 * cuts[0].rotationPeriod, accuracy: 1e-9)

        // PRI follows the cut: surveillance cuts at 322 Hz, Doppler at 1014 Hz.
        for p in e.pulses.dropFirst() where p.toa < volume {
            guard let cut = p.cut, let before = p.priBefore else { continue }
            let expected = (cut < 6 && cut % 2 == 0) ? 1 / 322.0 : 1 / 1014.0
            // The first pulse of each cut still follows the previous cut's PRI.
            if abs(before - expected) > 1e-9 {
                let previousCut = e.pulses[p.index - 1].cut
                XCTAssertNotEqual(previousCut, cut, "pulse \(p.index) in cut \(cut): PRI \(before)")
            }
        }
        // Main-beam peaks: the strongest pulse of each rotation is at its level.
        let firstCut = e.pulses.filter { $0.cut == 0 }
        XCTAssertEqual(firstCut.map(\.amplitudeDBFS).max() ?? 0, e.powerDBFS, accuracy: 0.05)
        let topCut = e.pulses.filter { $0.cut == cuts.count - 1 }
        XCTAssertEqual(topCut.map(\.amplitudeDBFS).max() ?? 0, e.powerDBFS + cuts.last!.levelDB, accuracy: 0.05)
    }

    func testVolumeScanJSONRoundTrip() throws {
        let spec = MicrowaveRadars.nexrad(offsetHz: 1e6, firstPeakTime: 3)
        let data = try JSONEncoder().encode(spec)
        XCTAssertEqual(try JSONDecoder().decode(EmitterSpec.self, from: data), spec)
        let json = """
        {"type": "elevationCuts", "beamwidthDegrees": 1,
         "cuts": [{"rotationPeriod": 10, "rotations": 2, "levelDB": 0}, {"rotationPeriod": 8, "levelDB": -6}]}
        """
        let scan = try JSONDecoder().decode(ScanSpec.self, from: Data(json.utf8))
        XCTAssertEqual(scan.volumePeriod, 28)
        XCTAssertEqual(scan.gainDB(at: 5), 0, accuracy: 1e-12, "peak halfway through each rotation by default")
        XCTAssertEqual(scan.gainDB(at: 24), -6, accuracy: 1e-12)
        XCTAssertEqual(scan.gainDB(at: 21), -30 - 6, accuracy: 1e-12, "sidelobe floor plus the cut's level")
    }

    // MARK: Presets

    func testMicrowavePresetsUseTheirAllocations() throws {
        let allocations: [String: ClosedRange<Double>] = [
            "asr": 2.7e9 ... 2.9e9, "asr-b": 2.7e9 ... 2.9e9, "nexrad": 2.7e9 ... 3.0e9, "marine": 2.9e9 ... 3.1e9,
            "tdwr": 5.60e9 ... 5.65e9, "cband-wx": 5.60e9 ... 5.65e9, "altimeter": 4.2e9 ... 4.4e9,
        ]
        for name in ["sband", "sband-clipped", "cband", "altimeter"] {
            var scene = try XCTUnwrap(ScenePresets.scene(named: name))
            XCTAssertEqual(scene.sampleRate, 20e6, name)
            scene.duration = 0.05
            for e in try SynthRenderer.truth(for: scene).emitters {
                let band = try XCTUnwrap(allocations[e.id], e.id)
                let edges = e.frequencyEdges
                XCTAssertTrue(band.contains(e.carrierHz), "\(name) \(e.id) at \(e.carrierHz)")
                if e.family == .swept { XCTAssertTrue(band.contains(edges.lower) && band.contains(edges.upper), e.id) }
            }
        }
        // Each pulsed radar's main beam passes inside the default first second.
        for name in ["sband", "sband-clipped", "cband"] {
            let truth = try SynthRenderer.truth(for: try XCTUnwrap(ScenePresets.scene(named: name)))
            for e in truth.emitters where e.family == .pulsed {
                XCTAssertFalse(e.scan?.peakTimes.isEmpty ?? true, "\(name) \(e.id)")
            }
        }
    }
}

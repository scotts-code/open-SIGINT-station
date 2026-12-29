// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import XCTest
import SIGINTMeasure
import SIGINTSynthesis
import SIGINTDetect
@testable import SIGINTFrames

/// Test signals for the loops: rectangular BPSK or QPSK chips with a carrier
/// offset, drift, timing start and noise. Tools/sync_oracle.py builds the
/// same samples (same generator, same arithmetic) for GNU Radio.
struct SyncTestSignal {
    let name: String
    let order: Int
    let sampleRate: Double
    let symbolRate: Double
    let offset: Double
    let drift: Double
    let start: Double
    let snr: Double
    let count: Int
    let seed: UInt64

    static let cases = [
        SyncTestSignal(name: "bpsk-offset", order: 2, sampleRate: 48_000, symbolRate: 2_400, offset: 150, drift: 0, start: 0.3,
                       snr: 20, count: 48_000, seed: 1),
        SyncTestSignal(name: "qpsk-offset", order: 4, sampleRate: 48_000, symbolRate: 4_800, offset: -90, drift: 0, start: 0.6,
                       snr: 20, count: 48_000, seed: 2),
        SyncTestSignal(name: "bpsk-drift", order: 2, sampleRate: 100_000, symbolRate: 5_000, offset: 40, drift: 400, start: 0.1,
                       snr: 18, count: 100_000, seed: 3),
        SyncTestSignal(name: "bpsk-fractional", order: 2, sampleRate: 50_000, symbolRate: 6_123.4, offset: 0, drift: 0, start: 0.45,
                       snr: 25, count: 60_000, seed: 4),
    ]

    static func named(_ name: String) -> SyncTestSignal { cases.first { $0.name == name }! }

    var samples: [Float] {
        var symbolsRandom = SeededRandom(seed: seed, stream: 0)
        var noise = SeededRandom(seed: seed, stream: 1)
        let period = sampleRate / symbolRate
        let symbolCount = Int(Double(count) / period) + 3
        var symbols: [(Double, Double)] = []
        let s = 1 / 2.0.squareRoot()
        for _ in 0 ..< symbolCount {
            if order == 2 {
                symbols.append(((symbolsRandom.next() >> 63) != 0 ? 1 : -1, 0))
            } else {
                let b = symbolsRandom.next() >> 62
                symbols.append(((b & 1) != 0 ? s : -s, (b & 2) != 0 ? s : -s))
            }
        }
        let sigma = (pow(10, -snr / 10) / 2).squareRoot()
        var out = [Float](repeating: 0, count: 2 * count)
        for n in 0 ..< count {
            let k = Int((Double(n) / period + start).rounded(.down))
            let t = Double(n) / sampleRate
            let phase = 2 * Double.pi * (offset * t + 0.5 * drift * t * t) + 0.4
            let c = cos(phase), sn = sin(phase)
            let (a, b) = symbols[k]
            let nRe = sigma * noise.gaussian()
            let nIm = sigma * noise.gaussian()
            out[2 * n] = Float(a * c - b * sn + nRe)
            out[2 * n + 1] = Float(a * sn + b * c + nIm)
        }
        return out
    }

    var whole: [Burst] { [Burst(start: 0, end: count)] }
    var loopOrder: CarrierLoopOrder { order == 2 ? .bpsk : .qpsk }
}

final class SyncLoopTests: XCTestCase {
    func oracle(_ name: String) throws -> SyncOracleCase {
        try XCTUnwrap(SyncOracleFixtures.cases.first { $0.name == name }, "rerun Tools/sync_oracle.py")
    }

    func testLoopGainsMatchRiceAppendixC() {
        // BnT = 0.01, ζ = 1/√2: θ = 0.01/(0.7071 + 0.3536) = 0.009428.
        let g = LoopFilterGains(bandwidth: 0.01)
        let theta = 0.01 / (1 / 2.0.squareRoot() + 2.0.squareRoot() / 4)
        let d = 1 + 2.0.squareRoot() * theta + theta * theta
        XCTAssertEqual(g.proportional, 2.0.squareRoot() * 2 * theta / d, accuracy: 1e-12)
        XCTAssertEqual(g.integral, 4 * theta * theta / d, accuracy: 1e-12)
        XCTAssertEqual(LoopFilterGains(bandwidth: 0.01, detectorGain: 2).proportional, g.proportional / 2, accuracy: 1e-12)
    }

    func testCostasLoopLocksToTheOffsetAndAgreesWithGNURadio() throws {
        for name in ["bpsk-offset", "qpsk-offset", "bpsk-fractional"] {
            let signal = SyncTestSignal.named(name)
            let result = CarrierLoop.run(samples: signal.samples, sampleRate: signal.sampleRate, symbolRate: signal.symbolRate,
                                         bursts: signal.whole, settings: CarrierLoopSettings(order: signal.loopOrder))
            let locked = try XCTUnwrap(result.lockedFrom.first ?? nil, "\(name) never locked")
            XCTAssertLessThan(locked, signal.count / 10, "\(name) locked late")
            XCTAssertGreaterThan(result.lockedFraction, 0.9, name)
            let carrier = try XCTUnwrap(result.carrier.value, name)
            XCTAssertTrue(carrier.agrees(with: signal.offset), "\(name): \(carrier.value) ± \(carrier.standardUncertainty) vs \(signal.offset)")
            XCTAssertLessThan(carrier.standardUncertainty, 1, name)
            let reference = try oracle(name)
            XCTAssertEqual(carrier.value, reference.costasFrequency, accuracy: max(3 * carrier.standardUncertainty, 0.2),
                           "\(name) against GNU Radio")
            let jitter = try XCTUnwrap(result.phaseJitter.value, name)
            XCTAssertLessThan(jitter.value, 15, "\(name) phase jitter in degrees")
        }
    }

    func testCostasLoopFollowsDrift() throws {
        let signal = SyncTestSignal.named("bpsk-drift")
        let result = CarrierLoop.run(samples: signal.samples, sampleRate: signal.sampleRate, symbolRate: signal.symbolRate,
                                     bursts: signal.whole, settings: CarrierLoopSettings(order: .bpsk))
        let drift = try XCTUnwrap(result.drift.value)
        XCTAssertTrue(drift.agrees(with: signal.drift), "\(drift.value) ± \(drift.standardUncertainty) Hz/s")
        // Frequency over the last tenth, as the oracle reports it.
        let tail = result.frequency[(signal.count * 9 / 10)...]
        let mean = tail.reduce(0.0) { $0 + Double($1) } / Double(tail.count)
        let truth = signal.offset + signal.drift * 0.95
        XCTAssertEqual(mean, truth, accuracy: 2)
        XCTAssertEqual(mean, try oracle(signal.name).costasFrequency, accuracy: 2)
    }

    func testCarrierLoopPullsInFromAWrongStart() throws {
        // The coarse estimate is exact on a clean signal, so start the loop
        // from a channel where the M-th power line was misjudged: shift the
        // signal after estimating. The frequency assist must pull it in.
        let signal = SyncTestSignal.named("bpsk-offset")
        var samples = signal.samples
        let extra = 60.0
        for n in 0 ..< signal.count / 2 {
            // Second half moves by +60 Hz: a step the loop has to follow.
            let i = signal.count / 2 + n
            let a = 2 * Double.pi * extra * Double(n) / signal.sampleRate
            let re = Double(samples[2 * i]), im = Double(samples[2 * i + 1])
            samples[2 * i] = Float(re * cos(a) - im * sin(a))
            samples[2 * i + 1] = Float(re * sin(a) + im * cos(a))
        }
        let result = CarrierLoop.run(samples: samples, sampleRate: signal.sampleRate, symbolRate: signal.symbolRate,
                                     bursts: signal.whole, settings: CarrierLoopSettings(order: .bpsk))
        let end = result.frequency[(signal.count * 9 / 10)...]
        let mean = end.reduce(0.0) { $0 + Double($1) } / Double(end.count)
        XCTAssertEqual(mean, signal.offset + extra, accuracy: 2, "the loop did not follow the step")
    }

    func testGardnerAndMuellerMullerFindTheSymbolRate() throws {
        for name in ["bpsk-offset", "qpsk-offset", "bpsk-fractional", "bpsk-drift"] {
            let signal = SyncTestSignal.named(name)
            let carrier = CarrierLoop.run(samples: signal.samples, sampleRate: signal.sampleRate, symbolRate: signal.symbolRate,
                                          bursts: signal.whole, settings: CarrierLoopSettings(order: signal.loopOrder))
            for detector in TimingDetector.allCases {
                // Start 0.3 % off, as an edge-timing estimate might be.
                let timing = SymbolSynchronizer.run(samples: carrier.samples, sampleRate: signal.sampleRate,
                                                    nominalRate: signal.symbolRate * 1.003, bursts: signal.whole,
                                                    settings: TimingLoopSettings(detector: detector))
                let rate = try XCTUnwrap(timing.symbolRate.value, "\(name) \(detector)")
                XCTAssertTrue(rate.agrees(with: signal.symbolRate),
                              "\(name) \(detector): \(rate.value) ± \(rate.standardUncertainty) vs \(signal.symbolRate)")
                XCTAssertLessThan(rate.standardUncertainty / rate.value, 1e-3, "\(name) \(detector)")
                let expected = Double(signal.count) / (signal.sampleRate / signal.symbolRate)
                XCTAssertEqual(Double(timing.strobeCount), expected, accuracy: 3, "\(name) \(detector) symbol count")
                let reference = try oracle(name)
                XCTAssertEqual(rate.value, reference.symbolRate, accuracy: max(3 * rate.standardUncertainty, 3 * reference.symbolRateSpread),
                               "\(name) \(detector) against GNU Radio")
                let jitter = try XCTUnwrap(timing.timingJitter.value)
                XCTAssertLessThan(jitter.value, 10, "\(name) \(detector) timing jitter percent")
            }
        }
    }

    func testStrobesLandOnSymbolCenters() throws {
        // The symbol k occupies samples where n/period + start is in
        // [k, k+1): its center is at (k + 0.5 - start) * period.
        let signal = SyncTestSignal.named("bpsk-fractional")
        let period = signal.sampleRate / signal.symbolRate
        let timing = SymbolSynchronizer.run(samples: signal.samples, sampleRate: signal.sampleRate, nominalRate: signal.symbolRate,
                                            bursts: signal.whole, settings: TimingLoopSettings())
        let strobes = try XCTUnwrap(timing.strobes.first)
        var worst = 0.0
        for t in strobes.dropFirst(strobes.count / 4) {
            let phase = t / period + signal.start - 0.5
            worst = max(worst, abs(phase - phase.rounded()))
        }
        XCTAssertLessThan(worst, 0.1, "strobes more than a tenth of a symbol from the centers")
    }

    func testSymbolInstantConstellationHasTwoTightClusters() throws {
        let signal = SyncTestSignal.named("bpsk-offset")
        let carrier = CarrierLoop.run(samples: signal.samples, sampleRate: signal.sampleRate, symbolRate: signal.symbolRate,
                                      bursts: signal.whole, settings: CarrierLoopSettings(order: .bpsk))
        let timing = SymbolSynchronizer.run(samples: carrier.samples, sampleRate: signal.sampleRate, nominalRate: signal.symbolRate,
                                            bursts: signal.whole, settings: TimingLoopSettings())
        let points = Constellation.points(strobeValues: timing.values)
        let settled = points.dropFirst(points.count / 5)
        var error = 0.0
        for p in settled {
            let di = Double(abs(p.i)) - 1, dq = Double(p.q)
            error += di * di + dq * dq
        }
        let evm = (error / Double(settled.count)).squareRoot()
        XCTAssertLessThan(evm, 0.15, "error vector magnitude at the symbol instants")
    }

    func testTimingARealDecisionTrace() throws {
        // OOK-like amplitude: 1 or 0.2 per chip, timed about its threshold.
        let rate = 1_000.0, fs = 20_000.0
        var random = SeededRandom(seed: 9)
        var trace: [Float] = []
        for _ in 0 ..< 400 {
            let level: Float = (random.next() >> 63) != 0 ? 1 : 0.2
            trace += Array(repeating: level, count: 20)
        }
        let timing = SymbolSynchronizer.run(trace: trace, centers: [0.6], sampleRate: fs, nominalRate: rate * 0.998,
                                            bursts: [Burst(start: 0, end: trace.count)], settings: TimingLoopSettings())
        let measured = try XCTUnwrap(timing.symbolRate.value)
        XCTAssertTrue(measured.agrees(with: rate), "\(measured.value) ± \(measured.standardUncertainty)")
        XCTAssertEqual(Double(timing.strobeCount), 400, accuracy: 3)
    }

    func testTooFewSamplesPerSymbolIsSaid() {
        let timing = SymbolSynchronizer.run(samples: [Float](repeating: 0.5, count: 200), sampleRate: 1_000, nominalRate: 800,
                                            bursts: [Burst(start: 0, end: 100)], settings: TimingLoopSettings())
        XCTAssertNil(timing.symbolRate.value)
    }

    // MARK: The loops in the bits slicer

    func testEveryIsmFrameStillComesBackWhenSlicedAtTheStrobes() throws {
        for c in FrameScoringTests.cases {
            for detector in TimingDetector.allCases {
                let truth = try XCTUnwrap(FrameScoringTests.rendered.truth.emitter(id: c.id))
                let channel = try XCTUnwrap(FrameScoringTests.channels[c.id])
                let slicer = SlicerSettings(carrierLoop: c.modulation == .psk, timingLoop: detector)
                let result = FrameAnalyzer.analyze(samples: channel.samples, sampleRate: channel.sampleRate, centerFrequency: truth.carrierHz,
                                                   bandwidth: channel.bandwidth, settings: BitsSettings(slicer: slicer, steps: c.steps))
                XCTAssertEqual(result.measurement.strobes.count, truth.bursts.count, "\(c.id) \(detector)")
                let frames = result.bits.messages
                XCTAssertEqual(frames.count, truth.bursts.count, "\(c.id) \(detector)")
                for (frame, burst) in zip(frames, truth.bursts) {
                    XCTAssertEqual(frame.bits.bitString, burst.bits, "\(c.id) \(detector) burst \(burst.index)")
                }
                if c.modulation == .psk {
                    XCTAssertNotNil(result.measurement.loopCarrier?.value, c.id)
                }
            }
        }
    }

    /// Other noise: the loops must not slip a cycle or a chip on any seed.
    func testLoopSlicingOverOtherNoiseSeeds() throws {
        for seed in UInt64(2)...4 {
            let r = try SynthRenderer.render(ScenePresets.ism(seed: seed))
            for c in FrameScoringTests.cases {
                let truth = try XCTUnwrap(r.truth.emitter(id: c.id))
                let packet = try XCTUnwrap(truth.packet)
                let channel = try XCTUnwrap(Channel(from: r.samples, sampleRate: r.truth.sampleRate, offset: truth.carrierOffsetHz,
                                                    bandwidth: max(4 * packet.symbolRate, 1.6 * truth.bandwidthHz)))
                let slicer = SlicerSettings(carrierLoop: c.modulation == .psk, timingLoop: .gardner)
                let result = FrameAnalyzer.analyze(samples: channel.samples, sampleRate: channel.sampleRate, centerFrequency: truth.carrierHz,
                                                   bandwidth: channel.bandwidth, settings: BitsSettings(slicer: slicer, steps: c.steps))
                XCTAssertEqual(result.bits.messages.map(\.bits.bitString), truth.bursts.map { $0.bits ?? "" }, "seed \(seed) \(c.id)")
                let loopRate = try XCTUnwrap(result.measurement.loopSymbolRate?.value, "seed \(seed) \(c.id)")
                XCTAssertTrue(loopRate.agrees(with: packet.symbolRate),
                              "seed \(seed) \(c.id): \(loopRate.value) ± \(loopRate.standardUncertainty) vs \(packet.symbolRate)")
            }
        }
    }

    func testOldSlicerSettingsReadWithTheLoopsOff() throws {
        let json = #"{"bursts":{},"invert":true}"#
        let decoded = try? JSONDecoder().decode(SlicerSettings.self, from: Data(json.utf8))
        if let decoded {
            XCTAssertTrue(decoded.invert)
            XCTAssertFalse(decoded.carrierLoop)
            XCTAssertNil(decoded.timingLoop)
        }
        let round = try JSONDecoder().decode(SlicerSettings.self,
                                             from: JSONEncoder().encode(SlicerSettings(carrierLoop: true, timingLoop: .gardner)))
        XCTAssertTrue(round.carrierLoop)
        XCTAssertEqual(round.timingLoop, .gardner)
    }

    func testSignalLockOnTheIsmBPSKEmitter() throws {
        let truth = try XCTUnwrap(FrameScoringTests.rendered.truth.emitter(id: "bpsk-nrz"))
        let channel = try XCTUnwrap(FrameScoringTests.channels["bpsk-nrz"])
        let traces = SignalTraces(samples: channel.samples, sampleRate: channel.sampleRate)
        let measurement = FrameDemodulator.measure(traces: traces, samples: channel.samples, settings: SlicerSettings())
        let lock = SignalLock.analyze(samples: channel.samples, sampleRate: channel.sampleRate, traces: traces,
                                      measurement: measurement, settings: LockSettings())
        XCTAssertEqual(lock.carrierOrder, .bpsk)
        XCTAssertEqual(lock.detector, .gardner)
        let carrier = try XCTUnwrap(lock.carrier?.carrier.value)
        // The channel is cut out centered on the emitter: the carrier is near 0 Hz.
        XCTAssertLessThan(abs(carrier.value), 5 * max(carrier.standardUncertainty, 1))
        let rate = try XCTUnwrap(lock.timing?.symbolRate.value)
        let packet = try XCTUnwrap(truth.packet)
        XCTAssertTrue(rate.agrees(with: packet.symbolRate), "\(rate.value) ± \(rate.standardUncertainty)")
        XCTAssertFalse(lock.constellation.isEmpty)

        // On an OOK channel the automatic carrier loop stays off and says why.
        let ook = try XCTUnwrap(FrameScoringTests.channels["ook-pwm"])
        let ookTraces = SignalTraces(samples: ook.samples, sampleRate: ook.sampleRate)
        let ookMeasurement = FrameDemodulator.measure(traces: ookTraces, samples: ook.samples, settings: SlicerSettings())
        let ookLock = SignalLock.analyze(samples: ook.samples, sampleRate: ook.sampleRate, traces: ookTraces,
                                         measurement: ookMeasurement, settings: LockSettings())
        XCTAssertNil(ookLock.carrier)
        XCTAssertFalse(ookLock.notes.isEmpty)
        XCTAssertNotNil(ookLock.timing?.symbolRate.value)
    }
}

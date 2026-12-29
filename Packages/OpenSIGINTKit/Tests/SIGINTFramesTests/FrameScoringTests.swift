// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import XCTest
import SIGINTCore
import SIGINTDecode
import SIGINTDetect
import SIGINTMeasure
import SIGINTSynthesis
@testable import SIGINTFrames

/// Scores the bits workspace against the synthetic `ism` scene, the way
/// Phase 2 is scored against its presets: every measured value must agree
/// with the truth within 3 standard uncertainties, and every frame's bits
/// must come back exactly.
final class FrameScoringTests: XCTestCase {
    struct Case {
        let id: String
        let steps: [LineStep]
        let modulation: FrameModulation
    }

    static let cases = [
        Case(id: "ook-pwm", steps: [.pwm], modulation: .ook),
        Case(id: "fsk-manchester", steps: [.manchester(ieee: true)], modulation: .fsk),
        Case(id: "ask-nrz", steps: [], modulation: .ask),
        Case(id: "bpsk-nrz", steps: [], modulation: .psk),
    ]

    static let rendered: (samples: [Float], truth: GroundTruth) = {
        let r = try! SynthRenderer.render(ScenePresets.ism())
        return (r.samples, r.truth)
    }()

    /// The emitter cut out as the inspector would: shifted to 0 Hz and
    /// filtered to about twice its nominal bandwidth.
    static func channel(_ truth: EmitterTruth) -> Channel {
        let r = rendered
        return Channel(from: r.samples, sampleRate: r.truth.sampleRate, offset: truth.carrierOffsetHz,
                       bandwidth: max(4 * (truth.packet?.symbolRate ?? 0), 1.6 * truth.bandwidthHz))!
    }

    static let channels: [String: Channel] = {
        var out: [String: Channel] = [:]
        for c in cases { out[c.id] = channel(rendered.truth.emitter(id: c.id)!) }
        return out
    }()

    func analysis(_ c: Case, policy: PrivacyPolicy = .usDefault) throws -> (FrameAnalysis, EmitterTruth, Channel) {
        let truth = try XCTUnwrap(Self.rendered.truth.emitter(id: c.id))
        let channel = try XCTUnwrap(Self.channels[c.id])
        let result = FrameAnalyzer.analyze(samples: channel.samples, sampleRate: channel.sampleRate, centerFrequency: truth.carrierHz,
                                           bandwidth: channel.bandwidth, settings: BitsSettings(steps: c.steps), policy: policy)
        return (result, truth, channel)
    }

    func testModulationSymbolRateAndBitsForEveryEmitter() throws {
        for c in Self.cases {
            let (result, truth, channel) = try analysis(c)
            let packet = try XCTUnwrap(truth.packet)
            XCTAssertEqual(result.measurement.modulation, c.modulation, "\(c.id): \(String(describing: result.measurement.evidence))")
            XCTAssertEqual(result.measurement.search.bursts.count, truth.bursts.count, c.id)
            let rate = try XCTUnwrap(result.measurement.symbolRate.value, c.id)
            XCTAssertTrue(rate.agrees(with: packet.symbolRate), "\(c.id): \(rate.value) ± \(rate.standardUncertainty) vs \(packet.symbolRate)")
            XCTAssertLessThan(rate.standardUncertainty / rate.value, 0.01, c.id)

            let frames = result.bits.messages
            XCTAssertEqual(frames.count, truth.bursts.count, c.id)
            for (frame, burst) in zip(frames, truth.bursts) {
                XCTAssertEqual(frame.bits.bitString, burst.bits, "\(c.id) burst \(burst.index)")
                XCTAssertEqual(frame.codeErrors, 0, c.id)
                let start = Double(frame.start) / channel.sampleRate
                XCTAssertEqual(start, burst.start, accuracy: 3 / packet.symbolRate, "\(c.id) start")
            }
        }
    }

    /// The same scene with other noise: every frame still comes back.
    func testEveryFrameOverOtherNoiseSeeds() throws {
        for seed in UInt64(2)...4 {
            let r = try SynthRenderer.render(ScenePresets.ism(seed: seed))
            for c in Self.cases {
                let truth = try XCTUnwrap(r.truth.emitter(id: c.id))
                let packet = try XCTUnwrap(truth.packet)
                let channel = try XCTUnwrap(Channel(from: r.samples, sampleRate: r.truth.sampleRate, offset: truth.carrierOffsetHz,
                                                    bandwidth: max(4 * packet.symbolRate, 1.6 * truth.bandwidthHz)))
                let result = FrameAnalyzer.analyze(samples: channel.samples, sampleRate: channel.sampleRate, centerFrequency: truth.carrierHz,
                                                   bandwidth: channel.bandwidth, settings: BitsSettings(steps: c.steps))
                XCTAssertEqual(result.bits.messages.map(\.bits.bitString), truth.bursts.map { $0.bits ?? "" }, "seed \(seed) \(c.id)")
                XCTAssertTrue(result.measurement.symbolRate.value?.agrees(with: packet.symbolRate) ?? false, "seed \(seed) \(c.id)")
            }
        }
    }

    func testFSKTonesAndStructure() throws {
        let (fsk, truth, _) = try analysis(Self.cases[1])
        let dev = try XCTUnwrap(truth.packet?.deviationHz)
        XCTAssertEqual(fsk.measurement.tones.count, 2)
        XCTAssertEqual(fsk.measurement.tones[0], -dev, accuracy: 0.05 * dev)
        XCTAssertEqual(fsk.measurement.tones[1], dev, accuracy: 0.05 * dev)
        let structure = try XCTUnwrap(fsk.structure)
        XCTAssertEqual(structure.preambleBits, 16)
        XCTAssertEqual(Array(structure.commonStart.prefix(16)).hexString, "2dd4", "the sync word follows the preamble")
        let interval = try XCTUnwrap(structure.packetInterval.value)
        XCTAssertTrue(interval.agrees(with: 0.25), "\(interval)")
    }

    func testOOKRepeatsAndCopyGap() throws {
        let (ook, truth, _) = try analysis(Self.cases[0])
        let structure = try XCTUnwrap(ook.structure)
        XCTAssertTrue(ook.measurement.search.keyed)
        XCTAssertEqual(structure.copiesPerPacket, 3)
        XCTAssertEqual(structure.groups.count, 2)
        let gap = try XCTUnwrap(structure.copyGap.value)
        XCTAssertEqual(gap.value, truth.packet?.repeatGap ?? 0, accuracy: 2 / 4_000.0, "within two chips: edges are smoothed")
        let interval = try XCTUnwrap(structure.packetInterval.value)
        XCTAssertEqual(interval.value, 0.4, accuracy: 1e-3)
    }

    func testCRCSearchFindsThePresetsUsed() throws {
        for (c, crc) in [(Self.cases[0], CRCParameters.crc8), (Self.cases[1], .crc16IBM3740), (Self.cases[3], .crc32)] {
            let (result, _, _) = try analysis(c)
            // Data starts after preamble and sync: preamble + 16 sync bits.
            let preamble = result.structure?.preambleBits ?? 0
            let matches = CRCSearch.search(result.bits.messages.map(\.bits), extraStarts: [preamble + 16])
            XCTAssertTrue(matches.contains { $0.parameters == crc && $0.dataStart == preamble + 16 }, "\(c.id): \(matches.map(\.id))")
        }
        let (ask, _, _) = try analysis(Self.cases[2])
        XCTAssertFalse(ask.crcMatches.contains { $0.parameters.width >= 16 }, "the ASK frames carry no CRC")
    }

    func testPrivacyGateBlocksSlicingButNotMeasurement() throws {
        var policy = PrivacyPolicy.usDefault
        policy.blockedBands.append(BlockedBand(name: "test", lowerHz: 433e6, upperHz: 435e6, reason: "test block"))
        let (blocked, truth, _) = try analysis(Self.cases[1], policy: policy)
        guard case .blocked(let reasons) = blocked.bits else { return XCTFail("expected a block") }
        XCTAssertTrue(reasons.contains { $0.contains("test block") })
        XCTAssertNil(blocked.structure)
        XCTAssertTrue(blocked.measurement.symbolRate.value?.agrees(with: truth.packet?.symbolRate ?? 0) ?? false,
                      "externals are still measured")

        var modeBlocked = PrivacyPolicy.usDefault
        modeBlocked.blockedModes.append(BlockedMode(mode: BitsDecoder.mode, reason: "no bits"))
        let (byMode, _, _) = try analysis(Self.cases[0], policy: modeBlocked)
        XCTAssertEqual(byMode.bits.messages, [])

        let channel = Self.channel(truth)
        let unknown = FrameAnalyzer.analyze(samples: channel.samples, sampleRate: channel.sampleRate, centerFrequency: nil,
                                            bandwidth: channel.bandwidth, settings: BitsSettings())
        guard case .blocked = unknown.bits else { return XCTFail("an unknown frequency cannot be checked") }
    }

    func testUserSetRateAndModulation() throws {
        let truth = try XCTUnwrap(Self.rendered.truth.emitter(id: "ask-nrz"))
        let channel = Self.channel(truth)
        let settings = BitsSettings(slicer: SlicerSettings(modulation: .ask, symbolRate: 2_400, invert: true))
        let result = FrameAnalyzer.analyze(samples: channel.samples, sampleRate: channel.sampleRate, centerFrequency: truth.carrierHz,
                                           bandwidth: channel.bandwidth, settings: settings)
        XCTAssertTrue(result.measurement.symbolRateIsUserSet)
        XCTAssertEqual(result.measurement.symbolRate.value?.standardUncertainty, 0)
        let expected = String(truth.bursts[0].bits!.map { $0 == "1" ? "0" : "1" })
        XCTAssertEqual(result.bits.messages.first?.bits.bitString, expected)
    }
}

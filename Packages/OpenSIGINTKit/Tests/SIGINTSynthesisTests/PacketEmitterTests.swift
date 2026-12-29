// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import XCTest
import SIGINTCore
@testable import SIGINTSynthesis

final class PacketEmitterTests: XCTestCase {
    func testFrameBitsAndLineCodes() {
        let bits = PacketSpec.frameBits(preamble: 4, sync: [0x2D], payload: [0x81], crc: nil)
        XCTAssertEqual(bits.map { $0 ? "1" : "0" }.joined(), "1010" + "00101101" + "10000001")
        XCTAssertEqual(PacketSpec.LineCode.manchester.chips(false), [true, false])
        XCTAssertEqual(PacketSpec.LineCode.manchester.chips(true), [false, true])
        XCTAssertEqual(PacketSpec.LineCode.pwm.chips(true), [true, true, true, false])
        XCTAssertEqual(PacketSpec.LineCode.pwm.chips(false), [true, false, false, false])
        let withCRC = PacketSpec.frameBits(preamble: 0, sync: [], payload: Array("123456789".utf8), crc: .crc8)
        XCTAssertEqual(Array(withCRC.suffix(8)), CRCParameters.crc8.bits(of: 0xF4))
    }

    func testOOKPWMTimingCopiesAndTruth() throws {
        let rate = 200_000.0
        let scene = quietScene(sampleRate: rate, duration: 0.2, emitters: [
            .packet(PacketSpec(id: "p", offsetHz: 0, level: .dBFS(0), modulation: .ook, symbolRate: 4_000, lineCode: .pwm,
                               preambleBits: 4, syncWord: "", payloads: ["a5"], crc: "CRC-8/SMBUS", repeats: 2, repeatGap: 0.002,
                               packetInterval: 0.1, firstPacketTime: 0.01)),
        ])
        let rendered = try SynthRenderer.render(scene)
        let truth = rendered.truth.emitters[0]
        let packet = try XCTUnwrap(truth.packet)
        XCTAssertEqual(truth.kind, .packet)
        XCTAssertEqual(truth.family, .burst)
        XCTAssertEqual(packet.bitRate, 1_000)
        XCTAssertEqual(packet.repeats, 2)
        XCTAssertEqual(truth.bandwidthHz, 8_000)
        // 4 + 8 + 8 bits, 4 chips each, at 4000 chips/s: 20 ms per copy.
        XCTAssertEqual(truth.bursts.count, 4, "two packets of two copies fit before 0.2 s")
        XCTAssertEqual(truth.bursts[2].packetIndex, 1)
        XCTAssertEqual(truth.bursts[2].start, 0.11, accuracy: 1e-12)
        XCTAssertEqual(truth.bursts[0].duration, 0.02, accuracy: 1e-12)
        XCTAssertEqual(truth.bursts[1].start, 0.01 + 0.02 + 0.002, accuracy: 1e-12)
        XCTAssertEqual(truth.bursts[0].bits, "1010" + "10100101" + String(CRCParameters.crc8.compute([0xA5]), radix: 2).leftPad(8))
        XCTAssertEqual(truth.bursts[1].bits, truth.bursts[0].bits)
        XCTAssertEqual(truth.bursts[0].payloadHex, "a5")
        XCTAssertEqual(truth.bursts[1].copyIndex, 1)

        // First bit is 1: chips 1 1 1 0, each 250 us = 50 samples.
        let start = 2_000
        XCTAssertEqual(magnitude(rendered.samples, start - 1), 0)
        XCTAssertEqual(magnitude(rendered.samples, start + 10), 1, accuracy: 1e-9)
        XCTAssertEqual(magnitude(rendered.samples, start + 140), 1, accuracy: 1e-9)
        XCTAssertEqual(magnitude(rendered.samples, start + 160), 0)
        // Second bit is 0: chips 1 0 0 0.
        XCTAssertEqual(magnitude(rendered.samples, start + 210), 1, accuracy: 1e-9)
        XCTAssertEqual(magnitude(rendered.samples, start + 260), 0)
    }

    func testFSKIsPhaseContinuousAndBPSKFlips() throws {
        let rate = 400_000.0
        let fsk = try SynthRenderer.render(quietScene(sampleRate: rate, duration: 0.01, emitters: [
            .packet(PacketSpec(id: "f", offsetHz: 50_000, level: .dBFS(0), modulation: .fsk, symbolRate: 10_000, deviationHz: 20_000,
                               preambleBits: 8, syncWord: "", payloads: ["ff"], packetInterval: 0.009, firstPacketTime: 0.001)),
        ]))
        let start = 400
        // Preamble 1 0 1 0 ...: chip 0 at +dev, chip 1 at -dev, 40 samples each.
        XCTAssertEqual(instantaneousFrequency(fsk.samples, start + 20, sampleRate: rate), 70_000, accuracy: 1)
        XCTAssertEqual(instantaneousFrequency(fsk.samples, start + 60, sampleRate: rate), 30_000, accuracy: 1)
        // Phase continuity: no sample-to-sample step bigger than the tone allows.
        for n in (start + 1)..<(start + 600) {
            let f = instantaneousFrequency(fsk.samples, n, sampleRate: rate)
            XCTAssertTrue(f > 29_000 && f < 71_000, "sample \(n): \(f)")
        }
        XCTAssertEqual(fsk.truth.emitters[0].bandwidthHz, 50_000)

        let psk = try SynthRenderer.render(quietScene(sampleRate: rate, duration: 0.01, emitters: [
            .packet(PacketSpec(id: "b", offsetHz: 0, level: .dBFS(0), modulation: .bpsk, symbolRate: 10_000,
                               preambleBits: 2, syncWord: "", payloads: ["00"], packetInterval: 0.009, firstPacketTime: 0.001)),
        ]))
        XCTAssertEqual(sample(psk.samples, start + 20).re, 1, accuracy: 1e-6, "bit 1: phase 0")
        XCTAssertEqual(sample(psk.samples, start + 60).re, -1, accuracy: 1e-6, "bit 0: phase pi")
    }

    func testASKDepthAndRandomPayloadsAreSeeded() throws {
        let rate = 100_000.0
        let spec = PacketSpec(id: "a", offsetHz: 0, level: .dBFS(0), modulation: .ask, symbolRate: 1_000, askDepth: 0.75,
                              preambleBits: 2, syncWord: "", payloadBytes: 2, packetInterval: 0.03, firstPacketTime: 0.001)
        let a = try SynthRenderer.render(quietScene(sampleRate: rate, duration: 0.1, emitters: [.packet(spec)]))
        XCTAssertEqual(magnitude(a.samples, 100 + 50), 1, accuracy: 1e-9)
        XCTAssertEqual(magnitude(a.samples, 100 + 150), 0.25, accuracy: 1e-9)
        let b = try SynthRenderer.render(quietScene(sampleRate: rate, duration: 0.1, emitters: [.packet(spec)]))
        XCTAssertEqual(a.truth.emitters[0].bursts.map(\.payloadHex), b.truth.emitters[0].bursts.map(\.payloadHex))
        XCTAssertEqual(a.truth.emitters[0].bursts.count, 3)
        XCTAssertEqual(a.truth.emitters[0].bursts[0].payloadHex?.count, 4)
    }

    func testRejectsBadSpecsAndRoundTripsJSON() throws {
        func plan(_ spec: PacketSpec) throws { _ = try SynthRenderer.truth(for: quietScene(emitters: [.packet(spec)])) }
        XCTAssertThrowsError(try plan(PacketSpec(id: "x", offsetHz: 0, level: .dBFS(0), modulation: .ook, symbolRate: 400_000, packetInterval: 1)))
        XCTAssertThrowsError(try plan(PacketSpec(id: "x", offsetHz: 0, level: .dBFS(0), modulation: .ook, symbolRate: 1_000, crc: "CRC-99", packetInterval: 1)))
        XCTAssertThrowsError(try plan(PacketSpec(id: "x", offsetHz: 0, level: .dBFS(0), modulation: .ook, symbolRate: 1_000, packetInterval: 0.001)))
        XCTAssertThrowsError(try plan(PacketSpec(id: "x", offsetHz: 0, level: .dBFS(0), modulation: .ook, symbolRate: 1_000, syncWord: "zz", packetInterval: 1)))

        let scene = ScenePresets.ism()
        let decoded = try SynthScene.decode(from: try scene.encoded())
        XCTAssertEqual(decoded, scene)
        let truth = try SynthRenderer.truth(for: scene)
        XCTAssertEqual(truth.emitters.map(\.kind), [.packet, .packet, .packet, .packet])
        XCTAssertEqual(truth.emitter(id: "ook-pwm")?.bursts.count, 6, "two packets of three copies")
        XCTAssertTrue(truth.emitters.allSatisfy { !$0.bursts.isEmpty && $0.bursts.allSatisfy { $0.bits != nil } })
    }

    func testAnnotationsCarryTheBits() throws {
        let truth = try SynthRenderer.truth(for: ScenePresets.ism())
        let annotations = SynthAnnotations.annotations(for: truth, perPulse: true)
        let copy = try XCTUnwrap(annotations.first { $0.fields["oss:emitter"] == .string("ook-pwm") && $0.fields["oss:copy_index"] == .int(2) })
        XCTAssertEqual(copy.fields["oss:bits"], .string(truth.emitter(id: "ook-pwm")?.bursts[2].bits ?? ""))
        XCTAssertEqual(copy.fields["oss:payload_hex"], .string("a1b2c3d4"))
    }
}

private extension String {
    func leftPad(_ width: Int) -> String { String(repeating: "0", count: max(0, width - count)) + self }
}

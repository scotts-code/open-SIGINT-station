// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import XCTest
@testable import SIGINTLoRa
import SIGINTSynthesis

final class LoRaDemodulatorTests: XCTestCase {
    /// Hex of a payload string.
    func hex(_ text: String) -> String { text.utf8.map { String(format: "%02x", $0) }.joined() }

    func loraScene(
        sampleRate: Double = 1_000_000, duration: Double, noise: Double? = -40, offset: Double = -200_000,
        sf: Int = 7, bandwidth: Double = 125_000, snr: Double = 20, frames: [String], codingRate: Int = 5,
        sync: Int = 0x2B, preamble: Int = 8, interval: Double, first: Double = 0.003, seed: UInt64 = 3
    ) -> SynthScene {
        SynthScene(sampleRate: sampleRate, centerFrequencyHz: 915_000_000, duration: duration, seed: seed, noisePowerDBFS: noise, emitters: [
            .lora(LoRaSpec(id: "l", offsetHz: offset, level: .snr(snr), bandwidthHz: bandwidth, spreadingFactor: sf,
                           preambleSymbols: preamble, syncWord: sync, frames: frames, codingRate: codingRate,
                           packetInterval: interval, firstPacketTime: first)),
        ])
    }

    func testDecodesCleanPacketsAndTimesThem() throws {
        let texts = ["hello mesh", "second frame, a bit longer than the first"]
        let scene = loraScene(duration: 0.2, frames: texts.map(hex), interval: 0.09)
        let rendered = try SynthRenderer.render(scene)
        let truth = rendered.truth.emitters[0]
        XCTAssertEqual(truth.bursts.first?.frameHex, hex(texts[0]))
        XCTAssertEqual(truth.lora?.codingRate, 5)

        let demod = try LoRaDemodulator(settings: .init(spreadingFactor: 7, bandwidthHz: 125_000, channelOffsetHz: -200_000), sampleRate: 1_000_000)
        let packets = demod.demodulate(rendered.samples)
        XCTAssertEqual(packets.count, truth.bursts.count)
        for (packet, burst) in zip(packets, truth.bursts) {
            let frame = try XCTUnwrap(packet.frame, "\(String(describing: packet.failure))")
            XCTAssertEqual(frame.payload, Array(texts[burst.index % 2].utf8))
            XCTAssertEqual(frame.crcValid, true)
            XCTAssertEqual(packet.syncWord, 0x2B)
            XCTAssertEqual(packet.symbols, burst.payloadSymbols)
            // Sync starts after 8 preamble symbols of 1.024 ms.
            let expectedSync = (burst.start + 8 * 1.024e-3) * 1_000_000
            XCTAssertEqual(packet.syncSample, expectedSync, accuracy: 4, "timing within half a chip (4 samples)")
            XCTAssertEqual(packet.endSample, (burst.start + burst.duration) * 1_000_000, accuracy: 4)
            XCTAssertEqual(packet.frequencyErrorHz, 0, accuracy: 30)
            XCTAssertGreaterThan(packet.snrDB, 20)
            XCTAssertGreaterThanOrEqual(packet.preambleSymbolsSeen, 6)
        }
    }

    func testFrequencyErrorAndFractionalTiming() throws {
        // A transmitter 3.3 kHz high (about 3.4 bins at SF7, 125 kHz) and a
        // start that falls between chips.
        let error = 3_300.0
        let scene = loraScene(sampleRate: 500_000, duration: 0.08, offset: 100_000 + error, frames: [hex("drifting")], interval: 0.07, first: 0.0041237)
        let rendered = try SynthRenderer.render(scene)
        let demod = try LoRaDemodulator(settings: .init(spreadingFactor: 7, bandwidthHz: 125_000, channelOffsetHz: 100_000), sampleRate: 500_000)
        let packets = demod.demodulate(rendered.samples)
        XCTAssertEqual(packets.count, 1)
        let packet = try XCTUnwrap(packets.first)
        XCTAssertEqual(packet.frame?.payload, Array("drifting".utf8))
        XCTAssertEqual(packet.frequencyErrorHz, error, accuracy: 50)
        XCTAssertEqual(packet.centerOffsetHz, 100_000 + error, accuracy: 50)
        XCTAssertLessThan(packet.frequencyUncertainty.standard, 50)
        XCTAssertEqual(packet.syncSample, (0.0041237 + 8 * 1.024e-3) * 500_000, accuracy: 2)
    }

    func testNegativeFrequencyErrorNearHalfABandwidthQuarter() throws {
        let error = -20_000.0 // 20.5 bins, under the N/4 = 32 bin limit
        let scene = loraScene(sampleRate: 250_000, duration: 0.06, offset: error, frames: [hex("cold crystal")], interval: 0.05)
        let rendered = try SynthRenderer.render(scene)
        let demod = try LoRaDemodulator(settings: .init(spreadingFactor: 7, bandwidthHz: 125_000), sampleRate: 250_000)
        let packet = try XCTUnwrap(demod.demodulate(rendered.samples).first)
        XCTAssertEqual(packet.frame?.payload, Array("cold crystal".utf8))
        XCTAssertEqual(packet.frequencyErrorHz, error, accuracy: 50)
    }

    func testSyncWordFilter() throws {
        let scene = loraScene(sampleRate: 250_000, duration: 0.06, offset: 0, frames: [hex("lorawan?")], sync: 0x34, interval: 0.05)
        let rendered = try SynthRenderer.render(scene)
        let any = try LoRaDemodulator(settings: .init(spreadingFactor: 7, bandwidthHz: 125_000), sampleRate: 250_000)
        XCTAssertEqual(any.demodulate(rendered.samples).first?.syncWord, 0x34)
        let meshOnly = try LoRaDemodulator(settings: .init(spreadingFactor: 7, bandwidthHz: 125_000, syncWord: 0x2B), sampleRate: 250_000)
        XCTAssertTrue(meshOnly.demodulate(rendered.samples).isEmpty)
    }

    func testDecodesAtLowSNR() throws {
        // Full-band SNR -12 dB at 1 MS/s is about -3 dB in the 125 kHz
        // channel; SF9 has 27 dB of processing gain.
        let scene = loraScene(duration: 0.3, sf: 9, snr: -12, frames: [hex("weak but readable")], codingRate: 8, interval: 0.28, first: 0.01)
        let rendered = try SynthRenderer.render(scene)
        let demod = try LoRaDemodulator(settings: .init(spreadingFactor: 9, bandwidthHz: 125_000, channelOffsetHz: -200_000), sampleRate: 1_000_000)
        let packet = try XCTUnwrap(demod.demodulate(rendered.samples).first)
        XCTAssertEqual(packet.frame?.payload, Array("weak but readable".utf8))
        XCTAssertEqual(packet.frame?.crcValid, true)
        XCTAssertEqual(packet.snrDB, -12 + 10 * log10(1_000_000 / 125_000.0), accuracy: 1.5)
    }

    func testNoiseAloneFindsNothing() throws {
        let scene = SynthScene(sampleRate: 1_000_000, centerFrequencyHz: 0, duration: 0.3, seed: 11, noisePowerDBFS: -20, emitters: [])
        let rendered = try SynthRenderer.render(scene)
        for sf in [7, 9] {
            let demod = try LoRaDemodulator(settings: .init(spreadingFactor: sf, bandwidthHz: 125_000), sampleRate: 1_000_000)
            XCTAssertTrue(demod.demodulate(rendered.samples).isEmpty)
        }
    }

    func testRandomPayloadPacketIsFoundButNotDecoded() throws {
        // The generator's default random symbols: detectable, not decodable.
        let scene = SynthScene(sampleRate: 500_000, centerFrequencyHz: 0, duration: 0.06, seed: 5, noisePowerDBFS: -40, emitters: [
            .lora(LoRaSpec(id: "r", offsetHz: 0, level: .snr(20), spreadingFactor: 7, payloadSymbols: 20, packetInterval: 0.05, firstPacketTime: 0.002)),
        ])
        let rendered = try SynthRenderer.render(scene)
        let demod = try LoRaDemodulator(settings: .init(spreadingFactor: 7, bandwidthHz: 125_000), sampleRate: 500_000)
        let packets = demod.demodulate(rendered.samples)
        XCTAssertEqual(packets.count, 1)
        let packet = try XCTUnwrap(packets.first)
        XCTAssertEqual(packet.syncWord, 0x2B)
        XCTAssertEqual(Array(packet.symbols.prefix(8)), Array(rendered.truth.emitters[0].bursts[0].payloadSymbols.prefix(8)))
        XCTAssertTrue(packet.frame == nil || packet.frame?.isIntact == false)
    }

    func testRejectsUnsupportedSetups() {
        XCTAssertThrowsError(try LoRaDemodulator(settings: .init(spreadingFactor: 6, bandwidthHz: 125_000), sampleRate: 1_000_000))
        XCTAssertThrowsError(try LoRaDemodulator(settings: .init(spreadingFactor: 7, bandwidthHz: 125_000), sampleRate: 300_000)) {
            XCTAssertEqual($0 as? LoRaDemodulator.SetupError, .sampleRateNotMultipleOfBandwidth(sampleRate: 300_000, bandwidthHz: 125_000))
        }
        XCTAssertThrowsError(try LoRaDemodulator(settings: .init(spreadingFactor: 7, bandwidthHz: 125_000, channelOffsetHz: 450_000), sampleRate: 1_000_000))
    }

    func testStartIndexShiftsPositions() throws {
        let scene = loraScene(sampleRate: 250_000, duration: 0.05, offset: 0, frames: [hex("offset")], interval: 0.045)
        let rendered = try SynthRenderer.render(scene)
        let demod = try LoRaDemodulator(settings: .init(spreadingFactor: 7, bandwidthHz: 125_000), sampleRate: 250_000)
        let a = try XCTUnwrap(demod.demodulate(rendered.samples).first)
        let b = try XCTUnwrap(demod.demodulate(rendered.samples, startIndex: 1_000).first)
        XCTAssertEqual(b.syncSample - a.syncSample, 1_000, accuracy: 1e-9)
    }
}

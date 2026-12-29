// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import XCTest
@testable import SIGINTLoRa
import SIGINTSynthesis

final class LoRaChirpDetectorTests: XCTestCase {
    func render(sf: Int, bandwidth: Double, preamble: Int = 8, snr: Double = 10, sampleRate: Double = 1_000_000, offset: Double = 0) throws -> (samples: [Float], packetDuration: Double) {
        let ts = Double(1 << sf) / bandwidth
        let packet = Double(preamble + 4) * ts + 40 * ts
        let scene = SynthScene(sampleRate: sampleRate, centerFrequencyHz: 0, duration: packet + 0.004, seed: 9, noisePowerDBFS: -30, emitters: [
            .lora(LoRaSpec(id: "x", offsetHz: offset, level: .snr(snr), bandwidthHz: bandwidth, spreadingFactor: sf, preambleSymbols: preamble,
                           frames: ["6d6561737572656d656e74"], packetInterval: packet + 0.002, firstPacketTime: 0.001)),
        ])
        return (try SynthRenderer.render(scene).samples, packet)
    }

    func testFindsSpreadingFactorAndBandwidth() throws {
        for (sf, bw) in [(7, 125_000.0), (9, 250_000.0), (8, 500_000.0), (7, 62_500.0)] {
            let (samples, _) = try render(sf: sf, bandwidth: bw)
            let found = LoRaChirpDetector.detect(samples, sampleRate: 1_000_000, spreadingFactors: 7...9)
            let best = try XCTUnwrap(found.first, "SF\(sf) \(bw)")
            XCTAssertEqual(best.spreadingFactor, sf, "SF\(sf) \(bw)")
            XCTAssertEqual(best.bandwidthHz, bw, "SF\(sf) \(bw)")
            XCTAssertEqual(best.symbolDuration, Double(1 << sf) / bw, accuracy: 1e-12)
            XCTAssertEqual(best.chirpRateHzPerSecond, bw * bw / Double(1 << sf), accuracy: 1e-3)
            XCTAssertGreaterThan(best.score, 0.5)
            XCTAssertEqual(best.packet?.frame?.payload, Array("measurement".utf8), "SF\(sf) \(bw)")
        }
    }

    func testSameChirpRateDifferentBandwidthIsResolved() throws {
        // 125 kHz SF7 and 250 kHz SF9 share a chirp rate of 122 MHz/s.
        XCTAssertEqual(125_000.0 * 125_000 / 128, 250_000.0 * 250_000 / 512)
        let (samples, _) = try render(sf: 7, bandwidth: 125_000)
        let found = LoRaChirpDetector.detect(samples, sampleRate: 1_000_000, bandwidths: [125_000, 250_000], spreadingFactors: 7...9)
        XCTAssertEqual(found.first?.spreadingFactor, 7)
        XCTAssertEqual(found.first?.bandwidthHz, 125_000)
        if let other = found.first(where: { $0.bandwidthHz == 250_000 && $0.spreadingFactor == 9 }) {
            XCTAssertLessThan(other.score, found[0].score * 0.8)
        }
    }

    func testMeshtasticLongFast() throws {
        // LongFast: SF11, 250 kHz, 16-symbol preamble, at 1 MS/s, off-center.
        let (samples, _) = try render(sf: 11, bandwidth: 250_000, preamble: 16, snr: 0, offset: 125_000)
        let found = LoRaChirpDetector.detect(samples, sampleRate: 1_000_000, channelOffsetHz: 125_000, bandwidths: [250_000], spreadingFactors: 10...12)
        let best = try XCTUnwrap(found.first)
        XCTAssertEqual(best.spreadingFactor, 11)
        XCTAssertEqual(best.symbolDuration, 8.192e-3, accuracy: 1e-12)
        XCTAssertGreaterThanOrEqual(best.preambleWindows, 12)
        XCTAssertEqual(best.packet?.frame?.payload, Array("measurement".utf8))
    }

    func testSkipsBandwidthsThatDoNotDivideTheRate() throws {
        let (samples, _) = try render(sf: 7, bandwidth: 125_000, sampleRate: 750_000)
        let found = LoRaChirpDetector.detect(samples, sampleRate: 750_000, spreadingFactors: 7...7)
        XCTAssertEqual(found.first?.bandwidthHz, 125_000) // 6x
        XCTAssertFalse(found.contains { $0.bandwidthHz == 500_000 }) // 1.5x is skipped
    }
}

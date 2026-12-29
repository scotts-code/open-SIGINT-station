// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import XCTest
@testable import SIGINTSynthesis

final class SweepAndLoRaTests: XCTestCase {
    func testSawtoothSweepFrequencyAndTruth() throws {
        let rate = 200_000.0
        let scene = quietScene(sampleRate: rate, duration: 0.1, emitters: [
            .sweep(SweepSpec(id: "s", startOffsetHz: -40_000, stopOffsetHz: 40_000, repetitionHz: 50, level: .dBFS(0))),
        ])
        let rendered = try SynthRenderer.render(scene)
        let sweep = try XCTUnwrap(rendered.truth.emitters[0].sweep)
        XCTAssertEqual(sweep.period, 0.02)
        XCTAssertEqual(sweep.rateHzPerSecond, 80_000 / 0.02, accuracy: 1e-6)
        XCTAssertEqual(sweep.bandwidthHz, 80_000)
        XCTAssertEqual(sweep.sweepStartTimes.count, 5)
        XCTAssertEqual(rendered.truth.emitters[0].family, .swept)
        // Frequency at tau into a sweep is -40 kHz + 4 MHz/s * tau.
        for tau in [0.001, 0.005, 0.01, 0.019] {
            let n = Int((tau * rate).rounded()) + 8_000 // third sweep starts at 0.04 s
            let expected = -40_000 + 4e6 * (Double(n) / rate - 0.04) + 4e6 / (2 * rate)
            XCTAssertEqual(instantaneousFrequency(rendered.samples, n, sampleRate: rate), expected, accuracy: 1)
        }
        for n in 0..<scene.sampleCount { XCTAssertEqual(magnitude(rendered.samples, n), 1, accuracy: 1e-5) }
    }

    func testTrianglePeaksAtHalfPeriod() throws {
        let rate = 100_000.0
        let scene = quietScene(sampleRate: rate, duration: 0.04, emitters: [
            .sweep(SweepSpec(id: "t", startOffsetHz: 0, stopOffsetHz: 10_000, repetitionHz: 50, shape: .triangle, level: .dBFS(0))),
        ])
        let rendered = try SynthRenderer.render(scene)
        let f = (0..<(scene.sampleCount - 1)).map { instantaneousFrequency(rendered.samples, $0, sampleRate: rate) }
        XCTAssertEqual(f[999], 10_000, accuracy: 20, "top of the triangle at T/2 = 10 ms")
        XCTAssertEqual(f[0], 0, accuracy: 20)
        XCTAssertEqual(f[1_999], 0, accuracy: 20)
        XCTAssertEqual(f[500], 5_000, accuracy: 20)
        XCTAssertEqual(f[1_500], 5_000, accuracy: 20)
        XCTAssertEqual(rendered.truth.emitters[0].sweep?.rateHzPerSecond ?? 0, 1e6, accuracy: 1e-6)
    }

    func testLoRaPacketTimingAndChirps() throws {
        let rate = 500_000.0
        let scene = quietScene(sampleRate: rate, duration: 0.2, emitters: [
            .lora(LoRaSpec(id: "l", offsetHz: 0, level: .dBFS(0), bandwidthHz: 125_000, spreadingFactor: 7, payloadSymbols: 10, packetInterval: 0.05, firstPacketTime: 0.01)),
        ])
        let rendered = try SynthRenderer.render(scene)
        let truth = rendered.truth.emitters[0]
        let lora = try XCTUnwrap(truth.lora)
        XCTAssertEqual(lora.symbolDuration, 128 / 125_000.0, accuracy: 1e-15)
        XCTAssertEqual(lora.chirpRateHzPerSecond, 125_000 * 125_000 / 128.0, accuracy: 1e-6)
        XCTAssertEqual(lora.packetDuration, (8 + 2 + 2.25 + 10) * 128 / 125_000.0, accuracy: 1e-12)
        XCTAssertEqual(truth.bursts.count, 4)
        for (burst, start) in zip(truth.bursts, [0.01, 0.06, 0.11, 0.16]) { XCTAssertEqual(burst.start, start, accuracy: 1e-12) }
        XCTAssertEqual(truth.bursts[0].payloadSymbols.count, 10)
        XCTAssertTrue(truth.bursts.allSatisfy { $0.payloadSymbols.allSatisfy { (0..<128).contains($0) } })
        XCTAssertEqual(truth.family, .burst)

        // Silent before the packet, unit envelope inside it.
        let start = 5_000 // 0.01 s
        XCTAssertEqual(magnitude(rendered.samples, start - 1), 0)
        XCTAssertEqual(magnitude(rendered.samples, start), 1, accuracy: 1e-6)
        let end = Int((0.01 + lora.packetDuration) * rate)
        XCTAssertEqual(magnitude(rendered.samples, end - 2), 1, accuracy: 1e-6)
        XCTAssertEqual(magnitude(rendered.samples, end + 2), 0)

        // First preamble upchirp starts near -B/2 and rises at B / Ts.
        let ts = lora.symbolDuration
        let f0 = instantaneousFrequency(rendered.samples, start + 1, sampleRate: rate)
        XCTAssertEqual(f0, -62_500 + 1.5 / rate * lora.chirpRateHzPerSecond, accuracy: 300)
        let mid = start + Int(ts / 2 * rate)
        XCTAssertEqual(instantaneousFrequency(rendered.samples, mid, sampleRate: rate), 0, accuracy: 300)
        // The first downchirp (after 10 upchirps) starts near +B/2 and falls.
        let down = start + Int(10.25 * ts * rate)
        XCTAssertEqual(instantaneousFrequency(rendered.samples, down, sampleRate: rate), 62_500 - 0.25 * 125_000, accuracy: 600)
    }

    func testLoRaPhaseIsContinuousAcrossSymbols() throws {
        let rate = 1_000_000.0
        let scene = quietScene(sampleRate: rate, duration: 0.05, emitters: [
            .lora(LoRaSpec(id: "l", offsetHz: 100_000, level: .dBFS(0), spreadingFactor: 7, packetInterval: 0.04, firstPacketTime: 0.001)),
        ])
        let rendered = try SynthRenderer.render(scene)
        let packet = rendered.truth.emitters[0].bursts[0]
        let first = Int(packet.startSample) + 1
        let last = Int(packet.startSample + packet.duration * rate) - 2
        // Away from wraps, consecutive samples differ by at most the band edge
        // frequency: |f| <= 100 kHz + 62.5 kHz. A phase jump would show as a
        // larger apparent frequency.
        var worst = 0.0
        for n in first..<last {
            worst = max(worst, abs(instantaneousFrequency(rendered.samples, n, sampleRate: rate)))
        }
        XCTAssertLessThan(worst, 163_000)
    }

    func testRejectsBadScenes() {
        XCTAssertThrowsError(try SynthRenderer.truth(for: quietScene(sampleRate: 100_000, emitters: [.cw(CWSpec(id: "a", offsetHz: 60_000, level: .dBFS(0)))]))) { error in
            guard case SynthError.outOfBand = error else { return XCTFail("expected outOfBand, got \(error)") }
        }
        XCTAssertThrowsError(try SynthRenderer.truth(for: quietScene(emitters: [.cw(CWSpec(id: "a", offsetHz: 0, level: .snr(10)))]))) { error in
            XCTAssertEqual(error as? SynthError, .snrWithoutNoise(id: "a"))
        }
        XCTAssertThrowsError(try SynthRenderer.truth(for: quietScene(emitters: [
            .cw(CWSpec(id: "a", offsetHz: 0, level: .dBFS(0))), .cw(CWSpec(id: "a", offsetHz: 10, level: .dBFS(0))),
        ]))) { error in
            XCTAssertEqual(error as? SynthError, .duplicateEmitterID("a"))
        }
        XCTAssertThrowsError(try SynthRenderer.truth(for: quietScene(sampleRate: 100_000, emitters: [
            .lora(LoRaSpec(id: "l", offsetHz: 0, level: .dBFS(0), bandwidthHz: 125_000, packetInterval: 0.5)),
        ])))
        XCTAssertThrowsError(try SynthRenderer.truth(for: quietScene(emitters: [.am(AMSpec(id: "a", offsetHz: 0, level: .dBFS(0), modulationIndex: 1.5, modulatingHz: 100))])))
    }
}

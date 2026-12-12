// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
@testable import SIGINTDetect
import SIGINTMeasure
import XCTest

final class ModulationClassifierTests: XCTestCase {
    private let rate = 24_000.0
    private let seconds = 1.0

    /// A complex baseband signal from amplitude and phase, plus noise at an SNR.
    private func make(snrDB: Double = 25, seed: UInt64 = 7, _ signal: (Double) -> (amplitude: Double, phase: Double)) -> [Float] {
        let n = Int(rate * seconds)
        var state = seed
        func uniform() -> Double {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return (Double(state >> 11) + 0.5) / Double(1 << 53)
        }
        func gaussian() -> Double { (-2 * log(uniform())).squareRoot() * cos(2 * .pi * uniform()) }
        let sigma = (pow(10, -snrDB / 10) / 2).squareRoot()
        var out = [Float](repeating: 0, count: 2 * n)
        for k in 0 ..< n {
            let (a, p) = signal(Double(k) / rate)
            out[2 * k] = Float(a * cos(p) + sigma * gaussian())
            out[2 * k + 1] = Float(a * sin(p) + sigma * gaussian())
        }
        return out
    }

    /// Deterministic symbols.
    private func symbol(_ index: Int, of order: Int) -> Int {
        var x = UInt64(index) &* 2_654_435_761 &+ 12_345
        x ^= x >> 13
        x = x &* 1_103_515_245
        return Int((x >> 16) % UInt64(order))
    }

    private func classify(_ samples: [Float], snrDB: Double = 25) -> ModulationEstimate {
        ModulationClassifier().classify(samples: samples, sampleRate: rate, snrDB: snrDB)
    }

    func testCarrier() {
        let estimate = classify(make { t in (1, 2 * .pi * 312 * t) })
        XCTAssertEqual(estimate.modulation, .carrier, estimate.reason)
        XCTAssertEqual(estimate.offset?.value ?? 0, 312, accuracy: 5)
    }

    func testAM() {
        let estimate = classify(make { t in (1 + 0.6 * sin(2 * .pi * 400 * t), 2 * .pi * -500 * t) })
        XCTAssertEqual(estimate.modulation, .am, estimate.reason)
        XCTAssertEqual(estimate.offset?.value ?? 0, -500, accuracy: 5)
    }

    func testFM() {
        let estimate = classify(make { t in (1, 2 * .pi * 200 * t + (2_500 / 300) * sin(2 * .pi * 300 * t)) })
        XCTAssertEqual(estimate.modulation, .fm, estimate.reason)
        XCTAssertEqual(estimate.offset?.value ?? 0, 200, accuracy: 30)
    }

    func testBPSKAndQPSKWithSymbolRate() throws {
        let baud = 1_200.0
        let bpsk = classify(make { t in (1, 2 * .pi * 150 * t + .pi * Double(self.symbol(Int(t * baud), of: 2))) })
        XCTAssertEqual(bpsk.modulation, .psk, bpsk.reason)
        XCTAssertEqual(bpsk.order, 2)
        XCTAssertEqual(bpsk.offset?.value ?? 0, 150, accuracy: 5)
        XCTAssertEqual(try XCTUnwrap(bpsk.symbolRate).value, baud, accuracy: 10)
        let qpsk = classify(make { t in (1, 2 * .pi * -80 * t + .pi / 2 * Double(self.symbol(Int(t * 2_400), of: 4)) + .pi / 4) })
        XCTAssertEqual(qpsk.modulation, .psk, qpsk.reason)
        XCTAssertEqual(qpsk.order, 4)
        XCTAssertEqual(try XCTUnwrap(qpsk.symbolRate).value, 2_400, accuracy: 20)
    }

    func testFSKWithShiftAndRate() throws {
        // 2-FSK, 850 Hz shift, 300 baud, continuous phase.
        let baud = 300.0
        var phase = 0.0
        var last = -1.0
        let samples = make { t in
            let f = self.symbol(Int(t * baud), of: 2) == 0 ? -425.0 : 425.0
            if last >= 0 { phase += 2 * .pi * f * (t - last) }
            last = t
            return (1, phase)
        }
        let estimate = classify(samples)
        XCTAssertEqual(estimate.modulation, .fsk, estimate.reason)
        XCTAssertEqual(estimate.order, 2)
        XCTAssertEqual(try XCTUnwrap(estimate.shift).value, 850, accuracy: 60)
        XCTAssertEqual(try XCTUnwrap(estimate.symbolRate).value, baud, accuracy: 5)
    }

    func testOnOffKeying() {
        let estimate = classify(make { t in (self.symbol(Int(t * 20), of: 2) == 1 ? 1 : 0, 2 * .pi * 700 * t) })
        XCTAssertEqual(estimate.modulation, .onOff, estimate.reason)
        XCTAssertEqual(estimate.offset?.value ?? 0, 700, accuracy: 5)
    }

    func testNoiseIsOtherAndShortIsUnknown() {
        let noise = ModulationClassifier().classify(samples: make(snrDB: -40) { _ in (0, 0) }, sampleRate: rate)
        XCTAssertEqual(noise.modulation, .other, noise.reason)
        XCTAssertEqual(classify([Float](repeating: 0.1, count: 100)).modulation, .unknown)
    }
}

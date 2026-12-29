// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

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
        let estimate = classify(make { (t: Double) -> (amplitude: Double, phase: Double) in (1, 2 * Double.pi * 312 * t) })
        XCTAssertEqual(estimate.modulation, .carrier, estimate.reason)
        XCTAssertEqual(estimate.offset?.value ?? 0, 312, accuracy: 5)
    }

    func testAM() {
        let estimate = classify(make { (t: Double) -> (amplitude: Double, phase: Double) in
            let envelope: Double = 1 + 0.6 * sin(2 * Double.pi * 400 * t)
            return (envelope, 2 * Double.pi * -500 * t)
        })
        XCTAssertEqual(estimate.modulation, .am, estimate.reason)
        XCTAssertEqual(estimate.offset?.value ?? 0, -500, accuracy: 5)
    }

    func testFM() {
        let estimate = classify(make { (t: Double) -> (amplitude: Double, phase: Double) in
            let carrier: Double = 2 * Double.pi * 200 * t
            let deviation: Double = (2_500.0 / 300.0) * sin(2 * Double.pi * 300 * t)
            return (1, carrier + deviation)
        })
        XCTAssertEqual(estimate.modulation, .fm, estimate.reason)
        XCTAssertEqual(estimate.offset?.value ?? 0, 200, accuracy: 30)
    }

    func testBPSKAndQPSKWithSymbolRate() throws {
        let baud = 1_200.0
        let bpsk = classify(make { (t: Double) -> (amplitude: Double, phase: Double) in
            let carrier: Double = 2 * Double.pi * 150 * t
            let step: Double = Double.pi * Double(self.symbol(Int(t * baud), of: 2))
            return (1, carrier + step)
        })
        XCTAssertEqual(bpsk.modulation, .psk, bpsk.reason)
        XCTAssertEqual(bpsk.order, 2)
        XCTAssertEqual(bpsk.offset?.value ?? 0, 150, accuracy: 5)
        XCTAssertEqual(try XCTUnwrap(bpsk.symbolRate).value, baud, accuracy: 10)
        let qpsk = classify(make { (t: Double) -> (amplitude: Double, phase: Double) in
            let carrier: Double = 2 * Double.pi * -80 * t
            let step: Double = Double.pi / 2 * Double(self.symbol(Int(t * 2_400), of: 4))
            return (1, carrier + step + Double.pi / 4)
        })
        XCTAssertEqual(qpsk.modulation, .psk, qpsk.reason)
        XCTAssertEqual(qpsk.order, 4)
        XCTAssertEqual(try XCTUnwrap(qpsk.symbolRate).value, 2_400, accuracy: 20)
    }

    func testFSKWithShiftAndRate() throws {
        // 2-FSK, 850 Hz shift, 300 baud, continuous phase.
        let baud = 300.0
        var phase = 0.0
        var last = -1.0
        let samples = make { (t: Double) -> (amplitude: Double, phase: Double) in
            let f: Double = self.symbol(Int(t * baud), of: 2) == 0 ? -425.0 : 425.0
            if last >= 0 { phase += 2 * Double.pi * f * (t - last) }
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
        let estimate = classify(make { (t: Double) -> (amplitude: Double, phase: Double) in
            let amplitude: Double = self.symbol(Int(t * 20), of: 2) == 1 ? 1 : 0
            return (amplitude, 2 * Double.pi * 700 * t)
        })
        XCTAssertEqual(estimate.modulation, .onOff, estimate.reason)
        XCTAssertEqual(estimate.offset?.value ?? 0, 700, accuracy: 5)
    }

    func testNoiseIsOtherAndShortIsUnknown() {
        let noise = ModulationClassifier().classify(samples: make(snrDB: -40) { _ in (0, 0) }, sampleRate: rate)
        XCTAssertEqual(noise.modulation, .other, noise.reason)
        XCTAssertEqual(classify([Float](repeating: 0.1, count: 100)).modulation, .unknown)
    }
}

final class UserMatcherTests: XCTestCase {
    private func print(_ modulation: ModulationClass, frequency: Double, rate: Double? = nil) -> CarrierFingerprint {
        CarrierFingerprint(modulation: modulation, order: modulation == .psk ? 2 : 0,
                           frequency: MeasuredValue(frequency, uncertainty: 2, unit: .hertz),
                           bandwidth: MeasuredValue(2_400, uncertainty: 100, unit: .hertz),
                           symbolRate: rate.map { MeasuredValue($0, uncertainty: 3, unit: .hertz) })
    }

    func testTellsTransmittersApartByOffsetAndModulation() {
        let matcher = UserMatcher()
        var users: [CarrierUser] = []
        // Two stations 60 Hz apart on one channel, transmitting in turn.
        let a1 = matcher.assign(print(.psk, frequency: 7_074_000, rate: 1_200), time: 0, to: &users)
        let b1 = matcher.assign(print(.psk, frequency: 7_074_060, rate: 1_200), time: 10, to: &users)
        let a2 = matcher.assign(print(.psk, frequency: 7_074_003, rate: 1_201), time: 20, to: &users)
        // Same frequency as A but FSK: a different user.
        let c1 = matcher.assign(print(.fsk, frequency: 7_074_001), time: 30, to: &users)
        XCTAssertEqual(a1.confidence, .new)
        XCTAssertEqual(b1.confidence, .new)
        XCTAssertNotEqual(a1.userID, b1.userID)
        XCTAssertEqual(a2.userID, a1.userID)
        XCTAssertEqual(a2.confidence, .clear)
        XCTAssertEqual(c1.confidence, .new)
        XCTAssertEqual(users.map(\.name), ["A", "B", "C"])
        XCTAssertEqual(users[0].transmissions, 2)
        // Halfway between A and B with a loose measurement: ambiguous.
        var loose = print(.psk, frequency: 7_074_030, rate: 1_200)
        loose.frequency = MeasuredValue(7_074_030, uncertainty: 15, unit: .hertz)
        let either = matcher.assign(loose, time: 40, to: &users)
        XCTAssertEqual(either.confidence, .ambiguous)
        XCTAssertEqual(either.alternatives.count, 1)
        XCTAssertEqual(UserMatcher.name(index: 27), "AB")
    }
}

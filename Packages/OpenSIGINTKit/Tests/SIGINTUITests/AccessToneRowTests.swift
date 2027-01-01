// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import SIGINTCore
import SIGINTDetect
import SIGINTMeasure
@testable import SIGINTUI
import XCTest

final class AccessToneRowTests: XCTestCase {
    /// Narrow FM as a repeater sends it: a 1 kHz "voice" at 2.5 kHz
    /// deviation over a 107.2 Hz access tone at 500 Hz, 4 s.
    private func box(center: Double, tone: Double?) -> ExtractedRegion {
        let rate = 50_000.0
        let count = Int(4 * rate)
        var state: UInt64 = 7
        func noise() -> Float {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return (Float(state >> 40) / Float(1 << 24) - 0.5) * 0.002
        }
        var samples = [Float](repeating: 0, count: 2 * count)
        for n in 0 ..< count {
            let t = Double(n) / rate
            var phase = 2_500 / 1_000 * sin(2 * Double.pi * 1_000 * t)
            if let tone { phase += 500 / tone * sin(2 * Double.pi * tone * t) }
            samples[2 * n] = Float(0.1 * cos(phase)) + noise()
            samples[2 * n + 1] = Float(0.1 * sin(phase)) + noise()
        }
        let region = WaterfallRegion(channel: 0, frequency: (center - 20_000) ... (center + 20_000), lines: 0 ... 119, time: 0 ... 4,
                                     samples: 0 ..< count, sampleRate: rate)
        return ExtractedRegion(region: region, samples: samples, sampleRate: rate, centerFrequency: center, centerKnown: true,
                               bandwidth: 40_000, startTime: 0, noise: NoiseReference(density: 1e-11, uncertaintyDB: 0.3))
    }

    private func toneRows(_ box: ExtractedRegion) -> [MeasurementRow] {
        RegionMeasurement.measure(box, receiver: nil, settings: nil, antenna: nil).rows.filter { $0.name == "Access tone (CTCSS)" }
    }

    func testTheToneOfANarrowFMSignalIsListed() {
        let rows = toneRows(box(center: 146_625_000, tone: 107.2))
        XCTAssertEqual(rows.map(\.value), ["107.2 Hz"])
    }

    func testNoToneNoRow() {
        XCTAssertTrue(toneRows(box(center: 146_625_000, tone: nil)).isEmpty)
    }
}
#endif

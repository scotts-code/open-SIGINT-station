// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

@testable import SIGINTMeasure
import XCTest

final class GroupingTests: XCTestCase {
    let limits = MeasurementLimits(sampleRate: 2e6, referencePPM: 0.5)

    func train(pri: [Double], start: Double, until end: Double) -> [Double] {
        var t = start
        var out: [Double] = []
        var i = 0
        while t < end {
            out.append(t)
            t += pri[i % pri.count]
            i += 1
        }
        return out
    }

    func testSDIFFindsBothPRIsOfTwoInterleavedTrains() {
        let toas = (train(pri: [1e-3], start: 0, until: 0.2) + train(pri: [1.37e-3], start: 0.00021, until: 0.2)).sorted()
        let result = PRIDeinterleaver().separate(toas: toas, tolerance: 2e-6)
        XCTAssertEqual(result.trains.count, 2)
        let pris = result.searchPRIs.sorted()
        XCTAssertEqual(pris[0], 1e-3, accuracy: 1e-6)
        XCTAssertEqual(pris[1], 1.37e-3, accuracy: 1e-6)
        XCTAssertLessThanOrEqual(result.unassigned.count, 2)
    }

    func testStaggerComesBackAsOneTrain() {
        let stagger = train(pri: [0.9e-3, 1.1e-3, 1.0e-3], start: 0, until: 0.3)
        let other = train(pri: [1.53e-3], start: 0.0004, until: 0.3)
        let toas = (stagger + other).sorted()
        let result = PRIDeinterleaver().separate(toas: toas, tolerance: 2e-6)
        XCTAssertEqual(result.trains.count, 2, "\(result.searchPRIs)")
        let sizes = result.trains.map(\.count).sorted()
        XCTAssertEqual(sizes, [other.count, stagger.count].sorted())
        // The merged stagger train is classified as a stagger.
        let staggerTrain = result.trains.max { $0.count < $1.count }!
        let analysis = PRIAnalyzer().analyze(toas: staggerTrain.map { toas[$0] }, snrDB: 25, riseTime: nil, accuracy: limits)
        XCTAssertEqual(analysis.pattern, .stagger, analysis.explanation)
    }

    func testGrouperSeparatesByFrequencyWidthAndPRI() {
        var pulses: [PulseDescriptor] = []
        // Emitter A: 100 kHz, 10 us, PRI 1 ms. Emitter B: 100 kHz, 10 us,
        // PRI 1.37 ms (same frequency and width as A). Emitter C: -200 kHz,
        // 50 us, PRI 2 ms.
        for t in train(pri: [1e-3], start: 0, until: 0.1) {
            pulses.append(PulseDescriptor(timeOfArrival: t, pulseWidth: 10e-6, frequency: 100e3, amplitudeDBFS: -20, snrDB: 30))
        }
        for t in train(pri: [1.37e-3], start: 0.00033, until: 0.1) {
            pulses.append(PulseDescriptor(timeOfArrival: t, pulseWidth: 10e-6, frequency: 100e3 + 50, amplitudeDBFS: -25, snrDB: 25))
        }
        for t in train(pri: [2e-3], start: 0.0005, until: 0.1) {
            pulses.append(PulseDescriptor(timeOfArrival: t, pulseWidth: 50e-6, frequency: -200e3, amplitudeDBFS: -30, snrDB: 20))
        }
        let groups = PulseGrouper().group(pulses, accuracy: limits)
        XCTAssertEqual(groups.count, 3, groups.map(\.basis).description)
        let counts = groups.map(\.pulses.count).sorted()
        XCTAssertEqual(counts, [50, 73, 100])
        for g in groups {
            let f = Set(g.pulses.map { Int(pulses[$0].frequency / 1000) })
            XCTAssertEqual(f.count, 1)
        }
    }
}

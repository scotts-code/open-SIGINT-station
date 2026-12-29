// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTMeasure
import SIGINTRadar
import XCTest

final class RadarPlotsTests: XCTestCase {
    /// A 3-position stagger (800, 1000, 1150 us), 60 pulses, with one long
    /// silence (a beam gap) in the middle.
    static func staggerPulses() -> [PulseDescriptor] {
        let levels = [800e-6, 1000e-6, 1150e-6]
        var t = 0.0
        var pulses: [PulseDescriptor] = []
        for i in 0 ..< 60 {
            if i == 30 { t += 0.2 }
            pulses.append(PulseDescriptor(timeOfArrival: t, pulseWidth: 10e-6, frequency: 1e9 + Double(i % 2) * 100,
                                          amplitudeDBFS: -30 - Double(i % 5), snrDB: 20, clipped: i == 7))
            t += levels[i % 3]
        }
        return pulses
    }

    func testPRISequenceShowsTheStaggerLevelsAndSkipsTheSilence() {
        let points = RadarPlots.points(.priSequence, pulses: Self.staggerPulses())
        XCTAssertEqual(points.count, 58, "59 intervals less the beam gap")
        let levels = Set(points.map { ($0.y).rounded() })
        XCTAssertEqual(levels, [800, 1000, 1150])
    }

    func testScatterPlotsCarryTheClippedMark() {
        let pulses = Self.staggerPulses()
        let amplitude = RadarPlots.points(.amplitude, pulses: pulses)
        XCTAssertEqual(amplitude.count, pulses.count)
        XCTAssertEqual(amplitude.filter(\.clipped).map(\.id), [7])
        let frequency = RadarPlots.points(.frequency, pulses: pulses)
        XCTAssertEqual(frequency.map(\.y).max()! - frequency.map(\.y).min()!, 0.1, accuracy: 1e-9, "kHz about the mean")
        XCTAssertEqual(RadarPlots.points(.pulseWidth, pulses: pulses).first?.y ?? 0, 10, accuracy: 1e-9)
    }

    func testSDIFPeaksAtTheStaggerLevels() {
        let bins = RadarPlots.histogram(.sdif, pulses: Self.staggerPulses(), bins: 400, maximumInterval: 2e-3)
        XCTAssertEqual(bins.count, 400)
        let above = bins.filter { $0.count > 0 && Double($0.count) > $0.threshold }.map { $0.interval * 1e6 }
        for level in [800.0, 1000, 1150] {
            XCTAssertTrue(above.contains { abs($0 - level) < 10 }, "a bar above threshold near \(level) us: \(above)")
        }
        XCTAssertTrue(RadarPlots.histogram(.cdif, pulses: Self.staggerPulses()).contains { $0.count > 0 })
        XCTAssertTrue(RadarPlots.histogram(.pulseWidth, pulses: Self.staggerPulses()).isEmpty)
    }
}

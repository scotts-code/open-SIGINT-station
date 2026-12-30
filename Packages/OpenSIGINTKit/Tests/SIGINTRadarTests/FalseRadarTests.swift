// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTDetect
import SIGINTMeasure
import SIGINTProfiles
import SIGINTRadar
import SIGINTSynthesis
import XCTest

/// Boxes without a radar in them.
final class FalseRadarTests: XCTestCase {
    /// A switching supply heard as spikes: groups of `group` spikes 35 to 50 us
    /// apart, at random times, over noise and a few steady carriers.
    static func supply(groups: Double, sizes: ClosedRange<Int>, seconds: Double, seed: UInt64) throws -> [Float] {
        let rate = 2e6
        let carriers = [-431e3, -310e3, -186e3, -150.7e3, 21e3, 77e3].enumerated().map { i, f in
            EmitterSpec.cw(CWSpec(id: "c\(i)", offsetHz: f, level: .dBFS(-45)))
        }
        let scene = SynthScene(sampleRate: rate, centerFrequencyHz: 7.15e6, duration: seconds, seed: seed, noisePowerDBFS: -40, emitters: carriers)
        var samples = try SynthRenderer.render(scene).samples
        var random = SeededRandom(seed: seed)
        func uniform() -> Double { Double.random(in: 0 ..< 1, using: &random) }
        var start = 0.0
        while start < seconds {
            start += -log(1 - uniform()) / groups
            var t = start
            for _ in 0 ..< Int.random(in: sizes, using: &random) {
                let k = Int(t * rate)
                guard 2 * k + 1 < samples.count else { break }
                let a = 0.01 * pow(10, (15 + 6 * uniform()) / 20), phase = 2 * Double.pi * uniform()
                samples[2 * k] += Float(a * cos(phase))
                samples[2 * k + 1] += Float(a * sin(phase))
                t += 35e-6 + 15e-6 * uniform()
            }
        }
        return samples
    }

    /// Seen on a Mac: 2 s of spikes in a 535 kHz box on 40 m gave eight
    /// "jittered radars". Carriers in the box kept the spikes from being
    /// called impulsive by their bandwidth, so that rule is off here.
    func testSupplySpikesAreNoRadar() throws {
        let rate = 2e6, center = 7.15e6
        let accuracy = ProfileAccuracy(receiver: .conservativeDefault(sampleRate: rate),
                                       settings: ReceiverSettings(sampleRate: rate, centerFrequencyHz: center))
        var analyzer = RadarAnalyzer()
        analyzer.signalAnalyzer.classifier.impulsiveBandFraction = .infinity
        let analysis = try analyzer.analyze(samples: try Self.supply(groups: 800, sizes: 2 ... 20, seconds: 1, seed: 7), sampleRate: rate,
                                            centerFrequency: center, band: AnalysisBand(mode: .manual(lower: 6.717e6, upper: 7.252e6)),
                                            usableBandwidth: 1.5e6, accuracy: accuracy).get()
        XCTAssertGreaterThan(analysis.pulses.count, 1000)
        XCTAssertTrue(analysis.emitters.isEmpty, "\(analysis.emitters.map { "\($0.pulses.count) \($0.report.familyReason)" })")
        XCTAssertTrue(analysis.notes.contains { $0.hasPrefix("No clear radar") }, analysis.notes.joined(separator: "; "))
    }
}

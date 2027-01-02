// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTDetect
import SIGINTIdentify
import SIGINTMeasure
import SIGINTProfiles
import SIGINTSynthesis
import XCTest

/// Generator -> measurement -> identification. The scenes use signals
/// shaped like library entries plus one that matches nothing, and the test
/// checks that the measured externals (with their uncertainties) pick the
/// right entry, and that the odd one out is logged as unidentified.
final class EndToEndTests: XCTestCase {
    func analyze(_ scene: SynthScene) throws -> [SignalReport] {
        let rendered = try SynthRenderer.render(scene)
        let accuracy = ProfileAccuracy(receiver: .synthetic(sampleRate: scene.sampleRate),
                                       settings: ReceiverSettings(sampleRate: scene.sampleRate, centerFrequencyHz: scene.centerFrequencyHz))
        return try SignalAnalyzer().analyze(samples: rendered.samples, sampleRate: scene.sampleRate,
                                            centerFrequency: scene.centerFrequencyHz, accuracy: accuracy).get().reports
    }

    func nearest(_ reports: [SignalReport], to hz: Double) -> SignalReport? {
        reports.min { abs(($0.centerFrequency.value?.value ?? 0) - hz) < abs(($1.centerFrequency.value?.value ?? 0) - hz) }
    }

    static func describe(_ id: Identification) -> String {
        var lines = ["\(id.label) [\(id.status.rawValue)]"]
        for c in id.candidates.prefix(3) {
            lines.append("  \(c.verdict.rawValue) \(c.name) \(c.variant ?? "")")
            for e in c.evidence { lines.append("    - \(e.explanation)") }
        }
        for c in id.rejected.prefix(3) {
            lines.append("  rejected \(c.name): " + c.conflicts.map(\.explanation).joined(separator: "; "))
        }
        if let a = id.allocation { lines.append("  allocation: \(a.explanation)") }
        return lines.joined(separator: "\n")
    }

    func testOverTheHorizonScene() throws {
        let scene = SynthScene(
            sampleRate: 500_000, centerFrequencyHz: 12_000_000, duration: 1, seed: 4, noisePowerDBFS: -60,
            emitters: [
                .sweep(SweepSpec(id: "pluto", label: "20 kHz at 50 sweeps/s", startOffsetHz: -210_000, stopOffsetHz: -190_000,
                                 repetitionHz: 50, level: .snr(15))),
                .sweep(SweepSpec(id: "rothr", label: "100 kHz at 42 sweeps/s", startOffsetHz: -160_000, stopOffsetHz: -60_000,
                                 repetitionHz: 42, level: .snr(15))),
                .sweep(SweepSpec(id: "twin", label: "16 kHz at 32 sweeps/s", startOffsetHz: -20_000, stopOffsetHz: -4_000,
                                 repetitionHz: 32, level: .snr(15))),
                .sweep(SweepSpec(id: "odd", label: "25 kHz at 30 sweeps/s", startOffsetHz: 60_000, stopOffsetHz: 85_000,
                                 repetitionHz: 30, level: .snr(15))),
            ],
            description: "OTH-like sweeps for identification"
        )
        let reports = try analyze(scene)
        let identifier = try Identifier.bundled()
        var log = IdentificationLog()

        let swept = reports.filter { $0.family == .swept }
        let pluto = try XCTUnwrap(nearest(swept, to: 11.8e6))
        let a = identifier.identify(pluto)
        log.append(a)
        XCTAssertEqual(a.status, .identified, Self.describe(a))
        XCTAssertEqual(a.candidates.first?.signatureID, "pluto-ii-oth", Self.describe(a))

        let rothr = try XCTUnwrap(nearest(swept, to: 11.89e6))
        let b = identifier.identify(rothr)
        log.append(b)
        XCTAssertEqual(b.status, .identified, Self.describe(b))
        XCTAssertEqual(b.candidates.first?.signatureID, "rothr-oth", Self.describe(b))

        // 16 kHz at 32 sweeps/s are both listed for ROTHR. JORN's published
        // range also reaches 32 per second, but no report lists that rate,
        // so the matcher does not name it; the OTHR ranking keeps it.
        let twin = try XCTUnwrap(nearest(swept, to: 11.988e6))
        let d = identifier.identify(twin)
        log.append(d)
        XCTAssertEqual(d.status, .identified, Self.describe(d))
        XCTAssertEqual(d.candidates.first?.signatureID, "rothr-oth", Self.describe(d))
        let ranking = try XCTUnwrap(OTHRRanker.bundled().rank(twin))
        XCTAssertEqual(ranking.standing.first?.id, "rothr-oth")
        XCTAssertTrue(ranking.standing.contains { $0.id == "jorn-oth" })

        let odd = try XCTUnwrap(nearest(swept, to: 12.0725e6))
        let c = identifier.identify(odd)
        log.append(c)
        XCTAssertEqual(c.status, .unidentified, Self.describe(c))
        XCTAssertEqual(log.unidentified.count, 1)
        XCTAssertEqual(log.unidentified.first?.identification.report.sweep?.repetitionFrequency.value.map { round($0.value) }, 30)
        print([a, b, d, c].map(Self.describe).joined(separator: "\n"))
    }

    func testPulsedAndTimeSignalScene() throws {
        let scene = SynthScene(
            sampleRate: 500_000, centerFrequencyHz: 9_950_000, duration: 1, seed: 5, noisePowerDBFS: -60,
            emitters: [
                .am(AMSpec(id: "wwv", label: "10 MHz time signal", offsetHz: 50_000, level: .snr(25), modulationIndex: 0.5, modulatingHz: 500)),
                .pulsed(PulsedSpec(id: "digisonde", label: "533 us at 200 pulses/s", offsetHz: -100_000, level: .snr(20),
                                   pulseWidth: 533.3e-6, pri: .constant(pri: 5e-3))),
            ],
            description: "Time signal and ionosonde pulses"
        )
        let reports = try analyze(scene)
        let identifier = try Identifier.bundled()

        let wwv = try XCTUnwrap(nearest(reports, to: 10e6))
        let a = identifier.identify(wwv)
        XCTAssertEqual(a.candidates.first?.signatureID, "wwv-wwvh", Self.describe(a))
        XCTAssertEqual(a.status, .identified, Self.describe(a))
        XCTAssertEqual(a.allocation?.allocations.first?.uses, "WWV and WWVH 10 MHz")

        let sonde = try XCTUnwrap(nearest(reports.filter { $0.family == .pulsed }, to: 9.85e6))
        let b = identifier.identify(sonde)
        XCTAssertEqual(b.candidates.first?.signatureID, "digisonde-dps", Self.describe(b))
        XCTAssertEqual(b.status, .identified, Self.describe(b))
        print([a, b].map(Self.describe).joined(separator: "\n"))
    }
}

// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore
import SIGINTMeasure
import SIGINTRadar
import SIGINTSynthesis
import XCTest

final class RadarExportTests: XCTestCase {
    private func column(_ name: String, of row: [String]) -> String {
        PulseTable.columns.firstIndex(of: name).map { row[$0] } ?? "no such column"
    }

    private func rows(_ table: PulseTable) -> [[String]] {
        table.csv().split(separator: "\n").dropFirst()
            .map { $0.split(separator: ",", omittingEmptySubsequences: false).map(String.init) }
    }

    func testPulseTableHasEveryPulseInTimeOrder() throws {
        let (_, analysis) = try RadarAnalyzerTests.radarScene()
        let table = analysis.pulseTable(name: "radar.csv", context: RadarExportContext(emitters: analysis.emitters))
        let rows = rows(table)
        XCTAssertEqual(rows.count, analysis.pulses.count)
        XCTAssertEqual(rows.map { column("pulse_id", of: $0) }, (1 ... rows.count).map(String.init))
        let times = rows.compactMap { Double(column("toa_s", of: $0)) }
        XCTAssertEqual(times, times.sorted())
        for emitter in analysis.emitters {
            let mine = rows.filter { column("emitter_id", of: $0) == String(emitter.id) }
            XCTAssertEqual(mine.count, emitter.pulses.count, "emitter \(emitter.id)")
            XCTAssertEqual(column("interval_s", of: mine[0]), "", "the first pulse has none before it")
            // Intervals run between this emitter's own pulses, not between rows.
            let intervals = mine.dropFirst().compactMap { Double(column("interval_s", of: $0)) }
            let expected = zip(emitter.pulses.dropFirst(), emitter.pulses).map { $0.timeOfArrival - $1.timeOfArrival }
            XCTAssertEqual(intervals.count, expected.count)
            for (a, b) in zip(intervals, expected) { XCTAssertEqual(a, b, accuracy: 1e-9) }
        }
        XCTAssertTrue(rows.allSatisfy { column("level_dbm", of: $0).isEmpty }, "not calibrated")
        XCTAssertNil(table.description.levelPlane)
    }

    /// The per-pulse uncertainties are one sigma: against the synthetic
    /// truth, nearly all arrival times and frequencies lie within three.
    func testPerPulseUncertaintiesHoldAgainstTheTruth() throws {
        let (scene, analysis) = try RadarAnalyzerTests.radarScene()
        XCTAssertEqual(analysis.pulseUncertainties.count, analysis.pulses.count)
        let truth = try SynthRenderer.truth(for: scene).emitters.flatMap(\.pulses)
        var checked = 0, timeOK = 0, widthOK = 0, frequencyOK = 0
        for (pulse, u) in zip(analysis.pulses, analysis.pulseUncertainties) {
            guard let sigma = u.timeOfArrival, let widthSigma = u.pulseWidth else { continue }
            guard let real = truth.min(by: { abs($0.toa - pulse.timeOfArrival) < abs($1.toa - pulse.timeOfArrival) }),
                  abs(real.toa - pulse.timeOfArrival) < 5e-6, abs(real.width - pulse.pulseWidth) < 5e-6 else { continue }
            guard let frequencySigma = u.frequency, abs(real.carrierHz - pulse.frequency) < 50e3 else { continue }
            checked += 1
            if abs(real.carrierHz - pulse.frequency) <= 3 * frequencySigma { frequencyOK += 1 }
            if abs(real.toa - pulse.timeOfArrival) <= 3 * sigma { timeOK += 1 }
            if abs(real.width - pulse.pulseWidth) <= 3 * widthSigma { widthOK += 1 }
        }
        XCTAssertGreaterThan(checked, 200)
        XCTAssertGreaterThan(Double(timeOK) / Double(checked), 0.9, "\(timeOK) of \(checked) arrival times")
        XCTAssertGreaterThan(Double(widthOK) / Double(checked), 0.9, "\(widthOK) of \(checked) widths")
        XCTAssertGreaterThan(Double(frequencyOK) / Double(checked), 0.9, "\(frequencyOK) of \(checked) frequencies")
        print("within 3 sigma: \(timeOK) times, \(widthOK) widths, \(frequencyOK) frequencies of \(checked)")
    }

    func testCalibratedLevelsAndTheRecordingReference() throws {
        let (_, analysis) = try RadarAnalyzerTests.radarScene()
        let start = RecordTime(wholeSeconds: 1_782_400_000, fraction: 0.5, uncertainty: 1, source: .recording)
        let recording = RecordingPlayback(file: "example.sigmf-meta", fileSamples: 5_000_000, startIndex: 1000, count: 4_000_000)
        let level = LevelReference(plane: "receiverInput", uncertainty: 1) { _ in -40 }
        let context = RadarExportContext(start: start, recording: recording, receiver: "RSPduo", level: level, emitters: analysis.emitters)
        let table = analysis.pulseTable(name: "radar.csv", context: context)
        XCTAssertEqual(table.description.start, start)
        XCTAssertEqual(table.description.levelPlane, "receiverInput")
        for row in table.rows { XCTAssertEqual(row.levelDBm ?? 0, row.pulse.amplitudeDBFS - 40, accuracy: 1e-9) }

        let observations = analysis.observations(context: context)
        XCTAssertEqual(observations.map(\.emitterID), analysis.emitters.map(\.id))
        XCTAssertEqual(observations.map(\.id), analysis.observations(context: context).map(\.id), "exporting twice keeps the ids")
        for (observation, emitter) in zip(observations, analysis.emitters) {
            let place = try XCTUnwrap(observation.recording)
            XCTAssertEqual(Double(place.sampleStart - 1000) / analysis.sampleRate, emitter.report.firstSeen, accuracy: 1 / analysis.sampleRate)
            XCTAssertLessThanOrEqual(place.sampleStart + place.sampleCount, 1000 + 4_000_000 + 1)
        }
    }

    func testIntrapulseResultsAreExported() throws {
        var scene = ScenePresets.radar()
        scene.emitters = scene.emitters.filter { $0.id == "dwell" }
        scene.duration = 0.05
        let analysis = try RadarAnalyzerTests.analyze(scene)
        let context = RadarExportContext(emitters: analysis.emitters)
        let observation = try XCTUnwrap(analysis.observations(context: context).first)
        let data = try [observation].jsonData()
        let value = try XCTUnwrap(JSONDecoder().decode([SignalObservation].self, from: data).first?.characteristics[.intrapulse])
        XCTAssertEqual(value.name, "phase-code")
        XCTAssertEqual(value.details["name"], "Barker-13")
        XCTAssertEqual(value.details["code"], "barker")
        XCTAssertEqual(value.details["code_order"]?.intValue, 13)
        XCTAssertEqual(value.details["chips"]?.intValue, 13)
        XCTAssertGreaterThan(value.details["chip_width_s"]?.doubleValue ?? 0, 0)

        let modulation = rows(analysis.pulseTable(name: "radar.csv", context: context)).map { column("mop", of: $0) }
        XCTAssertTrue(modulation.contains("Barker-13"))
        let analyzed = analysis.emitters.reduce(0) { $0 + ($1.intrapulse?.pulses.count ?? 0) }
        XCTAssertEqual(modulation.filter { !$0.isEmpty }.count, analyzed, "blank for pulses that were not looked into")
    }

    func testASweptEmitterBecomesAnObservation() throws {
        let analysis = try RadarAnalyzerTests.analyze(ScenePresets.overTheHorizon())
        let swept = try XCTUnwrap(analysis.emitters.first { $0.kind == .swept })
        let observation = try XCTUnwrap(analysis.observations(context: RadarExportContext(emitters: analysis.emitters))
            .first { $0.emitterID == swept.id })
        XCTAssertEqual(observation.family, .swept)
        XCTAssertNotNil(observation.characteristics[.sweepRate]?.number)
        XCTAssertNil(observation.characteristics[.intrapulse])
        XCTAssertNil(observation.pulseCount)
    }
}

// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore
@testable import SIGINTMeasure
import XCTest

/// The stored formats: the characteristic dictionary, observations and the
/// pulse table. These strings are read by other programs, so the tests spell
/// them out instead of building them from the code.
final class SignalFormatTests: XCTestCase {
    private var guide: String {
        get throws {
            let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            return try String(contentsOf: root.appendingPathComponent("Docs/signal-characteristics-format.md"), encoding: .utf8)
        }
    }

    // MARK: Dictionary

    func testTheGuideListsEveryCharacteristicWithItsUnitAndStatus() throws {
        let lines = try guide.split(separator: "\n").map(String.init)
        for c in SignalCharacteristic.allCases {
            let unit = c.unit?.rawValue ?? "name"
            let row = "| `\(c.rawValue)` | \(unit) | \(c.definition) | \(c.status.rawValue) |"
            XCTAssertTrue(lines.contains(row), "Docs/signal-characteristics-format.md is missing: \(row)")
        }
    }

    func testTheGuideListsEveryPulseTableColumn() throws {
        let text = try guide
        for column in PulseTable.columns { XCTAssertTrue(text.contains("`\(column)`"), column) }
    }

    func testDictionaryNamesAreStable() {
        XCTAssertEqual(SignalCharacteristic.allCases.map(\.rawValue).joined(separator: " "), """
        center_frequency frequency_drift occupied_bandwidth bandwidth_3db bandwidth_26db power peak_power snr duration \
        modulation modulation_order symbol_rate tone_spacing peak_deviation burst_period pulse_width rise_time fall_time \
        pri pri_pattern intrapulse chirp_rate sweep_span sweep_rate sweep_repetition_frequency scan_type scan_period \
        bearing polarization
        """)
        XCTAssertLessThan(SignalCharacteristic.pulseWidth, .pri)
    }

    // MARK: Values

    private func json(_ value: some Encodable) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    func testCharacteristicValuesAreFlatJSON() throws {
        let width = CharacteristicValue(.measured(MeasuredValue(2.5, uncertainty: 0.25, unit: .seconds, bound: .atMost)), as: .pulseWidth)
        XCTAssertEqual(try json(width), #"{"bound":"atMost","u":0.25,"unit":"s","value":2.5}"#)
        let pattern = CharacteristicValue(.name("stagger"), details: ["levels_s": [0.5, 0.75].asJSON])
        XCTAssertEqual(try json(pattern), #"{"levels_s":[0.5,0.75],"value":"stagger"}"#)
        let missing = CharacteristicValue(Parameter.notMeasured(reason: "needs three scans, saw 2"), as: .scanPeriod)
        XCTAssertEqual(try json(missing), #"{"not_measured":"needs three scans, saw 2"}"#)
        for value in [width, pattern, missing] {
            XCTAssertEqual(try JSONDecoder().decode(CharacteristicValue.self, from: JSONEncoder().encode(value)), value)
        }
    }

    func testNumbersJSONCannotHoldAreNotMeasured() {
        let value = CharacteristicValue(.measured(MeasuredValue(.infinity, uncertainty: 1, unit: .seconds)), as: .pri)
        XCTAssertNotNil(value.notMeasuredReason)
        let noU = CharacteristicValue(.measured(MeasuredValue(1, uncertainty: .nan, unit: .seconds)), as: .pri)
        XCTAssertNotNil(noU.notMeasuredReason)
    }

    func testAValueWithoutItsUncertaintyIsRefused() {
        let bare = Data(#"{"value": 1.5, "unit": "s"}"#.utf8)
        XCTAssertThrowsError(try JSONDecoder().decode(CharacteristicValue.self, from: bare))
    }

    // MARK: Time

    func testRecordTimeKeepsNanoseconds() {
        // One double for the whole time steps by 0.24 us here.
        let anchor = TimeAnchor(sampleIndex: 1000, time: 1_782_400_000.25, sampleRate: 1e9, uncertainty: 0.02, source: .hostClock)
        let a = RecordTime(ofSample: 1001, anchor: anchor)
        XCTAssertEqual(a.wholeSeconds, 1_782_400_000)
        XCTAssertEqual(a.fraction - 0.25, 1e-9, accuracy: 1e-13)
        // Before the anchor, and across a second.
        let b = RecordTime(ofSample: 1000 - 500_000_000, anchor: anchor)
        XCTAssertEqual(b.wholeSeconds, 1_782_399_999)
        XCTAssertEqual(b.fraction, 0.75, accuracy: 1e-12)
        let c = a.adding(2.75)
        XCTAssertEqual(c.wholeSeconds, 1_782_400_003)
        XCTAssertEqual(c.fraction, 1e-9, accuracy: 1e-13)
        XCTAssertEqual(c.uncertainty, 0.02)
    }

    // MARK: Recording

    func testRecordingReferenceStaysWithinALoopingFile() {
        func playback(start: Int, count: Int) -> RecordingPlayback {
            RecordingPlayback(file: "a.sigmf-meta", fileSamples: 1000, startIndex: start, count: count)
        }
        func reference(_ start: Int, _ count: Int) -> RecordingReference {
            RecordingReference(file: "a.sigmf-meta", sampleStart: start, sampleCount: count)
        }
        XCTAssertEqual(playback(start: 100, count: 900).reference(), reference(100, 900))
        XCTAssertEqual(playback(start: 3100, count: 200).reference(), reference(100, 200), "the third time round")
        XCTAssertEqual(playback(start: 0, count: 5000).reference(), reference(0, 1000), "longer than the file")
        XCTAssertEqual(playback(start: 900, count: 200).reference(), reference(0, 1000), "over the end")
        XCTAssertEqual(playback(start: 900, count: 500).reference(offset: 150, count: 50), reference(50, 50),
                       "a signal seen after the loop")
    }

    // MARK: Observation

    private func staggeredReport() -> SignalReport {
        let pri = PRIAnalysis(pattern: .stagger, pulseCount: 100, missedPulses: 0, silences: 0, outliers: 0,
                              meanPRI: .measured(MeasuredValue(1.05e-3, uncertainty: 1e-8, unit: .seconds)),
                              meanPRF: .measured(MeasuredValue(952.4, uncertainty: 0.01, unit: .hertz)),
                              jitterPercent: .notMeasured(reason: "not a jittered train"),
                              staggerLevels: [MeasuredValue(1e-3, uncertainty: 1e-8, unit: .seconds),
                                              MeasuredValue(1.1e-3, uncertainty: 1e-8, unit: .seconds)],
                              framePeriod: .measured(MeasuredValue(2.1e-3, uncertainty: 2e-8, unit: .seconds)), dwells: [],
                              slideRate: .notMeasured(reason: "not a sliding PRI"),
                              dutyCycle: .measured(MeasuredValue(0.1, uncertainty: 0.001, unit: .percent)), explanation: "2-position stagger")
        let pulses = PulseTrainReport(pulseCount: 100, pulseWidth: .measured(MeasuredValue(1.02e-6, uncertainty: 1e-8, unit: .seconds)),
                                      riseTime: .notMeasured(reason: "edges faster than a sample"),
                                      amplitude: .measured(MeasuredValue(-20, uncertainty: 0.3, unit: .dBFS)),
                                      intrapulseChirpRate: .measured(MeasuredValue(0, uncertainty: 1e6, unit: .hertzPerSecond)),
                                      pulseToPulseFrequencySpread: .notMeasured(reason: "one frequency"), pri: pri,
                                      groupingBasis: "test", clippedPulses: 2)
        let scan = ScanAnalysis(type: .unknown, period: .notMeasured(reason: "needs at least three scans, saw 2"),
                                illuminationTime: .notMeasured(reason: "none"), modulationDepth: .notMeasured(reason: "none"),
                                beamHits: 2, explanation: "Only 2 beam hits")
        return SignalReport(id: 3, family: .pulsed, familyReason: "test", firstSeen: 0.5, lastSeen: 2.5,
                            centerFrequency: .measured(MeasuredValue(2.804e9, uncertainty: 120, unit: .hertz)),
                            power: .measured(MeasuredValue(-20, uncertainty: 0.3, unit: .dBFS)),
                            snr: .measured(MeasuredValue(30, uncertainty: 0.3, unit: .decibels)), pulses: pulses, scan: scan)
    }

    func testObservationFromAReport() throws {
        let start = RecordTime(wholeSeconds: 1_782_400_000, fraction: 0.75, uncertainty: 0.02, source: .hostClock)
        let level = LevelReference(plane: "antennaTerminals", uncertainty: 0.4) { _ in -50 }
        let observation = SignalObservation(report: staggeredReport(), start: start, level: level)
        XCTAssertEqual(observation.start?.wholeSeconds, 1_782_400_001, "starts when the signal was first seen")
        XCTAssertEqual(observation.start?.fraction ?? 0, 0.25, accuracy: 1e-12)
        XCTAssertEqual(observation.observedSeconds, 2)
        let c = observation.characteristics
        XCTAssertEqual(c[.pulseWidth]?.number, 1.02e-6)
        XCTAssertEqual(c[.priPattern]?.name, "stagger")
        XCTAssertEqual(c[.priPattern]?.details["levels_s"], [1e-3, 1.1e-3].asJSON)
        XCTAssertEqual(c[.riseTime]?.notMeasuredReason, "edges faster than a sample")
        XCTAssertEqual(c[.scanType]?.notMeasuredReason, "Only 2 beam hits")
        XCTAssertEqual(c[.power]?.number, -20, "power stays in dBFS")
        XCTAssertEqual(c[.power]?.details["dbm"]?.doubleValue, -70)
        XCTAssertEqual(c[.power]?.details["dbm_u_db"]?.doubleValue ?? 0, 0.5, accuracy: 1e-12)
        XCTAssertNil(c[.occupiedBandwidth], "no bandwidth was attempted, so there is nothing to say")

        let data = try [observation].jsonData()
        let back = try XCTUnwrap(JSONDecoder().decode([SignalObservation].self, from: data).first)
        XCTAssertEqual(back.id, observation.id)
        XCTAssertEqual(back.start, observation.start)
        XCTAssertEqual(Set(back.characteristics.keys), Set(c.keys))
        XCTAssertEqual(back.characteristics[.pulseWidth], c[.pulseWidth])
        XCTAssertEqual(back.clippedPulseCount, 2)

        let text = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(text.contains(#""format" : "oss-observation""#))
        XCTAssertTrue(text.contains(#""version" : 1"#))
        XCTAssertTrue(text.contains(#""id" : "\#(observation.id.uuidString.lowercased())""#))
        for derived in ["prf", "duty", "_0", "standardUncertainty"] { XCTAssertFalse(text.contains(derived), derived) }
    }

    func testUncalibratedPowerHasNoDBm() {
        let c = staggeredReport().characteristics()
        XCTAssertEqual(c[.power]?.details, [:])
        let unknown = LevelReference(plane: "receiverInput", uncertainty: nil) { _ in -50 }
        let details = staggeredReport().characteristics(level: unknown)[.power]?.details
        XCTAssertEqual(details?["dbm"]?.doubleValue, -70)
        XCTAssertNil(details?["dbm_u_db"], "no uncertainty is given when the calibration's own is unknown")
    }

    func testReadingSkipsNewCharacteristicsAndRefusesOtherFormats() throws {
        func observation(format: String = "oss-observation", version: Int = 1) -> Data {
            Data("""
            {"format": "\(format)", "version": \(version), "id": "6f1c2a52-0d0e-4c1b-9a55-3f6f0c1e7a10",
             "observed_s": 1, "family": "pulsed",
             "characteristics": {"pri": {"value": 0.001, "u": 1e-9, "unit": "s", "bound": "estimate"},
                                 "invented_later": {"value": 3, "u": 1, "unit": "furlong", "bound": "estimate"}}}
            """.utf8)
        }
        let read = try JSONDecoder().decode(SignalObservation.self, from: observation())
        XCTAssertEqual(read.characteristics.keys.map(\.rawValue), ["pri"])
        XCTAssertNil(read.start)
        XCTAssertThrowsError(try JSONDecoder().decode(SignalObservation.self, from: observation(format: "other")))
        XCTAssertThrowsError(try JSONDecoder().decode(SignalObservation.self, from: observation(version: 2)))
    }

    // MARK: Pulse table

    func testPulseTableRows() throws {
        XCTAssertEqual(PulseTable.columns.joined(separator: ","),
                       "pulse_id,emitter_id,toa_s,pw_s,rise_s,fall_s,freq_hz,level_dbfs,level_dbm,snr_db,mop,chirp_hz_per_s,"
                           + "freq_residual_hz,toa_u_s,pw_u_s,freq_u_hz,level_u_db,interval_s,clipped,truncated,bearing_deg,bearing_u_deg")
        let pulse = PulseDescriptor(timeOfArrival: 0.001, pulseWidth: 1e-5, frequency: 1e6, amplitudeDBFS: -20, snrDB: 30,
                                    riseTime: 1e-6, chirpRate: -2e9, clipped: false)
        let full = PulseTableRow(id: 2, emitterID: 1, pulse: pulse,
                                 uncertainty: PulseUncertainty(timeOfArrival: 1e-8, pulseWidth: 1.5e-8, frequency: 25, level: 0.1),
                                 levelDBm: -70.5, modulation: "close, \"odd\"", interval: 1e-3)
        XCTAssertEqual(PulseTable.line(full),
                       "2,1,0.001000000000,1.000000e-05,1.000e-06,,1000000.0,-20.00,-70.50,30.0,\"close, \"\"odd\"\"\",-2.000000e+09,"
                           + "0.0,1.00e-08,1.50e-08,2.50e+01,0.100,1.000000000e-03,0,0,,")
        var unchecked = pulse
        unchecked.clipped = nil
        let bare = PulseTable.line(PulseTableRow(id: 1, pulse: unchecked))
        XCTAssertTrue(bare.hasPrefix("1,,0.001"), "no emitter yet")
        unchecked.chirpRate = 0
        XCTAssertTrue(PulseTable.line(PulseTableRow(id: 1, pulse: unchecked)).contains(",30.0,,,,"), "no slope was fitted to a short pulse")
        XCTAssertTrue(bare.hasSuffix(",,,,,,,0,,"), "blank, not zero, where nothing was measured or checked: \(bare)")
        XCTAssertEqual(bare.filter { $0 == "," }.count, PulseTable.columns.count - 1)
    }

    func testPulseUncertaintiesFollowThePulse() throws {
        let limits = MeasurementLimits(sampleRate: 10e6, referencePPM: 0.001)
        let strong = PulseDescriptor(timeOfArrival: 0, pulseWidth: 1e-5, frequency: 1e6, amplitudeDBFS: -20, snrDB: 40, riseTime: 1e-6,
                                     sampleRate: 10e6, clipped: false)
        var weak = strong, cut = strong, clipped = strong, slow = strong
        weak.snrDB = 20
        cut.truncated = true
        clipped.clipped = true
        slow.sampleRate = 2e6
        let u = PulseUncertainty.all([strong, weak, cut, clipped, slow], accuracy: limits, edgeBias: 0)
        XCTAssertGreaterThan(try XCTUnwrap(u[1].timeOfArrival), try XCTUnwrap(u[0].timeOfArrival))
        XCTAssertGreaterThan(try XCTUnwrap(u[1].frequency), try XCTUnwrap(u[0].frequency))
        XCTAssertNil(u[2].pulseWidth, "a cut pulse's width is not a measurement")
        XCTAssertNil(u[2].timeOfArrival)
        XCTAssertNil(u[3].level, "a clipped level is only a lower bound")
        let alone = PulseUncertainty(slow, accuracy: limits.withSampleRate(2e6), edgeBias: 0)
        XCTAssertEqual(u[4], alone, "each pulse uses its own sample rate")
    }

    func testPulseTableDescription() throws {
        let description = PulseTableDescription(table: "radar.csv", start: nil, sampleRate: 2e6, frequencyIsAbsolute: false)
        let fields = try JSONDecoder().decode([String: JSONValue].self, from: description.jsonData())
        XCTAssertEqual(fields["format"], "oss-pulse-table")
        XCTAssertEqual(fields["version"], 1)
        XCTAssertEqual(fields["freq_reference"], "capture center")
        XCTAssertEqual(fields["pulse_width_definition"], "50% to 50% of pulse-top amplitude (-6 dB)")
        XCTAssertNil(fields["start"], "an unknown start time is left out")
        XCTAssertEqual(try JSONDecoder().decode(PulseTableDescription.self, from: description.jsonData()), description)
    }
}

private extension Array where Element == Double {
    var asJSON: JSONValue { .array(map { .double($0) }) }
}

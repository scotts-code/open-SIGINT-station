// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore
import SIGINTDetect
import SIGINTMeasure
import XCTest
@testable import SIGINTUI

/// Boxes with signals that are on for a while but not steady: a weak
/// carrier that drifts, a voice transmission. Simulated from what two real
/// boxes on the 2 m band looked like.
final class TransmissionTests: XCTestCase {
    private struct Source: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        mutating func normal() -> Double {
            (-2 * log(Double.random(in: 1e-12 ..< 1, using: &self))).squareRoot() * cos(2 * .pi * Double.random(in: 0 ..< 1, using: &self))
        }
    }

    private let rate = 125_000.0
    private let width = 48_000.0
    private let center = 146_000_000.0
    /// Noise power per hertz.
    private let density = 1e-12

    /// Noise in a box `seconds` long, cut to its width, with a signal added.
    /// - Parameters:
    ///   - snr: signal power over the noise in 1 Hz, dB.
    ///   - offset: hertz from the center at a time, nil while it is off.
    private func measure(seconds: Double, snr: Double = 0, seed: UInt64 = 1, clicks: [Double] = [], thresholdDB: Double = 13,
                         offset: (Double) -> Double?) throws
        -> (reports: [SignalReport], items: [SignalListItem], rows: [MeasurementRow]) {
        var random = Source(state: seed)
        let count = Int(seconds * rate)
        let sigma = (density * rate / 2).squareRoot(), level = (density * pow(10, snr / 10)).squareRoot()
        var x = [Float](repeating: 0, count: 2 * count)
        var phase = 0.0
        for i in 0 ..< count {
            var re = sigma * random.normal(), im = sigma * random.normal()
            if let f = offset(Double(i) / rate) {
                phase = (phase + 2 * .pi * f / rate).truncatingRemainder(dividingBy: 2 * .pi)
                re += level * cos(phase)
                im += level * sin(phase)
            }
            x[2 * i] = Float(re)
            x[2 * i + 1] = Float(im)
        }
        for t in clicks { x[2 * Int(t * rate)] += Float(60 * sigma) }
        let cut = try XCTUnwrap(Channel(from: x, sampleRate: rate, offset: 0, bandwidth: width, decimation: 1))
        let region = WaterfallRegion(channel: 0, frequency: (center - width / 2) ... (center + width / 2), lines: 0 ... 10, time: 0 ... seconds,
                                     samples: 0 ..< count, sampleRate: rate)
        let box = ExtractedRegion(region: region, samples: cut.samples, sampleRate: cut.sampleRate, centerFrequency: center, centerKnown: true,
                                  bandwidth: width, noise: NoiseReference(density: density, uncertaintyDB: 0.3))
        let result = RegionMeasurement.measure(box, receiver: nil, settings: nil, antenna: nil, pulseThresholdDB: thresholdDB)
        return (result.reports, SignalListItem.items(reports: result.reports, rows: result.rows), result.rows)
    }

    /// Starts high, falls 1.6 kHz in two seconds, then creeps back.
    private func hook(_ t: Double) -> Double? {
        guard t > 1, t < 9 else { return nil }
        return t < 3 ? 5_000 - 1_600 * sin(.pi / 4 * (t - 1)) : 3_400 + 40 * (t - 3)
    }

    func testAWeakDriftingCarrierAmongClicksComesFirst() throws {
        for threshold in [10.0, 13, 20] {
            let result = try measure(seconds: 10, snr: 30, clicks: [0.7, 1.9, 2.2, 4.1, 4.9, 7.3, 9.4], thresholdDB: threshold, offset: hook)
            let line = try XCTUnwrap(result.reports.first { $0.family == .continuous }, "\(threshold) dB")
            XCTAssertEqual(result.reports.filter { $0.family != .impulsive }.count, 1, "\(threshold) dB: \(result.items.map(\.label))")
            XCTAssertEqual(result.items.first?.signalID, line.id)
            XCTAssertLessThanOrEqual(result.items.count, 2)
            let drift = try XCTUnwrap(line.drift)
            XCTAssertEqual(drift.start, center + 5_000, accuracy: 120)
            XCTAssertEqual(drift.lowest, center + 3_400, accuracy: 60)
            XCTAssertEqual(drift.end, center + 3_640, accuracy: 60)
            XCTAssertEqual(line.firstSeen, 1, accuracy: 0.15)
            XCTAssertEqual(line.lastSeen, 9, accuracy: 0.15)
            XCTAssertLessThan(try XCTUnwrap(line.bandwidth?.occupied99.value?.value), 400, "the drift is not width")
            // The signal's own power, 30 dB over the noise in 1 Hz.
            XCTAssertEqual(try XCTUnwrap(line.power.value?.value), -90, accuracy: 1.5)
            let row = try XCTUnwrap(result.rows.first { $0.name == "Frequency drift" })
            XCTAssertEqual(row.value, FrequencyFormatting.string(hertz: drift.highest - drift.lowest))
            XCTAssertTrue(row.note.hasPrefix("lowest to highest: " + FrequencyFormatting.string(hertz: drift.lowest)), row.note)
            let match = try SignalMatching.matches(for: [line], centerKnown: true)[line.id]
            XCTAssertEqual(match?.headline, "Narrow carrier")
        }
    }

    func testAVoiceTransmissionIsOneNarrowbandFMSignal() throws {
        // Swings like speech for the first half, then only an access tone.
        let result = try measure(seconds: 8, snr: 50) { t in
            guard t > 2, t < 6 else { return nil }
            let tone = 700 * sin(2 * .pi * 107.2 * t)
            guard t < 4 else { return tone }
            return tone + 1_800 * sin(2 * .pi * 3 * t) * (sin(2 * .pi * 540 * t) + 0.6 * sin(2 * .pi * 1_130 * t))
        }
        XCTAssertEqual(result.reports.count, 1, "\(result.items.map(\.label))")
        let voice = try XCTUnwrap(result.reports.first)
        XCTAssertEqual(voice.family, .continuous)
        XCTAssertEqual(voice.shapeName, "narrowband FM")
        XCTAssertEqual(voice.lastSeen - voice.firstSeen, 4, accuracy: 0.25)
        XCTAssertEqual(try XCTUnwrap(voice.power.value?.value), -70, accuracy: 1)
        XCTAssertNotNil(voice.snr.value)
        let occupied = try XCTUnwrap(voice.bandwidth?.occupied99.value?.value)
        XCTAssertGreaterThan(occupied, 2_000)
        XCTAssertLessThan(occupied, 16_000)
        XCTAssertEqual(try SignalMatching.matches(for: [voice], centerKnown: true)[voice.id]?.headline, "Narrowband FM")
        XCTAssertTrue(result.rows.contains { $0.name == "On time" })
    }

    /// A digital voice burst just over the noise: on for its own time only,
    /// inside the box, and with no more SNR than it has.
    func testAFaintBurstIsMeasuredOverItsOwnTime() throws {
        var random = Source(state: 7)
        let symbols = (0 ..< 40_000).map { _ in Bool.random(using: &random) ? 1.0 : -1.0 }
        let result = try measure(seconds: 5, snr: 40) { t in
            t > 0.5 && t < 4.5 ? -1_800 + 1_200 * symbols[Int(t * 4_800)] : nil
        }
        XCTAssertEqual(result.reports.filter { $0.family != .impulsive }.count, 1, "\(result.items.map(\.label))")
        let burst = try XCTUnwrap(result.reports.first { $0.family == .continuous })
        XCTAssertEqual(burst.firstSeen, 0.5, accuracy: 0.15)
        XCTAssertEqual(burst.lastSeen, 4.5, accuracy: 0.15)
        XCTAssertEqual(try XCTUnwrap(burst.centerFrequency.value?.value), center - 1_800, accuracy: 300)
        // 10 kHz of noise would put it at 0 dB, 1 kHz at 10.
        let snr = try XCTUnwrap(burst.snr.value?.value)
        XCTAssertGreaterThan(snr, 0)
        XCTAssertLessThan(snr, 10)
        XCTAssertLessThan(try XCTUnwrap(burst.bandwidth?.occupied99.value?.value), 10_000)
        XCTAssertNil(burst.shapeName, "too weak to say what it is")
    }

    func testNoiseAloneHoldsNoTransmission() throws {
        for seed in 1 ... 3 {
            for threshold in [10.0, 13] {
                let result = try measure(seconds: 4, seed: UInt64(seed), thresholdDB: threshold) { _ in nil }
                XCTAssertFalse(result.reports.contains { $0.family != .impulsive }, "seed \(seed), \(threshold) dB: \(result.items.map(\.label))")
            }
        }
    }

    /// Pulses at a steady rate are a set of steady lines, and stay pulses.
    func testAPulseTrainIsNotSteadyLines() throws {
        let result = try measure(seconds: 4, snr: 62) { t in
            (t * 200).truncatingRemainder(dividingBy: 1) < 0.1 ? 3_000 : nil
        }
        XCTAssertFalse(result.reports.isEmpty)
        XCTAssertFalse(result.reports.contains { $0.family == .continuous }, "\(result.items.map(\.label))")
    }

    func testValuesLessCertainThanThemselvesAreNotShown() {
        let wild = RegionMeasurement.format(.measured(MeasuredValue(0.2475, uncertainty: 3.6e14, unit: .seconds)))
        XCTAssertEqual(wild.value, "not measured")
        XCTAssertEqual(wild.uncertainty, "")
        let fine = RegionMeasurement.format(.measured(MeasuredValue(0.2475, uncertainty: 0.001, unit: .seconds)))
        XCTAssertNotEqual(fine.value, "not measured")
    }
}

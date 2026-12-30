// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
@testable import SIGINTDetect
import SIGINTMeasure
import SIGINTSources
@testable import SIGINTUI
import XCTest

/// SNR and width of a boxed signal against what was put in. A box is cut
/// out through a filter, and the noise must come from before that filter.
final class RegionNoiseTests: XCTestCase {
    private let rate = 2_000_000.0
    private let captureCenter = 103_184_330.0

    /// White noise at -60 dBFS over the capture, with a station at +300 kHz:
    /// FM by noise-like audio, so its spectrum is a bell like a real one.
    /// `snrDB` is its power over the noise in `noiseWidth`.
    private func capture(snrDB: Double, noiseWidth: Double, deviation: Double = 30_000) -> [Float] {
        var generator = SeededGenerator(state: 11)
        func gaussian() -> Double {
            let u = max(Double.random(in: 0 ..< 1, using: &generator), 1e-12)
            return (-2 * log(u)).squareRoot() * cos(2 * .pi * Double.random(in: 0 ..< 1, using: &generator))
        }
        let count = 1_000_000
        let noisePower = 1e-6
        let amplitude = (noisePower * noiseWidth / rate * pow(10, snrDB / 10)).squareRoot()
        var samples = [Float](repeating: 0, count: 2 * count)
        // Audio: noise through a one-pole filter at about 5 kHz, unit power.
        let pole = exp(-2 * .pi * 5_000 / rate)
        let drive = (1 - pole * pole).squareRoot()
        var audio = 0.0, phase = 0.0
        for i in 0 ..< count {
            audio = pole * audio + drive * gaussian()
            phase += 2 * .pi * (300_000 + deviation * audio) / rate
            phase.formTruncatingRemainder(dividingBy: 2 * .pi)
            let sigma = (noisePower / 2).squareRoot()
            samples[2 * i] = Float(amplitude * cos(phase) + sigma * gaussian())
            samples[2 * i + 1] = Float(amplitude * sin(phase) + sigma * gaussian())
        }
        return samples
    }

    /// A station whose loudness changes like speech and music, 5 s long. Its
    /// 99% width is about 139 kHz with seed 3 and 148 kHz with seed 8,
    /// measured where it is strong. `snrDB` counts over 90 kHz.
    private func program(snrDB: Double, seed: UInt64, seconds: Double = 5) -> [Float] {
        var generator = SeededGenerator(state: seed)
        func gaussian() -> Double {
            let u = max(Double.random(in: 0 ..< 1, using: &generator), 1e-12)
            return (-2 * log(u)).squareRoot() * cos(2 * .pi * Double.random(in: 0 ..< 1, using: &generator))
        }
        let count = Int(seconds * rate), noisePower = 1e-6, sigma = (noisePower / 2).squareRoot()
        let amplitude = (noisePower * 90_000 / rate * pow(10, snrDB / 10)).squareRoot()
        let pole = exp(-2 * .pi * 4_000 / rate), slow = exp(-2 * .pi * 2 / rate)
        let drive = (1 - pole * pole).squareRoot(), slowDrive = (1 - slow * slow).squareRoot()
        var samples = [Float](repeating: 0, count: 2 * count), audio = 0.0, loudness = 0.0, phase = 0.0
        for i in 0 ..< count {
            audio = pole * audio + drive * gaussian()
            loudness = slow * loudness + slowDrive * gaussian()
            let deviation = min(max(16_000 * exp(0.6 * loudness) * audio, -75_000), 75_000)
            phase += 2 * .pi * (300_000 + deviation) / rate
            phase.formTruncatingRemainder(dividingBy: 2 * .pi)
            samples[2 * i] = Float(amplitude * cos(phase) + sigma * gaussian())
            samples[2 * i + 1] = Float(amplitude * sin(phase) + sigma * gaussian())
        }
        return samples
    }

    func testAWeakStationHasAWidthThatAdmitsWhatTheNoiseHides() throws {
        // The Mac's station at 104.1 MHz: 6 dB, and no width at all.
        let report = try measure(program(snrDB: 4, seed: 8, seconds: 2.5), low: 190_000, high: 410_000)
        let width = try XCTUnwrap(report.bandwidth?.occupied99.value)
        XCTAssertLessThan(try XCTUnwrap(report.bandwidth?.peakSNRDB), 10)
        XCTAssertLessThan(abs(148_000 - width.value), 3 * width.standardUncertainty)
        let matches = try SignalMatching.matches(for: [report], centerKnown: true)
        XCTAssertEqual(matches[report.id]?.headline, "Likely FM broadcast")
        let item = SignalListItem.items(reports: [report], rows: [])[0]
        XCTAssertTrue(item.width.hasPrefix("\u{2248} "), item.width)
        XCTAssertNotNil(item.widthNote)
    }

    func testAStationsSwingsAreNotSignals() throws {
        // A wider box, as in the second try on the Mac: a swept signal
        // 48 kHz from the station's center. At 40 dB its skirts were listed
        // as the same station two more times. The swing that looks like a
        // sweep comes only in the longer one.
        for (snr, seconds) in [(12.0, 5.0), (40, 2)] {
            let report = try measure(program(snrDB: snr, seed: 8, seconds: seconds), low: 153_000, high: 447_000)
            XCTAssertEqual(report.family, .continuous)
            XCTAssertEqual(report.centerFrequency.value?.value ?? 0, captureCenter + 300_000, accuracy: 2_000)
        }
    }

    func testARepeatingSweepBesideAStationIsKept() throws {
        var samples = program(snrDB: 12, seed: 3, seconds: 2)
        // 10 kHz in 20 ms, ten times, 60 kHz above the station.
        for k in 0 ..< 10 {
            let start = Int((0.1 + 0.18 * Double(k)) * rate), length = Int(0.02 * rate)
            for j in 0 ..< length {
                let t = Double(j) / rate
                let phase = 2 * .pi * ((355_000 * t).truncatingRemainder(dividingBy: 1) + 0.5 * 500_000 * t * t)
                samples[2 * (start + j)] += Float(3e-4 * cos(phase))
                samples[2 * (start + j) + 1] += Float(3e-4 * sin(phase))
            }
        }
        let measured = RegionMeasurement.measure(try extract(samples, low: 153_000, high: 447_000), receiver: nil, settings: nil, antenna: nil)
        XCTAssertTrue(measured.reports.contains { $0.sweep != nil }, describe(measured.reports))
    }

    func testNoiseIsNotListedAtTheHighestSensitivity() throws {
        let extracted = try extract(program(snrDB: -100, seed: 4, seconds: 2), low: 190_000, high: 410_000)
        let measured = RegionMeasurement.measure(extracted, receiver: nil, settings: nil, antenna: nil, pulseThresholdDB: 10)
        XCTAssertTrue(measured.reports.isEmpty, describe(measured.reports))
        XCTAssertTrue(measured.notes.contains { $0.contains("no stronger than the noise's own") }, "\(measured.notes)")
    }

    private func extract(_ samples: [Float], low: Double, high: Double) throws -> ExtractedRegion {
        let region = WaterfallRegion(channel: 0, frequency: (captureCenter + low) ... (captureCenter + high), lines: 0 ... 10, time: 0 ... 0.5,
                                     samples: 0 ..< samples.count / 2, sampleRate: rate)
        let slice = RollingIQBuffer.Slice(samples: samples, sampleRate: rate, centerFrequency: captureCenter, startIndex: 0, channel: 0,
                                          missingSamples: 0, tooOldSamples: 0, retuned: false)
        return try XCTUnwrap(ExtractedRegion(region: region, slice: slice) { Double($0) / self.rate })
    }

    private func measure(_ samples: [Float], low: Double, high: Double) throws -> SignalReport {
        let measured = RegionMeasurement.measure(try extract(samples, low: low, high: high), receiver: nil, settings: nil, antenna: nil)
        XCTAssertEqual(measured.reports.count, 1, measured.notes.joined(separator: "; "))
        return try XCTUnwrap(measured.reports.first)
    }

    func testAnFMStationHasItsRealSNRAndFitsItsBox() throws {
        // 15 dB in 150 kHz, in a 228 kHz box, as in the first Mac test,
        // which read 131 dB and a width of 245 kHz.
        let report = try measure(capture(snrDB: 15, noiseWidth: 150_000), low: 186_000, high: 414_000)
        let snr = try XCTUnwrap(report.snr.value)
        XCTAssertEqual(snr.value, 15, accuracy: 2.5)
        XCTAssertGreaterThanOrEqual(snr.standardUncertainty, 0.3)
        let width = try XCTUnwrap(report.bandwidth?.occupied99.value).value
        // Gaussian audio of 30 kHz rms deviation: 99% within 2.58 sigma.
        XCTAssertEqual(width, 2 * 2.58 * 30_000, accuracy: 25_000)
        XCTAssertLessThan(width, 228_000)
    }

    func testABoxTightOnASignalStillFindsIt() throws {
        // No noise inside the box to compare with: it comes from around it.
        let report = try measure(capture(snrDB: 20, noiseWidth: 80_000), low: 260_000, high: 340_000)
        XCTAssertEqual(try XCTUnwrap(report.snr.value).value, 20, accuracy: 3)
    }

    /// A weak station whose signal also arrives by an echo 8 us later, with
    /// clicks: its level swings by more than 10 dB as the modulation runs
    /// through the notches. The Mac listed one as 35 signals, some outside
    /// the box, and measured it 85 kHz wide.
    private func fadingStation(clicks: Int) -> [Float] {
        let direct = capture(snrDB: 18, noiseWidth: 150_000, deviation: 30_000)
        var samples = direct
        let delay = 16
        // The same noise without the station: only the station echoes.
        let noise = capture(snrDB: -200, noiseWidth: 150_000, deviation: 30_000)
        for i in 2 * delay ..< samples.count { samples[i] += 0.8 * (direct[i - 2 * delay] - noise[i - 2 * delay]) }
        var generator = SeededGenerator(state: 5)
        let click = Float((1e-6 * pow(10, 3.0)).squareRoot())
        for _ in 0 ..< clicks {
            let start = Int.random(in: 0 ..< samples.count / 2 - 8, using: &generator)
            for j in 0 ..< 3 { samples[2 * (start + j)] += j == 1 ? -click : click }
        }
        return samples
    }

    func testAFadingStationIsOneSignalInsideItsBox() throws {
        let extracted = try extract(fadingStation(clicks: 30), low: 186_000, high: 414_000)
        let measured = RegionMeasurement.measure(extracted, receiver: nil, settings: nil, antenna: nil)
        let reports = measured.reports
        let stations = reports.filter { $0.family == .continuous }
        XCTAssertEqual(stations.count, 1, describe(reports))
        XCTAssertLessThanOrEqual(reports.count, 2, describe(reports))
        let width = try XCTUnwrap(stations.first?.bandwidth?.occupied99.value).value
        XCTAssertGreaterThan(width, 115_000)
        XCTAssertLessThan(width, 200_000)
        let band = (captureCenter + 186_000) ... (captureCenter + 414_000)
        for report in reports {
            if let hertz = report.centerFrequency.value?.value { XCTAssertTrue(band.contains(hertz), describe([report])) }
        }
        XCTAssertLessThan(try XCTUnwrap(stations.first?.snr.value).standardUncertainty, 3)
        // Less sensitivity never adds anything.
        let fewer = RegionMeasurement.measure(extracted, receiver: nil, settings: nil, antenna: nil, pulseThresholdDB: 20).reports
        XCTAssertEqual(fewer.map(\.family), [.continuous], describe(fewer))
    }

    func testASlopingNoiseFloorWithClicksIsOnlyNoise() throws {
        // The Mac's background box: the floor rises by about 4 dB across it,
        // with clicks of many strengths and lengths. It listed 14 signals.
        let base = capture(snrDB: -100, noiseWidth: 150_000)
        var generator = SeededGenerator(state: 77)
        var samples = base
        // Extra noise, stronger towards the upper edge of the box.
        let extra = capture(snrDB: 0, noiseWidth: 1, deviation: 0)
        var re = 0.0, im = 0.0
        for i in 0 ..< samples.count / 2 {
            let angle = 2 * .pi * (420_000 * Double(i) / rate).truncatingRemainder(dividingBy: 1)
            let c = cos(angle), s = sin(angle)
            let a = Double(extra[(2 * i + 7_777) % samples.count]), b = Double(extra[(2 * i + 7_778) % samples.count])
            let turned = (0.75 * re + 0.33 * (a * c + b * s), 0.75 * im + 0.33 * (b * c - a * s))
            (re, im) = turned
            samples[2 * i] += Float(re * c - im * s)
            samples[2 * i + 1] += Float(re * s + im * c)
        }
        for _ in 0 ..< 150 {
            let length = Int.random(in: 1 ... 40, using: &generator)
            let start = Int.random(in: 0 ..< samples.count / 2 - length, using: &generator)
            let peak = pow(10, Double.random(in: -30 ... -10, using: &generator) / 20) / Double(length).squareRoot()
            let turn = Double.random(in: 0.7 ... 1.2, using: &generator)
            for j in 0 ..< length {
                samples[2 * (start + j)] += Float(peak * cos(turn * Double(j)))
                samples[2 * (start + j) + 1] += Float(peak * sin(turn * Double(j)))
            }
        }
        let extracted = try extract(samples, low: 200_000, high: 354_000)
        let reports = RegionMeasurement.measure(extracted, receiver: nil, settings: nil, antenna: nil).reports
        XCTAssertLessThanOrEqual(reports.count, 2, describe(reports))
        XCTAssertTrue(reports.allSatisfy { $0.family == .impulsive }, describe(reports))
    }

    func testALinesSNRAndWidthAreItsOwn() throws {
        let reports = try measureLineBox(lineAndClicks(lineSNRDB: 5, clickSNRDB: 17, clicks: 20)).reports
        let line = try XCTUnwrap(reports.first { $0.family == .continuous }, describe(reports))
        // 5 dB in 1 kHz is 15 dB or more in under 100 Hz.
        XCTAssertGreaterThan(try XCTUnwrap(line.snr.value).value, 12)
        XCTAssertLessThan(try XCTUnwrap(line.bandwidth?.occupied99.value).value, 300)
        XCTAssertEqual(try XCTUnwrap(line.power.value).value, 10 * log10(1e-6 * 1_000 / rate) + 5, accuracy: 1.5)
        XCTAssertEqual(try XCTUnwrap(line.centerFrequency.value).value, 104_000_000, accuracy: 30)
    }

    func testTheReferenceIsTheReceiversNoise() throws {
        let expected = 10 * log10(1e-6 / rate)
        let samples = capture(snrDB: 20, noiseWidth: 150_000)
        for band in [186_000.0 ... 414_000, 260_000 ... 340_000, -500_000 ... -499_000, -900_000 ... 900_000] {
            let noise = try XCTUnwrap(NoiseReference(samples: samples, sampleRate: rate, band: band))
            XCTAssertEqual(10 * log10(noise.density), expected, accuracy: 1, "\(band)")
        }
        XCTAssertNil(NoiseReference(samples: [0, 0], sampleRate: rate, band: 0 ... 1_000))
    }

    /// A steady carrier at 104.000 MHz in noise, with short wideband clicks
    /// at random times: a box from the first Mac test, where the carrier was
    /// missed, the clicks filled the list and the box itself matched FM
    /// broadcast. Clicks are 3 us long, so a 67 kHz box shows them about
    /// 25 us long, at `clickSNRDB` or a little more inside the box.
    private func lineAndClicks(lineSNRDB: Double, clickSNRDB: Double, clicks: Int, every period: Double? = nil) -> [Float] {
        var generator = SeededGenerator(state: 23)
        func gaussian() -> Double {
            let u = max(Double.random(in: 0 ..< 1, using: &generator), 1e-12)
            return (-2 * log(u)).squareRoot() * cos(2 * .pi * Double.random(in: 0 ..< 1, using: &generator))
        }
        let count = 2_000_000, noisePower = 1e-6
        let sigma = (noisePower / 2).squareRoot()
        var samples = [Float](repeating: 0, count: 2 * count)
        for i in 0 ..< samples.count { samples[i] = Float(sigma * gaussian()) }
        // The line's power against the noise in 1 kHz.
        let offset = 104_000_000 - captureCenter
        let line = (noisePower * 1_000 / rate * pow(10, lineSNRDB / 10)).squareRoot()
        for i in 0 ..< count {
            let phase = 2 * .pi * (offset * Double(i) / rate).truncatingRemainder(dividingBy: 1)
            samples[2 * i] += Float(line * cos(phase))
            samples[2 * i + 1] += Float(line * sin(phase))
        }
        // A click of n equal samples leaves a peak of about a * n * width / rate
        // behind a filter `width` wide, whose noise is noisePower * width / rate.
        let length = 6, width = 67_248.0
        let click = (noisePower * width / rate * pow(10, clickSNRDB / 10)).squareRoot() * rate / (Double(length) * width)
        let boxOffset = 104_008_000 - captureCenter
        for k in 0 ..< clicks {
            let start = period.map { Int((0.01 + Double(k) * $0) * rate) } ?? Int.random(in: 1_000 ..< count - 1_000, using: &generator)
            let phase0 = Double.random(in: 0 ..< 2 * .pi, using: &generator)
            let strength = click * Double.random(in: 1 ... 1.3, using: &generator)
            for j in 0 ..< length where start + j < count {
                let phase = phase0 + 2 * .pi * boxOffset * Double(j) / rate
                samples[2 * (start + j)] += Float(strength * cos(phase))
                samples[2 * (start + j) + 1] += Float(strength * sin(phase))
            }
        }
        return samples
    }

    private func measureLineBox(_ samples: [Float], pulseThresholdDB: Double = PulseSensitivity.standardDB) throws
        -> (rows: [MeasurementRow], notes: [String], signals: [MeasuredSignal], reports: [SignalReport]) {
        let extracted = try extract(samples, low: 104_008_000 - 33_624 - captureCenter, high: 104_008_000 + 33_624 - captureCenter)
        return RegionMeasurement.measure(extracted, receiver: nil, settings: nil, antenna: nil, pulseThresholdDB: pulseThresholdDB)
    }

    private func describe(_ reports: [SignalReport]) -> String {
        reports.map { r in
            "\(r.id) \(r.family.rawValue) \(r.centerFrequency.value?.value ?? 0) snr \(r.snr.value?.value ?? -99) "
                + "w \(r.bandwidth?.occupied99.value?.value ?? -1) pulses \(r.pulses?.pulseCount ?? 0) \(r.familyReason)"
        }.joined(separator: "\n")
    }

    func testASteadyLineIsFoundAmongClicksAndIsNotFMBroadcast() throws {
        let measured = try measureLineBox(lineAndClicks(lineSNRDB: 15, clickSNRDB: 17, clicks: 60))
        let reports = measured.reports
        let lines = reports.filter { abs(($0.centerFrequency.value?.value ?? 0) - 104_000_000) < 500 }
        XCTAssertEqual(lines.count, 1, describe(reports))
        let line = try XCTUnwrap(lines.first)
        XCTAssertNil(line.pulses)
        XCTAssertLessThan(line.bandwidth?.occupied99.value?.value ?? 0, 10_000)
        // The clicks are one item, without a frequency.
        let rest = reports.filter { $0.id != line.id }
        XCTAssertEqual(rest.count, 1, describe(reports))
        XCTAssertEqual(rest.first?.family, .impulsive)
        XCTAssertNil(rest.first?.centerFrequency.value)
        let matches = try SignalMatching.matches(for: reports, centerKnown: true)
        for report in reports {
            let names = matches[report.id]?.matches.map(\.signatureID) ?? []
            XCTAssertFalse(names.contains { $0.contains("fm-broadcast") }, "\(report.id): \(names)")
        }
    }

    func testLessSensitivityLeavesOutTheClicksButNotTheLine() throws {
        let samples = lineAndClicks(lineSNRDB: 15, clickSNRDB: 17, clicks: 60)
        let reports = try measureLineBox(samples, pulseThresholdDB: 30).reports
        XCTAssertEqual(reports.count, 1, describe(reports))
        XCTAssertEqual(reports.first?.centerFrequency.value?.value ?? 0, 104_000_000, accuracy: 500)
    }

    func testRegularClicksStayAPulseTrain() throws {
        // The same clicks at a steady 20 ms: a pattern worth its own entry.
        let measured = try measureLineBox(lineAndClicks(lineSNRDB: 15, clickSNRDB: 20, clicks: 45, every: 0.02))
        let trains = measured.reports.filter { abs(($0.pulses?.pri.meanPRI.value?.value ?? 0) - 0.02) < 1e-4 }
        XCTAssertEqual(trains.count, 1, describe(measured.reports))
    }

    func testAQuietBoxHasNoSignal() throws {
        let samples = capture(snrDB: 15, noiseWidth: 150_000)
        let extracted = try extract(samples, low: -600_000, high: -400_000)
        let measured = RegionMeasurement.measure(extracted, receiver: nil, settings: nil, antenna: nil)
        XCTAssertTrue(measured.reports.isEmpty, measured.rows.map { "\($0.name) \($0.value)" }.joined(separator: ", "))
    }
}

/// SplitMix64, so the noise is the same on every run.
private struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
#endif

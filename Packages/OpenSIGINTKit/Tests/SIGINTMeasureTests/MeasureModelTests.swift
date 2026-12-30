// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

@testable import SIGINTMeasure
import XCTest

final class MeasureModelTests: XCTestCase {
    let limits = MeasurementLimits(sampleRate: 2e6, referencePPM: 1)

    // MARK: Values and limits

    func testAgreementAndBounds() {
        let v = MeasuredValue(100, uncertainty: 1, unit: .hertz)
        XCTAssertTrue(v.agrees(with: 102.9))
        XCTAssertFalse(v.agrees(with: 103.1))
        XCTAssertEqual(v.expanded(), 2)
        let bound = MeasuredValue(100, uncertainty: 1, unit: .hertz, bound: .atMost)
        XCTAssertTrue(bound.agrees(with: 10))
        XCTAssertFalse(bound.agrees(with: 104))
    }

    func testPulseWidthReasonMatchesRequirementWording() {
        XCTAssertEqual(limits.pulseWidth(1e-6, snrDB: 30, riseTime: nil),
                       .notMeasurable(reason: "PW below 4 samples at 2 MS/s"))
    }

    func testReferenceErrorDominatesLongToneAtHF() throws {
        // 1 ppm at 10 MHz is +/-10 Hz, so u = 10 / sqrt(3).
        let u = try XCTUnwrap(limits.frequency(atHz: 10e6, snrDB: 40, samples: 2_000_000).standard)
        XCTAssertEqual(u, 10 / 3.0.squareRoot(), accuracy: 0.01)
    }

    func testTOAUncertaintyFallsWithSNR() throws {
        let low = try XCTUnwrap(limits.timeOfArrival(snrDB: 10, riseTime: 2e-6).standard)
        let high = try XCTUnwrap(limits.timeOfArrival(snrDB: 30, riseTime: 2e-6).standard)
        XCTAssertEqual(low / high, 10, accuracy: 0.01)  // sigma scales as 1 / sqrt(SNR)
        XCTAssertNil(limits.timeOfArrival(snrDB: 3, riseTime: nil).standard)
        // A one-sample edge adds the quantization term T / sqrt(12).
        let sharp = try XCTUnwrap(limits.timeOfArrival(snrDB: 60, riseTime: nil).standard)
        XCTAssertEqual(sharp, 0.5e-6 / 12.0.squareRoot(), accuracy: 2e-9)
    }

    // MARK: Analysis band

    func testAutoBandIsWholeCapture() throws {
        let r = try AnalysisBand.auto.resolve(sampleRate: 2e6, sampleCount: 1000, centerFrequency: 10e6).get()
        XCTAssertEqual(r.offset, 0)
        XCTAssertEqual(r.width, 2e6)
        XCTAssertEqual(r.samples, 0 ..< 1000)
        XCTAssertEqual(r.frequencies, 9e6 ... 11e6)
    }

    func testManualBandAndTimeWindow() throws {
        let band = AnalysisBand(mode: .manual(lower: 10.1e6, upper: 10.3e6), timeWindow: 0.25 ... 0.5)
        let r = try band.resolve(sampleRate: 2e6, sampleCount: 2_000_000, centerFrequency: 10e6).get()
        XCTAssertEqual(r.offset, 200e3, accuracy: 1e-6)
        XCTAssertEqual(r.width, 200e3, accuracy: 1e-6)
        XCTAssertEqual(r.samples, 500_000 ..< 1_000_000)
        XCTAssertTrue(r.notes.isEmpty)
    }

    func testBandIsClippedOrRefused() throws {
        let clipped = try AnalysisBand(mode: .manual(lower: 10.5e6, upper: 11.5e6))
            .resolve(sampleRate: 2e6, sampleCount: 10, centerFrequency: 10e6, usableBandwidth: 1.6e6).get()
        XCTAssertEqual(clipped.frequencies.upperBound, 10.8e6)
        XCTAssertEqual(clipped.notes.count, 1)
        let refused = AnalysisBand(mode: .manual(lower: 12e6, upper: 13e6)).resolve(sampleRate: 2e6, sampleCount: 10, centerFrequency: 10e6)
        guard case let .failure(problem) = refused, case .outsideCapture = problem else { return XCTFail("\(refused)") }
        XCTAssertEqual(AnalysisBand(mode: .manual(lower: 2, upper: 1)).resolve(sampleRate: 2e6, sampleCount: 10, centerFrequency: nil),
                       .failure(.emptyBand))
    }

    // MARK: Bandwidth

    /// A spectrum with a flat-topped signal `width` wide plus noise.
    func spectrum(width: Double, binWidth: Double = 100, bins: Int = 1000, snrDB: Double = 30) -> PowerSpectrum {
        let noise = [Double](repeating: 1e-6, count: bins)
        var power = noise
        let level = 1e-6 * pow(10, snrDB / 10)
        let center = Double(bins / 2)
        for i in 0 ..< bins {
            let f = (Double(i) - center) * binWidth
            if abs(f) <= width / 2 { power[i] += level }
        }
        return PowerSpectrum(power: power, noise: noise, firstFrequency: -center * binWidth, binWidth: binWidth,
                             resolutionBandwidth: 1.5 * binWidth, averages: 100)
    }

    func testFlatSignalBandwidths() throws {
        let m = BandwidthEstimator().measure(spectrum(width: 10_000), accuracy: limits)
        let bw3 = try XCTUnwrap(m.minus3dB.value)
        XCTAssertEqual(bw3.value, 10_000, accuracy: 200)
        XCTAssertEqual(bw3.bound, .estimate)
        let obw = try XCTUnwrap(m.occupied99.value)
        XCTAssertEqual(obw.value, 0.99 * 10_100, accuracy: 200)
        XCTAssertEqual(try XCTUnwrap(m.centroid.value).value, 0, accuracy: 50)
        XCTAssertNotNil(m.minus26dB.value)  // 30 dB SNR is enough for -26 dB
    }

    /// A bell-shaped signal in fine bins, each scattered as an average of
    /// `averages` spectra is, with an optional line at its center.
    func noisySpectrum(halfPowerWidth: Double, snr: Double, averages: Int, seed: UInt64, line: Double = 0) -> PowerSpectrum {
        var generator = SeededGenerator(seed: seed)
        let bins = 1000, noise = 1e-6
        let power = (0 ..< bins).map { i -> Double in
            let f = Double(i - bins / 2) * 10
            let away: Double = 2 * f / halfPowerWidth
            let bell: Double = snr * pow(2, -away * away)
            let extra: Double = i == bins / 2 ? line : 0
            let level: Double = noise * (1 + bell + extra)
            var sum = 0.0
            for _ in 0 ..< averages { sum -= log(Double.random(in: 1e-12 ..< 1, using: &generator)) }
            return level * sum / Double(averages)
        }
        return PowerSpectrum(power: power, noise: [Double](repeating: noise, count: bins), firstFrequency: -5000, binWidth: 10,
                             resolutionBandwidth: 15, averages: averages)
    }

    func testHalfPowerWidthIsNotThatOfOneHighBin() throws {
        var errors: [Double] = []
        for seed in 1 ... 40 as ClosedRange<UInt64> {
            let m = BandwidthEstimator().measure(noisySpectrum(halfPowerWidth: 2500, snr: 5, averages: 60, seed: seed), accuracy: limits)
            let width = try XCTUnwrap(m.minus3dB.value)
            XCTAssertEqual(width.value, 2500, accuracy: 600, "seed \(seed)")
            errors.append((width.value - 2500) / width.standardUncertainty)
        }
        // The stated uncertainty covers the scatter, without being empty.
        let rms = (errors.reduce(0) { $0 + $1 * $1 } / Double(errors.count)).squareRoot()
        XCTAssertLessThan(rms, 1.5)
        XCTAssertGreaterThan(rms, 0.3)
    }

    func testShortCarrierBeforeTheDataIsNotTheWidth() throws {
        // 15 times the noise in its bin, about 1% of the power.
        let m = BandwidthEstimator().measure(noisySpectrum(halfPowerWidth: 2500, snr: 3.3, averages: 75, seed: 5, line: 15), accuracy: limits)
        XCTAssertEqual(try XCTUnwrap(m.minus3dB.value).value, 2500, accuracy: 500)
    }

    func testCarrierInsideAWideSignalKeepsItsOwnWidth() throws {
        let m = BandwidthEstimator().measure(noisySpectrum(halfPowerWidth: 2500, snr: 5, averages: 60, seed: 3, line: 2000), accuracy: limits)
        let width = try XCTUnwrap(m.minus3dB.value)
        XCTAssertEqual(width.bound, .atMost)
        XCTAssertLessThan(width.value, 40)
    }

    func testNarrowSignalIsAnUpperBound() throws {
        let m = BandwidthEstimator().measure(spectrum(width: 0), accuracy: limits)
        let bw3 = try XCTUnwrap(m.minus3dB.value)
        XCTAssertEqual(bw3.bound, .atMost)
    }

    func testWeakSignalGivesReasons() {
        let m = BandwidthEstimator().measure(spectrum(width: 5000, snrDB: 5), accuracy: limits)
        XCTAssertNotNil(m.minus3dB.reason)
        XCTAssertNotNil(m.minus26dB.reason)
    }

    // MARK: Sweeps

    func ridge(start: Double, rate: Double, t0: Double, duration: Double, step: Double) -> [RidgePoint] {
        stride(from: 0.0, to: duration, by: step).map { RidgePoint(time: t0 + $0, frequency: start + rate * $0, weight: 1) }
    }

    func testSawtoothSweeps() throws {
        // 100 kHz/s up-sweeps from -40 kHz to +40 kHz, every 1 s (0.8 s on).
        let ridges = (0 ..< 4).map { ridge(start: -40e3, rate: 100e3, t0: Double($0) + 0.1, duration: 0.8, step: 0.002) }
        let r = SweepAnalyzer().analyze(ridges: ridges, band: -100e3 ... 100e3, observation: 0 ... 4,
                                        frequencyResolution: 500, timeResolution: 0.002, accuracy: limits)
        XCTAssertEqual(r.shape, .sawtooth)
        XCTAssertEqual(r.sweeps, 4)
        XCTAssertTrue(try XCTUnwrap(r.rate.value).agrees(with: 100e3), "\(r.rate)")
        XCTAssertTrue(try XCTUnwrap(r.repetitionInterval.value).agrees(with: 1.0), "\(r.repetitionInterval)")
        XCTAssertEqual(try XCTUnwrap(r.span.value).value, 79.8e3, accuracy: 600)
        XCTAssertEqual(try XCTUnwrap(r.span.value).bound, .estimate)
    }

    func testSweepCutByBandEdgeIsABound() throws {
        let ridges = [ridge(start: -100e3, rate: 100e3, t0: 0, duration: 2, step: 0.002)]
        let r = SweepAnalyzer().analyze(ridges: ridges, band: -100e3 ... 100e3, observation: 0 ... 2,
                                        frequencyResolution: 500, timeResolution: 0.002, accuracy: limits)
        XCTAssertEqual(r.shape, .single)
        XCTAssertEqual(try XCTUnwrap(r.span.value).bound, .atLeast)
        XCTAssertNotNil(r.repetitionInterval.reason)
    }

    func testTriangleSweeps() throws {
        var ridges: [[RidgePoint]] = []
        for k in 0 ..< 4 {
            let up = k % 2 == 0
            ridges.append(ridge(start: up ? -40e3 : 40e3, rate: up ? 80e3 : -80e3, t0: Double(k), duration: 1, step: 0.005))
        }
        let r = SweepAnalyzer().analyze(ridges: ridges, band: -100e3 ... 100e3, observation: 0 ... 4,
                                        frequencyResolution: 500, timeResolution: 0.005, accuracy: limits)
        XCTAssertEqual(r.shape, .triangle)
        XCTAssertTrue(try XCTUnwrap(r.rate.value).agrees(with: 80e3))
        XCTAssertTrue(try XCTUnwrap(r.repetitionInterval.value).agrees(with: 2.0), "\(r.repetitionInterval)")
    }

    // MARK: Classifier and report

    func features(occupancy: Double = 0.01, pulses: Int = 100, width: Double = 10e-6, pattern: PRIPattern? = .constant,
                  span: Double = 0, r2: Double = 0, bandFraction: Double = 0.01) -> ShapeFeatures {
        ShapeFeatures(occupancy: occupancy, pulseCount: pulses, medianPulseWidth: width, priPattern: pattern,
                      sweepSpan: span, sweepFitR2: r2, bandFraction: bandFraction, frequencyResolution: 1000, frameDuration: 1e-3)
    }

    func testClassifierRules() {
        let c = ShapeClassifier()
        XCTAssertEqual(c.classify(features()).family, .pulsed)
        XCTAssertEqual(c.classify(features(occupancy: 0.99, pulses: 1, width: 1)).family, .continuous)
        XCTAssertEqual(c.classify(features(span: 50_000, r2: 0.99)).family, .swept)
        XCTAssertEqual(c.classify(features(pattern: .irregular)).family, .burst)
        XCTAssertEqual(c.classify(features(occupancy: 0.3, pulses: 12, width: 0.02, pattern: .jitter)).family, .pulsed)
        XCTAssertEqual(c.classify(features(pulses: 5, width: 50e-6, pattern: .irregular, bandFraction: 0.8)).family, .impulsive)
        XCTAssertEqual(c.classify(features(pulses: 0, pattern: nil)).family, .unknown)
    }

    func testReportRoundTripsThroughJSON() throws {
        let report = SignalReport(id: 1, family: .continuous, familyReason: "on", firstSeen: 0, lastSeen: 1,
                                  centerFrequency: .measured(MeasuredValue(10e6, uncertainty: 5.8, unit: .hertz)),
                                  power: .measured(MeasuredValue(-20, uncertainty: 0.1, unit: .dBFS)),
                                  snr: .notMeasured(reason: "test"))
        let data = try [report].jsonData()
        let back = try JSONDecoder().decode([SignalReport].self, from: data)
        XCTAssertEqual(back, [report])
    }
}

// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Turns a receiver profile and its settings into the resolution and
/// uncertainty of each external parameter (requirement R-02), following the
/// "Measurement accuracy and what limits it" table of the requirements.
///
/// Every method returns either an `Uncertainty` (a standard uncertainty with
/// its named contributions) or the reason the parameter cannot be measured.
/// SNRs are linear power ratios given in dB; unless a method says otherwise
/// they are the SNR in the bandwidth the measurement uses.
///
/// The formulas are standard results, cited at each method. They are
/// planning figures for a well-behaved receiver; the validation suite (R-06)
/// checks them against known signals.
public struct AccuracyModel: Sendable {
    public let receiver: ReceiverProfile
    public let settings: ReceiverSettings
    public let antenna: AntennaProfile?
    /// What sits between the antenna and the receiver, if described.
    public let chain: SignalChain?
    /// The level calibration that applies to these settings, if any.
    public let levelCalibration: LevelCalibration?

    /// Minimum samples across a pulse for a width measurement; from the
    /// requirements' pulse-level table ("needs at least about 4 samples").
    public static let minimumSamplesPerPulse = 4.0
    /// Minimum samples across a 10-90% edge for a rise-time measurement.
    public static let minimumSamplesPerEdge = 3.0
    /// Minimum scans observed for a scan-period measurement.
    public static let minimumScans = 3

    public init(receiver: ReceiverProfile, settings: ReceiverSettings, antenna: AntennaProfile? = nil,
                chain: SignalChain? = nil, levelCalibration: LevelCalibration? = nil) {
        self.receiver = receiver
        self.settings = settings
        self.antenna = antenna
        self.chain = chain
        self.levelCalibration = levelCalibration
    }

    /// The path from the antenna terminals to the samples.
    public var chainAnalysis: ChainAnalysis { ChainAnalysis(chain: chain, receiver: receiver, settings: settings, antenna: antenna) }

    // MARK: Derived quantities

    public var sampleRate: Double { settings.sampleRate }
    public var samplePeriod: Double { 1 / settings.sampleRate }
    /// FFT bin width, fs / N.
    public var binWidth: Double { settings.sampleRate / Double(settings.fftSize) }
    public var usableBandwidth: Double { receiver.usableBandwidth(sampleRate: settings.sampleRate, modeName: settings.modeName) }

    /// 10-90% rise time of the receiver's own response, about 0.35 / B for
    /// a single-pole (or near-Gaussian) low-pass of bandwidth B (the usual
    /// rise-time/bandwidth rule, e.g. H. Johnson and M. Graham, High-Speed
    /// Digital Design, 1993). B here is the usable bandwidth, half on each
    /// side of the center, so the baseband low-pass has bandwidth B / 2.
    public var receiverRiseTime: Double { 0.35 / (usableBandwidth / 2) }

    public var effectiveBits: Double { receiver.effectiveBits(sampleRate: settings.sampleRate) }
    public var dynamicRangeDB: Double { receiver.dynamicRangeDB(sampleRate: settings.sampleRate) }

    static func linear(_ snrDB: Double) -> Double { Foundation.pow(10, snrDB / 10) }

    // MARK: Frequency

    /// Carrier or center frequency.
    ///
    /// Contributions:
    /// - reference oscillator: the profile's standard uncertainty in ppm
    ///   times the frequency (1 ppm is 10 Hz at 10 MHz);
    /// - estimator: with no SNR, the FFT bin quantization, bin / sqrt(12);
    ///   with an SNR and the number of samples N used, the Cramér-Rao bound
    ///   for a single tone in white noise,
    ///   sigma_f = fs / (2 pi) * sqrt(6 / (SNR N (N^2 - 1))),
    ///   where SNR is per sample (D. Rife and R. Boorstyn, "Single-tone
    ///   parameter estimation from discrete-time observations", IEEE Trans.
    ///   Information Theory 20(5), 1974). Interpolating FFT estimators come
    ///   close to it at moderate SNR; it is never larger than the bin term.
    public func frequency(atHz frequency: Double? = nil, snrDB: Double? = nil, samples: Int? = nil) -> MeasurementAssessment {
        let f = frequency ?? settings.centerFrequencyHz
        guard receiver.covers(f) else { return .notMeasurable(.outsideTuningRange(frequencyHz: f)) }
        let referenceName = receiver.decisiveReference.map { "reference (\($0.label))" } ?? "reference oscillator"
        var contributions = [Uncertainty.Contribution(name: referenceName, standard: receiver.referenceStandardUncertaintyPPM * 1e-6 * abs(f))]
        let quantization = binWidth / 12.0.squareRoot()
        if let snrDB, let samples, samples > 1 {
            let n = Double(samples)
            let crb = sampleRate / (2 * Double.pi) * (6 / (Self.linear(snrDB) * n * (n * n - 1))).squareRoot()
            contributions.append(.init(name: "estimator (Cramér-Rao bound)", standard: min(crb, quantization)))
        } else {
            contributions.append(.init(name: "FFT bin quantization", standard: quantization))
        }
        return .measurable(Uncertainty(unit: .hertz, contributions: contributions, resolution: binWidth))
    }

    // MARK: Time

    /// Combined rise time of the signal as seen through the receiver:
    /// sqrt(signal^2 + receiver^2), the usual cascade rule for rise times.
    public func effectiveRiseTime(signalRiseTime: Double?) -> Double {
        let signal = signalRiseTime ?? 0
        return (signal * signal + receiverRiseTime * receiverRiseTime).squareRoot()
    }

    /// Time of arrival of a pulse edge, relative to the recording (see
    /// `absoluteTime()` for clock time).
    ///
    /// - Without an SNR, or when the edge is shorter than two samples, the
    ///   TOA is quantized to the sample period: sigma = Ts / sqrt(12).
    /// - With an SNR and an edge of at least two samples, the 50% crossing
    ///   can be interpolated and noise sets the limit:
    ///   sigma = t_r / sqrt(2 SNR), with t_r the effective 10-90% rise time
    ///   and SNR the in-pulse SNR in the receiver bandwidth (the standard
    ///   leading-edge result; see R. G. Wiley, ELINT: The Interception and
    ///   Analysis of Radar Signals, Artech House 2006, ch. on TOA, and
    ///   M. Skolnik, Introduction to Radar Systems, 3rd ed., 6.3).
    public func timeOfArrival(snrDB: Double? = nil, riseTime: Double? = nil) -> MeasurementAssessment {
        .measurable(Uncertainty(unit: .seconds, contributions: toaContributions(snrDB: snrDB, riseTime: riseTime), resolution: samplePeriod))
    }

    private func toaContributions(snrDB: Double?, riseTime: Double?) -> [Uncertainty.Contribution] {
        let tr = effectiveRiseTime(signalRiseTime: riseTime)
        let quantization = Uncertainty.Contribution(name: "sample quantization", standard: samplePeriod / 12.0.squareRoot())
        guard let snrDB else { return [quantization] }
        let noise = Uncertainty.Contribution(name: "edge noise", standard: tr / (2 * Self.linear(snrDB)).squareRoot())
        return tr >= 2 * samplePeriod ? [noise] : [quantization, noise]
    }

    private func toaStandard(snrDB: Double?, riseTime: Double?) -> Double {
        Uncertainty(unit: .seconds, contributions: toaContributions(snrDB: snrDB, riseTime: riseTime)).standard
    }

    /// Pulse width between the 50% points: two independent edge times, so
    /// sigma_PW = sqrt(2) sigma_TOA. Needs at least four samples per pulse.
    public func pulseWidth(_ width: Double, snrDB: Double? = nil, riseTime: Double? = nil) -> MeasurementAssessment {
        guard width > 0 else { return .notMeasurable(.invalidInput("pulse width must be positive")) }
        let samples = width * sampleRate
        guard samples >= Self.minimumSamplesPerPulse else {
            return .notMeasurable(.tooFewSamples(parameter: "PW", samples: samples, required: Self.minimumSamplesPerPulse, sampleRate: sampleRate))
        }
        let edge = toaStandard(snrDB: snrDB, riseTime: riseTime)
        return .measurable(Uncertainty(unit: .seconds, contributions: [.init(name: "two edge times", standard: 2.0.squareRoot() * edge)], resolution: samplePeriod))
    }

    /// Pulse repetition interval.
    ///
    /// One interval is the difference of two TOAs: sqrt(2) sigma_TOA. For a
    /// constant PRI measured over M intervals (M + 1 pulses) by a
    /// least-squares line through TOA against pulse number, the slope's
    /// standard deviation is sigma_TOA sqrt(12 / (K (K^2 - 1))) with
    /// K = M + 1 pulses (standard linear-regression result; it equals
    /// sqrt(2) sigma_TOA for M = 1). The reference oscillator adds its ppm.
    public func pri(_ pri: Double, intervalCount: Int = 1, snrDB: Double? = nil, riseTime: Double? = nil) -> MeasurementAssessment {
        guard pri > 0, intervalCount >= 1 else { return .notMeasurable(.invalidInput("PRI and interval count must be positive")) }
        let k = Double(intervalCount + 1)
        let fit = toaStandard(snrDB: snrDB, riseTime: riseTime) * (12 / (k * (k * k - 1))).squareRoot()
        return .measurable(Uncertainty(unit: .seconds, contributions: [
            .init(name: intervalCount == 1 ? "two edge times" : "line fit over \(intervalCount + 1) pulses", standard: fit),
            .init(name: "reference oscillator", standard: receiver.referenceStandardUncertaintyPPM * 1e-6 * pri),
        ], resolution: samplePeriod / Double(intervalCount)))
    }

    /// 10-90% rise time. Measurable only if it is longer than the receiver's
    /// own rise time (about 0.35 / bandwidth) and spans at least three
    /// samples. Two threshold crossings, each quantized: sqrt(2) Ts / sqrt(12).
    public func riseTime(_ riseTime: Double, snrDB: Double? = nil) -> MeasurementAssessment {
        guard riseTime > 0 else { return .notMeasurable(.invalidInput("rise time must be positive")) }
        guard riseTime >= receiverRiseTime else {
            return .notMeasurable(.fasterThanReceiver(parameter: "Rise time", value: riseTime, limit: receiverRiseTime))
        }
        let samples = riseTime * sampleRate
        guard samples >= Self.minimumSamplesPerEdge else {
            return .notMeasurable(.tooFewSamples(parameter: "Rise time", samples: samples, required: Self.minimumSamplesPerEdge, sampleRate: sampleRate))
        }
        var contributions = [Uncertainty.Contribution(name: "two threshold crossings", standard: 2.0.squareRoot() * samplePeriod / 12.0.squareRoot())]
        if let snrDB {
            // Each crossing also moves with noise, by sigma_v / slope, where
            // the slope is 0.8 A / t_r: about t_r / (0.8 sqrt(2 SNR)).
            let noise = riseTime / (0.8 * (2 * Self.linear(snrDB)).squareRoot())
            contributions.append(.init(name: "edge noise", standard: 2.0.squareRoot() * noise))
        }
        return .measurable(Uncertainty(unit: .seconds, contributions: contributions, resolution: samplePeriod))
    }

    // MARK: Bandwidth and sweeps

    /// Signal bandwidth (or chirp span) from the spectrum: two edges, each
    /// quantized to a bin, so sqrt(2) bin / sqrt(12). Must fit inside the
    /// usable instantaneous bandwidth.
    public func bandwidth(_ bandwidth: Double) -> MeasurementAssessment {
        guard bandwidth >= 0 else { return .notMeasurable(.invalidInput("bandwidth must not be negative")) }
        guard bandwidth <= usableBandwidth else {
            return .notMeasurable(.widerThanBandwidth(parameter: "Bandwidth", bandwidthHz: bandwidth, usableHz: usableBandwidth))
        }
        return .measurable(Uncertainty(unit: .hertz, contributions: [
            .init(name: "two band edges, bin quantization", standard: 2.0.squareRoot() * binWidth / 12.0.squareRoot()),
        ], resolution: binWidth))
    }

    /// Sweep rate (slope) of an FMCW or chirp signal, from a frequency track
    /// of one FFT frame per step: M points spaced dt = N / fs apart over the
    /// sweep. A least-squares line through them has slope uncertainty
    /// sigma_f / (dt sqrt(M (M^2 - 1) / 12)), with sigma_f = bin / sqrt(12)
    /// per point. The sweep span must fit in the usable bandwidth; the
    /// reference error scales the rate by 2 ppm (frequency and time both
    /// come from the one clock).
    public func sweepRate(rateHzPerSecond: Double, sweepDuration: Double, sweepBandwidthHz: Double) -> MeasurementAssessment {
        guard sweepDuration > 0 else { return .notMeasurable(.invalidInput("sweep duration must be positive")) }
        guard abs(sweepBandwidthHz) <= usableBandwidth else {
            return .notMeasurable(.widerThanBandwidth(parameter: "Sweep", bandwidthHz: abs(sweepBandwidthHz), usableHz: usableBandwidth))
        }
        let dt = Double(settings.fftSize) / sampleRate
        let points = (sweepDuration / dt).rounded(.down)
        guard points >= 3 else {
            return .notMeasurable(.tooFewSamples(parameter: "Sweep track", samples: points, required: 3, sampleRate: sampleRate))
        }
        let sigmaF = binWidth / 12.0.squareRoot()
        let slope = sigmaF / (dt * (points * (points * points - 1) / 12).squareRoot())
        return .measurable(Uncertainty(unit: .hertzPerSecond, contributions: [
            .init(name: "line fit over \(Int(points)) FFT frames", standard: slope),
            .init(name: "reference oscillator", standard: 2 * receiver.referenceStandardUncertaintyPPM * 1e-6 * abs(rateHzPerSecond)),
        ], resolution: binWidth / dt))
    }

    // MARK: Amplitude

    /// Relative amplitude (dBFS) of a signal averaged over K samples.
    ///
    /// Power is estimated as mean |x|^2 minus the noise power. For a signal
    /// of power S in complex white noise of power N, var(|x|^2) per sample is
    /// N^2 + 2 S N, so the relative standard deviation over K samples is
    /// sqrt((1 + 2 SNR) / K) / SNR, or 10 / ln(10) times that in dB. AGC must
    /// be off (A-05).
    public func amplitude(snrDB: Double, samples: Int) -> MeasurementAssessment {
        guard settings.gain.isFixed else { return .notMeasurable(.gainNotFixed(parameter: "Amplitude")) }
        guard samples >= 1 else { return .notMeasurable(.invalidInput("need at least one sample")) }
        let snr = Self.linear(snrDB)
        let relative = ((1 + 2 * snr) / Double(samples)).squareRoot() / snr
        return .measurable(Uncertainty(unit: .decibels, contributions: [
            .init(name: "noise over \(samples) samples", standard: 10 / Foundation.log(10) * relative),
        ]))
    }

    /// Absolute amplitude (dBm, or field strength with an antenna factor):
    /// needs a receiver amplitude calibration and a calibrated antenna
    /// (AN-04). Adds the calibration's uncertainty to the relative one.
    /// A `levelCalibration` counts as the receiver calibration.
    public func absoluteAmplitude(snrDB: Double, samples: Int) -> MeasurementAssessment {
        let legacy = receiver.calibration.flatMap { $0.fullScaleDBm.isEmpty ? nil : ($0.amplitudeUncertaintyDB ?? 1) }
        guard let calibrationU = levelCalibration?.uncertaintyDB ?? legacy, antenna?.isCalibrated == true else {
            return .notMeasurable(.notCalibrated(parameter: "Absolute amplitude"))
        }
        guard case .measurable(var relative) = amplitude(snrDB: snrDB, samples: samples) else {
            return amplitude(snrDB: snrDB, samples: samples)
        }
        relative = Uncertainty(unit: .decibels, contributions: relative.contributions + [
            .init(name: "amplitude calibration", standard: calibrationU),
        ])
        return .measurable(relative)
    }

    /// Power at the antenna terminals (dBm), from a level calibration and,
    /// when the calibration is at the receiver input, the signal chain.
    ///
    /// Contributions, independent and added in quadrature: the reading
    /// noise (as `amplitude`), the calibration (its tier's uncertainty) and
    /// the chain correction (each stage's data tier; a frequency in a
    /// stopband is very uncertain because datasheets give a minimum
    /// rejection there).
    public func antennaLevel(snrDB: Double, samples: Int, atHz frequency: Double? = nil) -> MeasurementAssessment {
        let f = frequency ?? settings.centerFrequencyHz
        guard let levelCalibration else { return .notMeasurable(.notCalibrated(parameter: "Level at the antenna")) }
        let relative = amplitude(snrDB: snrDB, samples: samples)
        guard case .measurable(let reading) = relative else { return relative }
        var contributions = reading.contributions
        contributions.append(.init(name: "level calibration (\(levelCalibration.tier.label.lowercased()))",
                                   standard: levelCalibration.uncertaintyDB))
        let path = chainAnalysis
        if levelCalibration.referencePlane == .receiverInput {
            if !path.components.isEmpty {
                let tier = chain?.tier(atHz: f)?.label.lowercased() ?? "receiver filters"
                contributions.append(.init(name: "chain correction (\(tier))", standard: path.levelUncertaintyDB(atHz: f)))
            }
        }
        if path.mismatchLossDB(atHz: f) != nil {
            contributions.append(.init(name: "antenna mismatch loss (.s1p)",
                                       standard: AntennaMismatch.uncertaintyDB(antenna: antenna?.match, chainInput: chain?.inputMatch)))
        }
        return .measurable(Uncertainty(unit: .decibels, contributions: contributions))
    }

    /// dBm at the antenna terminals for a reading in dBFS, nil without a
    /// level calibration that covers the frequency.
    public func antennaDBm(fromDBFS reading: Double, atHz frequency: Double) -> Double? {
        dBm(fromDBFS: reading, atHz: frequency, at: .antennaTerminals)
    }

    /// dBm at either plane for a reading in dBFS: the calibration's own
    /// plane as it is, the other one through the signal chain's gain at
    /// that frequency. nil without a level calibration that covers it.
    ///
    /// At the antenna this is the power the antenna had available: when the
    /// antenna has `.s1p` match data the mismatch loss is added too, since
    /// neither kind of calibration includes it (a generator is a 50-ohm
    /// source, the antenna rarely is).
    public func dBm(fromDBFS reading: Double, atHz frequency: Double, at plane: ReferencePlane) -> Double? {
        guard let levelCalibration, let atPlane = levelCalibration.dBm(fromDBFS: reading, atHz: frequency) else { return nil }
        let path = chainAnalysis
        let mismatch = path.mismatchLossDB(atHz: frequency) ?? 0
        switch (levelCalibration.referencePlane, plane) {
        case (.receiverInput, .receiverInput): return atPlane
        case (.receiverInput, .antennaTerminals): return atPlane + path.levelCorrectionDB(atHz: frequency) + mismatch
        case (.antennaTerminals, .antennaTerminals): return atPlane + mismatch
        case (.antennaTerminals, .receiverInput): return atPlane - path.levelCorrectionDB(atHz: frequency)
        }
    }

    // MARK: Frequency separation

    /// The smallest difference in carrier frequency that can be called real
    /// when comparing carriers measured at different times or on different
    /// receivers (k = 2), from the frequency reference alone. It bounds how
    /// finely transmitters can be told apart by frequency offset.
    public func minimumFrequencySeparationHz(atHz frequency: Double? = nil) -> Double {
        let f = frequency ?? settings.centerFrequencyHz
        return 2 * 2.0.squareRoot() * receiver.referenceStandardUncertaintyPPM * 1e-6 * abs(f)
    }

    // MARK: Scan

    /// Scan period from the times of successive main-beam peaks.
    ///
    /// Needs at least three scans observed at fixed gain. Each peak time is
    /// quantized to the pulse times, sigma = PRI / sqrt(12); a line through
    /// n peak times gives the period with sigma_peak sqrt(12 / (n (n^2 - 1))).
    public func scanPeriod(_ period: Double, observationTime: Double, pri: Double) -> MeasurementAssessment {
        guard period > 0, pri > 0 else { return .notMeasurable(.invalidInput("scan period and PRI must be positive")) }
        guard settings.gain.isFixed else { return .notMeasurable(.gainNotFixed(parameter: "Scan period")) }
        let scans = Int((observationTime / period).rounded(.down))
        guard scans >= Self.minimumScans else {
            return .notMeasurable(.tooFewRepetitions(parameter: "Scan period", observed: scans, required: Self.minimumScans))
        }
        let n = Double(scans)
        let peak = pri / 12.0.squareRoot()
        return .measurable(Uncertainty(unit: .seconds, contributions: [
            .init(name: "beam peak quantized to pulses, \(scans) scans", standard: peak * (12 / (n * (n * n - 1))).squareRoot()),
        ], resolution: pri))
    }

    // MARK: Time and spurs

    /// Absolute (clock) time of an event: the timestamp source plus host
    /// buffering jitter.
    public func absoluteTime() -> MeasurementAssessment {
        .measurable(Uncertainty(unit: .seconds, contributions: [
            .init(name: "timestamp source (\(receiver.timestampSource.rawValue))", standard: receiver.timestampSource.typicalUncertaintySeconds),
            .init(name: "host buffering", standard: receiver.timestampJitterSeconds),
        ], resolution: samplePeriod))
    }

    /// A known receiver spur within a tolerance (default one FFT bin) of a
    /// frequency, so a detection there can be flagged as possibly false.
    public func possibleSpur(atHz frequency: Double, toleranceHz: Double? = nil) -> Spur? {
        let tolerance = toleranceHz ?? binWidth
        return receiver.spurs
            .filter { abs($0.frequencyHz - frequency) <= tolerance }
            .min { abs($0.frequencyHz - frequency) < abs($1.frequencyHz - frequency) }
    }

    /// Antenna warning for an analysis band (AN-06), if an antenna is set.
    public func antennaWarning(for band: FrequencyRange) -> AntennaWarning? {
        antenna?.warning(for: band)
    }

    /// Settings problems against the profile.
    public var settingsIssues: [SettingsIssue] { receiver.issues(with: settings) }
}

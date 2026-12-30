// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

// A guided signal-generator calibration: a CW source of known level (such
// as a tinySA Ultra+ in signal generator mode) goes straight into the
// receiver's input, and the app steps through the frequencies and gain
// settings, reading the tone's power each time. The result is one level
// calibration per gain setting (for the RSPduo, per LNA state at the chosen
// IF gain reduction), each a table of dBm-for-0-dBFS against frequency.
//
// A second guided run measures the passband shape: the tone stays put and
// the app retunes so it falls at different offsets across the sampled band,
// which shows the roll-off of the receiver's IF and decimation filters near
// the band edges.
//
// Units are named by the user ("Shack RSPduo"), never by serial number.

/// A CW source used for calibration, with its level accuracy.
public struct CalibrationSource: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String
    /// Rated level accuracy as a +/- bound in dB, and the frequency up to
    /// which it holds; above it `upperAccuracyDB` applies.
    public var accuracyDB: Double
    public var accuracyUpToHz: Double?
    public var upperAccuracyDB: Double?
    public var range: FrequencyRange
    public var note: String?

    public init(id: String, name: String, accuracyDB: Double, accuracyUpToHz: Double? = nil, upperAccuracyDB: Double? = nil,
                range: FrequencyRange, note: String? = nil) {
        self.id = id
        self.name = name
        self.accuracyDB = accuracyDB
        self.accuracyUpToHz = accuracyUpToHz
        self.upperAccuracyDB = upperAccuracyDB
        self.range = range
        self.note = note
    }

    /// The rated bound at a frequency, in dB.
    public func boundDB(atHz frequency: Double) -> Double {
        if let limit = accuracyUpToHz, frequency > limit { return upperAccuracyDB ?? accuracyDB * 1.5 }
        return accuracyDB
    }

    /// Standard uncertainty at a frequency: a +/- bound read as a uniform
    /// distribution, bound / sqrt(3) (GUM, JCGM 100:2008, 4.3.7).
    public func standardUncertaintyDB(atHz frequency: Double) -> Double {
        boundDB(atHz: frequency) / 3.0.squareRoot()
    }

    /// tinySA Ultra+ (ZS407) in signal generator mode: level +/-2 dB below
    /// 5.3 GHz (tinysa.org specification). Above that no figure is published,
    /// so +/-3 dB is assumed (Check).
    public static let tinySAUltraPlus = CalibrationSource(
        id: "tinysa-ultra-plus", name: "tinySA Ultra+ (signal generator)", accuracyDB: 2, accuracyUpToHz: 5.3e9,
        upperAccuracyDB: 3, range: FrequencyRange(lowerHz: 100e3, upperHz: 7.3e9),
        note: "Level ±2 dB below 5.3 GHz per the tinySA specification; ±3 dB above is assumed. Use the low output (below -40 dBm) straight into the receiver; never feed more than -10 dBm into an SDR.")

    /// A bench RF signal generator rated +/-1 dB.
    public static let benchGenerator = CalibrationSource(
        id: "bench-generator", name: "Bench signal generator (±1 dB)", accuracyDB: 1,
        range: FrequencyRange(lowerHz: 9e3, upperHz: 6e9))

    public static let builtIn: [CalibrationSource] = [.tinySAUltraPlus, .benchGenerator]
}

/// Nominal RSPduo LNA gain reduction per LNA state, by band and port
/// (SDRplay API Specification v3.15, gain reduction tables; some top
/// states include mixer gain reduction). The real steps differ by a dB or
/// two, which is why the guided calibration measures every state.
public enum RSPduoGainSteps {
    /// Gain reduction in dB for each LNA state (index = state).
    public static func gainReductionDB(atHz frequency: Double, hiZ: Bool) -> [Double] {
        if hiZ, frequency < 60e6 { return [0, 6, 12, 18, 37] }
        switch frequency {
        case ..<60e6: return [0, 6, 12, 18, 37, 42, 61]
        case ..<420e6: return [0, 6, 12, 18, 20, 26, 32, 38, 57, 62]
        case ..<1000e6: return [0, 7, 13, 19, 20, 27, 33, 39, 45, 64]
        default: return [0, 6, 12, 20, 26, 32, 38, 43, 62]
        }
    }

    /// Valid LNA states at a frequency, 0 up.
    public static func states(atHz frequency: Double, hiZ: Bool) -> [Int] {
        Array(gainReductionDB(atHz: frequency, hiZ: hiZ).indices)
    }
}

/// Measures a CW tone's total power from a power spectrum.
public enum ToneMeasurement {
    public struct Result: Sendable, Equatable {
        /// Tone power in dBFS (noise in the window taken out).
        public var powerDBFS: Double
        /// Median bin level outside the tone, in dBFS per bin.
        public var noiseDBFSPerBin: Double
        /// Tone power over the noise in the same bins, in dB.
        public var snrDB: Double
        /// Frequency of the strongest bin, in Hz.
        public var peakHz: Double
    }

    /// Finds the tone near `toneHz` in a spectrum (dBFS per bin, lowest
    /// frequency first, coherent-gain scaling so a full-scale tone on a bin
    /// centre reads 0 dBFS) and returns its power.
    ///
    /// With that scaling a tone's energy spreads over the window's main lobe
    /// and the bins add up to the tone power times the window's equivalent
    /// noise bandwidth in bins, so power = sum of bins / ENBW. Summing over
    /// +/- `halfWidthBins` makes the answer independent of where the tone
    /// falls between bins (no scalloping loss). The noise in those bins,
    /// from the median of the rest of the search window, is subtracted.
    public static func measure(powerDB: [Float], centerHz: Double, sampleRate: Double, toneHz: Double,
                               enbwBins: Double, searchHz: Double = 20e3, halfWidthBins: Int = 6) -> Result? {
        let n = powerDB.count
        guard n > 16, sampleRate > 0, enbwBins > 0 else { return nil }
        let binHz = sampleRate / Double(n)
        func bin(_ f: Double) -> Int { Int(((f - centerHz) / binHz + Double(n / 2)).rounded()) }
        let searchBins = max(Int(searchHz / binHz), halfWidthBins * 3)
        let lo = max(0, bin(toneHz) - searchBins), hi = min(n - 1, bin(toneHz) + searchBins)
        guard hi - lo > 2 * halfWidthBins else { return nil }
        var peak = lo
        for i in lo...hi where powerDB[i] > powerDB[peak] { peak = i }
        let a = max(0, peak - halfWidthBins), b = min(n - 1, peak + halfWidthBins)
        var sum = 0.0
        for i in a...b { sum += Foundation.pow(10, Double(powerDB[i]) / 10) }
        var outside: [Double] = []
        for i in lo...hi where i < a || i > b { outside.append(Double(powerDB[i])) }
        guard !outside.isEmpty else { return nil }
        outside.sort()
        let noiseDB = outside[outside.count / 2]
        let noiseInWindow = Foundation.pow(10, noiseDB / 10) * Double(b - a + 1)
        let tone = max(sum - noiseInWindow, 1e-30) / enbwBins
        let toneDB = 10 * Foundation.log10(tone)
        let snr = 10 * Foundation.log10(max(sum - noiseInWindow, 1e-30) / max(noiseInWindow, 1e-30))
        return Result(powerDBFS: toneDB, noiseDBFSPerBin: noiseDB, snrDB: snr,
                      peakHz: centerHz + (Double(peak) - Double(n / 2)) * binHz)
    }
}

/// A guided level calibration's plan.
public struct GuidedLevelPlan: Codable, Sendable, Equatable {
    /// The name the user gives this receiver ("Shack RSPduo").
    public var unitName: String
    public var source: CalibrationSource
    /// Source output level, in dBm.
    public var sourceDBm: Double
    /// Loss of the jumper between source and receiver at each frequency,
    /// in dB (positive); from a NanoVNA sweep of that cable when there is one.
    public var cableLossDB: [FrequencyPoint]
    public var cableLossUncertaintyDB: Double
    public var frequenciesHz: [Double]
    /// LNA states to step through at each frequency (RSPduo); empty means
    /// the current gain only.
    public var lnaStates: [Int]
    /// Where the tone sits from the tuned centre, as a fraction of the
    /// sample rate: off the centre so the DC spike and LO leakage stay clear.
    public var toneOffsetFraction: Double

    public init(unitName: String, source: CalibrationSource = .tinySAUltraPlus, sourceDBm: Double = -60,
                cableLossDB: [FrequencyPoint] = [], cableLossUncertaintyDB: Double = 0.2,
                frequenciesHz: [Double] = GuidedLevelPlan.defaultFrequenciesHz, lnaStates: [Int] = [],
                toneOffsetFraction: Double = 0.05) {
        self.unitName = unitName
        self.source = source
        self.sourceDBm = sourceDBm
        self.cableLossDB = cableLossDB
        self.cableLossUncertaintyDB = cableLossUncertaintyDB
        self.frequenciesHz = frequenciesHz
        self.lnaStates = lnaStates
        self.toneOffsetFraction = toneOffsetFraction
    }

    /// A spread over the RSPduo's range: HF, VHF, UHF and L band, so every
    /// LNA band of the receiver gets at least two points.
    public static let defaultFrequenciesHz: [Double] = [1e6, 7e6, 14e6, 28e6, 50e6, 100e6, 145e6, 300e6, 435e6,
                                                        900e6, 1090e6, 1500e6, 1900e6]

    public func cableLossDB(atHz frequency: Double) -> Double { cableLossDB.interpolated(atHz: frequency) ?? 0 }

    /// Total number of readings.
    public var stepCount: Int { frequenciesHz.count * max(lnaStates.count, 1) }
}

/// One reading of a guided calibration.
public struct GuidedReading: Codable, Sendable, Equatable {
    public var frequencyHz: Double
    public var lnaState: Int?
    public var readingDBFS: Double
    public var snrDB: Double
    /// Set when the reading cannot be used, with why.
    public var problem: String?

    public init(frequencyHz: Double, lnaState: Int?, readingDBFS: Double, snrDB: Double, problem: String? = nil) {
        self.frequencyHz = frequencyHz
        self.lnaState = lnaState
        self.readingDBFS = readingDBFS
        self.snrDB = snrDB
        self.problem = problem
    }

    /// Minimum tone-over-noise for a reading to count, in dB: below it the
    /// noise adds more than about 0.04 dB to the tone.
    public static let minimumSNRDB = 20.0
    /// A reading above this is near full scale and may be compressed.
    public static let maximumDBFS = -6.0

    /// The reason a reading is unusable, or nil.
    public static func problem(readingDBFS: Double, snrDB: Double) -> String? {
        if readingDBFS > maximumDBFS { return String(format: "Too strong (%.1f dBFS): lower the source level or use a higher LNA state", readingDBFS) }
        if snrDB < minimumSNRDB { return String(format: "Too weak (%.0f dB over noise): raise the source level", snrDB) }
        return nil
    }
}

extension GuidedLevelPlan {
    /// Turns readings into level calibrations, one per LNA state (or one
    /// for the current gain). `base` is the receiver's conditions at the
    /// time; each calibration gets the LNA state written into its driver
    /// options under `lnaOption`. Made at the receiver input, so the chain
    /// ID is left out and they hold whatever chain is in front.
    public func calibrations(from readings: [GuidedReading], base: CalibrationConditions, lnaOption: String,
                             date: Date = Date()) -> [LevelCalibration] {
        let usable = readings.filter { $0.problem == nil }
        let groups = Dictionary(grouping: usable) { $0.lnaState ?? -1 }
        var result: [LevelCalibration] = []
        for state in groups.keys.sorted() {
            guard let group = groups[state] else { continue }
            var conditions = base
            conditions.chainID = nil
            if state >= 0 {
                var options = conditions.driverOptions ?? [:]
                options[lnaOption] = Double(state)
                conditions.driverOptions = options
            }
            let points = group.map { reading in
                SignalGeneratorPoint(frequencyHz: reading.frequencyHz, generatorDBm: sourceDBm,
                                     cableLossDB: cableLossDB(atHz: reading.frequencyHz), readingDBFS: reading.readingDBFS,
                                     generatorAccuracyDB: source.standardUncertaintyDB(atHz: reading.frequencyHz),
                                     cableLossUncertaintyDB: cableLossUncertaintyDB, readingUncertaintyDB: 0.1)
            }
            guard var calibration = LevelCalibration.fromSignalGenerator(conditions: conditions, points: points,
                                                                         referencePlane: .receiverInput, date: date) else { continue }
            calibration.unitName = unitName
            let lna = state >= 0 ? ", LNA state \(state)" : ""
            calibration.notes = "Guided calibration with \(source.name) at \(String(format: "%.0f", sourceDBm)) dBm\(lna)."
            result.append(calibration)
        }
        return result
    }
}

/// The receiver's response across its sampled band, relative to near the
/// centre: the IF and decimation filters roll off towards the edges, so a
/// signal near the edge reads low. Holds for one receiver, input, sample
/// rate and IF bandwidth.
public struct PassbandResponse: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var receiverID: String
    public var inputName: String?
    public var sampleRate: Double
    /// The IF filter width in kHz, if the receiver has a choice.
    public var bandwidthKHz: Double?
    public var unitName: String?
    /// Relative level in dB (0 near the centre, negative towards the edges)
    /// against offset from the tuned centre as a fraction of the sample rate
    /// (-0.5 to +0.5), in `FrequencyPoint`s whose frequency is that fraction.
    public var relativeDB: [FrequencyPoint]
    /// Frequency the tone was measured at.
    public var measuredAtHz: Double?
    public var date: Date?

    public init(id: UUID = UUID(), receiverID: String, inputName: String?, sampleRate: Double, bandwidthKHz: Double?,
                unitName: String? = nil, relativeDB: [FrequencyPoint], measuredAtHz: Double? = nil, date: Date? = nil) {
        self.id = id
        self.receiverID = receiverID
        self.inputName = inputName
        self.sampleRate = sampleRate
        self.bandwidthKHz = bandwidthKHz
        self.unitName = unitName
        self.relativeDB = relativeDB.sorted { $0.frequencyHz < $1.frequencyHz }
        self.measuredAtHz = measuredAtHz
        self.date = date
    }

    /// Corrections are capped here: further down the filter skirt a reading
    /// is mostly noise and aliases, and boosting it would mislead.
    public static let maximumCorrectionDB = 10.0

    /// Offsets (fractions of the sample rate) a guided run puts the tone at:
    /// dense near the edges where the roll-off is, clear of DC.
    public static let defaultOffsets: [Double] = [-0.49, -0.48, -0.47, -0.46, -0.45, -0.43, -0.4, -0.35, -0.3, -0.2, -0.1, -0.05,
                                                  0.05, 0.1, 0.2, 0.3, 0.35, 0.4, 0.43, 0.45, 0.46, 0.47, 0.48, 0.49]

    /// Builds the response from tone readings in dBFS at offsets (fractions
    /// of the sample rate), normalised to the mean of the readings within
    /// +/-10 % of the centre.
    public static func from(readings: [(offsetFraction: Double, dBFS: Double)], receiverID: String, inputName: String?,
                            sampleRate: Double, bandwidthKHz: Double?, unitName: String?, measuredAtHz: Double?,
                            date: Date = Date()) -> PassbandResponse? {
        let near = readings.filter { abs($0.offsetFraction) <= 0.1 }
        guard !near.isEmpty, readings.count >= 3 else { return nil }
        // Average in power, not in dB.
        let mean = 10 * Foundation.log10(near.map { Foundation.pow(10, $0.dBFS / 10) }.reduce(0, +) / Double(near.count))
        let points = readings.map { FrequencyPoint(frequencyHz: $0.offsetFraction, value: $0.dBFS - mean) }
        return PassbandResponse(receiverID: receiverID, inputName: inputName, sampleRate: sampleRate, bandwidthKHz: bandwidthKHz,
                                unitName: unitName, relativeDB: points, measuredAtHz: measuredAtHz, date: date)
    }

    /// dB to add to a reading `offsetHz` from the tuned centre to undo the
    /// roll-off: minus the relative level, capped at `maximumCorrectionDB`.
    /// 0 inside the measured span's flat part; nil outside the measured span.
    public func correctionDB(offsetHz: Double) -> Double? {
        guard sampleRate > 0, let first = relativeDB.first, let last = relativeDB.last else { return nil }
        let fraction = offsetHz / sampleRate
        guard fraction >= first.frequencyHz - 1e-9, fraction <= last.frequencyHz + 1e-9 else { return nil }
        // Between the innermost points either side of the centre the
        // response is flat by construction: no correction near DC.
        let inner = relativeDB.filter { abs($0.frequencyHz) <= 0.1 }
        if let lo = inner.map(\.frequencyHz).min(), let hi = inner.map(\.frequencyHz).max(), fraction >= lo, fraction <= hi { return 0 }
        guard let level = relativeDB.interpolated(atHz: fraction) else { return nil }
        return min(max(-level, -Self.maximumCorrectionDB), Self.maximumCorrectionDB)
    }

    /// The usable width: the span of offsets where the roll-off is under
    /// `withinDB`, as a fraction of the sample rate.
    public func usableFraction(withinDB: Double = 1) -> Double? {
        let good = relativeDB.filter { $0.value >= -withinDB }.map(\.frequencyHz)
        guard let lo = good.min(), let hi = good.max() else { return nil }
        return hi - lo
    }

    /// True if this response is for these settings.
    public func matches(receiverID: String, inputName: String?, sampleRate: Double, bandwidthKHz: Double?) -> Bool {
        self.receiverID == receiverID && self.inputName == inputName && abs(self.sampleRate - sampleRate) < 1
            && self.bandwidthKHz == bandwidthKHz
    }
}

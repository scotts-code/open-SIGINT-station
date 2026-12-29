// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// How a level calibration was made, from roughest to best. Each tier
/// replaces the one before it for the same conditions; the ITU-R P.372
/// check is a sanity test on top, not a calibration.
public enum LevelCalibrationTier: String, Codable, Sendable, CaseIterable, Comparable {
    /// From the receiver's datasheet noise figure and a noise floor read
    /// with the input terminated in 50 ohms.
    case datasheet
    /// A table of offsets measured with a signal generator of known level.
    case signalGenerator
    /// A calibrated noise source (ENR table) and the Y-factor method.
    case noiseSource

    public var label: String {
        switch self {
        case .datasheet: return "Datasheet noise figure"
        case .signalGenerator: return "Signal generator"
        case .noiseSource: return "Noise source (Y-factor)"
        }
    }

    public static func < (a: Self, b: Self) -> Bool {
        allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)!
    }
}

/// The conditions a level calibration holds for: the receiver, the chain
/// in front of it, and the settings that change the gain. Change any of
/// them and the calibration no longer applies.
public struct CalibrationConditions: Codable, Sendable, Hashable {
    public var receiverID: String
    public var chainID: String?
    public var inputName: String?
    public var modeName: String?
    /// Fixed gain setting in dB; calibrations need fixed gain (A-05).
    public var gainDB: Double?
    /// Driver options that change the gain or filtering (LNA state,
    /// notches, bias-T), by name.
    public var driverOptions: [String: Double]?

    public init(receiverID: String, chainID: String? = nil, inputName: String? = nil, modeName: String? = nil,
                gainDB: Double? = nil, driverOptions: [String: Double]? = nil) {
        self.receiverID = receiverID
        self.chainID = chainID
        self.inputName = inputName
        self.modeName = modeName
        self.gainDB = gainDB
        self.driverOptions = driverOptions
    }

    /// The conditions of a capture. Returns nil when the gain is not fixed.
    public init?(receiverID: String, chainID: String?, settings: ReceiverSettings) {
        guard case .fixed(let gain) = settings.gain else { return nil }
        self.init(receiverID: receiverID, chainID: chainID, inputName: settings.inputName, modeName: settings.modeName,
                  gainDB: gain, driverOptions: settings.driverOptions)
    }

    /// True if a calibration made under `self` applies to `other`: same
    /// receiver, chain, input and mode, the gain within 0.05 dB, and the
    /// same driver options.
    public func matches(_ other: CalibrationConditions) -> Bool {
        guard receiverID == other.receiverID, chainID == other.chainID, inputName == other.inputName,
              modeName == other.modeName, (driverOptions ?? [:]) == (other.driverOptions ?? [:]) else { return false }
        switch (gainDB, other.gainDB) {
        case (nil, nil): return true
        case (let a?, let b?): return abs(a - b) <= 0.05
        default: return false
        }
    }
}

/// Where a calibrated level is referred to.
public enum ReferencePlane: String, Codable, Sendable {
    /// The receiver's input connector: chain corrections still apply.
    case receiverInput
    /// The antenna terminals: the calibration was made through the chain.
    case antennaTerminals
}

/// A level calibration: the power at the reference plane that reads
/// 0 dBFS, against frequency, with its uncertainty and how it was made.
public struct LevelCalibration: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var conditions: CalibrationConditions
    public var tier: LevelCalibrationTier
    public var referencePlane: ReferencePlane
    /// dBm at the reference plane for 0 dBFS, against frequency.
    public var fullScaleDBm: [FrequencyPoint]
    /// Standard uncertainty, in dB.
    public var uncertaintyDB: Double
    /// Noise figure of the receiver (or chain plus receiver, at the antenna
    /// plane) found along the way, in dB, against frequency.
    public var noiseFigureDB: [FrequencyPoint]?
    public var date: Date?
    /// The generator points behind a signal-generator calibration.
    public var generatorPoints: [SignalGeneratorPoint]?
    /// The noise-source readings behind a Y-factor calibration.
    public var noisePoints: [NoiseSourcePoint]?
    /// The name the user gave this receiver unit ("Shack RSPduo"); never
    /// a serial number.
    public var unitName: String?
    public var notes: String?

    public init(id: UUID = UUID(), conditions: CalibrationConditions, tier: LevelCalibrationTier,
                referencePlane: ReferencePlane = .receiverInput, fullScaleDBm: [FrequencyPoint], uncertaintyDB: Double,
                noiseFigureDB: [FrequencyPoint]? = nil, date: Date? = nil, generatorPoints: [SignalGeneratorPoint]? = nil,
                noisePoints: [NoiseSourcePoint]? = nil, notes: String? = nil) {
        self.id = id
        self.conditions = conditions
        self.tier = tier
        self.referencePlane = referencePlane
        self.fullScaleDBm = fullScaleDBm.sorted { $0.frequencyHz < $1.frequencyHz }
        self.uncertaintyDB = uncertaintyDB
        self.noiseFigureDB = noiseFigureDB
        self.date = date
        self.generatorPoints = generatorPoints
        self.noisePoints = noisePoints
        self.notes = notes
    }

    /// True if this calibration holds for a capture's conditions: they
    /// match, or it was made at the receiver input with no chain recorded,
    /// in which case the chain in front does not matter.
    public func applies(to other: CalibrationConditions) -> Bool {
        if conditions.matches(other) { return true }
        guard referencePlane == .receiverInput, conditions.chainID == nil else { return false }
        var chainless = other
        chainless.chainID = nil
        return conditions.matches(chainless)
    }

    /// dBm at the reference plane for 0 dBFS at a frequency (interpolated).
    public func fullScaleDBm(atHz frequency: Double) -> Double? {
        fullScaleDBm.interpolated(atHz: frequency)
    }

    /// Converts a reading in dBFS to dBm at the reference plane.
    public func dBm(fromDBFS reading: Double, atHz frequency: Double) -> Double? {
        fullScaleDBm(atHz: frequency).map { $0 + reading }
    }

    // MARK: Tier 1: datasheet noise figure

    /// Thermal noise density at the standard temperature T0 = 290 K,
    /// 10 log10(k T0 / 1 mW) = -173.98 dBm/Hz (ITU-R P.372, k = 1.380649e-23 J/K).
    public static let thermalNoiseDBmPerHz = 10 * Foundation.log10(1.380649e-23 * 290 / 1e-3)

    /// Datasheet tier: with the input terminated in a matched load, the
    /// noise floor is k T0 F, so a floor read at `floorDBFSPerHz` (dBFS in
    /// 1 Hz) gives full scale = -174 + NF - floor. The datasheet noise
    /// figure is typical, not tested, so the uncertainty is a cautious 3 dB.
    public static func fromDatasheet(conditions: CalibrationConditions, receiver: ReceiverProfile,
                                     floors: [FrequencyPoint], date: Date? = Date()) -> LevelCalibration? {
        var table: [FrequencyPoint] = []
        var figures: [FrequencyPoint] = []
        for floor in floors {
            guard let nf = receiver.noiseFigureDB(atHz: floor.frequencyHz) else { continue }
            table.append(FrequencyPoint(frequencyHz: floor.frequencyHz, value: thermalNoiseDBmPerHz + nf - floor.value))
            figures.append(FrequencyPoint(frequencyHz: floor.frequencyHz, value: nf))
        }
        guard !table.isEmpty else { return nil }
        return LevelCalibration(conditions: conditions, tier: .datasheet, fullScaleDBm: table, uncertaintyDB: 3,
                                noiseFigureDB: figures, date: date,
                                notes: "Estimated from the datasheet noise figure and a terminated noise floor.")
    }

    // MARK: Tier 2: signal generator

    /// Signal-generator tier: each point gives full scale = generator level
    /// minus cable loss minus the reading. The uncertainty combines the
    /// generator's level accuracy, the cable-loss uncertainty, the reading
    /// noise, and the scatter of the points about the table, in quadrature.
    public static func fromSignalGenerator(conditions: CalibrationConditions, points: [SignalGeneratorPoint],
                                           referencePlane: ReferencePlane = .receiverInput,
                                           date: Date? = Date()) -> LevelCalibration? {
        guard !points.isEmpty else { return nil }
        var worst = 0.0
        for point in points {
            let u = point.generatorAccuracyDB * point.generatorAccuracyDB
                + point.cableLossUncertaintyDB * point.cableLossUncertaintyDB
                + point.readingUncertaintyDB * point.readingUncertaintyDB
            worst = max(worst, u.squareRoot())
        }
        // Repeated points at one frequency show the repeatability.
        let byFrequency = Dictionary(grouping: points) { $0.frequencyHz }
        var scatter = 0.0
        for group in byFrequency.values where group.count > 1 {
            let values = group.map(\.fullScaleDBm)
            let mean = values.reduce(0, +) / Double(values.count)
            let variance = values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(values.count - 1)
            scatter = max(scatter, variance.squareRoot())
        }
        var merged: [FrequencyPoint] = []
        for (frequency, group) in byFrequency {
            merged.append(FrequencyPoint(frequencyHz: frequency, value: group.map(\.fullScaleDBm).reduce(0, +) / Double(group.count)))
        }
        return LevelCalibration(conditions: conditions, tier: .signalGenerator, referencePlane: referencePlane,
                                fullScaleDBm: merged, uncertaintyDB: (worst * worst + scatter * scatter).squareRoot(),
                                date: date, generatorPoints: points)
    }

    // MARK: Tier 3: noise source

    /// Noise-source tier, by the Y-factor method (Keysight application note
    /// 57-1, "Fundamentals of RF and Microwave Noise Figure Measurements"):
    ///
    ///     Y  = N_on / N_off               (linear, from the two readings)
    ///     F  = ENR / (Y - 1)              (linear), so NF = ENR_dB - 10 log10(Y - 1)
    ///
    /// With the source off the input sees T0, so the off reading is
    /// k T0 F per hertz: full scale = -174 + NF - off reading (dBFS/Hz).
    /// The uncertainty is the ENR uncertainty and the reading uncertainty,
    /// amplified by Y / (Y - 1) for the noise figure (small Y means a noisy
    /// receiver and a poor measurement).
    public static func fromNoiseSource(conditions: CalibrationConditions, points: [NoiseSourcePoint],
                                       referencePlane: ReferencePlane = .receiverInput,
                                       date: Date? = Date()) -> LevelCalibration? {
        var table: [FrequencyPoint] = []
        var figures: [FrequencyPoint] = []
        var worst = 0.0
        for point in points {
            guard let nf = point.noiseFigureDB else { continue }
            table.append(FrequencyPoint(frequencyHz: point.frequencyHz, value: thermalNoiseDBmPerHz + nf - point.offDBFSPerHz))
            figures.append(FrequencyPoint(frequencyHz: point.frequencyHz, value: nf))
            let y = point.yFactor
            let amplify = y / (y - 1)
            let reading = point.readingUncertaintyDB * amplify
            worst = max(worst, (point.enrUncertaintyDB * point.enrUncertaintyDB + reading * reading).squareRoot())
        }
        guard !table.isEmpty else { return nil }
        return LevelCalibration(conditions: conditions, tier: .noiseSource, referencePlane: referencePlane,
                                fullScaleDBm: table, uncertaintyDB: worst, noiseFigureDB: figures, date: date, noisePoints: points)
    }
}

/// One signal-generator reading.
public struct SignalGeneratorPoint: Codable, Sendable, Equatable {
    public var frequencyHz: Double
    /// Generator output level, in dBm.
    public var generatorDBm: Double
    /// Loss of the cable and any pad between generator and the reference
    /// plane, in dB (positive).
    public var cableLossDB: Double
    /// What the app read, in dBFS (tone power).
    public var readingDBFS: Double
    /// Generator level accuracy as a standard uncertainty, in dB. Bench
    /// generators specify about +/-1 dB; 0.6 dB is that bound / sqrt(3).
    public var generatorAccuracyDB: Double
    public var cableLossUncertaintyDB: Double
    public var readingUncertaintyDB: Double

    public init(frequencyHz: Double, generatorDBm: Double, cableLossDB: Double = 0, readingDBFS: Double,
                generatorAccuracyDB: Double = 0.6, cableLossUncertaintyDB: Double = 0.1, readingUncertaintyDB: Double = 0.1) {
        self.frequencyHz = frequencyHz
        self.generatorDBm = generatorDBm
        self.cableLossDB = cableLossDB
        self.readingDBFS = readingDBFS
        self.generatorAccuracyDB = generatorAccuracyDB
        self.cableLossUncertaintyDB = cableLossUncertaintyDB
        self.readingUncertaintyDB = readingUncertaintyDB
    }

    /// dBm at the reference plane that reads 0 dBFS.
    public var fullScaleDBm: Double { generatorDBm - cableLossDB - readingDBFS }
}

/// One noise-source reading pair.
public struct NoiseSourcePoint: Codable, Sendable, Equatable {
    public var frequencyHz: Double
    /// Excess noise ratio from the source's calibration table, in dB.
    public var enrDB: Double
    public var enrUncertaintyDB: Double
    /// Noise density read with the source on and off, in dBFS per hertz.
    public var onDBFSPerHz: Double
    public var offDBFSPerHz: Double
    public var readingUncertaintyDB: Double

    public init(frequencyHz: Double, enrDB: Double, enrUncertaintyDB: Double = 0.2, onDBFSPerHz: Double,
                offDBFSPerHz: Double, readingUncertaintyDB: Double = 0.05) {
        self.frequencyHz = frequencyHz
        self.enrDB = enrDB
        self.enrUncertaintyDB = enrUncertaintyDB
        self.onDBFSPerHz = onDBFSPerHz
        self.offDBFSPerHz = offDBFSPerHz
        self.readingUncertaintyDB = readingUncertaintyDB
    }

    /// Y, the linear ratio of on to off noise power.
    public var yFactor: Double { Foundation.pow(10, (onDBFSPerHz - offDBFSPerHz) / 10) }

    /// Noise figure, in dB; nil if Y <= 1 (the source made no difference).
    public var noiseFigureDB: Double? {
        let y = yFactor
        guard y > 1 else { return nil }
        return enrDB - 10 * Foundation.log10(y - 1)
    }
}

// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore

/// The S-meter scale of IARU Region 1 Technical Recommendation R.1: S9 is
/// -73 dBm below 30 MHz and -93 dBm above 144 MHz, and each S unit below S9
/// is 6 dB. The recommendation leaves 30 to 144 MHz open; -93 dBm is used
/// there too.
public enum SMeterScale {
    /// The marks drawn on the scale, in dB from S9, with their names.
    public static let marks: [(name: String, dB: Double)] = [
        ("1", -48), ("3", -36), ("5", -24), ("7", -12), ("9", 0), ("+20", 20), ("+40", 40), ("+60", 60),
    ]

    /// The level that reads S9, dBm.
    public static func s9DBm(atHz frequency: Double) -> Double { frequency < 30e6 ? -73 : -93 }

    /// Where a level sits on the scale, 0 to 1: S0 to S9 takes the first
    /// 60%, S9 to 60 dB over it the rest.
    public static func position(dBm: Double, atHz frequency: Double) -> Double {
        position(dBOverS9: dBm - s9DBm(atHz: frequency))
    }

    public static func position(dBOverS9 dB: Double) -> Double {
        let place = dB <= 0 ? 0.6 + dB / 54 * 0.6 : 0.6 + dB / 60 * 0.4
        return min(max(place, 0), 1)
    }

    /// The level at a place on the scale, dBm: the inverse of `position`.
    public static func dBm(atPosition position: Double, atHz frequency: Double) -> Double {
        let place = min(max(position, 0), 1)
        return s9DBm(atHz: frequency) + (place <= 0.6 ? (place - 0.6) / 0.6 * 54 : (place - 0.6) / 0.4 * 60)
    }

    /// "S7" or "S9 + 17 dB"; compact, "S9+17".
    public static func name(dBm: Double, atHz frequency: Double, compact: Bool = false) -> String {
        let dB = dBm - s9DBm(atHz: frequency)
        if dB >= 3 { return compact ? "S9+\(Int(dB.rounded()))" : "S9 + \(Int(dB.rounded())) dB" }
        return "S\(min(max(Int((9 + dB / 6).rounded()), 0), 9))"
    }
}

/// What the meter does with the level over time. Levels are in dB of any
/// one reference, as long as it stays the same.
public struct SMeterMotion: Sendable {
    /// Seconds the peak mark stays before it falls.
    public static let hold = 1.0
    /// How fast the peak mark then falls, dB a second.
    public static let fall = 12.0
    /// Seconds between changes of the numbers.
    public static let numberInterval = 0.5

    /// The level now: the bar.
    public private(set) var level: Double?
    /// The noise in the same filter, when known.
    public private(set) var noise: Double?
    /// The peak mark.
    public private(set) var peak: Double?
    /// The level the numbers show: the peak mark, read now and then.
    public private(set) var shown: Double?
    /// Signal to noise, whole dB, for the numbers; nil with only noise.
    public private(set) var snrDB: Int?

    private var peakTime = 0.0
    private var lastTime = 0.0
    private var shownTime = -Double.infinity

    public init() {}

    /// Starts again, such as after a retune.
    public mutating func reset() { self = SMeterMotion() }

    /// - Parameters:
    ///   - noise: the noise in the same filter, when known.
    ///   - time: seconds on any clock that only goes forward.
    public mutating func update(level now: Double, noise: Double?, time: Double) {
        level = now
        self.noise = noise
        if let old = peak, now < old {
            if time - peakTime > Self.hold { peak = max(now, old - Self.fall * max(time - lastTime, 0)) }
        } else {
            peak = now
            peakTime = time
        }
        lastTime = time
        guard time - shownTime >= Self.numberInterval - 1e-6 else { return }
        shownTime = time
        shown = peak
        guard let noise, let peak else {
            snrDB = nil
            return
        }
        // The level holds the noise too. Different limits for coming and
        // going, so a signal near the noise doesn't flicker.
        let over = peak - noise
        let wasHeard = snrDB != nil
        snrDB = over > (wasHeard ? 2 : 4) ? Int(SMeterMotion.signalToNoise(levelOverNoise: over).rounded()) : nil
    }

    /// Signal to noise in dB from how far signal plus noise is over the noise.
    static func signalToNoise(levelOverNoise dB: Double) -> Double {
        10 * Foundation.log10(max(Foundation.pow(10, dB / 10) - 1, 1e-3))
    }
}

/// Keeps a squelch at the same level at the antenna when the receiver's gain
/// changes. The setting itself stays in dBFS, as it was made; only what the
/// demodulator is given moves.
public struct SquelchKeeper: Sendable, Equatable {
    /// The setting this holds for, dBFS, and dBm for 0 dBFS when it was made.
    private var made: (setting: Double, offset: Double)?
    /// dBm for 0 dBFS when last told.
    private var lastOffset = 0.0
    private var source: Int?

    public init() {}

    public static func == (a: Self, b: Self) -> Bool {
        a.made?.setting == b.made?.setting && a.made?.offset == b.made?.offset && a.source == b.source && a.lastOffset == b.lastOffset
    }

    /// Tells it the dBm for 0 dBFS now. `source` names where that comes
    /// from: when it changes (a calibration was made) the threshold stays
    /// where it is in dBFS, since nothing at the receiver changed. While
    /// the offset isn't known (the receiver is starting), all stays as it is.
    public mutating func note(setting: Double?, offset: Double?, source: Int) {
        guard let setting else {
            made = nil
            return
        }
        guard let offset else { return }
        if let made, made.setting == setting {
            if self.source != source { self.made = (setting, made.offset + offset - lastOffset) }
        } else {
            made = (setting, offset)
        }
        self.source = source
        lastOffset = offset
    }

    /// The threshold for the demodulator, dBFS.
    public func threshold(setting: Double?) -> Double? {
        guard let setting, let made, made.setting == setting else { return setting }
        return setting + made.offset - lastOffset
    }

    /// The threshold at the antenna, dBm, or nil when that isn't known.
    public func dBm(setting: Double?) -> Double? {
        guard let setting, let made, made.setting == setting else { return nil }
        return setting + made.offset
    }

    /// A new threshold at `dBm`; returns the setting for it.
    public mutating func set(dBm: Double, offset: Double) -> Double {
        made = (dBm - offset, offset)
        lastOffset = offset
        return dBm - offset
    }
}

extension LevelCalibration {
    /// A calibration made at another gain, carried to this one.
    public struct Carried: Sendable {
        public var calibration: LevelCalibration
        /// False when the gain is far from the calibration's, so the
        /// nominal gain steps may be off by several dB, or the frequency is
        /// outside the calibration's.
        public var isClose: Bool
    }

    /// IF gain steps within this of the calibration's count as close.
    public static let closeGainDB = 10.0

    /// The calibration nearest in gain among those made with the same
    /// receiver, chain, input and mode, moved to the gain in force.
    ///
    /// - Parameters:
    ///   - conditions: the settings now, with the IF gain reduction in force
    ///     (the one Receiver AGC reports, when it is on) as `gainDB`.
    ///   - lnaOption: the driver option that holds the LNA state.
    ///   - lnaReductionDB: nominal gain reduction for each LNA state here.
    public static func carried(from calibrations: [LevelCalibration], to conditions: CalibrationConditions, atHz frequency: Double,
                               lnaOption: String, lnaReductionDB: [Double]) -> Carried? {
        guard let gain = conditions.gainDB else { return nil }
        func lnaState(_ options: [String: Double]?) -> Int { Int(options?[lnaOption] ?? 0) }
        let state = lnaState(conditions.driverOptions)
        guard lnaReductionDB.indices.contains(state) else { return nil }
        var best: (calibration: LevelCalibration, covers: Bool, lna: Double, ifGain: Double)?
        for calibration in calibrations {
            guard let madeAt = calibration.conditions.gainDB else { continue }
            let madeState = lnaState(calibration.conditions.driverOptions)
            guard lnaReductionDB.indices.contains(madeState) else { continue }
            // The same in everything but the gain?
            var same = conditions
            same.gainDB = madeAt
            var options = same.driverOptions ?? [:]
            options[lnaOption] = calibration.conditions.driverOptions?[lnaOption]
            same.driverOptions = options
            let covered = calibration.fullScaleDBm.map(\.frequencyHz)
            guard calibration.applies(to: same), let low = covered.min(), let high = covered.max() else { continue }
            let covers = low <= frequency && frequency <= high
            let lna = lnaReductionDB[state] - lnaReductionDB[madeState]
            let ifGain = gain - madeAt
            if let old = best {
                if old.covers != covers {
                    if covers { best = (calibration, covers, lna, ifGain) }
                    continue
                }
                let a = (abs(lna), abs(ifGain)), b = (abs(old.lna), abs(old.ifGain))
                if a > b { continue }
                if a == b {
                    if calibration.tier < old.calibration.tier { continue }
                    if calibration.tier == old.calibration.tier,
                       (calibration.date ?? .distantPast) < (old.calibration.date ?? .distantPast) { continue }
                }
            }
            best = (calibration, covers, lna, ifGain)
        }
        guard var found = best else { return nil }
        // Less gain: the same reading means more power at the input.
        let shift = found.lna + found.ifGain
        found.calibration.fullScaleDBm = found.calibration.fullScaleDBm.map {
            FrequencyPoint(frequencyHz: $0.frequencyHz, value: $0.value + shift)
        }
        return Carried(calibration: found.calibration, isClose: found.covers && found.lna == 0 && abs(found.ifGain) <= closeGainDB)
    }

    /// A typical figure for a receiver that was never calibrated, from the
    /// gain it reports: full scale at the converter is a 1.5 V peak sine
    /// into 50 ohms (+13.5 dBm), less the gain in front of it. SDRplay's
    /// users find this within a dB or two of SDRuno
    /// (https://www.sdrplay.com/community/viewtopic.php?p=11532), but the
    /// gain reported at some LNA states is several dB off.
    public static func typical(systemGainDB: Double, conditions: CalibrationConditions, atHz frequency: Double) -> LevelCalibration {
        let converterDBm = 10 * Foundation.log10(1.5 * 1.5 / 2 / 50 / 1e-3)
        return LevelCalibration(conditions: conditions, tier: .datasheet, referencePlane: .receiverInput,
                                fullScaleDBm: [FrequencyPoint(frequencyHz: frequency, value: converterDBm - systemGainDB)], uncertaintyDB: 6)
    }
}

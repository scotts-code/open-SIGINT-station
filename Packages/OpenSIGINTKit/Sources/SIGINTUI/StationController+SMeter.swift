// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import Observation
import SIGINTAudio
import SIGINTCore
import SIGINTProfiles
import SIGINTSDRplay
import SIGINTSources

/// The signal meter of Listen: what its views draw. On its own, so a new
/// reading ten times a second redraws only the meters.
@Observable
@MainActor
public final class SMeter {
    /// Where the dBm come from.
    enum Basis: Equatable, Sendable {
        /// A level calibration, made at this gain or near it.
        case calibrated
        /// A level calibration made at a gain far from this one.
        case calibratedElsewhere
        /// Typical figures for the receiver and the gain it reports.
        case typical
    }

    /// dBFS to dBm for the listening frequency.
    struct Reference: Equatable, Sendable {
        /// dBm for 0 dBFS.
        var offset: Double
        var basis: Basis
        /// Changes when the figure's origin does, not when the gain does.
        var source: Int
    }

    struct Reading: Equatable, Sendable {
        /// Places on the scale, 0 to 1.
        var level: Double
        var noise: Double?
        var peak: Double
        /// "S7", "S9 + 17 dB", "about S7"; "−87 dBFS" without S units.
        var name: String
        /// "S9+17", for the Listen Zoom line.
        var shortName: String
        /// "−85 dBm"; empty without S units.
        var levelText: String
        /// Signal to noise, dB; nil with only noise.
        var snrDB: Int?
        /// Nil: no S units, the scale is dBFS.
        var basis: Basis?

        var isEstimate: Bool { basis == .typical || basis == .calibratedElsewhere }
        /// Three figures at most, or dashes as wide as two.
        var snrDigits: String { snrDB.map { String(min($0, 999)) } ?? "––" }
    }

    /// Nil while nothing is heard.
    private(set) var reading: Reading?
    /// Where the squelch opens: its place on the scale and in words.
    private(set) var squelch: (place: Double, text: String)?

    @ObservationIgnored fileprivate var motion = SMeterMotion()
    @ObservationIgnored fileprivate var key: Key?
    @ObservationIgnored fileprivate var reference: Reference?
    @ObservationIgnored fileprivate var referenceTuner: Int?
    /// Levels are left out until then: after a jump in gain the samples on
    /// their way are still from before it.
    @ObservationIgnored fileprivate var settlesAt = 0.0
    @ObservationIgnored fileprivate var lastReading = 0.0
    @ObservationIgnored fileprivate var keeper = SquelchKeeper()
    /// The squelch the demodulator has, dBFS.
    @ObservationIgnored fileprivate var squelchSent: Double?

    /// What a reading belongs to; the meter starts again when it changes.
    fileprivate struct Key: Equatable {
        var tuner: Int
        var frequency: Double
        var mode: DemodMode
        var width: Double
        var source: Int?
    }

    nonisolated init() {}

    fileprivate func show(_ new: Reading?) {
        if reading != new { reading = new }
    }

    fileprivate func showSquelch(_ new: (place: Double, text: String)?) {
        if squelch?.place != new?.place || squelch?.text != new?.text { squelch = new }
    }

    /// The bottom of the scale without S units, dBFS. The top is 0.
    nonisolated static let bottomDBFS = -140.0

    nonisolated static func place(dBFS: Double) -> Double { min(max(1 - dBFS / bottomDBFS, 0), 1) }

    /// A whole number with a true minus sign.
    nonisolated static func whole(_ value: Double) -> String {
        let number = Int(value.rounded())
        return number < 0 ? "\u{2212}\(-number)" : "\(number)"
    }

    /// The reading for levels in dBm, or in dBFS without a basis.
    nonisolated static func reading(_ motion: SMeterMotion, basis: Basis?, frequency: Double) -> Reading? {
        guard let level = motion.level, let peak = motion.peak, let shown = motion.shown else { return nil }
        guard let basis else {
            let text = whole(shown) + " dBFS"
            return Reading(level: place(dBFS: level), noise: motion.noise.map(place(dBFS:)), peak: place(dBFS: peak), name: text,
                           shortName: text, levelText: "", snrDB: motion.snrDB, basis: nil)
        }
        func onScale(_ dBm: Double) -> Double { SMeterScale.position(dBm: dBm, atHz: frequency) }
        var reading = Reading(level: onScale(level), noise: motion.noise.map(onScale), peak: onScale(peak),
                              name: SMeterScale.name(dBm: shown, atHz: frequency),
                              shortName: SMeterScale.name(dBm: shown, atHz: frequency, compact: true),
                              levelText: whole(shown) + " dBm", snrDB: motion.snrDB, basis: basis)
        if reading.isEstimate {
            reading.name = "about " + reading.name
            reading.shortName = "about " + reading.shortName
        }
        return reading
    }
}

extension StationController {
    // MARK: Level reference

    /// dBm for 0 dBFS at the listening frequency: a calibration for these
    /// very settings, else one carried from another gain, else typical
    /// figures. Nil for receivers that tell nothing about their gain, and
    /// for recordings.
    func sMeterReference() -> SMeter.Reference? {
        // A gain change on its way: the samples still have the old gain.
        if gainApplying, sMeter.referenceTuner == displayedChannel { return sMeter.reference }
        let frequency = audio.demod.vfoFrequency
        let plane = levelPlane == .antennaTerminals ? 0 : 1
        if let offset = calibratedLevelOffset(atHz: frequency) { return .init(offset: offset, basis: .calibrated, source: 2 + plane) }
        guard hasLNAStates, let profile = receiver?.profile, let now = displayedSettings else { return nil }
        // The IF gain in force, which the receiver reports with its AGC on too.
        var settings = now
        if let reported = (receiver as? any AGCGainReporting)?.agcGainReductionDB[displayedChannel], !now.gain.isFixed {
            settings.gain = .fixed(dB: reported)
        }
        guard let conditions = CalibrationConditions(receiverID: profile.id, chainID: activeChain?.id, settings: settings) else { return nil }
        let steps = RSPduoGainSteps.gainReductionDB(atHz: now.centerFrequencyHz, hiZ: Self.isHiZ(now))
        if let carried = LevelCalibration.carried(from: levelCalibrations, to: conditions, atHz: frequency,
                                                  lnaOption: SDRplayConfiguration.Option.lnaState, lnaReductionDB: steps),
           let offset = offset(of: carried.calibration, settings: settings, atHz: frequency) {
            return .init(offset: offset, basis: carried.isClose ? .calibrated : .calibratedElsewhere, source: 2 + plane)
        }
        guard let gain = (receiver as? any SystemGainReporting)?.systemGainDB[displayedChannel] else { return nil }
        let typical = LevelCalibration.typical(systemGainDB: gain, conditions: conditions, atHz: frequency)
        return offset(of: typical, settings: settings, atHz: frequency).map { .init(offset: $0, basis: .typical, source: 4 + plane) }
    }

    private func offset(of calibration: LevelCalibration, settings: ReceiverSettings, atHz frequency: Double) -> Double? {
        guard let profile = activeProfile else { return nil }
        let model = AccuracyModel(receiver: profile, settings: settings, antenna: activeAntenna, chain: activeChain, levelCalibration: calibration)
        return model.dBm(fromDBFS: 0, atHz: frequency, at: levelPlane).map { $0 + passbandCorrectionDB(atHz: frequency) }
    }

    // MARK: Refresh

    /// Takes the newest levels, about ten times a second while listening.
    func refreshSMeter(now: Double = ProcessInfo.processInfo.systemUptime) {
        guard audio.enabled else {
            sMeter.motion.reset()
            sMeter.show(nil)
            return
        }
        let before = sMeter.reference
        noteSMeterReference()
        // The squelch stays at its level at the antenna when the gain moves.
        if let threshold = effectiveSquelchDB, let sent = sMeter.squelchSent, abs(threshold - sent) >= 0.25 { updateSound() }
        showSquelchLevel()

        let reference = sMeter.reference, demod = audio.demod
        if let before, let reference, before.source == reference.source, abs(before.offset - reference.offset) > 3 {
            sMeter.settlesAt = now + 0.3
        }
        let key = SMeter.Key(tuner: displayedChannel, frequency: demod.vfoFrequency, mode: demod.mode, width: demod.bandwidth,
                             source: reference?.source)
        if sMeter.key != key {
            sMeter.key = key
            sMeter.motion.reset()
        }
        guard let levels = soundPath.takeMeterLevels() else {
            // Stopped: an old level would mislead.
            if now - sMeter.lastReading > 1 { sMeter.show(nil) }
            return
        }
        sMeter.lastReading = now
        // Nothing is received there (a blocked band, outside the capture).
        guard levels.level > -190 else {
            sMeter.motion.reset()
            sMeter.show(nil)
            return
        }
        guard now >= sMeter.settlesAt else { return }
        let offset = reference?.offset ?? 0
        sMeter.motion.update(level: levels.level + offset, noise: levels.noise.map { $0 + offset }, time: now)
        sMeter.show(SMeter.reading(sMeter.motion, basis: reference?.basis, frequency: demod.vfoFrequency))
    }

    /// The stream has ended: an old reading would mislead.
    func stopSMeter() {
        sMeter.motion.reset()
        sMeter.show(nil)
    }

    private func noteSMeterReference() {
        let reference = sMeterReference()
        sMeter.reference = reference
        sMeter.referenceTuner = displayedChannel
        sMeter.keeper.note(setting: audio.demod.squelchDB, offset: reference?.offset, source: reference?.source ?? 0)
    }

    private func showSquelchLevel() {
        guard let setting = audio.demod.squelchDB else { return sMeter.showSquelch(nil) }
        let frequency = audio.demod.vfoFrequency
        if sMeter.reference != nil, let dBm = sMeter.keeper.dBm(setting: setting) {
            sMeter.showSquelch((SMeterScale.position(dBm: dBm, atHz: frequency),
                                "opens at \(SMeterScale.name(dBm: dBm, atHz: frequency)), \(SMeter.whole(dBm)) dBm"))
        } else {
            let dBFS = effectiveSquelchDB ?? setting
            sMeter.showSquelch((SMeter.place(dBFS: dBFS), "opens at \(SMeter.whole(dBFS)) dBFS"))
        }
    }

    // MARK: Squelch

    /// The squelch threshold at the present gain, dBFS: what the
    /// demodulator gets and what is saved. `audio.demod.squelchDB` is the
    /// setting as it was made, at the gain of that moment.
    var effectiveSquelchDB: Double? { sMeter.keeper.threshold(setting: audio.demod.squelchDB) }

    /// The settings for the demodulator, with the squelch for the present gain.
    func demodForSound() -> DemodSettings {
        noteSMeterReference()
        showSquelchLevel()
        var demod = audio.demod
        demod.squelchDB = effectiveSquelchDB
        sMeter.squelchSent = demod.squelchDB
        return demod
    }

    /// Makes the threshold of this moment the setting, before it is saved
    /// in a memory, so the two compare as equal.
    func settleSquelch() {
        if let now = effectiveSquelchDB, now != audio.demod.squelchDB { audio.demod.squelchDB = now }
    }

    /// Turns squelch on, 6 dB above the level now, or off.
    func setSquelch(on: Bool) {
        guard on != (audio.demod.squelchDB != nil) else { return }
        audio.demod.squelchDB = on ? (min(audioLevelDB, 0) + 6).rounded() : nil
    }

    /// Puts the squelch threshold at a place on the meter's scale, to the
    /// whole dB.
    func setSquelch(place: Double) {
        if let reference = sMeter.reference {
            let dBm = SMeterScale.dBm(atPosition: place, atHz: audio.demod.vfoFrequency).rounded()
            let setting = sMeter.keeper.set(dBm: dBm, offset: reference.offset)
            if audio.demod.squelchDB != setting { audio.demod.squelchDB = setting }
        } else {
            let setting = ((1 - min(max(place, 0), 1)) * SMeter.bottomDBFS).rounded()
            if audio.demod.squelchDB != setting { audio.demod.squelchDB = setting }
        }
    }

    /// Moves the threshold by whole dB, for the keyboard and VoiceOver.
    func nudgeSquelch(dB: Double) {
        guard let setting = audio.demod.squelchDB else { return }
        if let reference = sMeter.reference, let dBm = sMeter.keeper.dBm(setting: setting) {
            audio.demod.squelchDB = sMeter.keeper.set(dBm: dBm.rounded() + dB, offset: reference.offset)
        } else {
            audio.demod.squelchDB = setting + dB
        }
    }
}
#endif

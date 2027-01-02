// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTAudio
import SIGINTProfiles
import SIGINTSources
#if canImport(AppKit)
import AppKit
#endif

// The self-test's guided steps: it asks for something to be done, seen or
// heard, and measures around it.

/// Which checks a run makes.
public enum SelfTestPart: String, CaseIterable, Sendable, Identifiable {
    case unattended, guided, both

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .unattended: return "By itself"
        case .guided: return "Guided, with you at the radio"
        case .both: return "Both"
        }
    }

    /// The choice as the window offers it, with what it takes. Radio button
    /// labels don't wrap, so these have to fit the window's smallest width.
    public var choiceTitle: String {
        switch self {
        case .unattended: return "By itself (about 3 minutes, hands off)"
        case .guided: return "Guided, with you at the radio (about 5 minutes)"
        case .both: return "Both, first by itself, then guided"
        }
    }

    /// What to know before choosing it, for a line that can wrap.
    public var note: String? {
        self == .unattended ? nil : "You unplug the antenna and the USB cable along the way, so save anything you need first."
    }

    /// The button that starts it.
    public var runTitle: String {
        switch self {
        case .unattended: return "Run by Itself"
        case .guided: return "Run Guided Steps"
        case .both: return "Run Both"
        }
    }

    /// The button's title when some checks are left out.
    static func runTitle(count: Int) -> String { count == 1 ? "Run 1 Check" : "Run \(count) Checks" }

    public func includes(_ check: SelfTestCheck) -> Bool {
        self == .both || check.isGuided == (self == .guided)
    }
}

/// Something the test asks the user to do or to say. It can always be skipped.
public struct SelfTestPrompt: Equatable, Sendable {
    public struct Choice: Equatable, Sendable, Identifiable {
        public var id: String
        public var title: String

        public init(_ id: String, _ title: String) {
            self.id = id
            self.title = title
        }
    }

    public var title: String
    public var message: String
    /// None when the test sees by itself that it was done.
    public var choices: [Choice]

    public init(title: String, message: String, choices: [Choice] = []) {
        self.title = title
        self.message = message
        self.choices = choices
    }
}

/// What was heard while listening.
enum HeardSound: String {
    case clear, broken, silent
}

/// What was seen while watching.
enum SeenMotion: String {
    case smooth, jerky, still
}

extension SelfTestJudge {
    typealias Verdict = (outcome: SelfTestOutcome, text: String)

    /// - Parameters:
    ///   - breaks: how often the app's own sound queue broke in `seconds`.
    ///   - wasMade: whether the demodulator made any sound.
    static func listening(_ heard: HeardSound, breaks: Int, seconds: Double, wasMade: Bool) -> Verdict {
        let counted = breaks == 0 ? "The app counted no breaks" : "The app counted \(breaks) break\(breaks == 1 ? "" : "s")"
        let count = counted + String(format: " in %.0f s.", seconds)
        switch heard {
        case .clear:
            // One can come from the sound card's clock drifting past the radio's.
            return breaks <= 1 ? (.passed, "You heard it clearly. " + count) : (.attention, "You heard it clearly, but the sound broke. " + count)
        case .broken:
            let cause = breaks == 0 ? " So the clicks come from the reception or from outside the app." : ""
            return (.failed, "You heard clicks or gaps. " + count + cause)
        case .silent:
            return (.failed, wasMade ? "You heard nothing, though the app made sound: check the Mac's volume and its sound output."
                : "You heard nothing, and the app made no sound.")
        }
    }

    static func watching(_ seen: SeenMotion, linesPerSecond: Double, wanted: Double) -> Verdict {
        let slow = linesPerSecond < 0.4 * wanted
        let count = String(format: "The app drew it %.0f times a second.", linesPerSecond)
        switch seen {
        case .smooth: return slow ? (.attention, "It looked smooth to you, but it was slow. " + count) : (.passed, "It looked smooth. " + count)
        case .jerky: return (slow ? .failed : .attention, "It looked jerky. " + count)
        case .still: return (.failed, "It stood still. " + count)
        }
    }

    /// The antenna step, from one signal's level with the antenna, without
    /// it, and with it again (nil when that was skipped).
    static func antenna(before: Level, unplugged: Level, after: Level?, limits: SelfTestLimits) -> Verdict {
        let snr = before.aboveNoiseDB
        guard snr >= limits.antennaSignalDB else { return (.notTested, "No signal was strong enough to see it go.") }
        let drop: Double = before.levelDB - unplugged.levelDB
        guard hasGone(unplugged, before: before) else {
            return (.attention, String(format: "The signal fell by only %.0f dB. The antenna may be on another input, or the station is so "
                + "strong that it gets in without one.", max(drop, 0)))
        }
        let fell = String(format: "The signal fell by %.0f dB without the antenna", drop)
        guard let after else { return (.passed, fell + ".") }
        let missing: Double = before.levelDB - after.levelDB
        guard isBack(after, before: before) else {
            return (.attention, fell + String(format: ", but came back %.0f dB weaker. Check the plug.", missing))
        }
        return (.passed, fell + " and came back.")
    }

    /// The signal fell as it should without its antenna. A weak one can only
    /// sink as far as the noise.
    static func hasGone(_ now: Level, before: Level) -> Bool {
        before.levelDB - now.levelDB >= min(10, before.aboveNoiseDB - 6)
    }

    static func isBack(_ now: Level, before: Level) -> Bool { before.levelDB - now.levelDB <= 6 }

    /// - Parameters:
    ///   - noticed: seconds without samples until the app said so.
    ///   - returned: seconds from finding the receiver again to samples.
    static func usb(noticed: Double, returned: Double, limits: SelfTestLimits) -> Verdict {
        let text = String(format: "Noticed after %.1f s, and samples came again %.1f s after the receiver was found.", noticed, returned)
        return (noticed <= limits.noticeSeconds ? .passed : .attention, text)
    }
}

#if canImport(Observation)
@MainActor
extension SelfTestController {
    /// How far the sleep step has come.
    enum SleepStage {
        case waiting
        case asleep(since: Date)
        /// `released`: the receiver was let go before the Mac slept.
        case awake(slept: Double, released: Bool)
    }

    static let skip = "skip"

    // MARK: Asking

    /// The user's answer: the id of one of the prompt's choices.
    public func answer(_ choice: String) {
        guard let prompt, choice == Self.skip || prompt.choices.contains(where: { $0.id == choice }) else { return }
        givenAnswer = choice
    }

    /// The Skip button.
    public func skipStep() { answer(Self.skip) }

    private func show(_ next: SelfTestPrompt) {
        givenAnswer = nil
        prompt = next
        #if canImport(AppKit)
        // Bounces the Dock icon when another app is in front.
        NSApplication.shared.requestUserAttention(.informationalRequest)
        #endif
    }

    private func checkSkipped() throws {
        if givenAnswer == Self.skip { throw NotTested(reason: "Skipped.") }
    }

    private func ask(_ question: SelfTestPrompt) async throws -> String {
        show(question)
        defer { prompt = nil }
        while true {
            try await pause(0.05)
            try checkSkipped()
            if let givenAnswer { return givenAnswer }
        }
    }

    // MARK: A signal to use

    /// A signal on whichever input hears one best.
    private struct BestSignal {
        var signal: FoundSignal
        var level: SelfTestJudge.Level
        var input: ReceiverInput
        var isFM: Bool
    }

    /// FM stations first, since they send at a constant power; then medium
    /// wave, for an antenna on an input that stops at 30 MHz.
    private func bestSignal(_ profile: ReceiverProfile) async throws -> BestSignal? {
        activity = "Looking for a strong station"
        var best: BestSignal?
        for isFM in [true, false] {
            for input in profile.inputs where input.range.contains(108e6) == isFM {
                if !isFM, !input.range.contains(1e6) { continue }
                guard let found = try await findSignal(from: isFM ? 88e6 : 530e3, to: isFM ? 108e6 : 1_700e3, width: isFM ? 200e3 : 10e3,
                                                       input: input, profile: profile) else { continue }
                let level = try await level(of: found, with: found.settings)
                if level.aboveNoiseDB > (best?.level.aboveNoiseDB ?? limits.antennaSignalDB) {
                    best = BestSignal(signal: found, level: level, input: input, isFM: isFM)
                }
            }
            if best != nil { break }
        }
        return best
    }

    // MARK: Listening and watching

    func checkListening() async throws -> SelfTestResult {
        let profile = try profile()
        let station = try current()
        guard let saved else { throw Stopped() }
        guard let best = try await bestSignal(profile) else {
            throw NotTested(reason: "No station was strong enough to listen to. Is an antenna connected?")
        }
        // An unheard volume says nothing about the sound.
        let volume: Float = saved.audio.volume < 0.1 ? 0.3 : saved.audio.volume
        _ = try await ask(SelfTestPrompt(
            title: "Listen to a station",
            message: String(format: "A strong station will play on this Mac's speakers, at your Listen volume (%.0f%%).", volume * 100),
            choices: [.init("play", "Play")]))

        try apply([best.signal.settings])
        try await settle()
        let spectrum = try await spectrum()
        var place = spectrum.middle(near: best.signal.frequency, width: best.signal.width * 1.2)
        // FM channels sit on a 100 kHz grid.
        if best.isFM { place = (place / 100e3).rounded() * 100e3 }
        drive {
            station.audio.output = .speakers
            station.audio.muted = false
            station.audio.volume = volume
            station.audio.demod.squelchDB = nil
            station.setDemodMode(best.isFM ? .wfm : .am)
            station.setFilterWidth(station.audio.demod.mode.defaultBandwidth)
            station.setVFO(place)
            station.setAudioEnabled(true)
        }
        defer { if isRunning { drive { station.setAudioEnabled(false) } } }
        // Its start does not count as a break.
        try await pause(limits.settleSeconds)
        let breaks = station.audioBreaks, audible = station.audioTotals.audible
        let start = ContinuousClock.now
        activity = "Playing a station"
        let answer = try await ask(SelfTestPrompt(
            title: "How does it sound?",
            message: "Listen for about ten seconds. Music or speech should come through without clicks, gaps or stutter. A little hiss is fine.",
            choices: [.init(HeardSound.clear.rawValue, "Clear"), .init(HeardSound.broken.rawValue, "Clicks or Gaps"),
                      .init(HeardSound.silent.rawValue, "Nothing Heard")]))
        let verdict = SelfTestJudge.listening(HeardSound(rawValue: answer) ?? .silent, breaks: station.audioBreaks - breaks,
                                              seconds: Self.seconds(since: start), wasMade: station.audioTotals.audible > audible)
        return SelfTestResult(.listening, verdict.outcome, verdict.text)
    }

    func checkWatching() async throws -> SelfTestResult {
        let profile = try profile()
        let station = try current()
        guard station.displayProbe.isOnScreen() else {
            throw NotTested(reason: "The main window was not on the screen.")
        }
        let input = profile.inputs.first
        try apply([Self.settings(profile: profile, input: input, center: Self.testCenter(input))])
        station.goLive()
        try await settle()
        let lines = station.displayProbe.framesWithNewLine
        let start = ContinuousClock.now
        let answer = try await ask(SelfTestPrompt(
            title: "Watch the waterfall",
            message: "Look at the waterfall in the main window for a few seconds. New lines should come in at the top and slide down evenly.",
            choices: [.init(SeenMotion.smooth.rawValue, "Smooth"), .init(SeenMotion.jerky.rawValue, "Jerky"),
                      .init(SeenMotion.still.rawValue, "Not Moving")]))
        let rate = Double(station.displayProbe.framesWithNewLine - lines) / max(Self.seconds(since: start), 0.1)
        let verdict = SelfTestJudge.watching(SeenMotion(rawValue: answer) ?? .still, linesPerSecond: rate,
                                             wanted: min(station.waterfall.rowsPerSecond, 60))
        return SelfTestResult(.watching, verdict.outcome, verdict.text)
    }

    // MARK: Cables

    func checkAntenna() async throws -> SelfTestResult {
        let profile = try profile()
        guard let best = try await bestSignal(profile) else {
            throw NotTested(reason: "No station was strong enough to see it go. Is an antenna connected?")
        }
        let name = best.input.name
        let before = try await level(of: best.signal, with: best.signal.settings)
        _ = try await ask(SelfTestPrompt(
            title: "Unplug the antenna",
            message: "Unplug the antenna from \(name). Leave the USB cable in.", choices: [.init("done", "It's Unplugged")]))
        activity = "Measuring without the antenna"
        let unplugged = try await level(of: best.signal) { SelfTestJudge.hasGone($0, before: before) }
        var after: SelfTestJudge.Level?
        do {
            _ = try await ask(SelfTestPrompt(title: "Plug the antenna back in", message: "Plug the antenna back into \(name).",
                                             choices: [.init("done", "It's Back In")]))
            activity = "Measuring with the antenna again"
            after = try await level(of: best.signal) { SelfTestJudge.isBack($0, before: before) }
        } catch is NotTested {
            // The first half still counts.
        }
        let verdict = SelfTestJudge.antenna(before: before, unplugged: unplugged, after: after, limits: limits)
        var details = ["Input: \(name)",
                       String(format: "The signal was %.0f dB above the noise with the antenna.", before.aboveNoiseDB),
                       String(format: "The noise fell by %.0f dB without it.", before.noiseDB - unplugged.noiseDB)]
        if after == nil { details.append("Plugging it back in was skipped.") }
        return SelfTestResult(.antenna, verdict.outcome, verdict.text, details: details)
    }

    /// Measures until the signal is as it should be, or for
    /// `limits.antennaWait` seconds: samples from before the answer can still
    /// be on their way, and a button is sometimes pressed before the plug
    /// moves.
    private func level(of signal: FoundSignal, until isDone: (SelfTestJudge.Level) -> Bool) async throws -> SelfTestJudge.Level {
        let start = ContinuousClock.now
        while true {
            let now = try await level(of: signal, with: signal.settings)
            if isDone(now) || Self.seconds(since: start) >= limits.antennaWait { return now }
            try await pause(0.2)
        }
    }

    func checkUSB() async throws -> SelfTestResult {
        let profile = try profile()
        let station = try current()
        guard let device = station.openDevice else { throw ReceiverLost(reason: "The receiver closed by itself.") }
        let input = profile.inputs.first
        let settings = [Self.settings(profile: profile, input: input, center: Self.testCenter(input))]
        try apply(settings)
        try await settle()
        saveProgress()
        receiverMayLeave = true
        defer {
            receiverMayLeave = false
            prompt = nil
        }

        activity = "Waiting for the cable"
        show(SelfTestPrompt(title: "Unplug the USB cable",
                            message: "Unplug the receiver's USB cable, at the Mac or at the receiver. The test notices by itself."))
        var silent = 0.0
        while true {
            try await pause(0.05)
            try checkSkipped()
            if station.stallMessage != nil || station.openDevice == nil || station.errorMessage != nil { break }
            silent = station.capture.secondsSinceLastBlock()
            if silent > limits.noticeSeconds + 10 {
                throw Failed(reason: String(format: "Samples stopped, but the app said nothing for %.0f s.", silent))
            }
        }
        let noticed = silent

        activity = "Waiting for the receiver"
        show(SelfTestPrompt(title: "Plug the USB cable back in",
                            message: "The app noticed. Now plug the cable back in. The receiver can take a few seconds to come back."))
        let asked = ContinuousClock.now
        var found: ContinuousClock.Instant?
        var lastLook = asked
        while true {
            try await pause(0.05)
            if givenAnswer == Self.skip {
                throw Failed(reason: "The receiver had not come back when the step was skipped.")
            }
            guard Self.seconds(since: asked) < limits.plugSeconds else {
                throw Failed(reason: found == nil ? "The receiver was not found again after the cable was pulled."
                    : "The receiver was found again but did not start.")
            }
            if station.receiver != nil, try await isStreaming(station) { break }
            guard Self.seconds(since: lastLook) >= limits.lookSeconds else { continue }
            lastLook = ContinuousClock.now
            // What the message asks of the user is done here: press Restart,
            // or choose the receiver again once it is attached.
            if station.needsManualRestart, station.openDevice != nil { station.restartAfterStall() }
            guard station.openDevice == nil else { continue }
            station.scanReceiversInBackground { [weak self, weak station] in
                guard let self, let station, isRunning, receiverMayLeave, station.openDevice == nil else { return }
                let match = station.catalog.flatMap(\.devices).first { $0.driverName == device.driverName && $0.profileID == device.profileID }
                guard let match else { return }
                if found == nil { found = ContinuousClock.now }
                drive { station.open(match, settings: settings) }
            }
        }
        let returned = Self.seconds(since: found ?? asked)
        prompt = nil
        try await useAgain(settings, in: station)
        let verdict = SelfTestJudge.usb(noticed: noticed, returned: returned, limits: limits)
        return SelfTestResult(.usb, verdict.outcome, verdict.text)
    }

    /// Whether new samples keep coming. (A stream just opened counts as
    /// alive before its first sample.)
    private func isStreaming(_ station: StationController) async throws -> Bool {
        guard let first = station.capture.sampleRange(channel: 0)?.upperBound else { return false }
        try await pause(limits.settleSeconds)
        guard station.receiver != nil, station.stallMessage == nil, let last = station.capture.sampleRange(channel: 0)?.upperBound else { return false }
        return last > first
    }

    /// Takes hold of the receiver again after it was away.
    private func useAgain(_ settings: [ReceiverSettings], in station: StationController) async throws {
        noteSettings(station)
        receiverMayLeave = false
        try apply(settings)
        try await settle()
    }

    // MARK: Sleep

    /// The Mac is about to sleep. Only the sleep step expects it.
    func macWillSleep() {
        guard isRunning, case .waiting = sleepStage else {
            sleepStage = nil
            stop(reason: "the Mac went to sleep.")
            return
        }
        sleepStage = .asleep(since: Date())
    }

    /// The Mac woke, before anything is opened again.
    func macDidWake() {
        guard isRunning, case .asleep(let since) = sleepStage else { return }
        sleepStage = .awake(slept: Date().timeIntervalSince(since), released: station?.receiver == nil)
    }

    func checkSleep() async throws -> SelfTestResult {
        let profile = try profile()
        let station = try current()
        let input = profile.inputs.first
        let settings = [Self.settings(profile: profile, input: input, center: Self.testCenter(input))]
        try apply(settings)
        try await settle()
        saveProgress()
        receiverMayLeave = true
        sleepStage = .waiting
        defer {
            receiverMayLeave = false
            sleepStage = nil
            prompt = nil
        }
        activity = "Waiting for the Mac to sleep"
        show(SelfTestPrompt(title: "Put the Mac to sleep",
                            message: "Choose Apple menu > Sleep. After about a minute, wake the Mac and come back here. The test goes on by itself."))
        var slept = 0.0
        var released = false
        while true {
            try await pause(0.05)
            if case .awake(let seconds, let wasReleased) = sleepStage {
                (slept, released) = (seconds, wasReleased)
                break
            }
            // Not once the Mac is on its way.
            if case .waiting = sleepStage { try checkSkipped() }
        }
        prompt = nil
        activity = "Waiting for the receiver after the sleep"
        let woke = ContinuousClock.now
        while true {
            try await pause(0.05)
            if station.receiver != nil, try await isStreaming(station) { break }
            guard Self.seconds(since: woke) < limits.wakeSeconds else {
                throw Failed(reason: String(format: "The receiver did not come back within %.0f s of waking.", limits.wakeSeconds))
            }
        }
        let back = Self.seconds(since: woke)
        // Its settings must have survived without the test's help.
        let kept = station.channelSettings == settings
        try await useAgain(settings, in: station)
        let text = String(format: "Slept %.0f s, and samples came again %.1f s after waking.", slept, back)
        guard released, kept else {
            return SelfTestResult(.sleep, .attention, text + (released ? " Its settings had changed." : " The receiver was not let go before the sleep."))
        }
        return SelfTestResult(.sleep, .passed, text)
    }
}
#endif

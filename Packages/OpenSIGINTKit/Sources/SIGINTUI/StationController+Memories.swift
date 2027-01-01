// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import SIGINTAudio
import SIGINTCore
import SIGINTDetect
import SIGINTHackRF
import SIGINTMemories
import SIGINTProfiles
import SIGINTSDRplay

/// How things were before a jump to a memory, for Go Back.
struct BeforeJump {
    var channelSettings: [ReceiverSettings]
    var displayedChannel: Int
    var audio: AudioSettings
    var listenModeNote: String?
    /// The part on screen while zoomed in, and the capture it belongs to.
    var view: (visible: ClosedRange<Double>, center: Double)?
    var place: MemoryDesk.Place?
    /// The decoder an earlier memory had started.
    var startedDecoder: MemoryDecoder?
    /// What the jump switched on and off.
    var turnedOn: MemoryDecoder?
    var turnedOff: MemoryDecoder?
}

/// Saving the present settings as a memory and jumping to one. A jump
/// changes as little as it can: only Listen moves when the receiver already
/// covers the frequency, and what a memory doesn't hold stays as it is.
extension StationController {
    /// The gain controls a memory may hold. Never a voltage for the antenna
    /// (bias-T, antenna power): a jump must not switch one on.
    nonisolated static let memoryGainOptions: Set<String> = [
        SDRplayConfiguration.Option.lnaState, HackRFConfiguration.Option.amp, HackRFConfiguration.Option.lnaGain,
        HackRFConfiguration.Option.vgaGain,
    ]
    /// What Go Back leaves as it is now.
    nonisolated static let antennaPowerOptions: Set<String> = [SDRplayConfiguration.Option.biasT, HackRFConfiguration.Option.antennaPower]

    private var gainModel: String? { activeProfile.map { $0.model ?? $0.name } }

    // MARK: Saving

    /// The present settings as a memory, every part filled in.
    func memoryOfNow(name: String = "") -> Memory {
        let demod = audio.demod
        var memory = Memory(station: Station(name: name, frequencyHz: demod.vfoFrequency, mode: audio.mode.id))
        memory.sound = .init(filterHz: demod.bandwidth, squelchDB: effectiveSquelchDB, agc: demod.agc.rawValue)
        if audio.mode == .analog(.nfm) { memory.toneSquelchHz = demod.toneSquelchHz }
        if receiver != nil, let settings = displayedSettings {
            memory.inputName = settings.inputName ?? activeProfile?.inputs.first?.name
            memory.sampleRate = settings.sampleRate
            if let gainModel {
                var fixed: Double?
                if case .fixed(let dB) = settings.gain { fixed = dB }
                memory.gain = .init(receiverModel: gainModel, fixedDB: fixed,
                                    options: (settings.driverOptions ?? [:]).filter { Self.memoryGainOptions.contains($0.key) })
            }
        }
        if captureRate > 0 { memory.visibleWidthHz = viewport.visibleWidth }
        return memory
    }

    /// Why nothing can be saved now, or nil.
    var saveMemoryRefusal: String? { audio.enabled ? nil : "Turn on Listen first: a memory holds the listening frequency." }

    /// Opens the Save Memory sheet with the present settings.
    func newMemory() {
        guard saveMemoryRefusal == nil else { return }
        settleSquelch()
        let now = memoryOfNow()
        let running = MemoryDecoder.allCases.first { decoders.settings[keyPath: $0.path] }
        var banks: Set<UUID> = []
        if case .bank(let id) = memories.book.choice { banks = [id] }
        memories.draft = MemoryDraft(memory: now, isEdit: false, name: "", comment: "", banks: banks, quick: nil,
                                     keepsInput: now.inputName != nil, keepsRate: false, keepsGain: false, keepsZoom: false, decoder: running)
    }

    /// Opens the sheet for a saved memory. What it doesn't hold is offered
    /// as it is now.
    func editMemory(_ id: UUID) {
        guard let saved = memories.book[id] else { return }
        memories.draft = draft(of: saved, isEdit: true)
    }

    /// Opens the sheet for a copy of a station on a list.
    func copyToMemories(_ station: Station, from listID: UUID) {
        var memory = Memory(station: station, source: memories.book.list(listID)?.source)
        if case .bank(let id) = memories.book.choice { memory.banks = [id] }
        memories.pick = nil
        let copy = draft(of: memory, isEdit: false)
        if memories.openList == nil {
            memories.draft = copy
        } else {
            memories.draftAfterList = copy
            memories.openList = nil
        }
    }

    /// Why a detected signal can't be saved as a memory, or nil.
    func saveMemoryRefusal(for signal: ClosedRange<Double>) -> String? {
        listenRefusal(at: (signal.lowerBound + signal.upperBound) / 2)
    }

    /// Opens the Save Memory sheet for a detected signal, with the mode and
    /// filter Listen would take for it. Nothing is tuned.
    func newMemory(of signal: ClosedRange<Double>, estimate: ModulationEstimate? = nil) {
        guard saveMemoryRefusal(for: signal) == nil else { return }
        var sound = audio
        if let suggestion = suggestListening(to: signal, estimate: estimate) {
            sound.setMode(.analog(suggestion.mode))
            if let bandwidth = suggestion.bandwidth {
                let range = suggestion.mode.bandwidthRange
                sound.demod.bandwidth = min(max(bandwidth, range.lowerBound), range.upperBound)
            }
        }
        var memory = Memory(station: Station(name: "", frequencyHz: Self.listeningFrequency(for: signal, mode: sound.demod.mode).rounded(),
                                             mode: sound.mode.id))
        memory.sound = .init(filterHz: sound.demod.bandwidth, squelchDB: sound.demod.squelchDB, agc: sound.demod.agc.rawValue)
        if case .bank(let id) = memories.book.choice { memory.banks = [id] }
        var new = draft(of: memory, isEdit: false)
        new.origin = .detection
        // It was heard on this input.
        new.keepsInput = new.memory.inputName != nil
        memories.draft = new
    }

    private func draft(of saved: Memory, isEdit: Bool) -> MemoryDraft {
        let now = memoryOfNow()
        var full = saved
        full.inputName = saved.inputName ?? now.inputName
        full.sampleRate = saved.sampleRate ?? now.sampleRate
        full.gain = saved.gain ?? now.gain
        full.visibleWidthHz = saved.visibleWidthHz ?? now.visibleWidthHz
        return MemoryDraft(memory: full, isEdit: isEdit, origin: .list, name: saved.station.name, comment: saved.station.comment,
                           banks: Set(saved.banks), quick: memories.book.quickNumber(of: saved.id), keepsInput: saved.inputName != nil,
                           keepsRate: saved.sampleRate != nil, keepsGain: saved.gain != nil, keepsZoom: saved.visibleWidthHz != nil,
                           decoder: saved.decoder.flatMap(MemoryDecoder.init(rawValue:)))
    }

    /// Saves what the sheet holds.
    func save(_ draft: MemoryDraft) {
        let saved = memories.change { book -> Memory in
            var memory = draft.result
            if memory.station.name.isEmpty { memory.station.name = Self.usualName(memory.station) }
            if !draft.newBank.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { memory.banks.append(book.addBank(named: draft.newBank).id) }
            memory = book.save(memory)
            book.setQuick(draft.quick, for: memory.id)
            return memory
        }
        guard let saved else { return }
        memories.draft = nil
        guard !draft.isEdit else { return }
        memories.before = nil
        let text: String
        switch draft.origin {
        case .listen:
            // It holds where Listen is now.
            memories.arrive(.memory(saved.id))
            text = "Saved."
        case .list: text = "Copied from the list, which didn't change."
        case .detection: text = "Saved. Listen didn't move."
        }
        memories.notice = .init(title: saved.label + " " + saved.station.name, text: text)
        log("Saved memory \(saved.label)")
    }

    nonisolated static func usualName(_ station: Station) -> String {
        (ListenMode(id: station.mode)?.name ?? station.mode) + " " + String(format: "%.4f", station.frequencyHz / 1e6)
    }

    // MARK: Words

    /// "146.8350 MHz NFM · transmit 0.6 MHz lower".
    nonisolated static func describe(_ station: Station) -> String {
        var text = String(format: "%.4f MHz ", station.frequencyHz / 1e6) + (ListenMode(id: station.mode)?.name ?? station.mode)
        if station.shiftHz != 0 {
            text += " · transmit \(FrequencyFormatting.compact(hertz: abs(station.shiftHz))) " + (station.shiftHz < 0 ? "lower" : "higher")
        }
        if let tone = station.toneText { text += " · " + tone }
        return text
    }

    /// What it is, its notes, and the file it came from.
    nonisolated static func details(of memory: Memory) -> String {
        let text = describe(memory.station) + (memory.station.comment.isEmpty ? "" : "\n" + memory.station.comment)
        return memory.source.map { text + "\nFrom “\($0)”" } ?? text
    }

    /// "12.5 kHz filter, squelch off, AGC slow".
    nonisolated static func describe(_ sound: Memory.Sound) -> String {
        FrequencyFormatting.compact(hertz: sound.filterHz) + " filter, squelch "
            + (sound.squelchDB.map { String(format: "%.0f dB", $0) } ?? "off") + ", AGC " + sound.agc
    }

    nonisolated static func describe(_ gain: Memory.Gain) -> String {
        (gain.fixedDB.map { String(format: "%.0f dB", $0) } ?? "Receiver AGC")
            + (gain.options[SDRplayConfiguration.Option.lnaState].map { String(format: ", LNA state %.0f", $0) } ?? "")
    }

    // MARK: Jumping

    /// Why `station` can't be heard now, in a few words, or nil.
    func memoryRefusal(_ station: Station) -> String? {
        guard sourceName != nil else { return "no receiver open" }
        guard ListenMode(id: station.mode) != nil else { return "needs a newer version of the app" }
        let hertz = station.frequencyHz
        if receiver == nil, !canListen(at: hertz) { return "outside this recording" }
        if receiver != nil, !canListen(at: hertz), !receiverCanReach(hertz) {
            let ranges = activeProfile?.frequencyRanges ?? []
            if let top = ranges.map(\.upperHz).max(), hertz > top {
                return "above this receiver's \(FrequencyFormatting.compact(hertz: top))"
            }
            if let bottom = ranges.map(\.lowerHz).min(), hertz < bottom {
                return "below this receiver's \(FrequencyFormatting.compact(hertz: bottom))"
            }
            return "not covered by this receiver"
        }
        return listenRefusal(at: hertz) == nil ? nil : "listening is off in private bands"
    }

    func jump(toMemory id: UUID) {
        guard let memory = memories.book[id] else { return }
        jump(to: memory, place: .memory(id))
    }

    /// Jumps to a station on a list. It brings its frequency and mode only.
    func jump(to station: Station, onList listID: UUID) {
        let memory = Memory(station: station)
        jump(to: memory, place: .list(listID, memory))
    }

    func jump(to station: BarStation) {
        if let listID = station.listID { jump(to: station.memory.station, onList: listID) } else { jump(toMemory: station.memory.id) }
    }

    /// Quick button `number`, from 1.
    func jumpToQuick(_ number: Int) {
        guard memories.book.quick.indices.contains(number - 1), let id = memories.book.quick[number - 1] else { return }
        jump(toMemory: id)
    }

    func canJumpToQuick(_ number: Int) -> Bool {
        guard let memory = memories.book[memories.book.quick[number - 1]] else { return false }
        return memoryRefusal(memory.station) == nil
    }

    /// The next (+1) or previous (-1) memory in the chosen bank that can be
    /// heard now.
    func stepMemory(_ direction: Int) {
        let next = memories.book.step(direction, from: memories.lastMemoryID, in: memories.book.choice) { memoryRefusal($0.station) == nil }
        if let next { jump(toMemory: next.id) }
    }

    /// Back to the memory after tuning away.
    func returnToMemory() {
        guard let place = memories.place, let memory = memories.current else { return }
        jump(to: memory, place: place)
    }

    private func jump(to memory: Memory, place: MemoryDesk.Place) {
        let title = memory.number > 0 ? memory.label + " " + memory.station.name : memory.station.name
        guard let mode = ListenMode(id: memory.station.mode) else { return }
        if let refusal = memoryRefusal(memory.station) {
            memories.before = nil
            memories.notice = .init(title: title, text: "Nothing changed: \(refusal).")
            return
        }
        var before = BeforeJump(channelSettings: channelSettings, displayedChannel: displayedChannel, audio: audio,
                                listenModeNote: listenModeNote, place: memories.place, startedDecoder: memories.startedDecoder)
        if isZoomed, let captureCenter { before.view = (viewport.visible, captureCenter) }
        let old = displayedSettings

        // The sound first: where the receiver goes depends on the filter.
        var sound = audio
        sound.setMode(mode)
        if let saved = memory.sound {
            if sound.digital == nil {
                let range = sound.demod.mode.bandwidthRange
                sound.demod.bandwidth = min(max(saved.filterHz, range.lowerBound), range.upperBound)
            }
            sound.demod.squelchDB = saved.squelchDB
            if let agc = AudioAGC(rawValue: saved.agc) { sound.demod.agc = agc }
        }
        // Off unless the memory has it, or the next memory would stay silent.
        sound.demod.toneSquelchHz = memory.toneSquelchHz
        audio = sound
        listenModeNote = nil

        var remarks: [String] = []
        if receiver != nil, let wanted = receiverSettings(for: memory, remarks: &remarks), wanted != channelSettings {
            let restarts = wanted[displayedChannel].sampleRate != old?.sampleRate
            channelSettings = wanted
            if restarts { restartReceiver() } else { applyReceiverSettings() }
            if displayedSettings?.centerFrequencyHz != wanted[displayedChannel].centerFrequencyHz {
                // Refused, or it only ended a self-test, which puts the
                // user's own tuning back.
                audio = before.audio
                listenModeNote = before.listenModeNote
                memories.before = nil
                memories.notice = .init(title: title, text: "Couldn't jump there: " + (errorMessage ?? "the receiver didn't retune."))
                return
            }
        }
        listen(at: memory.station.frequencyHz)
        switchDecoder(for: memory, before: &before)
        showMemory(memory)

        memories.before = before
        memories.pick = nil
        memories.openList = nil
        memories.arrive(place)
        memories.notice = .init(title: title, text: whatChanged(from: old, before: before, remarks: remarks))
        log(memory.number > 0 ? "Jumped to memory \(memory.label)" : "Jumped to a station on a list")
    }

    /// The receiver's settings for a memory: those it has now, with what
    /// the memory holds and, only when needed, another center or input.
    private func receiverSettings(for memory: Memory, remarks: inout [String]) -> [ReceiverSettings]? {
        guard let profile = activeProfile, channelSettings.indices.contains(displayedChannel) else { return nil }
        let hertz = memory.station.frequencyHz, isDual = channelSettings.count > 1
        var all = channelSettings
        func choices(at frequency: Double) -> [InputChoice] {
            InputChoices.make(profile: profile, channel: displayedChannel, isDual: isDual, frequencyHz: frequency)
        }

        if let rate = memory.sampleRate, rate != all[displayedChannel].sampleRate {
            if isRecording {
                remarks.append("The sample rate stays as it is, because changing it would end the recording.")
            } else if profile.mode(named: all[displayedChannel].modeName)?.sampleRates.supports(rate) == true {
                for index in all.indices { all[index].sampleRate = rate }
            } else {
                remarks.append("This receiver can't run at the saved \(FrequencyFormatting.sampleRate(rate)) now.")
            }
        }
        var own = all[displayedChannel]

        let inputs = choices(at: hertz)
        let present = own.inputName ?? inputs.first?.name
        if let wanted = memory.inputName, inputs.contains(where: { $0.name == wanted && $0.isAvailable }) {
            if wanted != present { own.inputName = wanted }
        } else {
            if let wanted = memory.inputName { remarks.append("The saved antenna input, \(wanted), can't be used here now.") }
            if inputs.first(where: { $0.name == present })?.isAvailable == false, let other = inputs.first(where: \.isAvailable) {
                own.inputName = other.name
            }
        }

        if let gain = memory.gain {
            if gain.receiverModel == gainModel {
                own.gain = gain.fixedDB.map { .fixed(dB: $0) } ?? .agc
                let options = gain.options.filter { Self.memoryGainOptions.contains($0.key) }
                if !options.isEmpty { own.driverOptions = (own.driverOptions ?? [:]).merging(options) { $1 } }
            } else {
                remarks.append("The saved gain is for the \(gain.receiverModel), so the gain stays as it is.")
            }
        }

        let demod = audio.demod
        let passband = demod.mode.passband(bandwidth: demod.bandwidth)
        let half = min(profile.usableBandwidth(sampleRate: own.sampleRate, modeName: own.modeName), own.sampleRate) / 2
        let input = own.inputName ?? present
        let isCovered = hertz + passband.low >= own.centerFrequencyHz - half && hertz + passband.high <= own.centerFrequencyHz + half
            && choices(at: own.centerFrequencyHz).first { $0.name == input }?.isAvailable != false
        if !isCovered {
            let offset = receiverHasCenterSpike ? Self.receiverCenterOffset(passband: passband, sampleRate: own.sampleRate) : 0
            own.centerFrequencyHz = receiverCanReach(hertz - offset) ? hertz - offset : hertz + offset
        }
        all[displayedChannel] = own
        return all
    }

    /// Stops the decoder an earlier memory started and starts this one's.
    /// One the user switched on is left alone.
    private func switchDecoder(for memory: Memory, before: inout BeforeJump) {
        let wanted = memory.decoder.flatMap(MemoryDecoder.init(rawValue:))
        if let old = memories.startedDecoder, old != wanted {
            if decoders.settings[keyPath: old.path] {
                decoders.settings[keyPath: old.path] = false
                before.turnedOff = old
            }
            memories.startedDecoder = nil
        }
        if let wanted, !decoders.settings[keyPath: wanted.path] {
            decoders.settings[keyPath: wanted.path] = true
            before.turnedOn = wanted
            memories.startedDecoder = wanted
        }
    }

    /// The saved zoom, or the present one moved along when the frequency
    /// would be off the screen.
    private func showMemory(_ memory: Memory) {
        let hertz = memory.station.frequencyHz
        guard let center = displayedSettings?.centerFrequencyHz ?? captureCenter else { return }
        let width: Double
        if let saved = memory.visibleWidthHz {
            width = saved
        } else {
            guard isZoomed, center != captureCenter || !viewport.visible.contains(hertz) else { return }
            width = viewport.visibleWidth
        }
        showZoom((hertz - width / 2) ... (hertz + width / 2), whenCenteredAt: center)
    }

    /// "The receiver retuned to 146.270 MHz, the antenna input is now …".
    private func whatChanged(from old: ReceiverSettings?, before: BeforeJump, remarks: [String]) -> String {
        var parts: [String] = []
        var receiverChanged = false
        if receiver != nil, let old, let new = displayedSettings {
            if new.centerFrequencyHz != old.centerFrequencyHz {
                parts.append("the receiver retuned to \(FrequencyFormatting.string(hertz: new.centerFrequencyHz, decimals: 3))")
            }
            if let input = new.inputName, input != old.inputName { parts.append("the antenna input is now \(input)") }
            if new.sampleRate != old.sampleRate { parts.append("the sample rate is now \(FrequencyFormatting.sampleRate(new.sampleRate))") }
            if new.gain != old.gain || new.driverOptions != old.driverOptions { parts.append("the gain is as saved") }
            receiverChanged = !parts.isEmpty
            if !receiverChanged { parts.append("only Listen moved; the receiver already covers this") }
        } else {
            parts.append("Listen moved")
        }
        if audio.demod.toneSquelchHz != before.audio.demod.toneSquelchHz {
            parts.append(audio.demod.toneSquelchHz.map { String(format: "Listen opens only on tone %.1f Hz", $0) } ?? "tone squelch is off")
        }
        if let decoder = before.turnedOff { parts.append("the \(decoder.name) decoder stopped") }
        if let decoder = before.turnedOn { parts.append("the \(decoder.name) decoder started") }
        if receiverChanged, isRecording { parts.append("the recording goes on and notes the change") }
        let sentence = parts.joined(separator: ", ")
        return ([sentence.prefix(1).uppercased() + sentence.dropFirst() + "."] + remarks).joined(separator: " ")
    }

    /// Undoes the last jump: tuning, input, gain, sound, decoders, zoom.
    /// The volume, mute and antenna power stay as they are now.
    func goBackFromMemory() {
        guard let before = memories.before else { return }
        memories.before = nil
        if receiver != nil, before.channelSettings.count == channelSettings.count, before.channelSettings != channelSettings {
            var settings = before.channelSettings
            for index in settings.indices {
                for option in Self.antennaPowerOptions {
                    let now = channelSettings[index].driverOptions?[option]
                    if now != settings[index].driverOptions?[option] { settings[index].driverOptions = (settings[index].driverOptions ?? [:]).merging([option: now ?? 0]) { $1 } }
                }
            }
            // Changing the rate would end a recording started since.
            if isRecording { for index in settings.indices { settings[index].sampleRate = channelSettings[index].sampleRate } }
            let restarts = settings[0].sampleRate != channelSettings[0].sampleRate
            channelSettings = settings
            if restarts { restartReceiver() } else { applyReceiverSettings() }
        }
        if displayedChannel != before.displayedChannel, channelSettings.indices.contains(before.displayedChannel) {
            displayedChannel = before.displayedChannel
        }
        var sound = before.audio
        sound.volume = audio.volume
        sound.muted = audio.muted
        sound.output = audio.output
        if !sound.enabled { setAudioEnabled(false) }
        audio = sound
        listenModeNote = before.listenModeNote
        if let decoder = before.turnedOn { decoders.settings[keyPath: decoder.path] = false }
        if let decoder = before.turnedOff { decoders.settings[keyPath: decoder.path] = true }
        memories.startedDecoder = before.startedDecoder
        if let view = before.view { showZoom(view.visible, whenCenteredAt: view.center) } else if isZoomed { zoomToFullSpan() }
        memories.place = before.place
        memories.notice = .init(title: "Went back", text: "Everything the jump changed is as it was.")
    }

    // MARK: Tuned away

    /// What differs from the memory now, such as "Moved 2.5 kHz up", or nil.
    var movedFromMemory: String? {
        guard audio.enabled, let memory = memories.current else { return nil }
        var parts: [String] = []
        let shift = audio.demod.vfoFrequency - memory.station.frequencyHz
        if abs(shift) >= 1 { parts.append("moved \(FrequencyFormatting.compact(hertz: abs(shift))) " + (shift > 0 ? "up" : "down")) }
        if audio.mode.id != memory.station.mode {
            parts.append("mode is \(audio.mode.name)")
        } else if let sound = memory.sound {
            if audio.digital == nil, abs(audio.demod.bandwidth - sound.filterHz) >= 1 { parts.append("filter changed") }
            if audio.demod.squelchDB != sound.squelchDB { parts.append("squelch changed") }
            if audio.demod.agc.rawValue != sound.agc { parts.append("AGC changed") }
        }
        if audio.mode == .analog(.nfm), audio.demod.toneSquelchHz != memory.toneSquelchHz { parts.append("tone squelch changed") }
        guard let first = parts.first else { return nil }
        return ([first.prefix(1).uppercased() + first.dropFirst()] + parts.dropFirst()).joined(separator: ", ")
    }

    /// Stores the present settings in the memory jumped to, in the parts it
    /// holds.
    func updateMemory() {
        guard !memories.currentIsFromList, var memory = memories.current else { return }
        settleSquelch()
        let now = memoryOfNow()
        memory.station.frequencyHz = now.station.frequencyHz
        memory.station.mode = now.station.mode
        memory.sound = now.sound
        memory.toneSquelchHz = now.toneSquelchHz
        if memory.inputName != nil, now.inputName != nil { memory.inputName = now.inputName }
        if memory.sampleRate != nil, now.sampleRate != nil { memory.sampleRate = now.sampleRate }
        if memory.gain != nil, now.gain != nil { memory.gain = now.gain }
        if memory.visibleWidthHz != nil, now.visibleWidthHz != nil { memory.visibleWidthHz = now.visibleWidthHz }
        guard let saved = memories.change({ $0.save(memory) }) else { return }
        memories.before = nil
        memories.notice = .init(title: saved.label + " " + saved.station.name, text: "Now holds \(Self.describe(saved.station)).")
        log("Updated memory \(saved.label)")
    }

    // MARK: Export

    /// The chosen bank as a CHIRP file.
    func exportedMemories() -> Data { ChirpFile.write(memories.book.memories(in: memories.book.choice).map(\.station)) }

    /// What the chosen bank is called, for the menu and the file's name.
    var memoryChoiceName: String {
        switch memories.book.choice {
        case .all: return "All Memories"
        case .none: return "No Bank"
        case .bank(let id): return memories.book.bank(id)?.name ?? "Bank"
        }
    }
}
#endif

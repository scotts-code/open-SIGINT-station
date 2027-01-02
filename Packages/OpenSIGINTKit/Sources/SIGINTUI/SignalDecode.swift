// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore
import SIGINTDecode
import SIGINTDetect
import SIGINTIdentify
import SIGINTMeasure
import SIGINTOperations

/// What the inspector's Decode button found: the modulation, the protocols
/// that fit it, and what came of running their decoders
/// (Docs/signal-decode.md).
public struct SignalDecode: Sendable, Equatable {
    public enum Stage: Sendable, Equatable {
        case idle
        case measuring
        /// The decoder running, and its place among those to run.
        case decoding(name: String, number: Int, of: Int)
        case done
        case stopped
        /// The privacy rules do not allow it; nothing was demodulated.
        case blocked([String])
        case failed(String)
    }

    /// One decoder that was run.
    public struct Attempt: Sendable, Equatable, Identifiable {
        public enum Result: Sendable {
            /// Its own check (a checksum, or error correction that fits) held.
            case confirmed
            /// Something came out, but nothing in the protocol proves it right.
            case unproven
            case nothing
        }

        /// The decoder's or recognizer's id.
        public var id: String
        public var name: String
        public var result: Result
        /// How it went, in a sentence or two.
        public var text: String
        /// What was read.
        public var lines: [String] = []
        /// Pictures read; the Decoders window shows them.
        var pictures: [DecodedMessage] = []
    }

    /// A decoder or a recognizer to run, for the protocols it reads.
    struct Step: Sendable, Equatable {
        var id: String
        var name: String
        var isRecognizer = false
        var check: EncodingMember.Check
        /// Runs over the whole box, not just the signal found in it.
        var wholeBox = false
    }

    public internal(set) var stage = Stage.idle
    public internal(set) var measurement: EncodingMeasurement?
    /// Hertz of the samples' 0 Hz, to show the signal's place.
    public internal(set) var centerHz = 0.0
    /// Best first.
    public internal(set) var matches: [EncodingMatch] = []
    /// When the modulation could not be told: what is usually found here.
    public internal(set) var usual: [EncodingMember] = []
    public internal(set) var attempts: [Attempt] = []
    /// The protocol a decoder proved.
    public internal(set) var confirmed: String?
    /// Decoders that were not run, because the measurements rule them out.
    public internal(set) var others = 0
    public internal(set) var triedOthers = false

    public init() {}

    public var isRunning: Bool {
        switch stage {
        case .measuring, .decoding: return true
        default: return false
        }
    }

    /// How far the answer goes.
    public var level: IdentityLevel {
        if confirmed != nil { return .confirmedProtocol }
        if attempts.contains(where: { $0.result == .unproven }) || !untried.isEmpty { return .probableProtocol }
        return measurement?.family == nil ? .unknown : .modulation
    }

    public var canTryOthers: Bool { (stage == .done || stage == .stopped) && confirmed == nil && others > 0 && !triedOthers }

    /// The matches worth naming: those about as good as the best. Protocols
    /// that share every measured figure stay together.
    public var probable: [EncodingMatch] {
        guard let best = matches.first, best.score >= 1 else { return [] }
        return Array(matches.prefix { $0.score > best.score - 0.6 }.prefix(6))
    }

    /// The modulation of the protocol that was proved, which outranks a measurement that differs.
    var confirmedFamily: EncodingFamily? { matches.first { $0.member.name == confirmed }?.member.family }

    /// Whether this protocol's decoder ran and found nothing.
    func readNothing(_ member: EncodingMember) -> Bool {
        attempts.contains { $0.result == .nothing && ($0.id == member.decoder || $0.id == member.recognizer) }
    }

    /// The matches still open: a decoder that read nothing speaks against its protocol.
    var untried: [EncodingMatch] { probable.filter { !readNothing($0.member) } }

    /// The modulation and its figures as a sentence, where there is one to name.
    private var measured: String {
        guard let measurement, measurement.family != nil else { return "" }
        return measurement.summary + (measurement.certainty == .probable ? " (probable). " : ". ")
    }

    /// The answer in a line or two: what was measured, then the protocol.
    public var headline: String {
        switch stage {
        case .idle: return ""
        case .measuring: return "Measuring the modulation…"
        case let .decoding(name, number, count): return count > 1 ? "Trying \(name) (\(number) of \(count))…" : "Trying \(name)…"
        case .blocked: return "Nothing is decoded here: the privacy rules do not allow it."
        case let .failed(text): return text
        case .done, .stopped: break
        }
        let stopped = stage == .stopped ? "Stopped. " : ""
        if let confirmed { return stopped + "Confirmed: \(confirmed)." }
        if let text = attempts.first(where: { $0.result == .unproven }) {
            return stopped + measured + "Probably \(text.name). Something was read, but this protocol carries no checksum to prove it."
        }
        switch untried.count {
        case 0: break
        case 1: return stopped + measured + "Probably \(untried[0].member.name), not confirmed."
        default: return stopped + measured + "Not confirmed. It fits " + Self.list(untried.map(\.member.name)) + "."
        }
        guard let measurement else { return stopped.isEmpty ? "Nothing was measured." : "Stopped." }
        guard let family = measurement.family else { return stopped + "The modulation could not be told." }
        return stopped + measured + (family == .carrier || family == .analog ? "No protocol was found." : "The exact system is unknown.")
    }

    static func list(_ names: [String]) -> String {
        names.count < 2 ? names.joined() : names.dropLast().joined(separator: ", ") + " or " + names[names.count - 1]
    }

    // MARK: Running it

    /// The signal, and what is needed to decode it.
    struct Input: Sendable {
        var samples: [Float]
        var sampleRate: Double
        /// Hertz of the samples' 0 Hz; nil when the frequency is not known.
        var center: Double?
        /// Real hertz.
        var band: ClosedRange<Double>
        /// Seconds since 1970 of the first sample, for modes sent in time slots.
        var startTime: Double?
        var noiseDensity: Double?
        /// Decoders the app offers, by id, with the names it shows.
        var decoders: [SelectionDecoder]
    }

    /// Why nothing may be demodulated in `band`; empty when it may. A band
    /// with no known frequency can't be checked, so it may not.
    static func refusals(_ input: Input, policy: PrivacyPolicy) -> [String] {
        guard input.center != nil else { return ["the RF frequency is unknown, so the blocklist cannot be checked"] }
        return policy.bandReasons(input.band.lowerBound, input.band.upperBound)
    }

    /// Measures the modulation, then runs the decoders that fit, best first,
    /// until one proves itself. Cancelling its task stops it between steps.
    static func run(_ input: Input, registry: DecoderRegistry, library: EncodingLibrary,
                    report: @Sendable (SignalDecode) -> Void = { _ in }) -> SignalDecode {
        var state = SignalDecode()
        let refusals = refusals(input, policy: registry.policy)
        guard refusals.isEmpty, let center = input.center else {
            state.stage = .blocked(refusals)
            return state
        }
        state.centerHz = center
        state.stage = .measuring
        report(state)
        let measured = EncodingAnalyzer().analyze(samples: input.samples, sampleRate: input.sampleRate,
                                                  band: input.band.lowerBound - center ... input.band.upperBound - center,
                                                  noiseDensity: input.noiseDensity)
        guard !Task.isCancelled else {
            state.stage = .stopped
            return state
        }
        state.measurement = measured
        let place = measured.band.lowerBound + center ... measured.band.upperBound + center
        state.matches = library.matches(for: measured, at: place)
        if measured.family == nil || measured.family == .unclear { state.usual = library.usual(at: place, width: measured.width) }
        let steps = state.steps(input, registry: registry)
        state.others = state.otherSteps(input, library: library, registry: registry, done: steps).count
        state.run(steps, input, registry, library, report)
        return state
    }

    /// Runs the decoders that were left out, over the whole box.
    func tryingOthers(_ input: Input, registry: DecoderRegistry, library: EncodingLibrary,
                      report: @Sendable (SignalDecode) -> Void = { _ in }) -> SignalDecode {
        var state = self
        let refusals = Self.refusals(input, policy: registry.policy)
        guard refusals.isEmpty else {
            state.stage = .blocked(refusals)
            return state
        }
        let steps = state.otherSteps(input, library: library, registry: registry, done: [])
        state.triedOthers = true
        state.run(steps, input, registry, library, report)
        if state.stage == .stopped { state.triedOthers = false }
        state.others = state.otherSteps(input, library: library, registry: registry, done: []).count
        return state
    }

    private mutating func run(_ steps: [Step], _ input: Input, _ registry: DecoderRegistry, _ library: EncodingLibrary,
                              _ report: @Sendable (SignalDecode) -> Void) {
        for (i, step) in steps.enumerated() {
            guard !Task.isCancelled else {
                stage = .stopped
                return
            }
            stage = .decoding(name: step.name, number: i + 1, of: steps.count)
            report(self)
            let (attempt, proved) = step.isRecognizer ? recognize(step, input, registry) : decode(step, input, registry, library)
            guard !Task.isCancelled else {
                stage = .stopped
                return
            }
            attempts.append(attempt)
            if attempt.result == .confirmed {
                confirmed = proved
                break
            }
        }
        stage = .done
    }

    // MARK: What to run

    /// The checks for the matching protocols, best first, each decoder once.
    private func steps(_ input: Input, registry: DecoderRegistry) -> [Step] {
        let members = matches.isEmpty ? usual : matches.map(\.member)
        var steps: [Step] = []
        for member in members {
            guard let step = Self.step(for: member, input, registry), !steps.contains(where: { $0.id == step.id }) else { continue }
            steps.append(step)
        }
        // The general two-tone decoder comes last, and also where no protocol's figures fit.
        let general = steps.firstIndex { $0.id == FSKDecoder.id }.map { steps.remove(at: $0) }
        let isTwoTone = measurement?.family == .frequencyShift && measurement?.orders == [2] && measurement?.carrierModulation == nil
        if general != nil || (isTwoTone && registry.decoders[FSKDecoder.id] != nil) {
            steps.append(general ?? Step(id: FSKDecoder.id, name: input.decoders.first { $0.id == FSKDecoder.id }?.name ?? "FSK", check: .code))
        }
        return steps
    }

    private static func step(for member: EncodingMember, _ input: Input, _ registry: DecoderRegistry) -> Step? {
        if let id = member.decoder, registry.decoders[id] != nil {
            return Step(id: id, name: input.decoders.first { $0.id == id }?.name ?? member.name, check: member.check ?? .none,
                        wholeBox: member.looksLike != nil)
        }
        if let id = member.recognizer, registry.recognizers[id] != nil {
            return Step(id: id, name: member.name, isRecognizer: true, check: .code)
        }
        return nil
    }

    /// Everything not run yet that may run on this band.
    private func otherSteps(_ input: Input, library: EncodingLibrary, registry: DecoderRegistry, done: [Step]) -> [Step] {
        let ran = Set(attempts.map(\.id) + done.map(\.id))
        var steps: [Step] = []
        for member in library.members {
            guard var step = Self.step(for: member, input, registry), !ran.contains(step.id), !steps.contains(where: { $0.id == step.id }),
                  step.isRecognizer || input.decoders.contains(where: { $0.id == step.id }) else { continue }
            // A decoder kept to its own bands only refuses elsewhere.
            let descriptor = step.isRecognizer ? registry.recognizers[step.id]?.descriptor : registry.decoders[step.id]?.descriptor
            guard let descriptor, case .allowed = registry.policy.check(descriptor, lowerHz: input.band.lowerBound, upperHz: input.band.upperBound),
                  descriptor.minimumSampleRate <= input.sampleRate else { continue }
            if member.onlyInBands == true, member.isUsual(at: input.band) == false { continue }
            step.wholeBox = true
            steps.append(step)
        }
        return steps
    }

    // MARK: One step

    /// The signal with room around it, inside the box.
    private func searched(_ input: Input, _ step: Step) -> ClosedRange<Double> {
        guard !step.wholeBox, let m = measurement, m.certainty >= .probable else { return input.band }
        let room = m.width / 4
        let low = max(m.band.lowerBound + centerHz - room, input.band.lowerBound), high = min(m.band.upperBound + centerHz + room, input.band.upperBound)
        return low < high ? low ... high : input.band
    }

    private func decode(_ step: Step, _ input: Input, _ registry: DecoderRegistry, _ library: EncodingLibrary) -> (Attempt, String?) {
        let band = searched(input, step)
        let (outcome, text) = DecodeOnce.decodeBox(
            registry: registry, decoderID: step.id, samples: input.samples, sampleRate: input.sampleRate, captureCenter: centerHz,
            lowerHz: band.lowerBound, upperHz: band.upperBound, startTime: input.startTime)
        let messages = outcome.messages
        guard !messages.isEmpty else { return (Attempt(id: step.id, name: step.name, result: .nothing, text: text), nil) }
        var lines = messages.prefix(Self.mostLines).map { String(format: "At %.1f s: ", $0.timeOffset) + $0.text }
        if messages.count > Self.mostLines { lines.append("And \(messages.count - Self.mostLines) more.") }
        // The general FSK decoder describes any two-tone signal; only a pattern names a system. Teletype is for its own decoder.
        if step.id == FSKDecoder.id {
            let isKnown = Self.system(messages) != nil, summary = messages.first { $0.fields["kind"] == "summary" }?.text
            return (Attempt(id: step.id, name: step.name, result: isKnown ? .confirmed : .nothing, text: summary ?? text, lines: lines),
                    isKnown ? proved(step, messages, library) : nil)
        }
        let proves = step.check != .none
        let pictures = messages.filter { $0.picture != nil }
        if !pictures.isEmpty { lines.append("The Pictures tab of the Decoders window shows it.") }
        return (Attempt(id: step.id, name: step.name, result: proves ? .confirmed : .unproven, text: text, lines: lines, pictures: pictures),
                proves ? proved(step, messages, library) : nil)
    }

    private static let mostLines = 20

    /// The system whose pattern the FSK decoder found in the bits.
    private static func system(_ messages: [DecodedMessage]) -> String? {
        messages.compactMap { $0.fields["protocol"] }.first { $0 != RTTYDecoder.id }
    }

    /// The protocol a decoder's messages prove. One decoder reads both APRS
    /// and other packets: a position, or an APRS channel, makes it APRS.
    private func proved(_ step: Step, _ messages: [DecodedMessage], _ library: EncodingLibrary) -> String {
        let members = library.members.filter { $0.decoder == step.id }
        var id = matches.first { $0.member.decoder == step.id }?.id
        if step.id == APRSDecoder.id {
            if messages.contains(where: { $0.fields["latitude"] != nil }) { id = "aprs" }
            if messages.allSatisfy({ $0.fields["kind"] == "packet" }) { id = "ax25-packet" }
        }
        if step.id == RadiosondeDecoder.id, let type = messages.compactMap({ $0.fields["type"] }).first { id = "radiosonde-" + type.lowercased() }
        if step.id == FSKDecoder.id { id = Self.system(messages) }
        return (members.first { $0.id == id } ?? members.first)?.name ?? step.name
    }

    private func recognize(_ step: Step, _ input: Input, _ registry: DecoderRegistry) -> (Attempt, String?) {
        let band = searched(input, step)
        let block = IQBlock(samples: input.samples, sampleRate: input.sampleRate, centerFrequency: centerHz, startIndex: 0)
        let signal = DecoderInput(block: block, lowerHz: input.band.lowerBound, upperHz: input.band.upperBound)
        let outcome = registry.recognize(step.id, in: RecognitionInput(signal: signal, centerHz: (band.lowerBound + band.upperBound) / 2,
                                                                       noiseDensity: input.noiseDensity))
        let check = RecognitionCheck(id: step.id, name: step.name, outcome: outcome)
        return (Attempt(id: step.id, name: step.name, result: check.isConfirmed ? .confirmed : .nothing, text: check.headline, lines: check.details),
                check.isConfirmed ? check.fullName : nil)
    }

    // MARK: In words

    /// "145.0500 MHz, 12.5 kHz wide, 10 dB over the noise".
    public var placeText: String? {
        guard let m = measurement, m.family != nil || m.snrDB != nil else { return nil }
        var text = String(format: "%.4f MHz, ", (centerHz + (m.band.lowerBound + m.band.upperBound) / 2) / 1e6)
            + "\(EncodingMeasurement.hertz(m.width)) wide"
        if let snr = m.snrDB { text += String(format: snr < 0 ? ", %.0f dB below the noise in that width" : ", %.0f dB over the noise", abs(snr)) }
        return text
    }

    /// "fits the number of tones, spacing and symbol rate".
    public static func reason(_ match: EncodingMatch) -> String {
        guard !match.agreeing.isEmpty else { return "same modulation" }
        let parts = match.agreeing
        return "fits the " + (parts.count < 2 ? parts[0] : parts.dropLast().joined(separator: ", ") + " and " + parts[parts.count - 1])
    }
}

#if canImport(Observation)
extension InspectorController {
    /// Works out what the signal in the box, or in the part of it now shown,
    /// is and decodes it, in this window (a live inspector takes a snapshot first).
    /// With a signal of the list picked, only that one.
    public func decode() async {
        guard !decoding.isRunning else { return }
        if source == .live { await snapshot() }
        await decode(others: false)
    }

    /// Runs the decoders that Decode left out.
    public func tryOtherDecoders() async {
        guard decoding.canTryOthers else { return }
        await decode(others: true)
    }

    public func stopDecoding() {
        decodeTask?.cancel()
    }

    private func decode(others: Bool) async {
        guard let region = extract, let station, let library = try? EncodingLibrary.bundled.get() else { return }
        let input = decodeInput(region, station.decoders), registry = station.decoders.registry, before = decoding
        decodeNumber += 1
        let number = decodeNumber
        let report: @Sendable (SignalDecode) -> Void = { [weak self] state in
            Task { @MainActor in
                guard let self, self.decodeNumber == number, self.decoding.isRunning else { return }
                self.decoding = state
            }
        }
        decoding.stage = .measuring
        let task = Task.detached(priority: .userInitiated) {
            others ? before.tryingOthers(input, registry: registry, library: library, report: report)
                : SignalDecode.run(input, registry: registry, library: library, report: report)
        }
        decodeTask = task
        let result = await task.value
        // The box may have changed meanwhile, which starts over.
        guard decodeNumber == number else { return }
        decoding = result
        let pictures = result.attempts.flatMap(\.pictures).map { m in
            DecodeLogEntry(id: 0, time: Date(timeIntervalSinceReferenceDate: region.startTime + m.timeOffset), decoderID: m.decoderID, source: title,
                           frequencyHz: m.frequencyHz, snrDB: m.snrDB, text: m.text, fields: m.fields, picture: m.picture)
        }
        if !pictures.isEmpty { station.decoders.runner.addPictures(pictures, jobID: nil) }
        station.log("Decode: " + result.headline)
    }

    private func decodeInput(_ region: ExtractedRegion, _ decoders: DecoderController) -> SignalDecode.Input {
        let half = region.bandwidth / 2
        var band = region.centerFrequency - half ... region.centerFrequency + half
        if let picked = signals.first(where: { $0.id == selectedSignalID })?.frequency {
            // Measured widths leave out the skirts.
            let room = max(0.25 * (picked.upperBound - picked.lowerBound), 100)
            let low = max(band.lowerBound, picked.lowerBound - room), high = min(band.upperBound, picked.upperBound + room)
            if low < high { band = low ... high }
        }
        return SignalDecode.Input(samples: region.samples, sampleRate: region.sampleRate, center: region.centerKnown ? region.centerFrequency : nil,
                                  band: band, startTime: region.startTime + Date.timeIntervalBetween1970AndReferenceDate,
                                  noiseDensity: region.noise?.density, decoders: decoders.selectionDecoders)
    }
}
#endif

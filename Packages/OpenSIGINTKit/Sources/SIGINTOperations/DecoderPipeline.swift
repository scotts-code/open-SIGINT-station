// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTAudio
import SIGINTCore
import SIGINTStation
import SIGINTDecode
import SIGINTDetect

/// One decoded message in the Decoders window's log.
public struct DecodeLogEntry: Identifiable, Equatable, Sendable {
    public var id: Int
    /// When the transmission started (UTC).
    public var time: Date
    public var decoderID: String
    /// The band it came from ("FT8 14.074 MHz") or the recording's name.
    public var source: String
    public var frequencyHz: Double
    public var snrDB: Double?
    public var text: String
    public var fields: [String: String]
    /// The picture, on its way to `DecoderRunner.pictures`; the log keeps none.
    public var picture: DecodedPicture?
    /// Read by a live decoder, not from a box or a recording decoded once.
    package var isLive = false

    /// When its last character was sent, as far as it is known.
    package var end: Date {
        fields["until"].flatMap(Double.init).map { Date(timeIntervalSince1970: $0) }
            ?? time.addingTimeInterval(fields["end"].flatMap(Double.init) ?? 0)
    }

    /// The source as the log shows it. Digital voice's is its own frequency, which
    /// has a column already; FT8's, FT4's and WSPR's is the band's dial frequency.
    package var shownSource: String {
        let names = [DStarDecoder.id: "D-STAR", P25Decoder.id: "P25", FusionDecoder.id: "System Fusion"]
        guard let name = names[decoderID], source.hasPrefix(name + " ") else { return source }
        return name
    }

    package init(id: Int, time: Date, decoderID: String, source: String, frequencyHz: Double, snrDB: Double? = nil, text: String,
                 fields: [String: String], picture: DecodedPicture? = nil, isLive: Bool = false) {
        self.id = id
        self.time = time
        self.decoderID = decoderID
        self.source = source
        self.frequencyHz = frequencyHz
        self.snrDB = snrDB
        self.text = text
        self.fields = fields
        self.picture = picture
        self.isLive = isLive
    }
}

/// Sample index to UTC: `referenceTime` (seconds since 1970) at
/// `referenceIndex`, counting forward at `sampleRate`.
public struct DecoderTimeBase: Equatable, Sendable {
    public var referenceIndex: Int
    public var referenceTime: Double
    public var sampleRate: Double

    public init(referenceIndex: Int, referenceTime: Double, sampleRate: Double) {
        self.referenceIndex = referenceIndex
        self.referenceTime = referenceTime
        self.sampleRate = sampleRate
    }

    public func time(ofSample index: Int) -> Double {
        referenceTime + Double(index - referenceIndex) / sampleRate
    }
}

/// Cuts one band out of a stream of capture blocks, seamlessly, through a
/// station channel (`ChannelTap`: half-band stages first, then one short
/// low-pass at the band's width), and keeps the last `keepSeconds` of it.
/// The first samples, while the filters fill, are left out; narrowband
/// sample n is at capture index `origin + n * decimation`, the filters'
/// delay taken out.
package final class NarrowbandTap {
    package let inputRate: Double
    package let offsetHz: Double
    package let bandwidthHz: Double
    package let decimation: Int
    package let outputRate: Double
    package let keepSamples: Int
    /// Input index of narrowband sample 0.
    package private(set) var origin: Int?

    private let channel: ChannelTap
    /// Taken out of the band, by frequency from the capture's center, Hz.
    package var notches: [NotchBand] = []
    private let notchFilter = NotchFilter()
    /// Input index the next samples must start at.
    package private(set) var nextInput: Int?
    /// Channel samples dropped at the start (filters filling).
    private var prime = 0
    /// Narrowband samples (interleaved) from narrowband index `outputStart`.
    package private(set) var output: [Float] = []
    package private(set) var outputStart = 0

    package init(inputRate: Double, offsetHz: Double, bandwidthHz: Double, decimation: Int, keepSeconds: Double) {
        self.inputRate = inputRate
        self.offsetHz = offsetHz
        self.bandwidthHz = bandwidthHz
        self.decimation = max(1, decimation)
        outputRate = inputRate / Double(max(1, decimation))
        keepSamples = Int(keepSeconds * outputRate)
        channel = ChannelTap(centerFrequency: offsetHz, bandwidth: bandwidthHz, decimation: self.decimation)
    }

    /// Narrowband index just past the newest output sample.
    package var outputEnd: Int { outputStart + output.count / 2 }

    /// Input index of a narrowband index.
    package func inputIndex(ofOutput n: Int) -> Int { (origin ?? 0) + n * decimation }

    /// Adds capture samples starting at `startIndex`. Returns false when
    /// they do not follow on (a gap or overlap), and the tap must be rebuilt.
    @discardableResult
    package func append(_ samples: [Float], startIndex: Int) -> Bool {
        if let nextInput, startIndex != nextInput { return false }
        nextInput = startIndex + samples.count / 2
        let block = IQBlock(samples: samples, sampleRate: inputRate, centerFrequency: 0, startIndex: startIndex)
        guard var part = channel.process(block) else { return true }
        part.samples = notchFilter.process(part.samples, sampleRate: part.sampleRate, center: offsetHz, bands: notches)
        if origin == nil {
            // Leave out the samples whose filter span reaches before the
            // first input (twice the delay covers the longest filter).
            prime = (2 * channel.delay + decimation - 1) / decimation
            origin = part.captureIndex + prime * decimation
        }
        let skip = max(0, prime - part.startIndex)
        if skip < part.count { output += part.samples[(2 * skip)...] }
        let excess = output.count / 2 - keepSamples
        if excess > 0 {
            output.removeFirst(2 * excess)
            outputStart += excess
        }
        return true
    }

    /// Narrowband samples `range` (clamped to what is held), with the
    /// narrowband index of the first one.
    package func samples(_ range: Range<Int>) -> (samples: [Float], start: Int)? {
        let lo = max(range.lowerBound, outputStart), hi = min(range.upperBound, outputEnd)
        guard hi > lo else { return nil }
        return (Array(output[(2 * (lo - outputStart)) ..< (2 * (hi - outputStart))]), lo)
    }
}

/// What the pipeline reports.
public enum DecoderPipelineEvent: Sendable {
    case decoded(jobID: String, [DecodeLogEntry])
    /// A window was decoded; `count` new messages (for the job's status
    /// line). `heard`: the kind of signal was there.
    case window(jobID: String, end: Date, count: Int, heard: Bool)
    case failed(jobID: String, String)
}

/// Runs a plan's jobs over a stream of capture blocks: every job has its
/// own narrowband tap; slotted jobs decode each UTC slot once it has been
/// heard, continuous ones decode overlapping windows and keep each packet
/// once. Not thread-safe: one caller at a time.
package final class DecoderPipeline {
    package let plan: DecoderPlan
    package let registry: DecoderRegistry
    package let centerHz: Double
    package let sampleRate: Double
    package private(set) var timeBase: DecoderTimeBase
    private var taps: [String: NarrowbandTap] = [:]
    /// Next slot start per slotted job (seconds since 1970).
    private var nextSlot: [String: Double] = [:]
    /// Continuous jobs: packets whose sync is before this time are done.
    private var acceptFrom: [String: Double] = [:]
    /// D-STAR radios repeat the header and message all through a
    /// transmission: when each was last heard, per job and content.
    private var lastHeard: [String: Double] = [:]
    /// Live text: end of the last character read, per job.
    private var readTo: [String: Double] = [:]
    /// What decoders keep from one window to the next, per job.
    private var memories: [String: DecoderMemory] = [:]
    /// Live radioteletype: the shift, and whether a new line is due, per job.
    private var teleprinter: [String: (text: RTTYText, newLine: Bool, hz: Double)] = [:]
    /// Decoders that give a live text one character at a time.
    package static let byCharacter: Set<String> = [CWDecoder.liveID, RTTYDecoder.liveID, PSK31Decoder.liveID, MFSK16Decoder.liveID]
    /// Heard again within this many seconds, it is the same transmission.
    package static let repeatSeconds = 10.0
    package static let packetRepeatSeconds = 30.0
    private var nextEntryID = 1
    /// Name used in place of the band label (a recording).
    package let sourceName: String?

    package init(plan: DecoderPlan, registry: DecoderRegistry, centerHz: Double, sampleRate: Double, timeBase: DecoderTimeBase,
         sourceName: String? = nil) {
        self.plan = plan
        self.registry = registry
        self.centerHz = centerHz
        self.sampleRate = sampleRate
        self.timeBase = timeBase
        self.sourceName = sourceName
        for job in plan.jobs {
            taps[job.id] = NarrowbandTap(inputRate: sampleRate, offsetHz: job.tapCenterHz - centerHz, bandwidthHz: job.tapBandwidthHz,
                                         decimation: job.decimation, keepSeconds: job.keepSeconds)
        }
    }

    /// Jobs taken over whole from another pipeline, with the samples they hold.
    package private(set) var kept: Set<String> = []

    /// Goes on where another pipeline for the same capture left off, after the
    /// Listen frequency or filter moved. Jobs the move does not touch (FT8) are
    /// taken over whole; live text goes on after its last character if it moved
    /// only a little. Returns the jobs that go on, by the ID of the one before.
    package func goOn(from old: DecoderPipeline) -> [String: String] {
        guard old.centerHz == centerHz, old.sampleRate == sampleRate else { return [:] }
        var out: [String: String] = [:]
        lastHeard = old.lastHeard
        for job in plan.jobs where old.plan.jobs.contains(job) {
            taps[job.id] = old.taps[job.id]
            memories[job.id] = old.memories[job.id]
            nextSlot[job.id] = old.nextSlot[job.id]
            acceptFrom[job.id] = old.acceptFrom[job.id]
            readTo[job.id] = old.readTo[job.id]
            teleprinter[job.id] = old.teleprinter[job.id]
            if old.lineEnded.contains(job.id) { lineEnded.insert(job.id) }
            kept.insert(job.id)
            out[job.id] = job.id
        }
        // The FSK decoder keeps its own place, and finds a signal again that only moved within the band.
        for job in plan.jobs where !kept.contains(job.id) && job.decoderID == FSKDecoder.liveID {
            guard let before = old.plan.jobs.first(where: { $0.decoderID == job.decoderID }) else { continue }
            memories[job.id] = old.memories[before.id]
            out[job.id] = before.id
        }
        for job in plan.jobs where !kept.contains(job.id) && Self.byCharacter.contains(job.decoderID) {
            guard let before = old.plan.jobs.first(where: { $0.decoderID == job.decoderID }), before.lowerHz < job.upperHz, job.lowerHz < before.upperHz,
                  let from = old.acceptFrom[before.id] else { continue }
            acceptFrom[job.id] = from
            readTo[job.id] = old.readTo[before.id]
            teleprinter[job.id] = old.teleprinter[before.id]
            if old.lineEnded.contains(before.id) { lineEnded.insert(job.id) }
            out[job.id] = before.id
        }
        return out
    }

    /// The job that is receiving a picture on the Listen frequency, if one is.
    package var receivingPicture: DecodeJob? {
        plan.jobs.first { $0.decoderID == SSTVDecoder.liveID && !DecoderFrequencies.isStandardSSTV($0.id) && isReceivingPicture($0.id) }
    }

    package func isReceivingPicture(_ jobID: String) -> Bool { memories[jobID].map(SSTVDecoder.isReceiving) ?? false }

    /// What every job leaves out from now on, radio frequencies.
    func setNotches(_ bands: [NotchBand]) {
        let shifted = bands.map { (band: NotchBand) -> NotchBand in NotchBand(frequency: band.frequency - centerHz, width: band.width) }
        for tap in taps.values { tap.notches = shifted }
    }

    /// Moves the time reference (for example after the sample clock has
    /// drifted from the wall clock).
    package func retime(_ timeBase: DecoderTimeBase) { self.timeBase = timeBase }

    /// Feeds capture samples. Returns nil when they do not follow on from
    /// the last ones (the caller starts a new pipeline).
    package func ingest(_ samples: [Float], startIndex: Int) -> [DecoderPipelineEvent]? {
        var events: [DecoderPipelineEvent] = []
        for job in plan.jobs {
            guard let tap = taps[job.id] else { continue }
            // The new jobs start further back than the ones taken over have read.
            let read = kept.contains(job.id) ? max(0, (tap.nextInput ?? startIndex) - startIndex) : 0
            guard read < samples.count / 2 else { continue }
            guard tap.append(read > 0 ? Array(samples[(2 * read)...]) : samples, startIndex: startIndex + read) else { return nil }
            events += decodeReady(job, tap: tap, final: false)
        }
        return events
    }

    /// Decodes what is left (the end of a recording).
    package func finish() -> [DecoderPipelineEvent] {
        for job in plan.jobs { memories[job.id, default: DecoderMemory()].isLast = true }
        return plan.jobs.flatMap { job in taps[job.id].map { decodeReady(job, tap: $0, final: true) } ?? [] }
    }

    private func time(_ tap: NarrowbandTap, _ n: Int) -> Double { timeBase.time(ofSample: tap.inputIndex(ofOutput: n)) }

    private func output(_ tap: NarrowbandTap, at t: Double) -> Int {
        Int(((t - timeBase.time(ofSample: tap.inputIndex(ofOutput: 0))) * tap.outputRate).rounded())
    }

    private func decodeReady(_ job: DecodeJob, tap: NarrowbandTap, final: Bool) -> [DecoderPipelineEvent] {
        guard tap.outputEnd > tap.outputStart else { return [] }
        let newest = time(tap, tap.outputEnd)
        let oldest = time(tap, tap.outputStart)
        var events: [DecoderPipelineEvent] = []
        switch job.timing {
        case let .slotted(period, preroll, length):
            var slot = nextSlot[job.id] ?? ((oldest + preroll) / period).rounded(.up) * period
            // Started mid-slot: take this slot anyway if most of it is held.
            if nextSlot[job.id] == nil, slot - period - preroll >= oldest - 0.15 * length { slot -= period }
            while true {
                let start = slot - preroll, end = start + length
                let complete = newest >= end
                guard complete || final else { break }
                let heldStart = max(start, oldest), heldEnd = min(end, newest)
                if heldEnd - heldStart >= 0.85 * length {
                    events += run(job, tap: tap, from: start, to: end)
                }
                slot += period
                if !complete { break }
            }
            nextSlot[job.id] = slot
        case let .continuous(longest, preamble):
            let from = acceptFrom[job.id] ?? (oldest + preamble)
            guard final || newest - from >= longest + job.every else { break }
            // A packet whose checksum is right is whole, so it need not wait
            // for later signal; `isRepeat` drops it when it is read again.
            let isProven = job.decoderID == APRSDecoder.id
            let acceptUntil = final || isProven ? Double.infinity : newest - longest
            // A character is known by the ones around it, so one missed in an
            // earlier window may turn up in a later one: go on from the last read.
            // The time of a SELCAL call varies a little from window to window:
            // take one that seems a bit early, and `isRepeat` drops it if it was listed.
            let early = job.decoderID == SELCALDecoder.id ? SELCALDecoder.jitter : 0
            let first = Self.byCharacter.contains(job.decoderID) ? readTo[job.id] ?? from : from - early
            if Self.byCharacter.contains(job.decoderID) { readTo[job.id] = first }
            events += run(job, tap: tap, from: from - preamble - job.lookback - 0.05, to: newest) { t in (t >= first || isProven) && t < acceptUntil }
            acceptFrom[job.id] = final ? newest : newest - longest
        }
        return events
    }

    /// A live radioteletype character as it prints, by the shift now in
    /// force; nil for a shift or a line end, which print nothing.
    private func teleprint(_ m: DecodedMessage, job: DecodeJob, afterPause: Bool) -> DecodedMessage? {
        guard let value = m.fields["code"].flatMap(Int.init), let baud = m.fields["baud"].flatMap(Double.init),
              let shift = m.fields["shift"].flatMap(Double.init) else { return nil }
        let format = RTTYFormat(baud: baud, shiftHz: shift)
        var state = teleprinter[job.id] ?? (RTTYText(format), false, m.frequencyHz)
        // Another signal starts with letters, on its own line.
        if abs(state.hz - m.frequencyHz) > 40 { state = (RTTYText(format), false, m.frequencyHz) }
        state.hz = m.frequencyHz
        (state.text.code, state.text.lettersAfterSpace) = (format.code, format.isAmateur)
        if afterPause { state.text.figures = false }
        defer { teleprinter[job.id] = state }
        guard let c = state.text.next(value) else { return nil }
        if c == "\n" || c == "\r" {
            state.newLine = true
            return nil
        }
        // A line does not begin with spaces.
        if state.newLine, c == " " { return nil }
        var out = m
        out.text = String(c)
        if state.newLine { out.fields["line"] = "new" }
        state.newLine = false
        return out
    }

    /// Takes back the character before it in the log's line.
    package static let backspace: Character = "\u{8}"

    /// Live PSK31 and MFSK16: whether a new line is due, per job.
    private var lineEnded: Set<String> = []

    /// A live PSK31 or MFSK16 character as it prints; nil for a line end or
    /// another control character. A backspace is passed on, for the line it
    /// takes a character from.
    private func keyboardText(_ m: DecodedMessage, job: DecodeJob) -> DecodedMessage? {
        guard let c = m.text.first else { return nil }
        if c.isNewline {
            lineEnded.insert(job.id)
            return nil
        }
        let ended = lineEnded.contains(job.id)
        // A line does not begin with spaces, and a sent line stays.
        guard c == Self.backspace || c.unicodeScalars.allSatisfy({ $0.value >= 32 && !(127 ... 159).contains($0.value) }),
              !(ended && (c == " " || c == Self.backspace)) else { return nil }
        lineEnded.remove(job.id)
        var out = m
        if ended { out.fields["line"] = "new" }
        return out
    }

    private func isRepeat(_ m: DecodedMessage, job: DecodeJob, at t: Double) -> Bool {
        if m.decoderID == APRSDecoder.id, let what = APRSDecoder.identity(m.fields) {
            // Repeaters send a packet again within seconds.
            let key = job.id + "|" + what
            if let last = lastHeard[key], abs(t - last) < Self.packetRepeatSeconds { return true }
            if lastHeard.count > 5_000 { lastHeard = lastHeard.filter { t - $0.value < 60 } }
            lastHeard[key] = t
            return false
        }
        if m.decoderID == SELCALDecoder.id {
            // A call lasts longer than this, so a second one is never this near.
            let key = job.id + "|" + m.text + "|" + String(Int((m.frequencyHz / 1_000).rounded()))
            if let last = lastHeard[key], abs(t - last) < 1.5 { return true }
            lastHeard[key] = t
            return false
        }
        guard m.decoderID == DStarDecoder.id, let kind = m.fields["kind"], kind != "data" else { return false }
        let what = kind == "header" ? [m.fields["caller"], m.fields["called"]] : [m.fields["message"]]
        let key = ([job.id, kind] + what.map { $0 ?? "" }).joined(separator: "|")
        let last = lastHeard[key]
        lastHeard[key] = t
        // A header at the start of a transmission is always news.
        if kind == "header", m.fields["late"] == nil { return false }
        return last.map { t - $0 < Self.repeatSeconds } ?? false
    }

    /// Whether the last 2 s hold the job's kind of signal, readable or not.
    private func hears(_ job: DecodeJob, tap: NarrowbandTap, to: Double) -> Bool {
        if job.decoderID == FSKDecoder.liveID { return memories[job.id].map(FSKDecoder.isFollowing) ?? false }
        guard job.decoderID == DStarDecoder.id || job.decoderID == RTTYDecoder.liveID,
              let (iq, _) = tap.samples(output(tap, at: to - 2) ..< output(tap, at: to)) else { return false }
        let block = IQBlock(samples: iq, sampleRate: tap.outputRate, centerFrequency: job.tapCenterHz, startIndex: 0)
        let input = DecoderInput(block: block, lowerHz: job.lowerHz, upperHz: job.upperHz, startTime: nil)
        return job.decoderID == RTTYDecoder.liveID ? RTTYDecoder.twoToneShift(input) != nil : DStarDecoder.hearsSignal(input)
    }

    private func run(_ job: DecodeJob, tap: NarrowbandTap, from: Double, to: Double,
                     accept: (Double) -> Bool = { _ in true }) -> [DecoderPipelineEvent] {
        guard let (iq, start) = tap.samples(output(tap, at: from) ..< output(tap, at: to)) else { return [] }
        let startTime = time(tap, start)
        let block = IQBlock(samples: iq, sampleRate: tap.outputRate, centerFrequency: job.tapCenterHz, startIndex: 0)
        // These keep their own place from window to window.
        let keepsPlace = job.decoderID == SSTVDecoder.liveID || job.decoderID == FSKDecoder.liveID
        let memory = memories[job.id] ?? DecoderMemory()
        memories[job.id] = memory
        // They go by the count of samples: the clock may be corrected in the middle of a picture or signal.
        let input = DecoderInput(block: block, lowerHz: job.lowerHz, upperHz: job.upperHz,
                                 startTime: keepsPlace ? Double(tap.inputIndex(ofOutput: start)) / sampleRate : startTime,
                                 alreadyRead: max(0, from + job.lookback - startTime), memory: memory)
        let endDate = Date(timeIntervalSince1970: to)
        switch registry.run(job.decoderID, on: input) {
        case let .decoded(messages):
            let entries: [DecodeLogEntry] = messages.compactMap { m in
                let t = startTime + m.timeOffset
                guard keepsPlace || accept(t), !isRepeat(m, job: job, at: t) else { return nil }
                var m = m
                if let length = m.fields["end"].flatMap(Double.init), Self.byCharacter.contains(m.decoderID) {
                    let last = readTo[job.id] ?? t
                    readTo[job.id] = t + length
                    if m.decoderID == RTTYDecoder.liveID {
                        guard let printed = teleprint(m, job: job, afterPause: t - last > RTTYDecoder.pause) else { return nil }
                        m = printed
                    }
                    if m.decoderID == PSK31Decoder.liveID || m.decoderID == MFSK16Decoder.liveID {
                        guard let printed = keyboardText(m, job: job) else { return nil }
                        m = printed
                    }
                }
                defer { nextEntryID += 1 }
                return DecodeLogEntry(id: nextEntryID, time: Date(timeIntervalSince1970: t), decoderID: m.decoderID,
                                      source: sourceName ?? job.label, frequencyHz: m.frequencyHz, snrDB: m.snrDB,
                                      text: m.text, fields: m.fields, picture: m.picture)
            }
            var out: [DecoderPipelineEvent] = [.window(jobID: job.id, end: endDate, count: entries.count,
                                                      heard: !entries.isEmpty || job.decoderID == CWDecoder.liveID && !messages.isEmpty
                                                          || hears(job, tap: tap, to: to))]
            if !entries.isEmpty { out.append(.decoded(jobID: job.id, entries)) }
            return out
        case let .blocked(reasons):
            return [.failed(jobID: job.id, "blocked by the privacy policy: " + reasons.joined(separator: "; "))]
        case let .unknownDecoder(id):
            return [.failed(jobID: job.id, "no decoder \(id)")]
        case let .failed(text):
            return [.failed(jobID: job.id, text)]
        }
    }
}

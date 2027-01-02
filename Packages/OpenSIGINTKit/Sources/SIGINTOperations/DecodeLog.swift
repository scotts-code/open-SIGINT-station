// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import SIGINTDecode
import SIGINTMesh

/// Putting what was decoded in the log and the other lists.
extension DecoderRunner {
    package func apply(_ events: [DecoderPipelineEvent]) {
        for event in events {
            switch event {
            case let .decoded(jobID, list) where list.first?.decoderID == ADSBDecoder.id:
                // Thousands of frames a minute: they go in the aircraft list, not the log.
                let heard = FrameLists.track(list, in: &tracker)
                station?.aircraftHeard(heard)
                aircraft = tracker.aircraft
                if let i = jobs.firstIndex(where: { $0.id == jobID }) {
                    jobs[i].total += list.count
                    jobs[i].aircraft = aircraft.count
                }
            case let .decoded(jobID, list) where list.first?.decoderID == RadiosondeDecoder.id:
                FrameLists.track(list, in: &sondes)
                balloons = sondes.sondes
                if let i = jobs.firstIndex(where: { $0.id == jobID }) {
                    jobs[i].total += list.count
                    jobs[i].balloons = balloons.count
                }
            case let .decoded(jobID, list) where list.first?.picture != nil:
                let finished = addPictures(Self.live(list), jobID: jobID)
                if let i = jobs.firstIndex(where: { $0.id == jobID }) { jobs[i].total += finished }
            case let .decoded(jobID, list):
                let listed = add(Self.live(list))
                if let i = jobs.firstIndex(where: { $0.id == jobID }) { jobs[i].total += listed }
            case let .window(jobID, end, count, heard):
                if jobID.hasPrefix(ADSBDecoder.id) {
                    tracker.forget(before: end)
                    aircraft = tracker.aircraft
                }
                if jobID.hasPrefix(RadiosondeDecoder.id) {
                    sondes.forget(before: end)
                    balloons = sondes.sondes
                }
                if let i = jobs.firstIndex(where: { $0.id == jobID }) {
                    // A signal that goes on after it was read is still being read,
                    // such as a D-STAR radio repeating its message.
                    if count > 0 || heard && jobs[i].isReading { jobs[i].lastRead = end }
                    jobs[i].lastWindow = end
                    jobs[i].lastCount = count
                    jobs[i].hearsSignal = heard
                    jobs[i].problem = nil
                    if jobID.hasPrefix(ADSBDecoder.id) { jobs[i].aircraft = aircraft.count }
                    if jobID.hasPrefix(RadiosondeDecoder.id) { jobs[i].balloons = balloons.count }
                }
            case let .failed(jobID, text):
                if let i = jobs.firstIndex(where: { $0.id == jobID }) { jobs[i].problem = text }
            }
        }
    }

    nonisolated private static func live(_ list: [DecodeLogEntry]) -> [DecodeLogEntry] {
        list.map { entry in
            var entry = entry
            entry.isLive = true
            return entry
        }
    }

    /// Adds pictures, or what has come of them since. Returns how many are
    /// finished now; those get a line in the log.
    @discardableResult
    package func addPictures(_ list: [DecodeLogEntry], jobID: String?) -> Int {
        var finished = 0
        for var entry in list {
            guard let picture = entry.picture else { continue }
            entry.picture = nil
            let key = entry.fields["picture"], mode = entry.fields["mode"] ?? ""
            if let i = pictures.lastIndex(where: { jobID != nil && $0.jobID == jobID && $0.key == key && !$0.picture.isFinished }) {
                (pictures[i].picture, pictures[i].text, pictures[i].snrDB) = (picture, entry.text, entry.snrDB)
            } else if let i = pictures.lastIndex(where: {
                // A recording that plays in a loop, or a box read twice.
                $0.source == entry.source && $0.mode == mode && $0.picture.isFinished && abs($0.time.timeIntervalSince(entry.time)) < 1
            }) {
                if picture.rows > pictures[i].picture.rows { (pictures[i].picture, pictures[i].text) = (picture, entry.text) }
                continue
            } else if jobID != nil, pictures.contains(where: { shown in
                // The bands of a standard frequency and of Listen can overlap, and both then hold the same sender.
                shown.jobID != jobID && jobs.contains { $0.id == shown.jobID } && shown.mode == mode
                    && abs(shown.frequencyHz - entry.frequencyHz) < 100
                    && abs(shown.time.timeIntervalSince(entry.time)) < SSTVModulator.duration(of: mode) ?? 0
            }) {
                continue
            } else {
                pictures.append(ReceivedPicture(id: nextID, jobID: jobID, key: key, time: entry.time, source: entry.source,
                                                frequencyHz: entry.frequencyHz, snrDB: entry.snrDB, mode: mode, text: entry.text, picture: picture))
                nextID += 1
                if pictures.count > Self.maximumPictures { pictures.removeFirst(pictures.count - Self.maximumPictures) }
            }
            if picture.isFinished {
                finished += 1
                add([entry])
            }
        }
        return finished
    }

    /// Ends pictures whose job has stopped, as far as they have come.
    func endPictures(except going: Set<String> = []) {
        for i in pictures.indices where !pictures[i].picture.isFinished && !going.contains(pictures[i].jobID ?? "") {
            pictures[i].picture.isFinished = true
            pictures[i].text = pictures[i].text.replacingOccurrences(of: "SSTV picture", with: "Part of an SSTV picture")
                .replacingOccurrences(of: " rows so far", with: " rows")
        }
    }

    /// Returns how many lines it added: repeats and pieces of a line do not count.
    @discardableResult
    package func add(_ list: [DecodeLogEntry]) -> Int {
        var list = list, added = 0
        if !settings.showUndecodedLoRa { list.removeAll { $0.fields["status"] == "undecoded" } }
        // A recording that plays in a loop brings the same signals again.
        list.removeAll(where: isListed)
        nameHashedCalls(&list)
        guard !list.isEmpty else { return 0 }
        for i in list.indices {
            if joinData(list[i]) || DigitalCallLines.join(list[i], into: &entries) { continue }
            list[i].id = nextID
            nextID += 1
            entries.append(list[i])
            added += 1
        }
        if entries.count > Self.maximumEntries { entries.removeFirst(entries.count - Self.maximumEntries) }
        for entry in list where entry.decoderID == MeshtasticSignalDecoder.id { recordNode(entry) }
        return added
    }

    /// Puts names to the stations that FT8 and FT4 messages give only as a
    /// hash, from the call signs heard so far and in this list.
    private func nameHashedCalls(_ list: inout [DecodeLogEntry]) {
        let ids = ["ft8", FT4Decoder.id]
        for entry in list where ids.contains(entry.decoderID) { heardCalls.learn(entry.fields, frequencyHz: entry.frequencyHz, time: entry.time) }
        for i in list.indices where ids.contains(list[i].decoderID) {
            var entry = list[i]
            heardCalls.name(text: &entry.text, fields: &entry.fields, frequencyHz: entry.frequencyHz, time: entry.time)
            list[i] = entry
        }
    }

    /// Adds a FreeDV transmission. Its call sign is told as soon as it is read,
    /// and its length at the end, on the same line.
    package func addListened(_ new: DecodeLogEntry) {
        let same = entries.lastIndex {
            $0.decoderID == new.decoderID && $0.source == new.source && $0.fields["callsign"] == new.fields["callsign"]
                && abs($0.time.timeIntervalSince(new.time)) < 1
        }
        guard let same else {
            add([new])
            return
        }
        // A recording that plays in a loop brings the same signals again.
        guard new.fields["seconds"] != nil, entries[same].fields["seconds"] == nil else { return }
        let id = entries[same].id
        entries[same] = new
        entries[same].id = id
    }

    /// Whether an FT8, FT4 or WSPR message, a D-STAR line or a character of live text is in the log already, at the same time.
    private func isListed(_ new: DecodeLogEntry) -> Bool {
        if DecoderPipeline.byCharacter.contains(new.decoderID) {
            return entries.contains {
                $0.decoderID == new.decoderID && ($0.source == new.source || abs($0.frequencyHz - new.frequencyHz) < 30)
                    && $0.time <= new.time && new.time < $0.end
            }
        }
        // Only live bands, whose source is their label: a box decoded twice lists its messages twice.
        if ["ft8", FT4Decoder.id, "wspr"].contains(new.decoderID), new.source.hasPrefix(new.decoderID.uppercased() + " ") {
            // Read again after a decoder was turned on or off or told to look
            // elsewhere (its label changes then), or the receiver was retuned.
            return entries.contains {
                $0.decoderID == new.decoderID && $0.source.hasPrefix(new.decoderID.uppercased() + " ")
                    // A name may have been put to a hash in its text since.
                    && ($0.fields["bits"] ?? $0.text) == (new.fields["bits"] ?? new.text)
                    && abs($0.time.timeIntervalSince(new.time)) < 5 && abs($0.frequencyHz - new.frequencyHz) < 10
            }
        }
        if new.decoderID == APRSDecoder.id {
            return entries.contains {
                $0.decoderID == new.decoderID && $0.source == new.source && $0.fields["raw"] == new.fields["raw"] && abs($0.time.timeIntervalSince(new.time)) < 0.1
            }
        }
        if new.decoderID == FSKDecoder.liveID {
            // Read again after the receiver or the searched band moved.
            let near = entries.suffix(200).filter { $0.decoderID == new.decoderID && abs($0.frequencyHz - new.frequencyHz) < 50 }
            if new.fields["kind"] == "bits" { return near.contains { $0.fields["kind"] == "bits" && $0.time <= new.time.addingTimeInterval(0.01) && new.end <= $0.end.addingTimeInterval(0.01) } }
            guard let last = near.last, near.last(where: { $0.fields["kind"] == "summary" })?.text == new.text else { return false }
            return abs(new.time.timeIntervalSince(last.end)) < 60
        }
        if new.decoderID == SELCALDecoder.id {
            // Read again after the receiver or the searched band moved.
            func isLive(_ source: String) -> Bool { source.hasPrefix("SELCAL ") }
            return entries.contains {
                $0.decoderID == new.decoderID && $0.text == new.text && ($0.source == new.source || isLive($0.source) && isLive(new.source))
                    && abs($0.time.timeIntervalSince(new.time)) < 1.5 && abs($0.frequencyHz - new.frequencyHz) < 50
            }
        }
        guard new.decoderID == DStarDecoder.id, let kind = new.fields["kind"] else { return false }
        let t = new.time.timeIntervalSince1970
        return entries.contains { old in
            guard old.decoderID == new.decoderID, old.source == new.source, old.fields["kind"] == kind else { return false }
            let start = old.time.timeIntervalSince1970
            if kind == "data" { return t >= start - 0.05 && t <= (old.fields["until"].flatMap(Double.init) ?? start) + 0.05 }
            return old.text == new.text && abs(t - start) < 0.05
        }
    }

    /// Live Morse comes a character at a time. Adds one to the line it
    /// continues; false when it starts a new one: after a pause of 3 s (15
    /// dots, if longer), or on another frequency.
    private func joinMorse(_ piece: DecodeLogEntry) -> Bool {
        // The source names the Listen frequency, which may move meanwhile.
        guard let i = entries.lastIndex(where: { $0.decoderID == piece.decoderID }),
              abs(entries[i].frequencyHz - piece.frequencyHz) < 30, entries[i].text.count < 1_000 else { return false }
        let speed = piece.fields["wpm"].flatMap(Double.init) ?? 20
        let gap = piece.time.timeIntervalSince(entries[i].end)
        guard gap >= 0, gap < max(3, 15 * 1.2 / max(speed, 1)) else { return false }
        entries[i].text += (piece.fields["word"] == "true" ? " " : "") + piece.text
        entries[i].fields["wpm"] = piece.fields["wpm"]
        entries[i].fields["until"] = String(piece.end.timeIntervalSince1970)
        entries[i].snrDB = piece.snrDB
        return true
    }

    /// Live radioteletype, PSK31 and MFSK16 also come a character at a time.
    /// A line ends where the sender ended it, or after a pause.
    private func joinTeleprint(_ piece: DecodeLogEntry) -> Bool {
        if piece.fields["line"] != "new",
           let i = entries.lastIndex(where: { $0.decoderID == piece.decoderID }),
           abs(entries[i].frequencyHz - piece.frequencyHz) < 40, entries[i].text.count < 1_000 {
            let gap = piece.time.timeIntervalSince(entries[i].end)
            // Characters may overlap a little where the sender runs fast.
            if gap > -0.05, gap < RTTYDecoder.pause {
                if piece.text.first == DecoderPipeline.backspace { _ = entries[i].text.popLast() } else { entries[i].text += piece.text }
                entries[i].fields["until"] = String(piece.end.timeIntervalSince1970)
                entries[i].snrDB = piece.snrDB
                return true
            }
        }
        return piece.text == " " || piece.text.first == DecoderPipeline.backspace
    }

    /// D-STAR slow data comes in pieces of 0.42 s. Adds a piece to the
    /// log line it continues; false when it starts a new one.
    private func joinData(_ piece: DecodeLogEntry) -> Bool {
        if piece.decoderID == CWDecoder.liveID { return joinMorse(piece) }
        if [RTTYDecoder.liveID, PSK31Decoder.liveID, MFSK16Decoder.liveID].contains(piece.decoderID) { return joinTeleprint(piece) }
        guard piece.decoderID == DStarDecoder.id, piece.fields["kind"] == "data",
              let i = entries.lastIndex(where: { $0.source == piece.source && $0.fields["kind"] == "data" }),
              entries[i].text.count < 1_000 else { return false }
        let last = entries[i].fields["until"].flatMap(Double.init) ?? entries[i].time.timeIntervalSince1970
        let gap = piece.time.timeIntervalSince1970 - last
        guard gap > 0, gap < 0.6 else { return false }
        let hex = (entries[i].fields["hex"] ?? "") + (piece.fields["hex"] ?? "")
        entries[i].fields["hex"] = hex
        entries[i].fields["until"] = String(piece.time.timeIntervalSince1970)
        entries[i].text = DStarDecoder.dataText(hex: hex)
        return true
    }

    private func recordNode(_ entry: DecodeLogEntry) {
        guard let sender = entry.fields["sender"] else { return }
        var node = meshNodes.first { $0.id == sender } ?? MeshNodeSummary(
            id: sender, firstHeard: entry.time, lastHeard: entry.time, packets: 0, frequencyHz: entry.frequencyHz)
        node.lastHeard = max(node.lastHeard, entry.time)
        node.packets += 1
        node.preset = entry.fields["preset"]
        node.frequencyHz = entry.frequencyHz
        node.hops = entry.fields["hops"].flatMap(Int.init)
        if node.hops == 0 {
            node.directPowerDBFS = entry.fields["powerDBFS"].flatMap(Double.init)
            node.directSNRDB = entry.snrDB
        }
        if let long = entry.fields["longName"] { node.longName = long }
        if let short = entry.fields["shortName"] { node.shortName = short }
        meshNodes.removeAll { $0.id == sender }
        meshNodes.insert(node, at: 0)
    }
}
#endif

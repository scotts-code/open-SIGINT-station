// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import CDSPCore
import Foundation

/// Finds SSTV pictures in a stream of tones and follows them to their end.
final class SSTVReceiver {
    static let rate = SSTVFrontEnd.rate

    /// A picture that changed.
    struct Update {
        var number: Int
        var mode: SSTVMode
        /// When the picture's first line began, in samples.
        var start: Double
        var leaderHz: Double
        var sense: Double
        var late: Bool
        var heardLines: Int
        var snrDB: Double?
        var picture: DecodedPicture
        /// The sender's clock against ours: 1e-4 is 100 ppm slow.
        var clockError: Double
    }

    /// Lowest and highest place for a tone.
    private let low: Double, high: Double
    /// Tones behind an FM demodulator: where 1900 Hz must be. nil for a sideband signal.
    private let fixedLeader: Double?

    private var samples: [Float] = []
    /// Index of the first sample held.
    private var held = 0
    private var end: Int { held + samples.count / 2 }
    /// Headers are looked for from here on, and pictures without one.
    var isReceiving: Bool { current != nil }
    private var headerFrom = 0, syncFrom = 0, syncLooked = 0
    private var current: SSTVPicture?
    /// Lines of it before the first one heard.
    private var skip = 0
    private var shownLines = 0
    private var number = 0

    init(width: Double, fm: Bool) {
        fixedLeader = fm ? SSTVTone.leader - SSTVFrontEnd.audioCenter : nil
        low = fm ? -900 : -min(5_000, width / 2)
        high = fm ? 800 : min(5_000, width / 2)
    }

    /// Adds samples; returns the pictures that changed.
    /// - Parameter isLast: no more will come.
    func add(_ new: [Float], isLast: Bool = false) -> [Update] {
        samples += new
        var out: [Update] = []
        // In steps, so that a long piece is treated like a stream.
        let step = Int(2 * Self.rate)
        var to = min(end, max(headerFrom, current?.next ?? held) + step)
        while true {
            to = min(to, end)
            let done = to >= end
            for header in headers(upTo: to) {
                finish(&out)
                number += 1
                let first = header.end + (header.mode.firstSync + header.mode.sync / 2) * Self.rate
                current = SSTVPicture(mode: header.mode, leaderHz: header.leaderHz, sense: header.sense, firstSync: first,
                                      slack: 0.012 * Self.rate, late: false, number: number)
                skip = 0
            }
            if current == nil, to - max(syncFrom, held) > Int(6 * Self.rate), to - syncLooked > Int(4 * Self.rate) || done && isLast {
                syncLooked = to
                current = pictureFromSyncs(upTo: to)
            }
            follow(upTo: to, isLast: done && isLast, &out)
            if done { break }
            to += step
        }
        // A picture may be noticed some time after it began.
        let keep = min(max(end - Int(40 * Self.rate), syncFrom), current?.next ?? end, headerFrom)
        if keep - held > Int(5 * Self.rate) {
            samples.removeFirst(2 * (keep - held))
            held = keep
        }
        return out
    }

    // MARK: Following a picture

    private func follow(upTo to: Int, isLast: Bool, _ out: inout [Update]) {
        guard let picture = current else { return }
        if picture.next < held { return drop() }
        if picture.next < to { picture.add(samples[(2 * (picture.next - held)) ..< (2 * (to - held))]) }
        let lines = picture.linesHere
        guard lines >= 4 else {
            if isLast { drop() }
            return
        }
        picture.align()
        picture.render()
        // Without line pulses there is no picture, whatever the header said.
        let silent = Double(lines - picture.lastHeard) * picture.mode.period
        let ended = lines >= picture.mode.lines || silent > 20 || isLast
        guard picture.heardLines >= Self.fewest(picture.mode) else {
            if ended { drop() }
            return
        }
        if ended { return finish(&out) }
        if picture.lastHeard > shownLines { emit(picture, lines: picture.lastHeard, &out) }
    }

    /// Lines with pulses before anything is shown.
    static func fewest(_ mode: SSTVMode) -> Int { max(6, Int(2.5 / mode.period)) }

    private func drop() {
        if let picture = current {
            headerFrom = max(headerFrom, held)
            syncFrom = max(syncFrom, picture.origin)
        }
        (current, shownLines) = (nil, 0)
    }

    private func finish(_ out: inout [Update]) {
        defer { (current, shownLines) = (nil, 0) }
        guard let picture = current, picture.linesHere >= 4 else { return }
        picture.align()
        picture.render(everything: true)
        guard picture.heardLines >= Self.fewest(picture.mode) else { return }
        picture.isFinished = true
        emit(picture, lines: picture.lastHeard, &out)
        syncFrom = Int(picture.middle(picture.lastHeard)) + picture.origin
        syncLooked = max(syncLooked, syncFrom)
    }

    private func emit(_ picture: SSTVPicture, lines: Int, _ out: inout [Update]) {
        shownLines = lines
        let start = picture.middle(skip) - (picture.mode.firstSync + picture.mode.sync / 2) * Self.rate
        out.removeAll { $0.number == picture.number }
        out.append(Update(number: picture.number, mode: picture.mode, start: start + Double(picture.origin), leaderHz: picture.leaderHz,
                          sense: picture.sense, late: picture.late, heardLines: min(picture.heardLines, lines - skip), snrDB: picture.snrDB,
                          picture: picture.image(from: skip, lines: lines), clockError: picture.period / (picture.mode.period * Self.rate) - 1))
    }

    // MARK: Header

    private struct Header {
        var mode: SSTVMode
        var leaderHz: Double
        var sense: Double
        /// Sample where the picture starts.
        var end: Double
    }

    private static let fftSize = 1_024
    private static let bin = rate / Double(fftSize)
    /// 30 ms, the length of one bit, and how often it is looked at.
    private static let bit = 360, look = 60
    private static let headerSpan = Int(0.91 * rate)

    /// Headers that end before a sample.
    private func headers(upTo to: Int) -> [Header] {
        let from = max(headerFrom, held)
        guard to - from >= Self.headerSpan + Self.bit, let fft = dsp_fft_create(Int32(Self.fftSize)) else { return [] }
        defer { dsp_fft_destroy(fft) }
        let margin = 820.0, first = Int(((low - margin) / Self.bin).rounded(.down)), bins = Int(((high + margin) / Self.bin).rounded(.up)) - first + 1
        let count = to - from, rows = (count - Self.bit) / Self.look + 1
        var power = [Float](repeating: 0, count: rows * bins)
        samples.withUnsafeBufferPointer { p in
            _ = dsp_sstv_spectra(fft, Int32(Self.fftSize), p.baseAddress! + 2 * (from - held), Int32(count), Int32(Self.bit), Int32(Self.look),
                                 Int32(first), Int32(bins), &power)
        }
        // Rows from the leader's start to the stop bit's.
        let last = rows - (122 + 9 * 6)
        guard last > 0 else { return [] }
        headerFrom = from + last * Self.look
        let a = max(0, Int(((fixedLeader.map { $0 - 60 } ?? low) / Self.bin).rounded(.up)) - first)
        let b = min(bins - 1, Int(((fixedLeader.map { $0 + 60 } ?? high) / Self.bin).rounded(.down)) - first)
        guard a < b else { return [] }
        let tones = [SSTVTone.one, SSTVTone.sync, SSTVTone.zero, SSTVTone.black, SSTVTone.leader]
        let shifts = tones.map { Int32((($0 - SSTVTone.leader) / Self.bin).rounded()) }, codes = SSTVMode.all.map { UInt8($0.code) }
        var list = [dsp_sstv_header](repeating: dsp_sstv_header(), count: 400)
        let written = dsp_sstv_headers(power, Int32(rows), Int32(bins), Int32(a), Int32(b), shifts, fixedLeader == nil ? 1 : 0, Int32(codes.count),
                                        codes, &list, 400)
        let found = list.prefix(Int(written)).compactMap { one -> (score: Double, header: Header, row: Int)? in
            guard let mode = SSTVMode.all.first(where: { $0.code == Int(one.code) }) else { return nil }
            let header = Header(mode: mode, leaderHz: (Double(first) + Double(one.bin)) * Self.bin, sense: Double(one.way),
                                end: Double(from + Int(one.row) * Self.look) + 0.91 * Self.rate)
            return (Double(one.score), header, Int(one.row))
        }
        // The best of those that overlap.
        var out: [(score: Double, header: Header, row: Int)] = []
        for one in found.sorted(by: { $0.score > $1.score }) where !out.contains(where: { abs($0.row - one.row) < 180 }) { out.append(one) }
        return out.sorted { $0.row < $1.row }.map(\.header)
    }

    // MARK: Without a header

    private func pictureFromSyncs(upTo to: Int) -> SSTVPicture? {
        let from = max(syncFrom, held, to - Int(16 * Self.rate)), count = to - from, hop = 12
        guard count > Int(6 * Self.rate) else { return nil }
        struct Candidate { var rank: Double, mode: SSTVMode, hz: Double, phase: Int }
        var found: [Candidate] = []
        // The signal in narrow bands, a value each millisecond.
        let hops = count / hop, apart = 20.0
        let lowest = fixedLeader.map { $0 + SSTVTone.sync - SSTVTone.leader } ?? low, bands = fixedLeader == nil ? Int((high - low) / apart) + 1 : 1
        var sums = [Float](repeating: 0, count: 2 * bands * hops), power = [Float](repeating: 0, count: hops)
        samples.withUnsafeBufferPointer { p in
            let base = p.baseAddress! + 2 * (from - held)
            dsp_sstv_waterfall(base, Int32(count), lowest * SSTVPicture.turn, apart * SSTVPicture.turn, Int32(bands), Int32(hop), Int32(hops), &sums)
            for h in 0 ..< hops { power[h] = Float(hop) * dsp_sstv_power(base + 2 * h * hop, Int32(hop)) }
        }
        // Sync pulses of about 5, 9 and 20 ms, in bands about as wide as they need.
        for (length, stride) in [(5, 4), (9, 2), (20, 1)] {
            let modes = SSTVMode.all.filter { abs(1_000 * $0.sync - Double(length)) < 1.6 }
            let rows = (bands + stride - 1) / stride, steps = hops - length + 1
            var values = [Float](repeating: 0, count: rows * steps)
            sums.withUnsafeBufferPointer { from in
                values.withUnsafeMutableBufferPointer { to in
                    for r in 0 ..< rows {
                        dsp_sstv_shares(from.baseAddress! + 2 * r * stride * hops, Int32(hops), power, Int32(hop), Int32(length), Int32(steps),
                                        to.baseAddress! + r * steps)
                    }
                }
            }
            for mode in modes {
                let lines = Double(steps) / (1_000 * mode.period)
                guard lines >= 7 else { continue }
                var best = [Float](repeating: 0, count: rows), second = best, phase = [Int32](repeating: 0, count: rows)
                dsp_sstv_fold(values, Int32(rows), Int32(steps), 1_000 * mode.period, Int32(2 * length), &best, &second, &phase)
                for r in 0 ..< rows where best[r] > 0.12 && second[r] < 0.8 * best[r] {
                    found.append(Candidate(rank: Double(best[r]) * lines.squareRoot(), mode: mode, hz: lowest + Double(r * stride) * apart,
                                           phase: Int(phase[r]) * hop + length * hop / 2))
                }
            }
        }
        // The strongest few, in both senses, are tried as pictures. A column of
        // one color looks like sync pulses too, but at the wrong frequency.
        var tried: [Candidate] = [], best: (quality: Double, picture: SSTVPicture)?
        for one in found.sorted(by: { $0.rank > $1.rank }) {
            guard tried.count < 6 else { break }
            if tried.contains(where: { $0.mode == one.mode && abs($0.hz - one.hz) < 0.6 / one.mode.sync && abs($0.phase - one.phase) < 120 }) { continue }
            tried.append(one)
            let senses: [Double] = fixedLeader == nil ? [1, -1] : [1]
            for sense in senses {
                guard let (picture, quality) = trial(one.mode, syncHz: one.hz, sense: sense, at: from + one.phase, to: to) else { continue }
                if quality > best?.quality ?? 0 { best = (quality, picture) }
            }
        }
        return best.flatMap { extend($0.picture, to: to) }
    }

    /// A picture of a mode with a sync pulse at a sample, if the signal fits it.
    private func trial(_ mode: SSTVMode, syncHz: Double, sense: Double, at: Int, to: Int) -> (SSTVPicture, Double)? {
        var hz = syncHz, at = Double(at)
        while Int(at - (mode.firstSync + 0.06) * Self.rate) < held + 1 { at += mode.period * Self.rate }
        for round in 0 ..< 3 {
            let leader = fixedLeader ?? hz + sense * (SSTVTone.leader - SSTVTone.sync)
            guard abs(leader) < max(-low, high) + 200 else { return nil }
            let picture = SSTVPicture(mode: mode, leaderHz: leader, sense: sense, firstSync: at, slack: 0.006 * Self.rate, late: true, number: number + 1)
            guard picture.next >= held, picture.next < to else { return nil }
            picture.add(samples[(2 * (picture.next - held)) ..< (2 * (to - held))])
            picture.align()
            let lines = picture.linesHere
            guard lines >= 5 else { return nil }
            let offset = picture.syncOffset(lines)
            // The same for either sense, so the wrong places go early.
            if round == 0, picture.pulseQuality(lines).echo > 0.5 { return nil }
            if round < 2, fixedLeader == nil, abs(offset) > 4 {
                hz += sense * offset
                continue
            }
            let steady = picture.steadiness(0 ..< lines), inside = picture.inRange(0 ..< lines), pulses = picture.pulseQuality(lines)
            let heard = Double(picture.heard(lines).filter { $0 }.count) / Double(lines)
            let clock = abs(picture.period / (mode.period * Self.rate) - 1)
            let fits = heard > 0.7 && steady > 0.55 && inside > 0.92 && pulses.echo < 0.28 && pulses.share > 0.42 * steady
            guard fits, clock < 1.2e-3 else { return nil }
            return (picture, inside * pulses.evidence)
        }
        return nil
    }

    /// The same picture from its first line that is still in memory.
    private func extend(_ found: SSTVPicture, to: Int) -> SSTVPicture? {
        let before = Double(max(syncFrom, held)) + (found.mode.firstSync + 0.08) * Self.rate
        let first = found.middle(0) + Double(found.origin)
        let lines = max(0, Int(((first - before) / found.period).rounded(.down)))
        number += 1
        let picture = SSTVPicture(mode: found.mode, leaderHz: found.leaderHz, sense: found.sense, firstSync: first - Double(lines) * found.period,
                                  slack: 0.004 * Self.rate, late: true, number: number, period: found.period)
        skip = 0
        guard picture.next >= held else { return found }
        picture.add(samples[(2 * (picture.next - held)) ..< (2 * (to - held))])
        picture.align()
        // From where the pulses go on without a longer break.
        let heard = picture.heard(picture.linesHere)
        var at = heard.count - 1, missing = 0
        var start = at
        while at >= 0 {
            if heard[at] { (start, missing) = (at, 0) } else { missing += 1 }
            if Double(missing) * picture.mode.period > 6 { break }
            at -= 1
        }
        // Marks take in lines beside them: here two in a row have to count by themselves.
        while start < heard.count - 2, min(picture.evidence(start), picture.evidence(start + 1)) < SSTVPicture.leastEvidence { start += 1 }
        skip = max(0, start)
        return picture
    }
}

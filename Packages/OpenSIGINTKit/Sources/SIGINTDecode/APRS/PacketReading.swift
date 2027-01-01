// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import CDSPCore
import Foundation

/// One way of reading a burst's tones, and what else they could have been.
final class Reading {
    /// 1 for the high tone.
    private(set) var tones: [UInt8]
    /// How narrowly each bit was decided.
    private var margins: [Float]
    private var choices: [UInt8]
    private var last: Int32 = 0
    private let look: PacketReceiver.Look, start: Double
    private let wave: OpaquePointer

    init?(_ look: PacketReceiver.Look, start: Double, bits: Int, tracker: PacketReceiver.Tracker, iq: [Float], count: Int) {
        guard let wave = PacketReceiver.wave(look) else { return nil }
        self.wave = wave
        self.look = look
        self.start = start
        tones = [UInt8](repeating: 0, count: bits)
        margins = [Float](repeating: 0, count: bits)
        choices = [UInt8](repeating: 0, count: 6 * bits)
        guard dsp_packet_follow(wave, iq, Int32(count), look.phase, PacketReceiver.follow, tracker.hold, tracker.pull, start, look.step, Int32(bits),
                                &tones, &choices, &margins, &last) >= 0 else { return nil }
    }

    deinit { dsp_packet_wave_destroy(wave) }

    /// Where these bits are.
    func samples(_ bits: Range<Int>) -> Range<Int> {
        let first = start + Double(bits.lowerBound) * look.step
        return Int(first) ..< Int(first + Double(bits.count) * look.step)
    }

    /// The signal with the swings of its carrier taken out, as this reading shows them.
    func steadied(iq: [Float], count: Int) -> [Float]? {
        var out = [Float](repeating: 0, count: 2 * count)
        guard dsp_packet_steady(wave, iq, Int32(count), look.phase, PacketReceiver.follow, start, look.step, Int32(tones.count), tones, last,
                                PacketReceiver.steadyHold, &out) == 0 else { return nil }
        return out
    }

    /// Frames in the tones as they were read.
    func frames() -> [(frame: AX25Frame, bits: Range<Int>)] { Self.frames(in: tones, 0 ..< tones.count) }

    private static func frames(in tones: [UInt8], _ part: Range<Int>) -> [(frame: AX25Frame, bits: Range<Int>)] {
        var reader = HDLCReader(), before: UInt8 = part.lowerBound > 0 ? tones[part.lowerBound - 1] : 0
        var out: [(frame: AX25Frame, bits: Range<Int>)] = []
        for k in part {
            if let (frame, place) = reader.next(tones[k] == before) {
                out.append((frame, part.lowerBound + place.lowerBound ..< part.lowerBound + place.upperBound))
            }
            before = tones[k]
        }
        return out
    }

    /// The last bit of every flag.
    private var flags: [Int] {
        var out: [Int] = [], ones = 0, before: UInt8 = 0
        for (k, tone) in tones.enumerated() {
            if tone == before { ones += 1 } else {
                if ones == 6 { out.append(k) }
                ones = 0
            }
            before = tone
        }
        return out
    }

    /// Whether three flags follow each other, as before nearly every packet and hardly ever in anything else.
    var hasFlagRun: Bool {
        let flags = flags
        return zip(flags, flags.dropFirst(2)).contains { $1 - $0 == 16 }
    }

    /// Narrow decisions tried the other way: this many on their own and in
    /// pairs, and the narrowest of them in threes.
    static let doubts = 12, threes = 7

    /// Frames that pass the check when up to three of the narrowest decisions
    /// go the other way. With that many tries the check alone no longer
    /// proves a frame: see `Repairs`.
    func repaired() -> [(frame: AX25Frame, bits: Range<Int>)] {
        // A wrong bit may look like a flag, so a frame may also reach past one.
        let flags = flags
        var out: [(frame: AX25Frame, bits: Range<Int>)] = []
        for i in flags.indices {
            for j in i + 1 ..< max(i + 1, min(flags.count, i + 3)) {
                let length = flags[j] - flags[i] - 8
                guard length >= 8 * (AX25Frame.shortest + 2), length < 9 * AX25Frame.longest else { continue }
                // From the flag's first bit; the next flag's last bit ends the frame.
                let part = max(0, flags[i] - 7) ..< flags[j] + 1
                out += repaired(part)
            }
        }
        return out
    }

    private func repaired(_ part: Range<Int>) -> [(frame: AX25Frame, bits: Range<Int>)] {
        // What each doubtful decision changes.
        let doubtful = part.sorted { margins[$0] < margins[$1] }.prefix(Self.doubts)
        var other = tones, changes: [[Int]] = []
        for bit in doubtful {
            let first = Int(dsp_packet_other(wave, choices, last, Int32(bit), Int32(tones.count), &other))
            guard first >= 0 else { continue }
            changes.append((first ... bit).filter { other[$0] != tones[$0] })
        }
        var tried = tones, out: [(frame: AX25Frame, bits: Range<Int>)] = []
        func flip(_ i: Int) { for k in changes[i] { tried[k] ^= 1 } }
        func attempt() {
            for found in Self.frames(in: tried, part) where Self.isPlausible(found.frame) { out.append(found) }
        }
        for a in changes.indices {
            flip(a)
            attempt()
            for b in changes.indices where b > a {
                flip(b)
                attempt()
                if b < Self.threes {
                    for c in b + 1 ..< max(b + 1, min(changes.count, Self.threes)) {
                        flip(c)
                        attempt()
                        flip(c)
                    }
                }
                flip(b)
            }
            flip(a)
        }
        return out
    }

    /// Text as APRS stations send it, with nothing a wrong bit easily makes.
    private static func isPlausible(_ frame: AX25Frame) -> Bool {
        frame.isUnnumberedInformation && frame.protocolID == 0xF0 && frame.information.allSatisfy { (0x1C ... 0x7F).contains($0) || $0 == 0x0D || $0 == 0x0A }
    }
}

/// Repaired frames count once two readings that differ inside the frame give
/// the very same one.
struct Repairs {
    private var seen: [(frame: AX25Frame, tones: [UInt8])] = []

    mutating func confirm(_ frame: AX25Frame, readFrom tones: [UInt8]) -> Bool {
        // The same bits may be sent as either tone.
        let changes = zip(tones, tones.dropFirst()).map { $0 ^ $1 }
        if seen.contains(where: { $0.frame == frame && $0.tones != changes }) { return true }
        if !seen.contains(where: { $0.frame == frame }) { seen.append((frame, changes)) }
        return false
    }
}

// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import CDSPCore
import Foundation

/// Removes steady whistles from demodulated audio: the beat of a carrier
/// near the station, or hum from a supply. It looks for tones that hold
/// their pitch for half a second, which speech doesn't, and puts a narrow
/// notch on each. Speech between the notches is untouched.
///
/// A whistle on the air fades, hides under speech and stops for a while. So a
/// notch stays for `holdTime` after its tone was last seen, and for
/// `memoryTime` after that the same pitch is taken out again after two
/// looks, about 0.2 s.
///
/// Not for Morse or data, where the tone is the signal, nor for music, whose
/// held notes it would take out. For listening only.
///
/// Not thread-safe: use one per task.
public final class AutomaticNotch {
    /// Tones below this are left alone: access tones (CTCSS, 67 to 254 Hz)
    /// lie there.
    public static let lowestFrequency = 280.0
    public static let mostNotches = 5
    /// Width of each notch at half power, Hz.
    static let width = 36.0
    /// Seconds a notch stays when its tone is no longer there.
    static let holdTime = 10.0
    /// Seconds a pitch is remembered once its notch is gone.
    static let memoryTime = 180.0
    /// The tones being removed now, Hz, lowest first.
    public var frequencies: [Double] { notches.filter(\.isOn).map(\.frequency).sorted() }

    /// Whether removing tones makes sense in a mode.
    public static func isUseful(in mode: DemodMode) -> Bool {
        switch mode {
        case .am, .usb, .lsb, .nfm: return true
        case .cw, .wfm: return false
        }
    }

    /// A notch on one tone, faded in and out so it doesn't click.
    struct Notch {
        var frequency: Double
        var isOn = true
        /// Looks since the tone was last there.
        var missing = 0
        /// Looks in a row that showed it.
        var seen = 0
        var mix = 0.0
        var b0 = 1.0, b1 = 0.0, a1 = 0.0, a2 = 0.0
        var s1 = 0.0, s2 = 0.0

        init(frequency: Double, rate: Double) {
            self.frequency = frequency
            tune(to: frequency, rate: rate)
        }

        mutating func tune(to frequency: Double, rate: Double) {
            self.frequency = frequency
            let w = 2 * Double.pi * frequency / rate
            let alpha = tan(Double.pi * AutomaticNotch.width / rate)
            b0 = 1 / (1 + alpha)
            b1 = -2 * cos(w) * b0
            a1 = b1
            a2 = (1 - alpha) * b0
        }

        mutating func run(_ audio: inout [Float], fade: Double) {
            for i in audio.indices {
                let x = Double(audio[i])
                let y = b0 * x + s1
                s1 = b1 * x - a1 * y + s2
                s2 = b0 * x - a2 * y
                mix = isOn ? min(mix + fade, 1) : max(mix - fade, 0)
                audio[i] = Float(x + mix * (y - x))
            }
        }
    }

    /// A tone seen in the last few looks, not yet sure to be steady.
    private struct Suspect {
        var frequency: Double
        var level: Double
        var looks: Int
        var missed = 0
    }

    private let rate: Double
    private let size: Int
    private let fft: OpaquePointer?
    private let window: [Float]
    private var recent: [Float] = []
    private var suspects: [Suspect] = []
    /// Pitches whose notches were lifted, and the looks since.
    private var remembered: [(frequency: Double, looks: Int)] = []
    private(set) var notches: [Notch] = []

    public init(audioRate: Double = 48_000) {
        rate = audioRate
        // About 6 Hz a bin: fine enough to part a whistle from speech.
        var size = 256
        while audioRate / Double(size) > 8 { size *= 2 }
        self.size = size
        fft = dsp_fft_create(Int32(size))
        let points = Double(size)
        window = (0 ..< size).map { i -> Float in Float(0.5 - 0.5 * cos(2 * Double.pi * Double(i) / points)) }
    }

    deinit { if let fft { dsp_fft_destroy(fft) } }

    /// Forgets every tone, as after a retune.
    public func reset() {
        recent.removeAll(keepingCapacity: true)
        suspects = []
        notches = []
        remembered = []
    }

    public func process(_ audio: [Float]) -> [Float] {
        guard fft != nil, !audio.isEmpty else { return audio }
        // The search hears the audio before the notches, so a tone that
        // goes away is noticed.
        recent.append(contentsOf: audio)
        var start = 0
        while recent.count - start >= size {
            look(at: start)
            start += size / 2
        }
        if start > 0 { recent.removeFirst(start) }
        guard !notches.isEmpty else { return audio }
        var out = audio
        let fade = 1 / (0.03 * rate)
        for i in notches.indices { notches[i].run(&out, fade: fade) }
        notches.removeAll { !$0.isOn && $0.mix == 0 }
        return out
    }

    /// Looks needed before a tone counts as steady, about half a second.
    private var looksNeeded: Int { max(Int((0.5 * rate / Double(size / 2)).rounded()), 3) }

    private func looks(in seconds: Double) -> Int { Int((seconds * rate / Double(size / 2)).rounded()) }

    private func lift(_ i: Int) {
        notches[i].isOn = false
        remembered.append((notches[i].frequency, 0))
    }

    private func look(at start: Int) {
        let tones = findTones(at: start)
        let binWidth = rate / Double(size)

        for i in notches.indices where notches[i].isOn {
            if let tone = tones.first(where: { abs($0.frequency - notches[i].frequency) < binWidth }) {
                notches[i].seen += 1
                // A voice gliding past the notch shows up in one look only.
                notches[i].missing = notches[i].seen > 1 ? 0 : notches[i].missing + 1
                let was = notches[i].frequency
                notches[i].tune(to: was + 0.3 * (tone.frequency - was), rate: rate)
            } else {
                notches[i].seen = 0
                notches[i].missing += 1
            }
            if notches[i].missing > looks(in: Self.holdTime) { lift(i) }
        }
        for i in remembered.indices { remembered[i].looks += 1 }
        remembered.removeAll { $0.looks > looks(in: Self.memoryTime) }

        var next: [Suspect] = []
        for var suspect in suspects {
            if let tone = tones.first(where: { abs($0.frequency - suspect.frequency) < 0.6 * binWidth && abs($0.level - suspect.level) < 8 }) {
                suspect = Suspect(frequency: tone.frequency, level: tone.level, looks: suspect.looks + 1)
                next.append(suspect)
            } else if suspect.missed == 0 {
                // One look may be spoiled by speech passing over the tone.
                suspect.missed = 1
                next.append(suspect)
            }
        }
        for tone in tones where !next.contains(where: { abs($0.frequency - tone.frequency) < 1.5 * binWidth }) {
            next.append(Suspect(frequency: tone.frequency, level: tone.level, looks: 1))
        }
        suspects = next.filter { suspect in !notches.contains { $0.isOn && abs($0.frequency - suspect.frequency) < Self.width / 2 } }
        // The strongest first, while there are notches left.
        for suspect in suspects.sorted(by: { $0.level > $1.level }) {
            let known = remembered.contains { abs($0.frequency - suspect.frequency) < binWidth }
            guard suspect.looks >= (known ? 2 : looksNeeded) else { continue }
            if notches.filter(\.isOn).count >= Self.mostNotches {
                // A notch whose tone is gone makes room for one that is here.
                guard let idle = notches.indices.filter({ notches[$0].isOn && notches[$0].missing > looksNeeded })
                    .max(by: { notches[$0].missing < notches[$1].missing }) else { break }
                lift(idle)
            }
            notches.append(Notch(frequency: suspect.frequency, rate: rate))
            suspects.removeAll { $0.frequency == suspect.frequency }
            remembered.removeAll { abs($0.frequency - suspect.frequency) < binWidth }
        }
    }

    /// Narrow peaks well above the spectrum around them.
    private func findTones(at start: Int) -> [(frequency: Double, level: Double)] {
        var work = [Float](repeating: 0, count: 2 * size)
        for i in 0 ..< size { work[2 * i] = recent[start + i] * window[i] }
        work.withUnsafeMutableBufferPointer { dsp_fft_forward(fft, $0.baseAddress, $0.baseAddress) }
        let binWidth = rate / Double(size)
        let low = Int((Self.lowestFrequency / binWidth).rounded(.up)), high = size / 2 - 32
        guard low > 2, high > low else { return [] }
        let power = (0 ..< size / 2).map { i -> Double in
            let re = Double(work[2 * i]), im = Double(work[2 * i + 1])
            return re * re + im * im
        }
        var out: [(frequency: Double, level: Double)] = []
        for i in low ..< high where power[i] > power[i - 1] && power[i] >= power[i + 1] && power[i] > 1e-9 {
            // Cheap check first: a tone falls off within three bins.
            guard power[i] > 30 * power[i - 4], power[i] > 30 * power[i + 4] else { continue }
            var around: [Double] = []
            for d in 4 ... 30 {
                if i - d > 0 { around.append(power[i - d]) }
                around.append(power[i + d])
            }
            around.sort()
            guard power[i] > 60 * around[around.count / 2] else { continue }
            // The peak of a Hann-windowed tone, from its two largest bins.
            let left = power[i - 1].squareRoot(), right = power[i + 1].squareRoot(), top = power[i].squareRoot()
            let toRight = right > left
            let ratio = (toRight ? right : left) / top
            let offset = (2 * ratio - 1) / (ratio + 1)
            out.append(((Double(i) + (toRight ? offset : -offset)) * binWidth, 10 * log10(power[i])))
        }
        return out
    }
}

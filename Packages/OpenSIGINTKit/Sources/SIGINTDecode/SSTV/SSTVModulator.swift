// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// SSTV waveforms, for test signals.
public enum SSTVModulator {
    public enum Path: Sendable, Equatable {
        case upperSideband
        case lowerSideband
        /// Tones as audio on an FM carrier with this deviation, hertz.
        case fm(deviation: Double)
    }

    /// Names of the modes there are ("Martin M1", "PD120").
    public static var modes: [String] { SSTVMode.all.map(\.name) }

    /// How long a whole picture takes, seconds; nil for an unknown mode.
    public static func duration(of mode: String) -> Double? { SSTVMode.named(mode)?.duration }

    /// Width and height of a mode's picture; nil for an unknown one.
    public static func size(of mode: String) -> (width: Int, height: Int)? { SSTVMode.named(mode).map { ($0.width, $0.height) } }

    /// The tones of a transmission: frequency and length of each.
    static func tones(_ picture: DecodedPicture, mode: SSTVMode, header: Bool, lines: Range<Int>) -> [(hz: Double, seconds: Double)] {
        var out: [(hz: Double, seconds: Double)] = []
        if header {
            out += [(SSTVTone.leader, 0.3), (SSTVTone.sync, 0.01), (SSTVTone.leader, 0.3), (SSTVTone.sync, 0.03)]
            for bit in 0 ..< 7 { out.append((mode.code >> bit & 1 == 1 ? SSTVTone.one : SSTVTone.zero, 0.03)) }
            out.append((mode.code.nonzeroBitCount % 2 == 1 ? SSTVTone.one : SSTVTone.zero, 0.03))
            out.append((SSTVTone.sync, 0.03))
        }
        func pixel(_ row: Int, _ column: Int) -> (Double, Double, Double) {
            let i = 3 * (row * picture.width + column) + picture.rgb.startIndex
            return (Double(picture.rgb[i]), Double(picture.rgb[i + 1]), Double(picture.rgb[i + 2]))
        }
        func tone(_ value: Double) -> Double { SSTVTone.black + (SSTVTone.white - SSTVTone.black) * min(max(value, 0), 255) / 255 }
        for line in lines {
            if line == lines.lowerBound, header, mode.firstSync > 0 { out.append((SSTVTone.sync, mode.sync)) }
            // What happens in a line, in order; gaps are black.
            let start = mode.firstSync > 0 ? -(mode.firstSync - mode.sync) : 0
            var parts: [(at: Double, tones: [(hz: Double, seconds: Double)])] = [(0, [(SSTVTone.sync, mode.sync)])]
            if mode.scans.contains(where: { $0.part == .chroma }) {
                parts.append((SSTVMode.chromaMark.start, [(line % 2 == 0 ? SSTVTone.black : SSTVTone.white, SSTVMode.chromaMark.length), (SSTVTone.leader, 0.0015)]))
            }
            let row = line * mode.rowsPerLine
            for scan in mode.scans {
                let each = scan.length / Double(mode.width)
                let values = (0 ..< mode.width).map { (x: Int) -> (hz: Double, seconds: Double) in
                    let (r, g, b) = pixel(row, x)
                    let value: Double
                    switch scan.part {
                    case .red: value = r
                    case .green: value = g
                    case .blue: value = b
                    case .y: value = SSTVColor.yuv(r, g, b).y
                    case .y2:
                        let p = pixel(row + 1, x)
                        value = SSTVColor.yuv(p.0, p.1, p.2).y
                    case .redMinusY, .blueMinusY, .chroma:
                        // Color is shared by two rows where only one is sent for both.
                        let other = mode.rowsPerLine == 2 || scan.part == .chroma ? pixel(row ^ 1, x) : (r, g, b)
                        let c = SSTVColor.yuv((r + other.0) / 2, (g + other.1) / 2, (b + other.2) / 2)
                        let red = scan.part == .redMinusY || (scan.part == .chroma && line % 2 == 0)
                        value = red ? c.redMinusY : c.blueMinusY
                    }
                    return (tone(value), each)
                }
                parts.append((scan.start, values))
            }
            var now = start
            for part in parts.sorted(by: { $0.at < $1.at }) {
                if part.at - now > 1e-9 { out.append((SSTVTone.black, part.at - now)) }
                out += part.tones
                now = part.at + part.tones.reduce(0) { $0 + $1.seconds }
            }
            let end = start + mode.period
            if end - now > 1e-9 { out.append((SSTVTone.black, end - now)) }
        }
        return out
    }

    /// Adds a transmission to interleaved I/Q.
    /// - Parameters:
    ///   - offsetHz: the suppressed carrier (dial frequency) or the FM carrier, from the center.
    ///   - lines: which lines to send; nil sends them all.
    ///   - header: whether the header that names the mode comes first.
    ///   - clockError: how much the sender's clock runs slow, as a fraction (1e-4 stretches time by 100 ppm).
    ///   - gain: amplitude at a time from the start of the samples.
    /// - Returns: when the last tone ends, seconds; nil for an unknown mode or a picture of another size.
    @discardableResult
    public static func add(_ picture: DecodedPicture, mode name: String, to iq: inout [Float], sampleRate: Double, offsetHz: Double,
                           path: Path, startTime: Double, header: Bool = true, lines: Range<Int>? = nil, clockError: Double = 0,
                           gain: (_ time: Double) -> Double) -> Double? {
        guard let mode = SSTVMode.named(name), picture.width == mode.width, picture.height == mode.height,
              picture.rgb.count == 3 * mode.width * mode.height else { return nil }
        let tones = tones(picture, mode: mode, header: header, lines: (lines ?? 0 ..< mode.lines).clamped(to: 0 ..< mode.lines))
        var end = startTime, i = 0, phase = 0.0, audio = 0.0
        var k = max(0, Int((startTime * sampleRate).rounded(.up)))
        let turn = 2 * Double.pi / sampleRate
        guard let first = tones.first else { return nil }
        end += first.seconds * (1 + clockError)
        while 2 * k + 1 < iq.count {
            let t = Double(k) / sampleRate
            while t >= end {
                i += 1
                guard i < tones.count else { return end }
                end += tones[i].seconds * (1 + clockError)
            }
            switch path {
            case .upperSideband: phase += (offsetHz + tones[i].hz) * turn
            case .lowerSideband: phase += (offsetHz - tones[i].hz) * turn
            case let .fm(deviation):
                audio += tones[i].hz * turn
                phase += (offsetHz + deviation * sin(audio)) * turn
            }
            if phase > Double.pi { phase -= 2 * Double.pi } else if phase < -Double.pi { phase += 2 * Double.pi }
            let a = gain(t)
            iq[2 * k] += Float(a * cos(phase))
            iq[2 * k + 1] += Float(a * sin(phase))
            k += 1
        }
        return end
    }
}

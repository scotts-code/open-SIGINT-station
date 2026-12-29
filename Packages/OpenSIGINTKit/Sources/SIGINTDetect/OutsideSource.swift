// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTMeasure

/// Tells pulses of the chosen band from the edge of a stronger pulse whose
/// carrier is outside it.
///
/// A short or coded pulse spreads over a wide band. When the band cuts off
/// its carrier, what leaks in looks like pulses with the wrong width and
/// frequency, at the regular times of a radar. The whole capture still
/// shows where they come from: at the time of the pulse the power rises
/// from its frequency, out of the band, to a stronger peak. A pulse of the
/// band's own is a peak itself, with a dip between it and any other.
struct OutsideSource {
    enum Side: Sendable { case below, above }

    /// How many times the power at the pulse the peak outside must be. The
    /// lower figure is only trusted where most pulses pass the higher one:
    /// the spectrum of a pulse a sample or two long is flat, and its noise
    /// can peak outside the band.
    static let peakRatio = 1.3, clearPeakRatio = 2.0
    static let minimumClearPeaks = 3
    /// The mean power on the way there, as a share of the power at the pulse.
    static let bridgeRatio = 0.1
    /// The peak must stand this far above the background.
    static let peakOverBackground = 10.0

    /// Band edges and pulse frequencies count from the capture's center.
    var band: ClosedRange<Double>
    var sampleRate: Double
    let fftSize: Int

    init(band: ClosedRange<Double>, sampleRate: Double) {
        self.band = band
        self.sampleRate = sampleRate
        // At least eight bins in the band; windows stay short, so that a
        // pulse fills its own.
        var n = 32
        while n < 512, (band.upperBound - band.lowerBound) * Double(n) < 8 * sampleRate { n *= 2 }
        fftSize = n
    }

    /// For each pulse, the side of the band it leaked in from, or nil when
    /// it belongs in the band. `offset` is the capture's center frequency.
    func sides(of pulses: [PulseDescriptor], samples: [Float], offset: Double) -> [Side?] {
        let peaks = peaks(of: pulses, samples: samples, offset: offset)
        func trusted(_ side: Side) -> Bool {
            let all = peaks.compactMap { $0 }.filter { $0.side == side }
            let clear = all.filter { $0.ratio >= Self.clearPeakRatio }.count
            return clear >= Self.minimumClearPeaks && 2 * clear >= all.count
        }
        let below = trusted(.below), above = trusted(.above)
        return zip(pulses, peaks).map { pulse, peak in
            // The band's filter lets a little through from just past its edge.
            let frequency = pulse.frequency - offset
            if frequency < band.lowerBound { return .below }
            if frequency > band.upperBound { return .above }
            guard let peak, peak.side == .below ? below : above else { return nil }
            return peak.side
        }
    }

    private struct Peak {
        var side: Side
        /// Its power, as a multiple of the power at the pulse.
        var ratio: Double
    }

    private func peaks(of pulses: [PulseDescriptor], samples: [Float], offset: Double) -> [Peak?] {
        let n = fftSize, count = samples.count / 2
        guard count >= 3 * n, !pulses.isEmpty else { return pulses.map { _ in nil } }
        var result: [Peak?] = []
        result.reserveCapacity(pulses.count)
        // In parts, so that many pulses don't take much memory at once.
        for part in stride(from: 0, to: pulses.count, by: 4096).map({ pulses[$0 ..< min($0 + 4096, pulses.count)] }) {
            // Three windows for each pulse: around it, before and after.
            var windows: [Float] = []
            windows.reserveCapacity(6 * n * part.count)
            for p in part {
                let middle = Int((p.timeOfArrival + p.pulseWidth / 2) * sampleRate)
                for shift in [0, -n, n] {
                    let start = min(max(0, middle - n / 2 + shift), count - n)
                    windows += samples[(2 * start) ..< (2 * (start + n))]
                }
            }
            guard let s = Spectrogram(samples: windows, sampleRate: sampleRate, fftSize: n, hop: n, startTime: 0) else {
                result += part.map { _ in nil }
                continue
            }
            for (i, p) in part.enumerated() { result.append(peak(at: p.frequency - offset, in: s, frame: 3 * i)) }
        }
        return result
    }

    private func peak(at frequency: Double, in s: Spectrogram, frame: Int) -> Peak? {
        let n = fftSize
        guard frame + 2 < s.frames else { return nil }
        // What the pulse added to the quieter of its two neighbors.
        var added = [Double](repeating: 0, count: n), background = 0.0
        for k in 0 ..< n {
            let quiet = Double(min(s[frame + 1, k], s[frame + 2, k]))
            added[k] = max(0, Double(s[frame, k]) - quiet)
            background += quiet / Double(n)
        }
        func bin(_ f: Double) -> Int { min(n - 1, max(0, Int((f / s.binWidth).rounded()) + n / 2)) }
        func level(_ k: Int) -> Double {
            let bins = max(0, k - 1) ... min(n - 1, k + 1)
            return added[bins].reduce(0, +) / Double(bins.count)
        }
        let here = bin(frequency), low = bin(band.lowerBound), high = bin(band.upperBound)
        let outside = (0 ..< n).filter { $0 < low || $0 > high }
        guard let peak = outside.max(by: { level($0) < level($1) }) else { return nil }
        // A coded pulse has several peaks: its own is the strongest in the
        // band on the way to the one outside.
        let inside = min(max(here, low), high)
        let own = (peak < low ? low ... inside : inside ... high).map(level).max() ?? level(here)
        let top = level(peak)
        guard top >= Self.peakRatio * own, top >= Self.peakOverBackground * background else { return nil }
        let way = here < peak ? here ... peak : peak ... here
        // The peak itself is on the way, and must not make up for a dip.
        let dip = way.filter { abs($0 - peak) > 2 && abs($0 - here) > 1 }
        let bridge = dip.reduce(0) { $0 + added[$1] } / Double(max(dip.count, 1))
        guard dip.isEmpty || bridge >= Self.bridgeRatio * own else { return nil }
        return Peak(side: peak < low ? .below : .above, ratio: top / max(own, 1e-300))
    }
}

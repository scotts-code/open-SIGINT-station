// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import SIGINTMeasure

public extension RepeatFinding {
    /// Neighbouring repeats at least this alike count as copies.
    private static let copies = 0.7

    /// Whether the burst was followed to its first and last whole sweep.
    /// Otherwise its ends are only where it rose out of the noise.
    private var endsAreExact: Bool {
        sweep != nil && !startIsLimit && !endIsLimit && abs(count - count.rounded()) < 0.01
    }

    /// The find as identification takes it, or nil when it is not a sweep.
    /// `center` is the frequency of the samples' 0 Hz; `findings` are all
    /// those of the same samples, for the pause to the nearest burst on the
    /// same frequencies.
    func sweepMeasurement(center: Double, among findings: [RepeatFinding] = []) -> RepeatingSweepMeasurement? {
        guard let sweep, period.value > 0 else { return nil }
        // The edges are known to a line or two of the sum, and fading cuts
        // into them.
        let spanError = max(2 / period.value, 0.02 * width)
        let rate = 1 / period.value
        let burst = MeasuredValue(duration, uncertainty: period.value / 2, unit: .seconds,
                                  bound: startIsLimit || endIsLimit ? .atLeast : .estimate)
        var out = RepeatingSweepMeasurement(
            centerFrequency: .measured(MeasuredValue(center + (lowerHz + upperHz) / 2, uncertainty: spanError, unit: .hertz)),
            span: .measured(MeasuredValue(width, uncertainty: spanError, unit: .hertz)),
            repetitionFrequency: .measured(MeasuredValue(rate, uncertainty: period.standardUncertainty * rate * rate, unit: .hertz)),
            direction: sweep.rate.value > 0 ? .up : .down,
            burstDuration: .measured(burst),
            duty: .measured(MeasuredValue(sweep.duty, uncertainty: 0.05, unit: .ratio)),
            repeatsIdentical: similarity >= Self.copies ? true : nil,
            delayedCopies: sweep.arrivals.count > 1 ? true : nil)
        if let pause = pause(among: findings) { out.pause = .measured(pause) }
        return out
    }

    /// Silence between this burst and its neighbours on the same frequencies.
    /// Nil when there are none, or an end was cut off.
    ///
    /// When the first path of one burst is too weak to see, that burst seems
    /// to begin late, which lengthens the pause before it and shortens the
    /// one after it by the same amount. So bursts sent in a row, with nearly
    /// equal pauses, give their average, and the scatter gives its error.
    private func pause(among findings: [RepeatFinding]) -> MeasuredValue? {
        let others = findings.filter { $0.sweep != nil && $0.lowerHz < upperHz && $0.upperHz > lowerHz }
        let before = others.filter { $0.end <= start }.sorted { $0.end > $1.end }
        let after = others.filter { $0.start >= end }.sorted { $0.start < $1.start }
        let earlier = Self.gaps(along: [self] + before) { Self.gap(from: $1, to: $0) }
        let later = Self.gaps(along: [self] + after) { Self.gap(from: $0, to: $1) }
        guard let nearest = [earlier.first, later.first].compactMap({ $0 }).min(by: { $0.value < $1.value }) else { return nil }
        guard nearest.standardUncertainty <= Self.pauseError else { return nearest }

        func alike(_ gap: MeasuredValue) -> Bool {
            gap.standardUncertainty <= Self.pauseError && abs(gap.value - nearest.value) <= 0.1 * nearest.value
        }
        let row = (earlier.prefix(while: alike) + later.prefix(while: alike)).map(\.value)
        guard row.count > 1 else { return nearest }
        let n = Double(row.count)
        let mean = row.reduce(0, +) / n
        let variance = row.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / (n - 1)
        return MeasuredValue(mean, uncertainty: max(Self.pauseError, (variance / n).squareRoot()), unit: .seconds)
    }

    /// One pause between two bursts followed to whole sweeps, in seconds.
    /// Paths through the ionosphere come and go between bursts; real bursts
    /// of one radar scattered by 1.2 ms.
    private static let pauseError = 0.0015

    /// The pauses between neighbours in a list of bursts, up to the first
    /// pair that gives none.
    private static func gaps(along bursts: [RepeatFinding],
                             _ gap: (RepeatFinding, RepeatFinding) -> MeasuredValue?) -> [MeasuredValue] {
        var out: [MeasuredValue] = []
        for (one, next) in zip(bursts, bursts.dropFirst()) {
            guard let value = gap(one, next) else { break }
            out.append(value)
        }
        return out
    }

    private static func gap(from earlier: RepeatFinding, to later: RepeatFinding) -> MeasuredValue? {
        guard !earlier.endIsLimit, !later.startIsLimit, later.start > earlier.end else { return nil }
        let error = earlier.endsAreExact && later.endsAreExact ? pauseError : max(earlier.period.value, later.period.value)
        return MeasuredValue(later.start - earlier.end, uncertainty: error, unit: .seconds)
    }
}

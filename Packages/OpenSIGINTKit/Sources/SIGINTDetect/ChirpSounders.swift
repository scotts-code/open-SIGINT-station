// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// One sweep heard, with its time, as kept in the chirp log.
public struct ChirpSighting: Codable, Sendable, Equatable, Identifiable {
    /// When the sweep, carried back in a straight line, was at 0 Hz
    /// (seconds since 1970). Good to about 0.1 s live: the Mac's clock and
    /// the USB delay, not the measurement, set the limit.
    public var zeroTime: Double
    public var rate: Double
    public var lowestHz: Double
    public var highestHz: Double
    public var lowestIsLimit: Bool
    public var highestIsLimit: Bool
    public var snrDB: Double
    public var score: Double

    public init(zeroTime: Double, rate: Double, lowestHz: Double, highestHz: Double, lowestIsLimit: Bool, highestIsLimit: Bool,
                snrDB: Double, score: Double) {
        self.zeroTime = zeroTime
        self.rate = rate
        self.lowestHz = lowestHz
        self.highestHz = highestHz
        self.lowestIsLimit = lowestIsLimit
        self.highestIsLimit = highestIsLimit
        self.snrDB = snrDB
        self.score = score
    }

    /// `time(sample)` gives seconds since 1970 of an input sample.
    public init(_ detection: ChirpDetection, sampleRate: Double, time: (Double) -> Double) {
        self.init(zeroTime: time(detection.zeroFrequencySample(sampleRate: sampleRate)), rate: detection.rate,
                  lowestHz: detection.lowestHz, highestHz: detection.highestHz, lowestIsLimit: detection.lowestIsLimit,
                  highestIsLimit: detection.highestIsLimit, snrDB: detection.snrDB, score: detection.score)
    }

    public var id: String { "\(zeroTime)/\(rate)" }

    /// When the sweep passed a frequency, seconds since 1970.
    public func time(atHz frequency: Double) -> Double { zeroTime + frequency / rate }
    /// When it was first heard.
    public var firstHeard: Double { time(atHz: lowestHz) }
}

/// A stretch of time the finder was listening, and where.
public struct ChirpListening: Codable, Sendable, Equatable {
    public var start: Double
    public var end: Double
    public var lowHz: Double
    public var highHz: Double

    public init(start: Double, end: Double, lowHz: Double, highHz: Double) {
        self.start = start
        self.end = end
        self.lowHz = lowHz
        self.highHz = highHz
    }
}

/// A transmitter inferred from sweeps that repeat on a schedule.
public struct ChirpSounder: Sendable, Equatable, Identifiable {
    public var rate: Double
    /// Minutes between sweeps; nil after a single sighting.
    public var repeatMinutes: Int?
    /// Seconds into the repeat interval (counted from the hour) at which the
    /// sweep would pass 0 Hz; into the hour when the interval isn't known.
    public var offsetSeconds: Double
    /// Oldest first.
    public var sightings: [ChirpSighting]
    /// Sweeps that should have crossed the capture while the finder was
    /// listening, from the first sighting to the last.
    public var chances: Int

    public var id: String { String(format: "%.0f/%d/%.1f", rate, repeatMinutes ?? 0, offsetSeconds) }

    /// The next time after `now` the sweep passes a frequency.
    public func next(atHz frequency: Double, after now: Double) -> Double? {
        guard let repeatMinutes, let last = sightings.last else { return nil }
        let period = Double(repeatMinutes) * 60
        let passed = last.time(atHz: frequency)
        return passed + max(1, ((now - passed) / period).rounded(.up)) * period
    }
}

/// Sorts sightings into sounders by sweep rate and schedule.
///
/// Sounders repeat after a whole number of minutes that divides the hour, so
/// sweeps of one sounder share their second of the minute. Sweeps that do
/// are split into the fewest schedules that leave the fewest unexplained
/// silences while the finder was listening.
public enum ChirpSchedule {
    public static let repeatChoices = [1, 2, 3, 4, 5, 6, 10, 12, 15, 20, 30, 60]
    /// Sweeps this close in rate are one kind.
    static let rateTolerance = 0.003
    /// Largest step between neighboring seconds of the minute in one group.
    static let secondTolerance = 0.25
    /// What one more schedule costs, in missed sweeps.
    static let scheduleCost = 3
    /// Most a single silence can cost: propagation closes for hours.
    static let gapLimit = 3

    public static func sounders(_ sightings: [ChirpSighting], listening: [ChirpListening]) -> [ChirpSounder] {
        var result: [ChirpSounder] = []
        for sameRate in groups(sightings.sorted { $0.rate < $1.rate }, joined: { $1.rate / $0.rate - 1 <= rateTolerance }) {
            for (group, second) in bySecond(sameRate) {
                result += schedules(group, second: second, listening: listening)
            }
        }
        return result.sorted { ($0.sightings.last?.zeroTime ?? 0) > ($1.sightings.last?.zeroTime ?? 0) }
    }

    private static func groups(_ sorted: [ChirpSighting], joined: (ChirpSighting, ChirpSighting) -> Bool) -> [[ChirpSighting]] {
        var out: [[ChirpSighting]] = []
        for s in sorted {
            if let last = out.last?.last, joined(last, s) { out[out.count - 1].append(s) } else { out.append([s]) }
        }
        return out
    }

    static func secondOfMinute(_ time: Double) -> Double { time - (time / 60).rounded(.down) * 60 }

    /// Groups by second of the minute, going around the minute's end.
    private static func bySecond(_ list: [ChirpSighting]) -> [(group: [ChirpSighting], second: Double)] {
        let sorted = list.sorted { secondOfMinute($0.zeroTime) < secondOfMinute($1.zeroTime) }
        var parts = groups(sorted) { secondOfMinute($1.zeroTime) - secondOfMinute($0.zeroTime) <= secondTolerance }
        if parts.count > 1, let first = parts.first?.first, let last = parts.last?.last,
           secondOfMinute(first.zeroTime) + 60 - secondOfMinute(last.zeroTime) <= secondTolerance {
            parts[0] = parts.removeLast() + parts[0]
        }
        return parts.map { group in
            // Average about the first, so 59.9 and 0.1 don't average to 30.
            let base = secondOfMinute(group[0].zeroTime)
            let mean = group.reduce(0.0) { sum, s in
                let d = secondOfMinute(s.zeroTime) - base
                return sum + d - (d / 60).rounded() * 60
            } / Double(group.count)
            return (group.sorted { $0.zeroTime < $1.zeroTime }, secondOfMinute(base + mean))
        }
    }

    private static func schedules(_ group: [ChirpSighting], second: Double, listening: [ChirpListening]) -> [ChirpSounder] {
        func minute(_ s: ChirpSighting) -> Int { Int(((s.zeroTime - second) / 60).rounded()) }
        var best: (cost: Int, period: Int)?
        for period in repeatChoices {
            let classes = Dictionary(grouping: group) { minute($0) % period }
            var cost = classes.count * scheduleCost
            for members in classes.values {
                let minutes = members.map(minute)
                for (a, b) in zip(minutes, minutes.dropFirst()) where b - a > period {
                    var missed = 0, at = a + period
                    while at < b, missed < gapLimit {
                        if heardThen(Double(at) * 60 + second, like: members[0], listening) { missed += 1 }
                        at += period
                    }
                    cost += missed
                }
            }
            // On a tie the longer interval claims less.
            if best.map({ cost <= $0.cost }) ?? true { best = (cost, period) }
        }
        guard let period = best?.period else { return [] }
        return Dictionary(grouping: group) { minute($0) % period }.values.map { members in
            let minutes = members.map(minute)
            guard let first = minutes.first, let last = minutes.last, last > first else {
                return ChirpSounder(rate: members[0].rate, repeatMinutes: nil, offsetSeconds: Double(minutes[0] % 60) * 60 + second,
                                    sightings: members, chances: members.count)
            }
            // A sighting is a chance too, even if the listening log has a hole there.
            let heard = Set(minutes)
            let chances = stride(from: first, through: last, by: period).reduce(0) { count, at in
                count + (heard.contains(at) || heardThen(Double(at) * 60 + second, like: members[0], listening) ? 1 : 0)
            }
            let rates = members.map(\.rate).sorted()
            return ChirpSounder(rate: rates[rates.count / 2], repeatMinutes: period,
                                offsetSeconds: Double(first % period) * 60 + second, sightings: members, chances: chances)
        }
    }

    /// Whether the finder was listening when a sweep of this rate with this
    /// zero-frequency time crossed the middle of its capture.
    private static func heardThen(_ zeroTime: Double, like sighting: ChirpSighting, _ listening: [ChirpListening]) -> Bool {
        listening.contains { l in
            let t = zeroTime + (l.lowHz + l.highHz) / 2 / sighting.rate
            return t >= l.start && t <= l.end
        }
    }
}

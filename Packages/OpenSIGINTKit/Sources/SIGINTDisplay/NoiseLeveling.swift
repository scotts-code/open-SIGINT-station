// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

/// Evens out the noise floor of a waterfall. Filters, receiver spurs and
/// steady carriers make some frequencies brighter than others for the whole
/// picture, and that uses up the colors a faint burst needs. Taking each
/// frequency's own usual level away leaves what changes with time.
///
/// It changes a picture only, never what is measured. What stays on for
/// more than about three quarters of the picture is taken for background
/// and fades, a steady carrier included.
public enum NoiseLeveling {
    /// Fewer lines than this don't tell the background from chance.
    public static let fewestLines = 16

    /// `lines` in decibels, one array for each moment and one value for each
    /// frequency; the same shape comes back. The whole picture keeps its
    /// usual level, so its colors still fit. Values that aren't finite, or
    /// at -299 dB and below (cells with no data), stay as they are. Lines of
    /// uneven length and pictures under `fewestLines` come back unchanged.
    public static func leveled(_ lines: [[Float]]) -> [[Float]] {
        guard let excess = excess(lines) else { return lines }
        return lines.map { take(excess, from: $0) }
    }

    /// `lines` are a closer view of a part of another picture, `part` of its
    /// width: levels them by the background of the whole picture, so a burst
    /// that fills the closer view doesn't count as background.
    public static func leveled(_ lines: [[Float]], by whole: [[Float]], part: ClosedRange<Double>) -> [[Float]] {
        guard let excess = excess(whole), let count = lines.first?.count, count > 0 else { return lines }
        let span = part.upperBound - part.lowerBound
        let here = (0 ..< count).map { i -> Float in
            let place = (part.lowerBound + (Double(i) + 0.5) / Double(count) * span) * Double(excess.count) - 0.5
            let low = min(max(Int(place.rounded(.down)), 0), excess.count - 1), high = min(low + 1, excess.count - 1)
            let weight = Float(min(max(place - Double(low), 0), 1))
            return excess[low] * (1 - weight) + excess[high] * weight
        }
        return lines.map { $0.count == count ? take(here, from: $0) : $0 }
    }

    private static func hasData(_ v: Float) -> Bool { v.isFinite && v > -299 }

    private static func take(_ excess: [Float], from line: [Float]) -> [Float] {
        var out = line
        for i in line.indices where excess[i].isFinite && hasData(line[i]) { out[i] = line[i] - excess[i] }
        return out
    }

    /// How far each frequency's usual level is above the picture's.
    private static func excess(_ lines: [[Float]]) -> [Float]? {
        guard lines.count >= fewestLines, let count = lines.first?.count, count > 0,
              lines.allSatisfy({ $0.count == count }) else { return nil }
        // The lower quartile: a burst may fill most of the picture's height
        // before it counts as background.
        var usual = [Float](repeating: 0, count: count)
        var known: [Float] = []
        known.reserveCapacity(count)
        var column: [Float] = []
        column.reserveCapacity(lines.count)
        for i in 0 ..< count {
            column.removeAll(keepingCapacity: true)
            for line in lines where hasData(line[i]) { column.append(line[i]) }
            guard column.count >= fewestLines else { usual[i] = .nan; continue }
            column.sort()
            usual[i] = column[column.count / 4]
            known.append(usual[i])
        }
        guard !known.isEmpty else { return nil }
        known.sort()
        let overall = known[known.count / 2]
        return usual.map { $0 - overall }
    }
}

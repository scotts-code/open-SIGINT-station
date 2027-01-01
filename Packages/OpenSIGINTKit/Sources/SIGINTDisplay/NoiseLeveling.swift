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
        guard lines.count >= fewestLines, let count = lines.first?.count, count > 0,
              lines.allSatisfy({ $0.count == count }) else { return lines }
        func hasData(_ v: Float) -> Bool { v.isFinite && v > -299 }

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
        guard !known.isEmpty else { return lines }
        known.sort()
        let overall = known[known.count / 2]
        return lines.map { line in
            var out = line
            for i in 0 ..< count where usual[i].isFinite && hasData(line[i]) { out[i] = line[i] - usual[i] + overall }
            return out
        }
    }
}

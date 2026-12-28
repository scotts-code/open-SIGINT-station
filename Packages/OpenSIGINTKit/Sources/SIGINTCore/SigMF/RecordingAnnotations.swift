// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// One SigMF annotation, reduced to what the waterfall draws.
public struct RecordingAnnotation: Equatable, Sendable {
    public var sampleStart: Int
    /// Samples covered; nil means to the end of the recording.
    public var sampleCount: Int?
    public var lowerFrequency: Double?
    public var upperFrequency: Double?
    /// `core:label`, else the first line of `core:comment`, else the
    /// generator, so every box has something to say.
    public var label: String?
    public var comment: String?

    public init(sampleStart: Int, sampleCount: Int?, lowerFrequency: Double? = nil, upperFrequency: Double? = nil,
                label: String? = nil, comment: String? = nil) {
        self.sampleStart = sampleStart
        self.sampleCount = sampleCount
        self.lowerFrequency = lowerFrequency
        self.upperFrequency = upperFrequency
        self.label = label
        self.comment = comment
    }

    /// Samples covered, with an open end taken as `end`.
    public func range(end: Int) -> Range<Int> {
        let stop = sampleCount.map { sampleStart + max($0, 1) } ?? max(end, sampleStart + 1)
        return sampleStart ..< stop
    }
}

extension RecordingAnnotation {
    /// What a hover tag says: the label, the whole comment with readable
    /// numbers (one clause a line) and the frequency edges.
    public var hoverText: String {
        var lines: [String] = []
        if let label { lines.append(label) }
        if let comment, comment != label {
            let readable = FrequencyFormatting.readable(comment)
            for clause in readable.components(separatedBy: "; ") {
                for line in clause.components(separatedBy: "\n") {
                    let trimmed = line.trimmingCharacters(in: .whitespaces)
                    if !trimmed.isEmpty { lines.append(trimmed) }
                }
            }
        }
        if let lowerFrequency, let upperFrequency {
            lines.append(FrequencyFormatting.string(hertz: lowerFrequency, decimals: 3) + " – "
                + FrequencyFormatting.string(hertz: upperFrequency, decimals: 3))
        }
        return lines.joined(separator: "\n")
    }
}

/// A recording's annotations, sorted by start, for fast lookup by sample.
public struct RecordingAnnotations: Sendable {
    public let items: [RecordingAnnotation]
    /// Length of the recording, for annotations with no sample count.
    public let sampleCount: Int
    /// Longest annotation, so a lookup knows how far back to search.
    private let longest: Int

    public init(_ items: [RecordingAnnotation], sampleCount: Int) {
        self.items = items.sorted { $0.sampleStart < $1.sampleStart }
        self.sampleCount = sampleCount
        longest = self.items.map { $0.range(end: sampleCount).count }.max() ?? 0
    }

    /// Reads the annotations of a metadata file.
    public init(metadata: SigMFMetadata, sampleCount: Int) {
        var list: [RecordingAnnotation] = []
        for entry in metadata.annotations {
            guard let start = entry["core:sample_start"]?.doubleValue else { continue }
            let count = entry["core:sample_count"]?.doubleValue.map { Int($0) }
            let comment = entry["core:comment"]?.stringValue
            let firstLine = comment?.split(separator: "\n").first.map(String.init)
            let label = entry["core:label"]?.stringValue ?? firstLine ?? entry["core:generator"]?.stringValue
            list.append(RecordingAnnotation(sampleStart: Int(start), sampleCount: count,
                                            lowerFrequency: entry["core:freq_lower_edge"]?.doubleValue,
                                            upperFrequency: entry["core:freq_upper_edge"]?.doubleValue,
                                            label: label, comment: comment))
        }
        self.init(list, sampleCount: sampleCount)
    }

    public var isEmpty: Bool { items.isEmpty }

    /// Indices of the annotations that overlap a sample range.
    public func overlapping(_ range: Range<Int>) -> [Int] {
        guard !items.isEmpty, !range.isEmpty else { return [] }
        // First item that starts at or after range.upperBound: nothing from
        // there on can overlap.
        var low = 0, high = items.count
        while low < high {
            let mid = (low + high) / 2
            if items[mid].sampleStart < range.upperBound { low = mid + 1 } else { high = mid }
        }
        var result: [Int] = []
        var index = low - 1
        let earliest = range.lowerBound - longest
        while index >= 0, items[index].sampleStart >= earliest {
            if items[index].range(end: sampleCount).overlaps(range) { result.append(index) }
            index -= 1
        }
        return result.reversed()
    }

    /// These annotations with the crowded ones joined: a recording can carry
    /// one per pulse, thousands a second, which drawn one by one would hide
    /// the signal. Annotations with the same label and frequency edges,
    /// each no longer than a third of `gap` and no further apart than
    /// `gap` samples, become one; its comment says how many it stands for.
    public func joined(gap: Int) -> RecordingAnnotations {
        struct Key: Hashable {
            var label: String?
            var lower: Double?
            var upper: Double?
        }
        guard gap > 0 else { return self }
        var out: [RecordingAnnotation] = []
        var counts: [Int] = []
        var latest: [Key: Int] = [:]
        for item in items {
            let range = item.range(end: sampleCount)
            guard range.count <= gap / 3 else {
                out.append(item)
                counts.append(1)
                continue
            }
            let key = Key(label: item.label, lower: item.lowerFrequency, upper: item.upperFrequency)
            if let i = latest[key], range.lowerBound - out[i].range(end: sampleCount).upperBound <= gap {
                let end = max(out[i].range(end: sampleCount).upperBound, range.upperBound)
                out[i].sampleCount = end - out[i].sampleStart
                counts[i] += 1
            } else {
                latest[key] = out.count
                out.append(item)
                counts.append(1)
            }
        }
        for i in out.indices where counts[i] > 1 {
            let first = out[i].comment.map { "; the first: \($0)" } ?? ""
            out[i].comment = "\(counts[i]) annotations close together" + first
        }
        return RecordingAnnotations(out, sampleCount: sampleCount)
    }

    /// Where a stretch of a looping recording's stream (whose indices count
    /// on every time round) lies in the file. A stretch that crosses the
    /// end gives the part after it.
    public func fileRange(_ samples: Range<Int>) -> Range<Int> {
        guard sampleCount > 0, samples.upperBound > sampleCount else { return samples }
        let end = (samples.upperBound - 1) % sampleCount + 1
        return max(end - samples.count, 0) ..< end
    }

    /// A box to draw: one annotation over a run of consecutive waterfall lines.
    public struct Box: Equatable, Sendable {
        public var index: Int
        /// Newest (highest numbered) line of the run.
        public var topLine: Int
        /// Oldest line of the run.
        public var bottomLine: Int
    }

    /// Groups the lines an annotation falls on into boxes. `lines` are
    /// waterfall lines with the sample range each covers, in any order; a
    /// recording that loops shows the same annotation again in a new box.
    public func boxes(lines: [(number: Int, samples: Range<Int>)], limit: Int = 400) -> [Box] {
        var open: [Int: Box] = [:]
        var done: [Box] = []
        for line in lines.sorted(by: { $0.number > $1.number }) {
            let hits = Set(overlapping(line.samples))
            for (index, box) in open where !hits.contains(index) || box.bottomLine != line.number + 1 {
                done.append(box)
                open[index] = nil
            }
            for index in hits {
                if var box = open[index] {
                    box.bottomLine = line.number
                    open[index] = box
                } else {
                    open[index] = Box(index: index, topLine: line.number, bottomLine: line.number)
                }
            }
            if done.count + open.count > limit { break }
        }
        done.append(contentsOf: open.values)
        return Array(done.sorted { ($0.topLine, $0.index) > ($1.topLine, $1.index) }.prefix(limit))
    }
}

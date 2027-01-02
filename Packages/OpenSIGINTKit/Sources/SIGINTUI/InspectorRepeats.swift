// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import SIGINTDetect
import SIGINTDisplay
import SIGINTIdentify
import SIGINTMeasure

/// The state of an inspector's Find Repeats.
public struct RepeatSearch: Sendable, Equatable {
    /// One burst of repeats, ready to show.
    public struct Burst: Sendable, Equatable, Identifiable {
        public var id: Int
        public var title: String
        /// Name and value of each fact.
        public var facts: [Fact]
        public var pictures: RepeatPictures?
        public var finding: RepeatFinding
        /// The radars that could have sent it. Nil for anything but sweeps
        /// on HF, and when the true frequency is not known.
        public var ranking: OTHRRanking?
        /// What a radar could measure with these sweeps.
        public var capability: String?
    }

    public struct Fact: Sendable, Equatable, Identifiable {
        public var name: String
        public var value: String
        public var id: String { name }
    }

    public var isSearching = false
    /// Nil until a search has finished.
    public var bursts: [Burst]?
    /// Why a search could not be made, or what it left out.
    public var note: String?

    public init() {}

    /// Widest box searched, Hz.
    static let widest = 100_000.0

    /// `center` is the frequency of the samples' 0 Hz, and `startTime` the
    /// time of the first (seconds, as the inspector shows it).
    /// `centerKnown` is false for recordings that don't say where they were
    /// tuned.
    static func bursts(_ findings: [RepeatFinding], samples: [Float], sampleRate: Double, center: Double, centerKnown: Bool,
                       startTime: Double) -> [Burst] {
        findings.enumerated().map { i, f -> Burst in
            let before = findings[..<i].last { $0.lowerHz < f.upperHz && $0.upperHz > f.lowerHz }
            var burst = Burst(id: i + 1, title: title(f), facts: facts(f, after: before, center: center, startTime: startTime),
                              pictures: f.pictures(samples: samples, sampleRate: sampleRate), finding: f)
            if centerKnown, let sweep = f.sweepMeasurement(center: center, among: findings),
               let ranking = OTHRRankings.ranking(for: sweep) {
                burst.ranking = ranking
                burst.capability = SweepCapability(sweep)?.summary
            }
            return burst
        }
    }

    static func title(_ f: RepeatFinding) -> String {
        guard let sweep = f.sweep else { return "Repeating signal" }
        return sweep.rate.value > 0 ? "Rising sweeps" : "Falling sweeps"
    }

    static func facts(_ f: RepeatFinding, after before: RepeatFinding?, center: Double, startTime: Double) -> [Fact] {
        var out: [Fact] = []
        func add(_ name: String, _ value: String) { out.append(Fact(name: name, value: value)) }
        let open = f.startIsLimit || f.endIsLimit
        add("One repeat", String(format: "%.3f ms ± %.3f ms", f.period.value * 1e3, max(f.period.standardUncertainty * 1e3, 0.001)))
        if open {
            add("Repeats", "at least \(Int(f.count.rounded(.down))) (cut off by the box)")
        } else {
            add("Repeats", (f.sweep == nil ? "about " : "") + "\(Int(f.count.rounded()))")
        }
        add("Began", clock(startTime + f.start) + (f.startIsLimit ? " or earlier" : ""))
        add("Lasted", (open ? "at least " : "") + String(format: "%.3f s", f.duration))
        if let before, !before.endIsLimit, !f.startIsLimit, f.start > before.end {
            add("Pause before it", String(format: "%.0f ms", (f.start - before.end) * 1e3))
        }
        add("Frequencies", String(format: "%.1f to %.1f kHz (%.1f kHz wide)", (center + f.lowerHz) / 1e3, (center + f.upperHz) / 1e3, f.width / 1e3))
        if let sweep = f.sweep {
            add("Sweep rate", String(format: "%.1f kHz per second", abs(sweep.rate.value) / 1e3))
            if sweep.duty < 0.85 { add("Silent between sweeps", String(format: "about %.0f%% of the time", (1 - sweep.duty) * 100)) }
            if sweep.arrivals.count > 1, let last = sweep.arrivals.last {
                add("Paths", "\(sweep.arrivals.count) copies, over \(String(format: "%.1f ms", last * 1e3))")
            }
        }
        add("Strength as received", strength(f.snrDB))
        add("After adding them", strength(f.combinedSNRDB))
        return out
    }

    /// In words, so that no sign has to be read.
    static func strength(_ db: Double) -> String {
        String(format: "%.1f dB ", abs(db)) + (db < 0 ? "below" : "above") + " the noise"
    }

    /// Time of day with milliseconds.
    private static func clock(_ time: Double) -> String {
        let whole = time.rounded(.down)
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter.string(from: Date(timeIntervalSinceReferenceDate: whole)) + String(format: ".%03d", min(Int((time - whole) * 1_000), 999))
    }
}

extension InspectorController {
    /// Looks for repeats in the inspector's box, or in the part of it now
    /// shown (a live inspector takes a snapshot first).
    public func findRepeats() async {
        guard !repeats.isSearching else { return }
        if source == .live { await snapshot() }
        guard let region = extract else { return }
        var search = RepeatSearch()
        guard region.bandwidth <= RepeatSearch.widest else {
            search.note = "This box is wider than 100 kHz. ⇧-drag a narrower one around the signal on the waterfall above."
            repeats = search
            return
        }
        search.isSearching = true
        repeats = search
        let bursts = await Task.detached(priority: .userInitiated) { () -> [RepeatSearch.Burst] in
            let half = region.bandwidth / 2
            let found = RepeatFinder().findAll(samples: region.samples, sampleRate: region.sampleRate, lowerHz: -half, upperHz: half)
            return RepeatSearch.bursts(found, samples: region.samples, sampleRate: region.sampleRate, center: region.centerFrequency,
                                       centerKnown: region.centerKnown, startTime: region.startTime)
        }.value
        // The box may have changed meanwhile, which starts over.
        guard repeats.isSearching, extract?.startIndex == region.startIndex, extract?.count == region.count,
              extract?.centerFrequency == region.centerFrequency else { return }
        search.isSearching = false
        search.bursts = bursts
        if region.duration > RepeatFinder.longestInput { search.note = "Only the first 30 seconds were searched." }
        repeats = search
    }
}
#endif

#if canImport(MetalKit) && canImport(SwiftUI)
import SwiftUI

/// Find Repeats, under the inspector's waterfall.
struct RepeatsSection: View {
    let inspector: InspectorController
    let colorMap: ColorMap

    var body: some View {
        let search = inspector.repeats
        VStack(alignment: .leading, spacing: 8) {
            Text("Repeating signals").font(.headline)
            Text("Finds a signal that sends the same thing again and again, such as radar sweeps, even under the noise, and adds the repeats together. It needs at least five repeats of 10 ms to half a second.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Find Repeats") { Task { await inspector.findRepeats() } }
                    .disabled(search.isSearching)
                    .help("Searches the raw signal of this box. It changes nothing else.")
                if search.isSearching {
                    ProgressView().controlSize(.small)
                    Text("Searching…").font(.callout).foregroundStyle(.secondary)
                } else if let bursts = search.bursts {
                    Text(summary(bursts.count)).font(.callout).foregroundStyle(.secondary)
                }
            }
            if let note = search.note { Text(note).font(.callout).fixedSize(horizontal: false, vertical: true) }
            ForEach(search.bursts ?? []) { (burst: RepeatSearch.Burst) in
                RepeatBurstView(burst: burst, colorMap: colorMap)
            }
        }
    }

    private func summary(_ count: Int) -> String {
        switch count {
        case 0: return "Nothing repeats in this box, or it is too weak to tell."
        case 1: return "1 burst found."
        default: return "\(count) bursts found."
        }
    }
}

private struct RepeatBurstView: View {
    let burst: RepeatSearch.Burst
    let colorMap: ColorMap
    @State private var showsRadars = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("\(burst.id). \(burst.title)").font(.callout.bold())
            HStack(alignment: .top, spacing: 18) {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 3) {
                    ForEach(burst.facts) { (fact: RepeatSearch.Fact) in
                        GridRow {
                            Text(fact.name).foregroundStyle(.secondary)
                            Text(fact.value).monospacedDigit().textSelection(.enabled)
                        }
                    }
                }
                .font(.callout)
                if let pictures = burst.pictures {
                    RepeatPictureView(title: "One as received", lines: pictures.one, brightest: pictures.brightestDB, colorMap: colorMap)
                    RepeatPictureView(title: "All added", lines: pictures.added, brightest: pictures.brightestDB, colorMap: colorMap)
                }
                Spacer(minLength: 0)
            }
            if let ranking = burst.ranking {
                DisclosureGroup(isExpanded: $showsRadars) {
                    OTHRRankingDetails(ranking: ranking, capability: burst.capability)
                        .font(.caption)
                        .padding(.top, 4)
                } label: {
                    HStack(spacing: 8) {
                        Text("Over-the-horizon radar?").foregroundStyle(.secondary)
                        Text(ranking.headline).fontWeight(.medium)
                    }
                }
                .font(.callout)
            }
        }
        .padding(8)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
    }
}

/// One repeat as a small waterfall, newest at the top.
private struct RepeatPictureView: View {
    let title: String
    let lines: [[Float]]
    let brightest: Float
    let colorMap: ColorMap

    var body: some View {
        let table = colorMap.rgbaTable(size: 256)
        VStack(spacing: 3) {
            Canvas { context, size in
                let rows = lines.count, columns = lines.first?.count ?? 0
                guard rows > 0, columns > 0 else { return }
                let width = size.width / CGFloat(columns), height = size.height / CGFloat(rows)
                for (row, line) in lines.enumerated() {
                    for (column, level) in line.enumerated() {
                        let index = Int(min(max(level / brightest, 0), 1) * 255)
                        let red = Double(table[4 * index]) / 255, green = Double(table[4 * index + 1]) / 255
                        let blue = Double(table[4 * index + 2]) / 255
                        // A little larger than its cell, so no seams show.
                        let cell = CGRect(x: CGFloat(column) * width, y: CGFloat(row) * height, width: width + 0.5, height: height + 0.5)
                        context.fill(Path(cell), with: .color(Color(red: red, green: green, blue: blue)))
                    }
                }
            }
            .frame(width: 130, height: 130)
            Text(title).font(.caption).foregroundStyle(.secondary)
        }
        .help("One repeat: frequency from left to right, time from bottom to top. Both pictures use the same colors.")
        .accessibilityLabel(title)
    }
}
#endif

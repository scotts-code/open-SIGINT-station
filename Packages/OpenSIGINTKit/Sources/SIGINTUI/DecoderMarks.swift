// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTOperations
import SIGINTCore

/// Where one running decoder reads, for its mark on the spectrum, the
/// waterfall and the Listen Zoom.
public struct DecoderMark: Equatable, Sendable, Identifiable {
    /// The live job's ID, "hdradio" or "outside".
    public var id: String
    /// "RTTY", "FT8", "Meshtastic LongFast".
    public var name: String
    public var lowerHz: Double
    public var upperHz: Double
    /// Reading something now; otherwise waiting for a signal.
    public var isReading: Bool
    /// What it is doing, in a few words.
    public var status: String

    /// The mark's color, the same for every decoder so it always means
    /// "decoded here". Change it here only.
    static let color = BandBarSwatch(hex: 0xC79BFF)

    /// "7.0965 MHz, 500 Hz wide": the band's middle and width.
    var place: String {
        FrequencyFormatting.string(hertz: (lowerHz + upperHz) / 2, decimals: 4) + ", "
            + FrequencyFormatting.compact(hertz: upperHz - lowerHz) + " wide"
    }
}

/// The decoders' name tags laid out on one line. Positions are points from
/// the left edge.
struct DecoderTagLayout: Equatable {
    struct Tag: Equatable {
        var mark: DecoderMark
        /// The name, with an arrow when the band lies outside the view.
        var text: String
        var left: Double
        var width: Double
        /// The band's edges.
        var lower: Double
        var upper: Double

        var right: Double { left + width }
    }

    static let gap = 3.0

    private(set) var tags: [Tag] = []

    /// - Parameters:
    ///   - leftEdge: where the first tag may start.
    ///   - showsOutside: also name decoders outside the view, at the edge they are past.
    init(marks: [DecoderMark], lowHz: Double, highHz: Double, width: Double, leftEdge: Double = 0, showsOutside: Bool) {
        guard highHz > lowHz, width > leftEdge else { return }
        let scale = width / (highHz - lowHz)
        for mark in marks {
            let lower = (mark.lowerHz - lowHz) * scale, upper = (mark.upperHz - lowHz) * scale
            let below = upper < 0, above = lower > width
            if below || above, !showsOutside { continue }
            let text = below ? "‹ " + mark.name : above ? mark.name + " ›" : mark.name
            // Counted, not measured, so drawing and clicking agree.
            let size = 7.5 * Double(text.count) + 12
            tags.append(Tag(mark: mark, text: text, left: (lower + upper) / 2 - size / 2, width: size, lower: lower, upper: upper))
        }
        tags.sort { ($0.lower + $0.upper, $0.mark.id) < ($1.lower + $1.upper, $1.mark.id) }
        // Side by side, never over each other: moved right, then back left
        // where they would leave the display.
        var next = leftEdge
        for i in tags.indices {
            tags[i].left = max(tags[i].left, next)
            next = tags[i].right + Self.gap
        }
        var end = width
        for i in tags.indices.reversed() {
            tags[i].left = min(tags[i].left, end - tags[i].width)
            end = tags[i].left - Self.gap
        }
    }

    func mark(at x: Double) -> DecoderMark? {
        tags.first { $0.left <= x && x <= $0.right }?.mark
    }

    /// Where the lines at a band's edges go: just outside it, so they do not
    /// hide the Listen filter's own edges, and never closer than 6 points.
    static func lines(lower: Double, upper: Double) -> (left: Double, right: Double) {
        let half = max((upper - lower) / 2 + 2, 3), middle = (lower + upper) / 2
        return (middle - half, middle + half)
    }
}

#if canImport(Observation)
extension DecoderController {
    /// Whether any decoder is switched on, running or not.
    var anyOn: Bool {
        #if os(macOS) || os(Linux)
        return settings.anyLive || hdRadio.isOn || link.isOn
        #else
        return settings.anyLive || link.isOn
        #endif
    }

    /// Every running decoder and where it reads.
    public var marks: [DecoderMark] {
        var out: [DecoderMark] = jobs.filter { $0.upperHz > $0.lowerHz }.map { job in
            DecoderMark(id: job.id, name: job.name, lowerHz: job.lowerHz, upperHz: job.upperHz, isReading: job.isReading,
                        status: job.problem ?? (job.isReading ? "reading a signal" : "waiting for a signal"))
        }
        #if os(macOS) || os(Linux)
        if case let .decoding(hz) = hdRadio.state {
            let reads = hdRadio.info.synchronized
            out.append(DecoderMark(id: "hdradio", name: "HD Radio", lowerHz: hz - 200e3, upperHz: hz + 200e3, isReading: reads,
                                   status: reads ? "reading a signal" : "waiting for a signal"))
        }
        #endif
        if case let .sending(hz, programs) = link.state {
            out.append(DecoderMark(id: "outside", name: "Outside", lowerHz: hz - 15e3, upperHz: hz + 15e3, isReading: programs > 0,
                                   status: programs > 0 ? "sent to another program" : "no program connected yet"))
        }
        return out
    }

    /// Shows what `mark` has read: in the Decode panel, which goes to its
    /// tab. Nil only opens the panel. A signal sent to another program has no
    /// text here, so its mark opens the Decoders window.
    func show(_ mark: DecoderMark?) {
        if let mark, mark.id == "outside" {
            tab = mark.id
            openRequests += 1
        } else {
            panel.reveal(mark.map { DecodeJob.key($0.id) } ?? panel.tab)
        }
    }

    /// Opens the Decoders window at a panel tab's newest line.
    func openWindow(at tab: DecodePanelTab) {
        self.tab = tab.windowTab ?? "log"
        filter = ""
        shownEntryID = entries.last { $0.isLive && PanelDecoder.key(ofDecoder: $0.decoderID) == tab.id }?.id
        openRequests += 1
    }

    /// Opens the Decoders window at what a box gave.
    func openWindow(showing result: BoxDecode) {
        tab = result.hasPictures ? "pictures" : "log"
        filter = ""
        shownEntryID = result.hasPictures || result.lines.isEmpty ? nil : entries.last { !$0.isLive && $0.decoderID == result.decoderID }?.id
        openRequests += 1
    }
}
#endif

#if canImport(SwiftUI)
import SwiftUI

extension DecoderMark {
    static var tint: Color { color.color }

    /// The lines at the band's edges, solid while reading and dashed while waiting.
    static func drawLines(_ context: GraphicsContext, _ tag: DecoderTagLayout.Tag, from top: CGFloat, to bottom: CGFloat, width: CGFloat) {
        guard tag.upper >= 0, tag.lower <= Double(width), bottom > top else { return }
        let lines = DecoderTagLayout.lines(lower: tag.lower, upper: tag.upper)
        var path = Path()
        for x in [CGFloat(lines.left), CGFloat(lines.right)] {
            path.move(to: CGPoint(x: x, y: top))
            path.addLine(to: CGPoint(x: x, y: bottom))
        }
        context.stroke(path, with: .color(tint), style: StrokeStyle(lineWidth: 1.5, dash: tag.mark.isReading ? [] : [4, 4]))
    }

    /// The name tag: filled while reading, outlined while waiting.
    static func drawTag(_ context: GraphicsContext, _ tag: DecoderTagLayout.Tag, y: CGFloat, height: CGFloat) {
        let box = CGRect(x: CGFloat(tag.left), y: y, width: CGFloat(tag.width), height: height)
        let shape = Path(roundedRect: box.insetBy(dx: 0.5, dy: 0.5), cornerRadius: 3)
        let reading = tag.mark.isReading
        context.fill(shape, with: .color(reading ? tint : Color(white: 0.08)))
        context.stroke(shape, with: .color(tint), style: StrokeStyle(lineWidth: 1, dash: reading ? [] : [3, 2]))
        context.draw(Text(tag.text).font(.system(size: 11, weight: .semibold)).foregroundColor(reading ? .black : tint),
                     at: CGPoint(x: box.midX, y: box.midY), anchor: .center)
    }
}

/// What a decoder is doing, shown while the pointer is on its tag.
struct DecoderMarkCard: View {
    let mark: DecoderMark

    static let width: CGFloat = 300

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(mark.name).font(.headline)
            Text(mark.place).monospacedDigit()
            Text(mark.status.prefix(1).uppercased() + mark.status.dropFirst())
            Text("Click to see what it has read.").font(.caption).foregroundStyle(Color(white: 0.77))
        }
        .font(.callout)
        .frame(width: Self.width - 26, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .bandCard()
    }
}
#endif

// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore
import SIGINTDetect
import SIGINTDisplay

/// A smaller box drawn inside an inspector's box: parts of its width (0 left,
/// 1 right) and of its time (0 oldest, 1 newest).
public struct BoxPart: Sendable, Equatable {
    public var frequency: ClosedRange<Double>
    public var time: ClosedRange<Double>

    /// From two corners of the waterfall's picture, whose newest line is at
    /// the top (y 0). Nil when it is under a hundredth of either side: a
    /// slip of the hand rather than a box.
    public init?(x0: Double, y0: Double, x1: Double, y1: Double) {
        func clamp(_ v: Double) -> Double { min(max(v, 0), 1) }
        let left = clamp(min(x0, x1)), right = clamp(max(x0, x1)), top = clamp(min(y0, y1)), bottom = clamp(max(y0, y1))
        guard right - left >= 0.01, bottom - top >= 0.01 else { return nil }
        frequency = left ... right
        time = (1 - bottom) ... (1 - top)
    }
}

extension ExtractedRegion {
    /// Fewest samples a part may have, for a spectrum and a measurement.
    static let minimumPart = 512

    /// The part of this signal in a smaller box, filtered to its width. The
    /// noise level stays the one measured around the whole box. Nil when it
    /// holds too few samples.
    func part(_ part: BoxPart) -> ExtractedRegion? {
        let first = Int((part.time.lowerBound * Double(count)).rounded(.down)), last = min(Int((part.time.upperBound * Double(count)).rounded(.up)), count)
        let width = (part.frequency.upperBound - part.frequency.lowerBound) * bandwidth
        let offset = (0.5 * (part.frequency.lowerBound + part.frequency.upperBound) - 0.5) * bandwidth
        guard first >= 0, last > first, width > 0,
              let channel = Channel(from: Array(samples[(2 * first) ..< (2 * last)]), sampleRate: sampleRate, offset: offset, bandwidth: width),
              channel.count >= Self.minimumPart else { return nil }
        var smaller = self
        // All of a part is in what was held.
        smaller.coverage = nil
        let start = Double(first) / sampleRate, end = Double(last) / sampleRate
        let middle = centerFrequency + offset
        smaller.samples = channel.samples
        smaller.sampleRate = channel.sampleRate
        smaller.centerFrequency = middle
        smaller.bandwidth = width
        smaller.startTime = startTime + start
        smaller.startIndex = startIndex + Int((start * region.sampleRate).rounded())
        smaller.region.frequency = (middle - width / 2) ... (middle + width / 2)
        // The box's own times are when its lines were drawn. For a recording
        // that is played back, that isn't when the signal was received.
        let shown = region.time.upperBound - Double(region.samples.upperBound - startIndex) / region.sampleRate
        smaller.region.time = (shown + start) ... (shown + end)
        smaller.region.samples = smaller.startIndex ..< max(startIndex + Int((end * region.sampleRate).rounded()), smaller.startIndex + 1)
        // The lines at the same places. A caller with the lines at hand can
        // look them up instead.
        let all = Double(max(region.samples.count, 1)), span = Double(region.lines.count)
        func line(_ sample: Int) -> Int {
            region.lines.lowerBound + min(max(Int(Double(sample - region.samples.lowerBound) / all * span), 0), region.lines.count - 1)
        }
        let low = line(smaller.region.samples.lowerBound)
        smaller.region.lines = low ... max(line(smaller.region.samples.upperBound - 1), low)
        return smaller
    }

    /// The FFT size that keeps the bins as wide as `size` gave at `rate`,
    /// but leaves at least a few frames.
    func fftSize(like size: Int, at rate: Double) -> Int {
        var n = size
        while n > 256, sampleRate / Double(n) < 0.7 * rate / Double(size) || count < 4 * n { n /= 2 }
        return n
    }
}

#if canImport(Observation)
extension StationController {
    /// The lines that hold a region's samples: line numbers can't be worked
    /// out from the samples alone, since the line rate may have changed.
    func withItsLines(_ region: WaterfallRegion, in box: ClosedRange<Int>) -> WaterfallRegion {
        guard let last = displayHistory.line(number: box.upperBound) else { return region }
        let numbers = box.filter { number in
            guard let line = displayHistory.line(number: number), line.session == last.session else { return false }
            return line.sampleIndex >= region.samples.lowerBound && line.sampleIndex <= region.samples.upperBound
        }
        guard let low = numbers.first, let high = numbers.last else { return region }
        var found = region
        found.lines = low ... high
        return found
    }

    /// Makes an inspector's smaller box a numbered selection of its own, with
    /// a new inspector on it. The first inspector goes back to its whole box.
    /// Returns the new inspector's id.
    func makeSelection(fromPartOf inspector: InspectorController) -> Int? {
        guard inspector.isRefined, let extracted = inspector.extract else { return nil }
        addSelection(extracted.region)
        let id = openInspector(for: extracted.region, with: extracted, scale: inspector.secondsPerHertz)
        self.inspector(id: id)?.measuresWhenLoaded = inspector.hasMeasured
        inspector.showWholeBox()
        return id
    }
}
#endif

#if canImport(SwiftUI) && canImport(CoreGraphics)
import SwiftUI

/// Shown above the plots while an inspector shows only a part of its box.
struct RefinedBar: View {
    let station: StationController
    let inspector: InspectorController
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "crop").foregroundStyle(.secondary)
            Text(summary).font(.callout)
            Spacer(minLength: 0)
            Button(inspector.selectionID.map { "Back to All of \(WaterfallSelection.name($0))" } ?? "Back to the Whole Box") { inspector.showWholeBox() }
                .help("Shows and uses the whole box again.")
            Button("Turn Part into New Selection") {
                if let id = station.makeSelection(fromPartOf: inspector) { openWindow(id: InspectorScene.windowID, value: id) }
            }
            .help("Makes this part a numbered selection of its own, with its own inspector. This inspector goes back to the whole box.")
        }
        .controlSize(.small)
        .padding(8)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
    }

    private var summary: String {
        let width = FrequencyFormatting.string(hertz: inspector.bandwidth)
        let time = inspector.extract.map { ", \(HistoryFormat.seconds($0.duration))" } ?? ""
        return "Showing and using only part of the box: \(width)\(time)."
    }
}
#endif

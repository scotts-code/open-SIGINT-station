// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// SwiftUI exists only on Apple platforms; elsewhere this module is empty so
// the rest of the package still builds and tests (for example on Linux CI).
#if canImport(SwiftUI)
import SIGINTCore
import SwiftUI

/// A spectrum plot: power in dBFS against frequency, with a labeled grid.
///
/// Phase 0 draws with SwiftUI Canvas. Phase 1 replaces it with a Metal
/// spectrum and waterfall (F-03, N-02).
public struct SpectrumView: View {
    public var powerDB: [Float]
    public var centerFrequency: Double?
    public var sampleRate: Double
    public var range: ClosedRange<Float>

    public init(powerDB: [Float], centerFrequency: Double?, sampleRate: Double, range: ClosedRange<Float> = -120 ... 0) {
        self.powerDB = powerDB
        self.centerFrequency = centerFrequency
        self.sampleRate = sampleRate
        self.range = range
    }

    private let leftMargin: CGFloat = 52
    private let bottomMargin: CGFloat = 24

    public var body: some View {
        Canvas { context, size in
            let plot = CGRect(x: leftMargin, y: 4, width: max(size.width - leftMargin - 8, 1), height: max(size.height - bottomMargin - 4, 1))
            drawGrid(in: context, plot: plot)
            drawTrace(in: context, plot: plot)
        }
        .background(Color.black)
        .accessibilityLabel("Spectrum")
    }

    // MARK: Drawing

    private func y(for db: Float, in plot: CGRect) -> CGFloat {
        let span = range.upperBound - range.lowerBound
        let t = (min(max(db, range.lowerBound), range.upperBound) - range.lowerBound) / span
        return plot.maxY - CGFloat(t) * plot.height
    }

    private func drawGrid(in context: GraphicsContext, plot: CGRect) {
        let gridColor = Color.white.opacity(0.15)
        let labelColor = Color.white.opacity(0.7)

        // Horizontal lines every 10 or 20 dB.
        let span = range.upperBound - range.lowerBound
        let step: Float = span > 100 ? 20 : 10
        var db = (range.lowerBound / step).rounded(.up) * step
        while db <= range.upperBound {
            let yPos = y(for: db, in: plot)
            var line = Path()
            line.move(to: CGPoint(x: plot.minX, y: yPos))
            line.addLine(to: CGPoint(x: plot.maxX, y: yPos))
            context.stroke(line, with: .color(gridColor), lineWidth: 1)
            context.draw(
                Text("\(Int(db))").font(.caption2.monospacedDigit()).foregroundColor(labelColor),
                at: CGPoint(x: plot.minX - 6, y: yPos),
                anchor: .trailing
            )
            db += step
        }

        // Ten vertical divisions across the span.
        let divisions = 10
        for i in 0 ... divisions {
            let fraction = Double(i) / Double(divisions)
            let xPos = plot.minX + CGFloat(fraction) * plot.width
            var line = Path()
            line.move(to: CGPoint(x: xPos, y: plot.minY))
            line.addLine(to: CGPoint(x: xPos, y: plot.maxY))
            context.stroke(line, with: .color(i == divisions / 2 ? Color.white.opacity(0.3) : gridColor), lineWidth: 1)
            if i % 2 == 0 {
                let offset = (fraction - 0.5) * sampleRate
                let label = centerFrequency.map { FrequencyFormatting.string(hertz: $0 + offset, decimals: 3) }
                    ?? FrequencyFormatting.string(hertz: offset, decimals: 1)
                let anchor: UnitPoint = i == 0 ? .topLeading : (i == divisions ? .topTrailing : .top)
                context.draw(
                    Text(label).font(.caption2.monospacedDigit()).foregroundColor(labelColor),
                    at: CGPoint(x: xPos, y: plot.maxY + 4),
                    anchor: anchor
                )
            }
        }
    }

    private func drawTrace(in context: GraphicsContext, plot: CGRect) {
        let count = powerDB.count
        guard count > 1 else { return }
        // One point per pixel column, keeping the peak of the bins in each
        // column so narrow signals stay visible when the FFT is larger than
        // the view is wide.
        let columns = max(Int(plot.width), 2)
        var path = Path()
        powerDB.withUnsafeBufferPointer { bins in
            for column in 0 ..< columns {
                let first = column * count / columns
                let last = max(first + 1, (column + 1) * count / columns)
                var peak = -Float.infinity
                for i in first ..< min(last, count) { peak = max(peak, bins[i]) }
                let point = CGPoint(x: plot.minX + CGFloat(column) / CGFloat(columns - 1) * plot.width, y: y(for: peak, in: plot))
                if column == 0 { path.move(to: point) } else { path.addLine(to: point) }
            }
        }
        context.stroke(path, with: .color(Color(red: 0.35, green: 0.85, blue: 1.0)), lineWidth: 1)
    }
}

#Preview {
    let size = 1024
    let bins: [Float] = (0 ..< size).map { i in
        let noise = Float(-100 + Double.random(in: -3 ... 3))
        return i == 700 ? -20 : noise
    }
    return SpectrumView(powerDB: bins, centerFrequency: 10_000_000, sampleRate: 2_000_000)
        .frame(width: 600, height: 300)
}

#endif

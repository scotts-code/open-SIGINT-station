// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

/// The zoomed-in part of one waterfall line, at finer resolution than the
/// line's own FFT.
public struct WaterfallDetail: Sendable, Equatable {
    /// Power in dBFS, lowest frequency first, evenly spread over `span`.
    public var powerDB: [Float]
    /// Frequencies covered, on the line's own axis.
    public var span: ClosedRange<Double>

    public init(powerDB: [Float], span: ClosedRange<Double>) {
        self.powerDB = powerDB
        self.span = span
    }

    /// Replaces the `columns` of a view of `visible` that this covers, each
    /// with the strongest bin it holds.
    public func overlay(on columns: inout [Float], visible: ClosedRange<Double>) {
        let bin = binWidth
        guard bin > 0, !columns.isEmpty else { return }
        let step = (visible.upperBound - visible.lowerBound) / Double(columns.count)
        for i in columns.indices {
            let low = (visible.lowerBound + Double(i) * step - span.lowerBound) / bin
            let first = Int(low.rounded(.down))
            let last = max(Int((low + step / bin).rounded(.up)) - 1, first)
            guard first >= 0, last < powerDB.count else { continue }
            var peak = powerDB[first]
            for k in first ... last where powerDB[k] > peak { peak = powerDB[k] }
            columns[i] = peak
        }
    }

    /// Hertz per bin.
    public var binWidth: Double { powerDB.isEmpty ? 0 : (span.upperBound - span.lowerBound) / Double(powerDB.count) }
}

/// How the zoomed-in part of the display is analyzed: the band taken from
/// the capture, how far its sample rate is lowered, and the FFT size, which
/// together act like one much larger FFT of the capture.
///
/// The display's own FFT is left alone: detection, the carrier inventory
/// and scans work on its lines, and changing it with every zoom step would
/// restart them.
public struct ZoomDetailPlan: Equatable, Sendable {
    /// Fewest bins wanted across the view.
    static let wantedBins = 800.0
    /// A plan is kept while the view still holds this many.
    static let keptBins = 500.0
    /// Longest FFT, seconds: finer bins would smear signals over many lines.
    static let longestFrame = 0.2
    /// How much finer than the display's own bins it must be to be worth it.
    static let worthwhile = 1.9
    /// Width analyzed, in views: room to pan and zoom out a little without
    /// starting again.
    static let coverage = 1.5

    /// The capture it was made for.
    public let captureCenter: Double
    public let sampleRate: Double
    /// The frequency moved to 0 Hz.
    public let center: Double
    public let decimation: Int
    public let fftSize: Int
    /// The part of the capture it shows.
    public let span: ClosedRange<Double>

    public var outputRate: Double { sampleRate / Double(decimation) }
    public var binWidth: Double { outputRate / Double(fftSize) }
    /// The size of the FFT over the whole capture with the same bins.
    public var equivalentFFTSize: Int { fftSize * decimation }

    /// The plan for showing `visible`, or nil when the display's own FFT of
    /// `baseFFTSize` points is fine enough or the view is off the capture.
    public init?(visible: ClosedRange<Double>, captureCenter: Double, sampleRate: Double, baseFFTSize: Int) {
        guard sampleRate > 0, baseFFTSize > 0 else { return nil }
        let capture = (captureCenter - sampleRate / 2) ... (captureCenter + sampleRate / 2)
        guard visible.overlaps(capture) else { return nil }
        let view = visible.clamped(to: capture)
        let width = view.upperBound - view.lowerBound
        guard width > 0 else { return nil }
        let middle = (view.lowerBound + view.upperBound) / 2
        let covered = min(Self.coverage * width, sampleRate)

        // The filter passes the middle half of the lowered rate.
        let decimation = min(max(Int(sampleRate / (2 * covered)), 1), 4_096)
        let rate = sampleRate / Double(decimation)
        var size = 16
        while size < 65_536, width / (rate / Double(size)) < Self.wantedBins,
              Double(2 * size) / rate <= Self.longestFrame { size *= 2 }
        guard sampleRate / Double(baseFFTSize) >= Self.worthwhile * rate / Double(size) else { return nil }

        self.captureCenter = captureCenter
        self.sampleRate = sampleRate
        center = middle
        self.decimation = decimation
        fftSize = size
        span = ((middle - covered / 2) ... (middle + covered / 2)).clamped(to: capture)
    }

    /// Whether it still suits `visible`, so small pans and zoom steps carry
    /// on without a break instead of starting a new analysis each time.
    public func serves(visible: ClosedRange<Double>, baseFFTSize: Int) -> Bool {
        let capture = (captureCenter - sampleRate / 2) ... (captureCenter + sampleRate / 2)
        guard visible.overlaps(capture), baseFFTSize > 0 else { return false }
        let view = visible.clamped(to: capture)
        let slack = binWidth
        guard view.lowerBound >= span.lowerBound - slack, view.upperBound <= span.upperBound + slack,
              sampleRate / Double(baseFFTSize) >= Self.worthwhile * binWidth else { return false }
        let bins = (view.upperBound - view.lowerBound) / binWidth
        // Already as fine as the frame length allows: no better plan exists.
        let finest = Double(2 * fftSize) / outputRate > Self.longestFrame
        return bins >= Self.keptBins || finest
    }
}

/// A line's fine part as kept in the display history: one byte per bin.
public struct HistoryDetail: Sendable, Equatable {
    public var span: ClosedRange<Double>
    /// Quantized levels: see `DisplayHistory.level(byte:)`.
    public var levels: [UInt8]
    /// The dB scale it was shown with. Finer bins hold less noise each, so
    /// it sits lower than the line's own.
    public var floorDB: Float
    public var ceilingDB: Float

    public init(span: ClosedRange<Double>, levels: [UInt8], floorDB: Float, ceilingDB: Float) {
        self.span = span
        self.levels = levels
        self.floorDB = floorDB
        self.ceilingDB = ceilingDB
    }

    /// Whether to draw it in a view: it reaches into the view and fills at
    /// least half of it. Zoomed out past that it would be a sharp sliver in
    /// a coarse line.
    public func shows(in visible: ClosedRange<Double>) -> Bool {
        guard !levels.isEmpty, span.overlaps(visible) else { return false }
        return 2 * (span.upperBound - span.lowerBound) >= visible.upperBound - visible.lowerBound
    }

    /// Lays the fine part over `columns`, the line's own levels already
    /// resampled for the same view, where `fine` has levels. With
    /// `matchingScales` the columns left coarse are moved from the line's
    /// scale to the fine part's, so one scale colors the whole row and the
    /// noise looks alike on both sides of the join.
    public static func overlay(_ fine: [Float], on columns: inout [Float], from line: DisplayScale, to detail: DisplayScale,
                               matchingScales: Bool) {
        let gain = (detail.ceilingDB - detail.floorDB) / max(line.ceilingDB - line.floorDB, 1)
        for i in columns.indices {
            if i < fine.count, fine[i] > -299 {
                columns[i] = fine[i]
            } else if matchingScales, columns[i] > -299 {
                columns[i] = detail.floorDB + (columns[i] - line.floorDB) * gain
            }
        }
    }
}

// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

/// The dB range mapped onto the color map and the spectrum's vertical axis.
public struct DisplayScale: Equatable, Sendable, Codable {
    public var floorDB: Float
    public var ceilingDB: Float

    public init(floorDB: Float, ceilingDB: Float) {
        self.floorDB = floorDB
        self.ceilingDB = max(ceilingDB, floorDB + 1)
    }

    public static let `default` = DisplayScale(floorDB: -120, ceilingDB: -20)

    /// Where `db` falls between floor (0) and ceiling (1), clamped.
    public func level(_ db: Float) -> Float {
        min(max((db - floorDB) / (ceilingDB - floorDB), 0), 1)
    }

    /// A scale fitted to a spectrum: the floor a little below the noise and
    /// the ceiling above the strongest signal.
    ///
    /// The noise level is taken as the 20th percentile of the bins, which is
    /// robust as long as signals fill less than about 80% of the span. The
    /// floor sits `noiseMarginDB` below it so the noise shows as a dim
    /// texture rather than black, and the ceiling is the strongest bin plus a
    /// margin, but never less than `minimumSpanDB` above the floor.
    public static func fitted(to spectrum: [Float], noiseMarginDB: Float = 6, peakMarginDB: Float = 6,
                              minimumSpanDB: Float = 30) -> DisplayScale? {
        let finite = spectrum.filter(\.isFinite)
        guard !finite.isEmpty else { return nil }
        let sorted = finite.sorted()
        let noise = sorted[Int(Double(sorted.count - 1) * 0.2)]
        let peak = sorted[sorted.count - 1]
        let floor = noise - noiseMarginDB
        return DisplayScale(floorDB: floor, ceilingDB: max(peak + peakMarginDB, floor + minimumSpanDB))
    }

    /// Moves towards `target` by `fraction` (0 to 1), so automatic scaling
    /// does not flicker from frame to frame.
    public func easing(towards target: DisplayScale, fraction: Float) -> DisplayScale {
        let f = min(max(fraction, 0), 1)
        return DisplayScale(floorDB: floorDB + (target.floorDB - floorDB) * f,
                            ceilingDB: ceilingDB + (target.ceilingDB - ceilingDB) * f)
    }
}

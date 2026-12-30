// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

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

/// Auto range over time: the scale to show, given the scale that fits each
/// new line.
///
/// It stays put while the levels move inside it. A band whose whole level
/// jumps with traffic would otherwise drag the scale, and with it every
/// color, up and down. It opens up quickly when the signal goes off scale or
/// the noise drops out of the bottom, and otherwise follows only a change
/// that lasts, slowly.
public struct AutoRange: Sendable, Equatable {
    /// Levels may move this far from the fitted range without moving it, dB.
    static let slackDB: Float = 3
    /// `DisplayScale.fitted`'s margin: past it, a level is off scale.
    static let marginDB: Float = 6
    static let openSeconds = 0.3
    /// Any other change must last this long before the scale follows it...
    static let holdSeconds = 4.0
    /// ...and then it does so gently.
    static let closeSeconds = 5.0
    /// After `restart` the scale follows closely for a while.
    static let settleSeconds = 2.0
    static let settleEaseSeconds = 0.6

    public private(set) var scale: DisplayScale?
    private var settling = AutoRange.settleSeconds
    /// How long each end's fit has been off by more than the slack.
    private var floorOff = 0.0
    private var ceilingOff = 0.0

    public init() {}

    /// Follow closely for the next `settleSeconds`: the levels are new, as
    /// after a retune. With `jump`, start from the next line's own range.
    public mutating func restart(jump: Bool) {
        settling = Self.settleSeconds
        floorOff = 0
        ceilingOff = 0
        if jump { scale = nil }
    }

    /// Takes the range that fits a new line, `seconds` after the last one.
    /// The first one is taken as it is.
    public mutating func follow(_ fitted: DisplayScale, seconds: Double) -> DisplayScale {
        guard let old = scale else {
            scale = fitted
            return fitted
        }
        func eased(_ from: Float, _ to: Float, over time: Double) -> Float {
            from + (to - from) * Float(1 - exp(-max(seconds, 0) / time))
        }
        var floor = old.floorDB, ceiling = old.ceilingDB
        if settling > 0 {
            settling -= seconds
            floor = eased(floor, fitted.floorDB, over: Self.settleEaseSeconds)
            ceiling = eased(ceiling, fitted.ceilingDB, over: Self.settleEaseSeconds)
        } else {
            floorOff = abs(fitted.floorDB - floor) > Self.slackDB ? floorOff + seconds : 0
            ceilingOff = abs(fitted.ceilingDB - ceiling) > Self.slackDB ? ceilingOff + seconds : 0
            if fitted.floorDB < floor - Self.marginDB {
                floor = eased(floor, fitted.floorDB, over: Self.openSeconds)
            } else if floorOff > Self.holdSeconds {
                floor = eased(floor, fitted.floorDB, over: Self.closeSeconds)
            }
            if fitted.ceilingDB > ceiling + Self.marginDB {
                ceiling = eased(ceiling, fitted.ceilingDB, over: Self.openSeconds)
            } else if ceilingOff > Self.holdSeconds {
                ceiling = eased(ceiling, fitted.ceilingDB, over: Self.closeSeconds)
            }
        }
        let new = DisplayScale(floorDB: floor, ceilingDB: ceiling)
        scale = new
        return new
    }
}

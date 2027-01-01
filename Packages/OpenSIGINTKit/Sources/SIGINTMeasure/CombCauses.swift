// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// How far a comb's spacing alone supports a cause. There is no "certain":
/// only switching the suspect off settles it.
public enum CombCauseConfidence: Int, Sendable, Codable, Comparable {
    case possible, likely
    public static func < (a: CombCauseConfidence, b: CombCauseConfidence) -> Bool { a.rawValue < b.rawValue }
    public var name: String { self == .likely ? "Likely" : "Possible" }
}

/// Something that makes evenly spaced lines.
public struct CombCause: Sendable, Equatable, Identifiable {
    public enum Kind: String, Sendable, Codable {
        case broadcastChannels, usb, ethernet, video, switchingSupply, lowRateSwitching, unknown
    }

    public var kind: Kind
    public var confidence: CombCauseConfidence
    public var name: String
    /// Why it fits.
    public var reason: String
    /// What to try to find out.
    public var test: String

    public var id: Kind { kind }
}

/// Suggests what makes a comb from its spacing, place and alignment.
///
/// Sources: USB sends a start-of-frame every 1 ms (full speed) and every
/// 125 µs (high speed), USB 2.0 specification chapter 8.4.3. 100 Mb/s
/// Ethernet repeats its 2,047-bit scrambler sequence at 125 Mb/s, 61.07 kHz
/// apart, on the air whether or not data flows. Video line rates are CTA-861
/// timings (total lines times frame rate). Common switching supplies run at
/// 30 to 150 kHz; many newer ones faster.
public enum CombCauses {
    /// Medium-wave channels: 10 kHz in the Americas, 9 kHz elsewhere.
    static let mediumWave = 526_500.0 ... 1_705_000.0
    static let shortWave = 2_300_000.0 ... 26_100_000.0

    static let ethernetSpacing = 125e6 / 2_047
    static let videoRates: [(rate: Double, name: String)] = [
        (15_734.27, "480i television"), (31_468.5, "480p video or VGA"), (33_750, "1080i or 1080p30 video"),
        (45_000, "720p60 video"), (67_500, "1080p60 video"), (135_000, "4K60 video"),
    ]

    /// Most likely first; never empty.
    public static func suggest(for comb: SpectralComb) -> [CombCause] {
        let spacing = comb.spacing.value
        let error = 3 * comb.spacing.standardUncertainty
        /// Within the measurement and the tolerance of the source's own clock.
        func matches(_ rate: Double, ppm: Double = 500) -> Bool { abs(spacing - rate) <= error + rate * ppm * 1e-6 }
        func isMultiple(of raster: Double) -> Bool {
            let k = (spacing / raster).rounded()
            return k >= 1 && k <= 3 && abs(spacing - k * raster) <= error + k * raster * 50e-6
        }
        let onGrid = comb.alignment == .harmonics
        var causes: [CombCause] = []

        if onGrid, mediumWave.contains(comb.range.lowerBound), mediumWave.contains(comb.range.upperBound),
           isMultiple(of: 10_000) || isMultiple(of: 9_000) {
            causes.append(CombCause(kind: .broadcastChannels, confidence: .likely, name: "AM broadcast stations",
                                    reason: "The lines sit on the medium-wave channels, so they are probably station carriers, not noise.",
                                    test: "Listen on a few of them in AM."))
        } else if onGrid, shortWave.contains(comb.range.lowerBound), isMultiple(of: 5_000) {
            causes.append(CombCause(kind: .broadcastChannels, confidence: .possible, name: "Shortwave broadcast stations",
                                    reason: "The lines sit on the 5 kHz channels shortwave broadcasters use.",
                                    test: "Listen on a few of them in AM."))
        }
        if matches(8_000) {
            causes.append(CombCause(kind: .usb, confidence: .possible, name: "High-speed USB",
                                    reason: "High-speed USB sends a timing tick 8,000 times a second. Other equipment can also run at 8 kHz.",
                                    test: "Unplug USB devices, hubs and docks one at a time."))
        } else if matches(1_000) {
            causes.append(CombCause(kind: .usb, confidence: .possible, name: "Full-speed USB",
                                    reason: "Full-speed USB sends a timing tick 1,000 times a second. Other equipment can also run at 1 kHz.",
                                    test: "Unplug USB keyboards, audio devices and serial adapters one at a time."))
        }
        if matches(ethernetSpacing) {
            causes.append(CombCause(kind: .ethernet, confidence: .likely, name: "100 Mb/s Ethernet",
                                    reason: "Its idle pattern repeats every 61.07 kHz, with or without traffic.",
                                    test: "Unplug network cables one at a time at the router or switch."))
        }
        if let video = videoRates.first(where: { matches($0.rate, ppm: 200) }) {
            causes.append(CombCause(kind: .video, confidence: .possible, name: "Monitor or video cable",
                                    reason: "The spacing is the line rate of \(video.name).",
                                    test: "Turn off or unplug monitors, TVs, cameras and video adapters one at a time."))
        }
        if spacing >= 20_000, spacing <= 3_000_000 {
            let typical = spacing >= 30_000 && spacing <= 500_000 && onGrid && causes.isEmpty
            causes.append(CombCause(kind: .switchingSupply, confidence: typical ? .likely : .possible, name: "Switching power supply",
                                    reason: onGrid
                                        ? "The lines are harmonics of a rate that chargers, LED lights, adapters and solar equipment switch at."
                                        : "Chargers, LED lights, adapters and solar equipment switch at rates like this.",
                                    test: "Unplug chargers, LED lights and adapters from the wall one at a time."))
        } else if spacing < 20_000, !causes.contains(where: { $0.kind == .broadcastChannels }) {
            causes.append(CombCause(kind: .lowRateSwitching, confidence: .possible, name: "Dimmer, motor drive or other digital equipment",
                                    reason: "Dimmers, motor drives and processors with a regular task make lines this close together.",
                                    test: "Switch off appliances, dimmers and network gear one at a time."))
        }
        if causes.isEmpty {
            causes.append(CombCause(kind: .unknown, confidence: .possible, name: "Unknown regular source",
                                    reason: "Evenly spaced lines come from one source, but this spacing doesn't point to a particular kind.",
                                    test: "Switch off equipment one item at a time and watch the level."))
        }
        return causes.enumerated().sorted { ($0.element.confidence, -$0.offset) > ($1.element.confidence, -$1.offset) }.map(\.element)
    }
}

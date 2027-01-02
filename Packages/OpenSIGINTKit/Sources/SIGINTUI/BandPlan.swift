// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTAudio
import SIGINTCore
import SIGINTDecode
import SIGINTIdentify
import SIGINTOperations
import SIGINTProfiles

/// A named stretch of spectrum to jump to from the Band menu.
public struct BandPreset: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var name: String
    public var group: String
    public var lowerHz: Double
    public var upperHz: Double
    /// The mode usually heard there, used when listening.
    public var mode: DemodMode?

    public var id: String { group + "/" + name }
    public var centerHz: Double { (lowerHz + upperHz) / 2 }
    public var widthHz: Double { upperHz - lowerHz }

    public init(_ name: String, group: String, lowerMHz: Double, upperMHz: Double, mode: DemodMode? = nil) {
        self.name = name
        self.group = group
        lowerHz = lowerMHz * 1e6
        upperHz = upperMHz * 1e6
        self.mode = mode
    }

    public func contains(_ frequency: Double) -> Bool { frequency >= lowerHz && frequency <= upperHz }
}

/// The Band menu's bands and the usual mode on a frequency. Both come from
/// one file, `band-plan-us.json` (`BandPlanTable`). Users add their own bands
/// with "Save Current as Band". Bands are grouped by service so the Band menu
/// can show one submenu per group.
public enum BandPlan {
    public static let groups = [
        "Broadcast", "Shortwave broadcast", "Amateur HF", "Amateur VHF/UHF",
        "Aviation & marine", "Personal radio", "ISM & data", "Time signals",
    ]

    /// The bundled plan, with the FT8 and WSPR channels the decoders use.
    public static let table: BandPlanTable = {
        guard var table = try? BandPlanTable.bundledUS() else {
            assertionFailure("band-plan-us.json is missing or damaged")
            return .empty
        }
        for dial in DecoderFrequencies.ft8Dials {
            table.channels.append(.init(megahertz: dial / 1e6, label: "FT8", short: "FT8", basis: .plan, source: "wsjtx", family: .data, mode: "usb",
                                        signalkHz: [0, 3], tags: ["Amateur", "Digital mode"]))
        }
        for dial in DecoderFrequencies.wsprDials {
            table.channels.append(.init(megahertz: dial / 1e6, label: "WSPR", short: "WSPR", basis: .plan, source: "wsjtx", family: .data, mode: "usb",
                                        signalkHz: [1.4, 1.6], tags: ["Amateur", "Digital mode", "Beacon", "Science project"]))
        }
        table.channels.sort { $0.megahertz < $1.megahertz }
        return table
    }()

    public static let presets: [BandPreset] = table.bands.compactMap { band in
        guard let group = band.menu, let lower = band.lowerMHz, let upper = band.upperMHz else { return nil }
        return BandPreset(band.menuName ?? band.name, group: group, lowerMHz: lower, upperMHz: upper,
                          mode: band.mode.flatMap(DemodMode.init(rawValue:)))
    }

    /// What people usually listen to on a frequency, and why.
    public struct UsualListening: Equatable, Sendable {
        public var mode: DemodMode
        /// A filter width, Hz, where the mode's default does not fit.
        public var filterWidth: Double?
        /// The band plan entry it came from: "FT8", "FM simplex calling".
        public var entry: String
    }

    /// The usual listening mode at `hertz`, or nil when the plan does not
    /// say. Always nil in the private bands.
    /// - Parameter table: the plan with the user's edits, or the built-in one.
    public static func usualListening(at hertz: Double, policy: PrivacyPolicy = .usDefault,
                                      table: BandPlanTable = BandPlan.table) -> UsualListening? {
        guard !policy.blockedBands.contains(where: { $0.lowerHz <= hertz && hertz <= $0.upperHz }),
              let usual = table.usualMode(at: hertz), let mode = DemodMode(rawValue: usual.mode) else { return nil }
        return UsualListening(mode: mode, filterWidth: usual.filterWidthHz, entry: usual.entry)
    }

    /// The built-in bands in `group`, in menu order.
    public static func presets(in group: String) -> [BandPreset] {
        presets.filter { $0.group == group }
    }

    /// A built-in or user band by its `id`, for restoring the Recent list.
    public static func band(withID id: String, userBands: [BandPreset] = []) -> BandPreset? {
        (userBands + presets).first { $0.id == id }
    }

    /// The menu text for `band`: its name with the centre frequency in
    /// parentheses, for example "SW 31 m (9.65 MHz)". The frequency is left
    /// out when the name already says it, as in "WWV 10 MHz".
    public static func menuLabel(for band: BandPreset) -> String {
        let center = centerText(band.centerHz)
        return band.name.contains(center) ? band.name : "\(band.name) (\(center))"
    }

    /// A short frequency, trailing zeros dropped: "216.5 kHz", "9.65 MHz",
    /// "1090 MHz" (radio users say MHz up to 10 GHz).
    static func centerText(_ hertz: Double) -> String {
        let (value, unit): (Double, String) = switch hertz {
        case 1e10...: (hertz / 1e9, "GHz")
        case 1e6...: (hertz / 1e6, "MHz")
        case 1e3...: (hertz / 1e3, "kHz")
        default: (hertz, "Hz")
        }
        var text = String(format: "%.3f", value)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text + " " + unit
    }

    /// Whether a receiver tuning `ranges` can reach any of `band`. With no
    /// ranges (no receiver open) every band counts as tunable.
    public static func isTunable(_ band: BandPreset, ranges: [FrequencyRange]) -> Bool {
        ranges.isEmpty || ranges.contains { band.lowerHz <= $0.upperHz && band.upperHz >= $0.lowerHz }
    }

    /// Where to tune for `band` with `usableWidth` of clean spectrum: the
    /// band's middle when it fits, otherwise its lower end.
    ///
    /// With `captureWidth` (the sample rate), the center is moved up where
    /// needed so the captured span starts at 0 Hz or above: at 2 MS/s the
    /// LW band's own center (216.5 kHz) would show negative frequencies.
    public static func tuningCenter(for band: BandPreset, usableWidth: Double, captureWidth: Double = 0) -> Double {
        let center: Double
        if band.widthHz <= usableWidth || usableWidth <= 0 {
            center = band.centerHz
        } else {
            center = band.lowerHz + usableWidth / 2
        }
        return max(center, captureWidth / 2)
    }

    /// The first band (built-in or the user's) containing `frequency`.
    public static func band(containing frequency: Double, userBands: [BandPreset] = []) -> BandPreset? {
        let all: [BandPreset] = userBands + presets
        // Prefer the narrowest match, so WWV wins over a broadcast band.
        return all.filter { $0.contains(frequency) }.min { $0.widthHz < $1.widthHz }
    }
}

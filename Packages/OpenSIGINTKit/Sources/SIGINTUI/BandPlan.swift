// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import SIGINTAudio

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

/// Common bands, US allocations (FCC Part 97 for amateur bands). Users add
/// their own with "Save Current as Band".
public enum BandPlan {
    public static let groups = ["Amateur", "Broadcast", "Utility", "Time signals"]

    public static let presets: [BandPreset] = {
        var bands: [BandPreset] = []
        let amateur: [(String, Double, Double, DemodMode)] = [
            ("160 m", 1.8, 2.0, .lsb), ("80 m", 3.5, 4.0, .lsb), ("60 m", 5.3305, 5.4065, .usb),
            ("40 m", 7.0, 7.3, .lsb), ("30 m", 10.1, 10.15, .cw), ("20 m", 14.0, 14.35, .usb),
            ("17 m", 18.068, 18.168, .usb), ("15 m", 21.0, 21.45, .usb), ("12 m", 24.89, 24.99, .usb),
            ("10 m", 28.0, 29.7, .usb), ("6 m", 50.0, 54.0, .usb), ("2 m", 144.0, 148.0, .nfm),
            ("1.25 m", 222.0, 225.0, .nfm), ("70 cm", 420.0, 450.0, .nfm), ("33 cm", 902.0, 928.0, .nfm),
        ]
        for (name, low, high, mode) in amateur {
            bands.append(BandPreset(name, group: "Amateur", lowerMHz: low, upperMHz: high, mode: mode))
        }
        let broadcast: [(String, Double, Double, DemodMode)] = [
            ("LW", 0.148, 0.285, .am), ("MW (AM)", 0.53, 1.71, .am), ("SW 120 m", 2.3, 2.5, .am),
            ("SW 90 m", 3.2, 3.4, .am), ("SW 75 m", 3.9, 4.0, .am), ("SW 60 m", 4.75, 5.06, .am),
            ("SW 49 m", 5.9, 6.2, .am), ("SW 41 m", 7.2, 7.45, .am), ("SW 31 m", 9.4, 9.9, .am),
            ("SW 25 m", 11.6, 12.1, .am), ("SW 22 m", 13.57, 13.87, .am), ("SW 19 m", 15.1, 15.8, .am),
            ("SW 16 m", 17.48, 17.9, .am), ("SW 13 m", 21.45, 21.85, .am), ("FM broadcast", 88.0, 108.0, .wfm),
        ]
        for (name, low, high, mode) in broadcast {
            bands.append(BandPreset(name, group: "Broadcast", lowerMHz: low, upperMHz: high, mode: mode))
        }
        let utility: [(String, Double, Double, DemodMode)] = [
            ("CB", 26.965, 27.405, .am), ("Airband", 118.0, 137.0, .am), ("NOAA weather radio", 162.4, 162.55, .nfm),
            ("Marine VHF", 156.0, 162.025, .nfm), ("MURS", 151.82, 154.6, .nfm), ("FRS/GMRS", 462.55, 467.725, .nfm),
            ("ISM 433 MHz", 433.05, 434.79, .nfm), ("LoRa / Meshtastic (US)", 902.0, 928.0, .nfm),
            ("ADS-B 1090", 1089.0, 1091.0, .am), ("Radiosondes", 400.0, 406.0, .nfm),
        ]
        for (name, low, high, mode) in utility {
            bands.append(BandPreset(name, group: "Utility", lowerMHz: low, upperMHz: high, mode: mode))
        }
        for mhz in [2.5, 5.0, 10.0, 15.0, 20.0, 25.0] {
            let name = String(format: "WWV %g MHz", mhz)
            bands.append(BandPreset(name, group: "Time signals", lowerMHz: mhz - 0.005, upperMHz: mhz + 0.005, mode: .am))
        }
        return bands
    }()

    /// Where to tune for `band` with `usableWidth` of clean spectrum: the
    /// band's middle when it fits, otherwise its lower end.
    public static func tuningCenter(for band: BandPreset, usableWidth: Double) -> Double {
        if band.widthHz <= usableWidth || usableWidth <= 0 { return band.centerHz }
        return band.lowerHz + usableWidth / 2
    }

    /// The first band (built-in or the user's) containing `frequency`.
    public static func band(containing frequency: Double, userBands: [BandPreset] = []) -> BandPreset? {
        let all: [BandPreset] = userBands + presets
        // Prefer the narrowest match, so WWV wins over a broadcast band.
        return all.filter { $0.contains(frequency) }.min { $0.widthHz < $1.widthHz }
    }
}

// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import SIGINTIdentify

/// The band plan bars' colors: dark ones with white text for bands, light
/// ones with black text for modes and channels, so the two are never
/// mistaken for each other.
enum BandBarColors {
    struct Swatch: Equatable {
        var name: String
        var red: Double
        var green: Double
        var blue: Double

        init(_ name: String, _ hex: Int) {
            self.name = name
            red = Double(hex >> 16 & 0xFF) / 255
            green = Double(hex >> 8 & 0xFF) / 255
            blue = Double(hex & 0xFF) / 255
        }
    }

    /// By `BandPlanTable.Band.kind`, in the color key's order.
    static let kinds: [(kind: String, swatch: Swatch)] = [
        ("amateur", Swatch("Amateur", 0x2C5F8A)),
        ("broadcast", Swatch("Broadcast", 0x6B4A86)),
        ("aviation", Swatch("Aviation", 0x3B6B3F)),
        ("marine", Swatch("Marine", 0x157A8C)),
        ("land", Swatch("Land mobile", 0x6A5A35)),
        ("personal", Swatch("Personal radio", 0x80592C)),
        ("government", Swatch("Government", 0x575B63)),
        ("private", Swatch("Private, blocked", 0x7A3F45)),
        ("satellite", Swatch("Satellite", 0x4A5596)),
        ("science", Swatch("Science", 0x7A3F6D)),
        ("ism", Swatch("Unlicensed (ISM)", 0x5C6A2F)),
        ("time", Swatch("Time signals", 0x6D5F7A)),
    ]

    static func swatch(kind: String) -> Swatch? { kinds.first { $0.kind == kind }?.swatch }

    static func swatch(_ family: BandPlanTable.Family) -> Swatch {
        switch family {
        case .cw: return Swatch("CW", 0xD1B548)
        case .data: return Swatch("Data", 0x66B88F)
        case .voice: return Swatch("SSB and AM voice", 0x86BDEB)
        case .fm: return Swatch("FM and digital voice", 0xE08FB5)
        case .mixed: return Swatch("Mixed", 0xB3A6DA)
        case .other: return Swatch("Other", 0xA6ABB4)
        }
    }
}

// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTIdentify

/// One color of the band plan bars.
struct BandBarSwatch: Equatable, Sendable {
    let hex: Int

    var red: Double { Double(hex >> 16 & 0xFF) / 255 }
    var green: Double { Double(hex >> 8 & 0xFF) / 255 }
    var blue: Double { Double(hex & 0xFF) / 255 }

    /// Relative luminance, as WCAG defines it.
    var luminance: Double {
        func linear(_ value: Double) -> Double { value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    static func contrast(_ a: BandBarSwatch, _ b: BandBarSwatch) -> Double {
        let light = max(a.luminance, b.luminance), dark = min(a.luminance, b.luminance)
        return (light + 0.05) / (dark + 0.05)
    }

    static let darkInk = BandBarSwatch(hex: 0x10131A)
    static let white = BandBarSwatch(hex: 0xFFFFFF)

    /// The text color that reads best on this one.
    var ink: BandBarSwatch { Self.contrast(self, Self.darkInk) >= Self.contrast(self, Self.white) ? Self.darkInk : Self.white }
}

/// The color schemes for the band plan, on the bars above the waterfall and
/// in the Band Plan window.
public enum BandPlanColors: String, CaseIterable, Identifiable, Sendable, Codable {
    case clear, lightBands, vivid, coolAndWarm, colorBlindSafe, muted

    public var id: String { rawValue }

    public var name: String {
        switch self {
        case .clear: return "Clear"
        case .lightBands: return "Light Bands"
        case .vivid: return "Vivid"
        case .coolAndWarm: return "Cool and Warm"
        case .colorBlindSafe: return "Color-Blind Safe"
        case .muted: return "Muted"
        }
    }

    /// By `BandPlanTable.Band.kind`, in the color key's order.
    static let kinds: [(kind: String, name: String)] = [
        ("amateur", "Amateur"), ("broadcast", "Broadcast"), ("aviation", "Aviation"), ("marine", "Marine"),
        ("land", "Land mobile"), ("personal", "Personal radio"), ("government", "Government"),
        ("private", "Private, blocked"), ("satellite", "Satellite"), ("science", "Science"),
        ("ism", "Unlicensed (ISM)"), ("time", "Time signals"),
    ]

    static let families: [BandPlanTable.Family] = [.cw, .data, .voice, .fm, .mixed, .other]

    static func name(_ family: BandPlanTable.Family) -> String {
        switch family {
        case .cw: return "CW"
        case .data: return "Data"
        case .voice: return "SSB and AM voice"
        case .fm: return "FM and digital voice"
        case .mixed: return "Mixed"
        case .other: return "Other"
        }
    }

    /// The bands' colors in the order of `kinds`, then the signals' in the
    /// order of `families`.
    private var hexes: (bands: [Int], signals: [Int]) {
        switch self {
        case .clear:
            return ([0x5AB0FF, 0xBE90FF, 0x5FD38D, 0x35D0D6, 0xFFC857, 0xFF9F5A,
                    0x9DB8F0, 0xFF7A7A, 0x8E9BFF, 0xF08FD8, 0xB5DB4C, 0xDDA6F5],
                    [0xFFE14D, 0x0FA968, 0x74C6FF, 0xFF8CC0, 0xB08CFF, 0xE6EBF5])
        case .lightBands:
            return ([0xA8D4FF, 0xDCC2FF, 0xB5EBC4, 0xA5ECEC, 0xFFE3A1, 0xFFCBA1,
                    0xC6D5F7, 0xFFB3B3, 0xC3C9FF, 0xFAC2EA, 0xDBF09C, 0xEBCBFA],
                    [0xFFD000, 0x009C6C, 0x4AA8FF, 0xFF75B5, 0x9A6BFF, 0xD3DCF0])
        case .vivid:
            return ([0x2E9BFF, 0xB46BFF, 0x22C55E, 0x06BFDC, 0xF7B500, 0xFF7F24,
                    0x7F9EF0, 0xFF4F6B, 0x7885FF, 0xF453A6, 0x9FD41C, 0xD06CF5],
                    [0xFFE500, 0x00A868, 0x4CC3FF, 0xFF63B2, 0xA070FF, 0xD9E4F7])
        case .coolAndWarm:
            return ([0x4FB4FF, 0x8FA6FF, 0x4FDDB0, 0x2FD0EA, 0x9BE3A0, 0x6FE0D0,
                    0xA4C4FF, 0xFF8A8A, 0xB3A2FF, 0x8BD8F2, 0xB6E86E, 0xCDB6FF],
                    [0xFFE04A, 0xF57F17, 0xFFF4CF, 0xFF8CB8, 0xD98BFF, 0xDCC3A0])
        case .colorBlindSafe:
            return ([0x5C9BFF, 0xFF8822, 0x33CC77, 0x66DDEE, 0xBBDD11, 0xEEFF44,
                    0x99AAFF, 0xEE3311, 0xAAFFEE, 0xDD11CC, 0xFFAAAA, 0xBB6688],
                    [0xFFFF6F, 0x00A198, 0x8BE6FF, 0xE9631F, 0xC35BFF, 0xDFBF79])
        case .muted:
            return ([0x8FB3D1, 0xB5A3CC, 0x9CC4A4, 0x8CC0C4, 0xD3C08C, 0xD9AE8A,
                    0xAAB4C6, 0xD19A9A, 0xA3A9D1, 0xCBA3C0, 0xB9C48A, 0xBDB0CC],
                    [0xDCC878, 0x5FA384, 0x9CC8E8, 0xD98FAF, 0xA38CC9, 0xDCE0E8])
        }
    }

    func swatch(kind: String) -> BandBarSwatch? {
        Self.kinds.firstIndex { $0.kind == kind }.map { BandBarSwatch(hex: hexes.bands[$0]) }
    }

    func swatch(_ family: BandPlanTable.Family) -> BandBarSwatch {
        BandBarSwatch(hex: hexes.signals[Self.families.firstIndex(of: family) ?? Self.families.count - 1])
    }

    /// The color of an entry of any kind: a band's use, or else the signal.
    func swatch(of entry: BandBarEntry) -> BandBarSwatch {
        guard let kind = entry.bandKind else { return swatch(entry.family) }
        return swatch(kind: kind) ?? BandBarSwatch(hex: 0x545454)
    }
}

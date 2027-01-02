// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTOperations

/// Every live decoder a memory can start, by the name it is saved under.
/// (`LiveDecoder` has only those the signal matches can offer.)
enum MemoryDecoder: String, CaseIterable, Identifiable, Sendable {
    case cw, rtty, fsk, psk31, mfsk16, ft8, ft4, wspr, aprs, sstv, selcal, dstar, p25, fusion, mesh, adsb, radiosonde

    var id: String { rawValue }

    var name: String {
        switch self {
        case .cw: return "CW"
        case .rtty: return "RTTY"
        case .fsk: return "FSK"
        case .psk31: return "PSK31"
        case .mfsk16: return "MFSK16"
        case .ft8: return "FT8"
        case .ft4: return "FT4"
        case .wspr: return "WSPR"
        case .aprs: return "APRS"
        case .sstv: return "SSTV"
        case .selcal: return "SELCAL"
        case .dstar: return "D-STAR"
        case .p25: return "P25"
        case .fusion: return "System Fusion"
        case .mesh: return "Meshtastic"
        case .adsb: return "ADS-B"
        case .radiosonde: return "Weather balloons"
        }
    }

    /// Its switch.
    var path: WritableKeyPath<DecoderSettings, Bool> {
        switch self {
        case .cw: return \.cwLive
        case .rtty: return \.rttyLive
        case .fsk: return \.fskLive
        case .psk31: return \.psk31Live
        case .mfsk16: return \.mfsk16Live
        case .ft8: return \.ft8Live
        case .ft4: return \.ft4Live
        case .wspr: return \.wsprLive
        case .aprs: return \.aprsLive
        case .sstv: return \.sstvLive
        case .selcal: return \.selcalLive
        case .dstar: return \.dstarLive
        case .p25: return \.p25Live
        case .fusion: return \.fusionLive
        case .mesh: return \.meshLive
        case .adsb: return \.adsbLive
        case .radiosonde: return \.sondeLive
        }
    }
}

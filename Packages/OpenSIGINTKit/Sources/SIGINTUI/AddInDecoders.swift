// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation) && (os(macOS) || os(Linux))
import Foundation

/// A kind of signal that needs a separate program the user adds: this app
/// has no decoder for it. Settings > Decoders lists them.
enum AddInDecoder: String, CaseIterable, Identifiable {
    case hdRadio, digitalVoice

    struct Status: Equatable {
        var isReady: Bool
        var text: String
    }

    var id: String { rawValue }

    var name: String {
        switch self {
        case .hdRadio: return "HD Radio"
        case .digitalVoice: return "Digital voice"
        }
    }

    var summary: String {
        switch self {
        case .hdRadio: return "Station names, titles and the HD1 to HD4 programs. Uses nrsc5."
        case .digitalVoice: return "Voice from P25, DMR, NXDN, System Fusion, D-STAR and TETRA. Uses DSD-neo."
        }
    }

    /// Opens the dialog with the steps.
    func buttonTitle(isReady: Bool) -> String {
        if isReady { return "Details…" }
        return self == .hdRadio ? "Set Up…" : "How to Connect…"
    }
}

extension DecoderController {
    /// nrsc5 is found on the Mac. DSD-neo is started by the user, so all
    /// the app can tell is whether a program is connected.
    func status(of addIn: AddInDecoder) -> AddInDecoder.Status {
        switch addIn {
        case .hdRadio:
            guard let program = hdRadio.decoder else { return .init(isReady: false, text: "Needs an add-in: nrsc5 is not on this Mac") }
            return .init(isReady: true, text: "Ready: " + program.path)
        case .digitalVoice:
            if case let .sending(_, programs) = link.state, programs > 0 {
                return .init(isReady: true, text: "Connected: a program is getting the Listen channel")
            }
            return .init(isReady: false, text: link.isOn ? "Waiting for DSD-neo to connect" : "Needs an add-in: DSD-neo is not connected")
        }
    }
}
#endif

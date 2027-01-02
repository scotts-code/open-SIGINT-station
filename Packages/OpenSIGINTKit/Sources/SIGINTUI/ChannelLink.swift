// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import Observation
import SIGINTCore
import SIGINTDecode
import SIGINTOperations
import SIGINTStation

/// What the outside decoder is asked to decode, for the command to copy.
public enum OutsideMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case p25Phase1, p25Phase2, dmr, dstar, systemFusion, nxdnNarrow, nxdnWide, tetra, automatic

    public var id: String { rawValue }

    public var name: String {
        switch self {
        case .p25Phase1: return "P25 Phase 1"
        case .p25Phase2: return "P25 Phase 2"
        case .dmr: return "DMR"
        case .dstar: return "D-STAR"
        case .systemFusion: return "System Fusion"
        case .nxdnNarrow: return "NXDN, 6.25 kHz"
        case .nxdnWide: return "NXDN, 12.5 kHz"
        case .tetra: return "TETRA"
        case .automatic: return "Not sure (all but TETRA)"
        }
    }

    /// DSD-neo's option for the mode (its docs/cli.md).
    var option: String {
        switch self {
        case .p25Phase1: return "-f1"
        case .p25Phase2: return "-f2"
        case .dmr: return "-fs"
        case .dstar: return "-fd"
        case .systemFusion: return "-fy"
        case .nxdnNarrow: return "-fi"
        case .nxdnWide: return "-fn"
        case .tetra: return "-fT"
        case .automatic: return "-fa"
        }
    }
}

/// Sends the signal around the Listen frequency to a decoder the user
/// installed: raw I/Q over a connection only programs on this Mac can
/// open. The app includes no such decoder. Off at every launch.
@MainActor
@Observable
public final class ChannelLink {
    public typealias State = ChannelLinkState

    public private(set) var state = State.off
    /// Samples per second sent, for the command; nil until a receiver streams.
    public private(set) var sampleRate: Double?
    public var mode = OutsideMode.p25Phase1
    /// 0 to 65535; used the next time the link is turned on.
    public var port: UInt16 = 7_355

    @ObservationIgnored weak var station: StationController?
    @ObservationIgnored private var engine: ChannelLinkEngine?
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var lastHz: Double?

    public init() {}

    public var isOn: Bool { state != .off }

    /// Turns the link on or off. Returns an error text if the port cannot be used.
    @discardableResult
    public func setOn(_ on: Bool) -> String? {
        guard on != isOn else { return nil }
        guard on else {
            loop?.cancel()
            loop = nil
            engine = nil
            state = .off
            sampleRate = nil
            lastHz = nil
            station?.log("Sending the channel to another program: off")
            return nil
        }
        do {
            let server = try LocalSampleServer(port: port)
            port = server.port
            engine = ChannelLinkEngine(server: server)
        } catch {
            return (error as? LocalSampleServer.Failure)?.text ?? error.localizedDescription
        }
        state = .waiting("Waiting for a receiver.")
        station?.log("Sending the channel to another program: on, port \(port) on this Mac")
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.step()
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        return nil
    }

    func step() async {
        guard let engine else { return }
        var next: State
        if station?.selfTest.isRunning == true {
            await engine.idle()
            guard self.engine === engine else { return }
            next = .waiting(SelfTestController.pausedText)
        } else if let station, station.receiver != nil {
            let result = await engine.step(capture: station.capture, channel: station.displayedChannel,
                                           listenHz: station.audio.demod.vfoFrequency, usableHalfWidth: station.usableWidth / 2,
                                           policy: station.privacyPolicy)
            // Turned off, or off and on again, while this ran.
            guard self.engine === engine else { return }
            next = result.state
            if let rate = result.sampleRate, rate != sampleRate { sampleRate = rate }
            if case let .sending(hz, _) = next, hz != lastHz {
                lastHz = hz
                station.log("Sending \(FrequencyLabel.mhz(hz)) to another program")
            }
        } else {
            await engine.idle()
            guard self.engine === engine else { return }
            next = .waiting("Waiting for a receiver.")
        }
        if next != state { state = next }
    }

    /// What is being sent and who gets it.
    var statusText: String {
        switch state {
        case .off: return "Off"
        case let .waiting(reason): return reason
        case let .sending(hz, programs):
            let who = programs == 0 ? "no program connected yet" : programs == 1 ? "1 program connected" : "\(programs) programs connected"
            return "Sending \(FrequencyLabel.mhz(hz)), 30 kHz wide: \(who)"
        }
    }

    /// The Terminal command that connects DSD-neo to the link.
    public var command: String? {
        guard let sampleRate, let hz = lastHz else { return nil }
        return Self.command(mode: mode, port: port, sampleRate: sampleRate, frequencyHz: hz)
    }

    nonisolated static func command(mode: OutsideMode, port: UInt16, sampleRate: Double, frequencyHz: Double) -> String {
        "./dsd-neo.sh \(mode.option) -i iqtcp:127.0.0.1:\(port):\(Int(sampleRate)):cf32:\(Int(frequencyHz.rounded()))"
    }
}
#endif

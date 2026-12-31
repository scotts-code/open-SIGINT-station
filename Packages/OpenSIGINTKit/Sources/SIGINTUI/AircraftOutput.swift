// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import Observation
import SIGINTDecode

/// Hands the aircraft messages a receiver hears to map programs on this
/// Mac, in the two formats such programs read. It listens on 127.0.0.1
/// only and connects to nothing itself. Off at every launch.
@MainActor
@Observable
public final class AircraftOutput {
    public private(set) var isOn = false
    /// Programs connected now.
    public private(set) var programs = 0
    /// Messages handed out since it was turned on.
    public private(set) var sent = 0
    /// Used the next time it is turned on.
    public var beastPort: UInt16 = 30_005
    public var baseStationPort: UInt16 = 30_003

    @ObservationIgnored weak var station: StationController?
    @ObservationIgnored private var beast: LocalSampleServer?
    @ObservationIgnored private var baseStation: LocalSampleServer?
    @ObservationIgnored private var loop: Task<Void, Never>?

    public init() {}

    /// Turns it on or off. Returns an error text if a port cannot be used.
    @discardableResult
    public func setOn(_ on: Bool) -> String? {
        guard on != isOn else { return nil }
        guard on else {
            loop?.cancel()
            loop = nil
            beast = nil
            baseStation = nil
            isOn = false
            programs = 0
            station?.log("Sending aircraft to other programs: off")
            return nil
        }
        do {
            let first = try LocalSampleServer(port: beastPort)
            let second = try LocalSampleServer(port: baseStationPort)
            (beast, baseStation) = (first, second)
            (beastPort, baseStationPort) = (first.port, second.port)
        } catch {
            return (error as? LocalSampleServer.Failure)?.text ?? error.localizedDescription
        }
        isOn = true
        sent = 0
        station?.log("Sending aircraft to other programs: on, ports \(beastPort) and \(baseStationPort) on this Mac")
        loop = Task { [weak self] in
            while !Task.isCancelled {
                self?.serve(Data(), Data())
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
        return nil
    }

    /// One line for the Aircraft tab.
    func status(isLive: Bool, hasReceiver: Bool) -> String {
        guard isOn else { return "Off" }
        let who = programs == 0 ? "no program connected yet" : programs == 1 ? "1 program connected" : "\(programs) programs connected"
        if !hasReceiver { return "On, " + who + "; nothing to send without a receiver (recordings are not sent)" }
        if !isLive { return "On, " + who + "; turn on Live ADS-B to send" }
        return "On, " + who + ", \(sent) messages sent"
    }

    /// Messages just added to the list, each with its aircraft as it is after it.
    func send(_ heard: [HeardFrame]) {
        guard isOn, !heard.isEmpty else { return }
        var raw = Data(), text = ""
        for h in heard {
            raw.append(contentsOf: AircraftFeedFormat.beast(h.frame, at: h.time, powerDBFS: h.powerDBFS))
            // One message alone may be a chance hit in noise.
            if h.aircraft.frames > 1 { text += AircraftFeedFormat.baseStation(h.frame, of: h.aircraft, at: h.time) }
        }
        serve(raw, Data(text.utf8))
        sent += heard.count
    }

    /// Takes in programs that want to connect, and lets go of those that left.
    private func serve(_ raw: Data, _ text: Data) {
        guard let beast, let baseStation else { return }
        beast.acceptWaiting()
        baseStation.acceptWaiting()
        beast.send(raw)
        baseStation.send(text)
        let now = beast.clientCount + baseStation.clientCount
        if now != programs { programs = now }
    }
}

/// A Mode S message and the aircraft it belongs to, as it stands after it.
struct HeardFrame: Sendable {
    var frame: ModeSFrame
    var aircraft: Aircraft
    var time: Date
    var powerDBFS: Double?
}
#endif

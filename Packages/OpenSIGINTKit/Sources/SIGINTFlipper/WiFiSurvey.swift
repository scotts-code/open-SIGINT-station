// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// An access point seen in a Flipper scan.
public struct WiFiAccessPoint: Equatable, Sendable {
    /// nil for entries from Marauder's list output, which omits the BSSID.
    public var bssid: MACAddress?
    public var ssid: String?
    public var channel: Int?
    public var security: WiFiSecurity
    public var strongestRSSIDBm: Int?
    public var lastRSSIDBm: Int?
    public var firstSeen: Double?
    public var lastSeen: Double?
    public var framesSeen: Int

    public var frequencyMHz: Double? { channel.flatMap(WiFiChannel.frequencyMHz(channel:)) }
}

/// A client device's probes: the networks it asked for.
public struct WiFiProbingClient: Equatable, Sendable {
    public var address: MACAddress
    /// Randomized (locally administered) addresses change often and do not
    /// identify a device.
    public var isRandomised: Bool { address.isLocallyAdministered }
    public var requestedSSIDs: [String]
    public var probes: Int
    public var strongestRSSIDBm: Int?
}

/// A record for the station's signal log: what the Flipper heard, when and
/// where in frequency. Kept free of other modules so the signal log can
/// take it as it is.
public struct ImportedDetection: Equatable, Sendable {
    public var source: String
    /// Seconds from the start of the scan, when known.
    public var time: Double?
    public var frequencyHz: Double?
    /// Nominal occupied bandwidth (20 MHz for these Wi-Fi channels).
    public var bandwidthHz: Double?
    public var label: String
    public var levelDBm: Int?
}

/// Builds the survey from scan observations: one entry per access point
/// and per probing client.
public struct WiFiSurvey: Sendable {
    public private(set) var accessPoints: [WiFiAccessPoint] = []
    public private(set) var clients: [WiFiProbingClient] = []
    public static let source = "Flipper Zero (ESP32 Marauder)"

    public init(_ observations: [WiFiObservation] = []) {
        observations.forEach { add($0) }
    }

    public mutating func add(_ obs: WiFiObservation) {
        switch obs.kind {
        case .beacon, .probeResponse, .accessPointSummary:
            let index = accessPoints.firstIndex { ap in
                if let bssid = obs.address { return ap.bssid == bssid }
                return ap.bssid == nil && ap.ssid == obs.ssid && ap.channel == obs.channel
            }
            var ap = index.map { accessPoints[$0] } ?? WiFiAccessPoint(
                bssid: obs.address, ssid: obs.ssid, channel: obs.channel, security: obs.security ?? .unknown,
                strongestRSSIDBm: nil, lastRSSIDBm: nil, firstSeen: obs.time, lastSeen: obs.time, framesSeen: 0
            )
            if ap.ssid == nil { ap.ssid = obs.ssid }
            if let channel = obs.channel { ap.channel = channel }
            if let security = obs.security, security > ap.security { ap.security = security }
            if let rssi = obs.rssiDBm {
                ap.strongestRSSIDBm = max(ap.strongestRSSIDBm ?? rssi, rssi)
                ap.lastRSSIDBm = rssi
            }
            if let t = obs.time {
                ap.firstSeen = min(ap.firstSeen ?? t, t)
                ap.lastSeen = max(ap.lastSeen ?? t, t)
            }
            ap.framesSeen += 1
            if let index { accessPoints[index] = ap } else { accessPoints.append(ap) }
        case .probeRequest:
            guard let address = obs.address else { return }
            let index = clients.firstIndex { $0.address == address }
            var client = index.map { clients[$0] } ?? WiFiProbingClient(address: address, requestedSSIDs: [], probes: 0)
            if let ssid = obs.ssid, !client.requestedSSIDs.contains(ssid) { client.requestedSSIDs.append(ssid) }
            client.probes += 1
            if let rssi = obs.rssiDBm { client.strongestRSSIDBm = max(client.strongestRSSIDBm ?? rssi, rssi) }
            if let index { clients[index] = client } else { clients.append(client) }
        }
    }

    /// One signal-log record per access point, strongest first.
    public var detections: [ImportedDetection] {
        accessPoints
            .sorted { ($0.strongestRSSIDBm ?? Int.min) > ($1.strongestRSSIDBm ?? Int.min) }
            .map { ap in
                let name = ap.ssid.map { "\"\($0)\"" } ?? "hidden network"
                let security = ap.security == .unknown ? "" : ", \(ap.security.rawValue.uppercased())"
                return ImportedDetection(
                    source: Self.source, time: ap.firstSeen, frequencyHz: ap.frequencyMHz.map { $0 * 1e6 },
                    bandwidthHz: ap.frequencyMHz == nil ? nil : 20e6,
                    label: "Wi-Fi access point \(name)\(ap.channel.map { " on channel \($0)" } ?? "")\(security)",
                    levelDBm: ap.strongestRSSIDBm
                )
            }
    }
}

/// Imports a file saved by the Flipper's Marauder app: a pcap capture or
/// a text log, told apart by content.
public enum FlipperImport {
    public struct Summary: Sendable {
        public var survey: WiFiSurvey
        public var observations: [WiFiObservation]
        /// Frames or lines that were not scan results.
        public var skipped: Int
        public var truncated: Bool
    }

    public static func load(_ bytes: [UInt8]) throws -> Summary {
        if bytes.count >= 4, [0xA1B2_C3D4, 0xA1B2_3C4D, 0xD4C3_B2A1, 0x4D3C_B2A1].contains(PcapFile.u32(bytes, 0, bigEndian: false)) {
            let result = try WiFiPcapImporter.load(bytes)
            return Summary(survey: WiFiSurvey(result.observations), observations: result.observations, skipped: result.framesSkipped, truncated: result.truncated)
        }
        let result = MarauderLogParser.parse(String(decoding: bytes, as: UTF8.self))
        return Summary(survey: WiFiSurvey(result.observations), observations: result.observations, skipped: result.linesSkipped, truncated: false)
    }

    public static func load(contentsOf url: URL) throws -> Summary {
        try load(Array(Data(contentsOf: url)))
    }
}

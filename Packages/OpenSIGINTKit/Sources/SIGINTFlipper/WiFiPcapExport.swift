// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore

/// Writes a cleaned copy of one or more Wi-Fi captures for Wireshark.
///
/// Only management frames that describe networks are kept: beacons and
/// probe responses, and probe requests when asked for. Data, control and
/// every other frame are dropped without being read, because Wi-Fi
/// payloads are identification only (requirement N-12). Probe requests are
/// left out by default because they carry the addresses of nearby phones
/// and laptops and the network names those devices remember.
///
/// Frames keep their link type (raw 802.11 or radiotap) and their bytes,
/// so Wireshark's own 802.11 dissector shows every field. Several captures
/// are merged in time order; they must share a link type.
public enum WiFiPcapExport {
    public struct Options: Sendable, Equatable {
        /// Keep probe requests (off by default; see the type's notes).
        public var includeProbeRequests: Bool
        /// Keep only beacons and probe responses from these access points
        /// (and probe requests to them, by SSID). nil keeps every network.
        public var networks: Set<MACAddress>?
        /// Added to every timestamp. Marauder stamps packets with seconds
        /// since the board started, which Wireshark shows as January 1970;
        /// pass the capture's real start time to fix the dates.
        public var timeOffset: Double

        public init(includeProbeRequests: Bool = false, networks: Set<MACAddress>? = nil, timeOffset: Double = 0) {
            self.includeProbeRequests = includeProbeRequests
            self.networks = networks
            self.timeOffset = timeOffset
        }
    }

    public struct Result: Sendable {
        public var pcap: Data
        public var linkType: UInt32
        public var framesKept: Int
        /// Data, control and other frames, never read.
        public var framesDropped: Int
        /// Probe requests left out because `includeProbeRequests` was off.
        public var probeRequestsLeftOut: Int
        /// True when an input ended partway through a record.
        public var truncated: Bool
    }

    public enum ExportError: Error, Equatable {
        case noCaptures
        case unsupportedLinkType(UInt32)
        /// The captures mix raw 802.11 and radiotap.
        case mixedLinkTypes([UInt32])
    }

    /// Cleans and merges captures given as file bytes.
    public static func export(_ captures: [[UInt8]], options: Options = .init()) throws -> Result {
        try export(files: captures.map { try PcapFile(bytes: $0) }, options: options)
    }

    public static func export(files: [PcapFile], options: Options = .init()) throws -> Result {
        guard let first = files.first else { throw ExportError.noCaptures }
        let types = Array(Set(files.map(\.linkType))).sorted()
        guard types.count == 1 else { throw ExportError.mixedLinkTypes(types) }
        guard first.linkType == PcapFile.linkTypeIEEE80211 || first.linkType == PcapFile.linkTypeRadiotap else {
            throw ExportError.unsupportedLinkType(first.linkType)
        }
        let radiotap = first.linkType == PcapFile.linkTypeRadiotap

        // SSIDs of the chosen networks, so probe requests to them can be kept.
        var chosenSSIDs: Set<String> = []
        if let networks = options.networks {
            for file in files {
                for record in file.records {
                    guard let frame = managementFrame(record.data, radiotap: radiotap),
                          let obs = IEEE80211.observation(frame: frame, rssi: nil, channelFromRadio: nil, time: nil),
                          obs.kind != .probeRequest, let address = obs.address, networks.contains(address),
                          let ssid = obs.ssid else { continue }
                    chosenSSIDs.insert(ssid)
                }
            }
        }

        var kept: [PcapFile.Record] = []
        var dropped = 0
        var probesLeftOut = 0
        for file in files {
            for record in file.records {
                guard let frame = managementFrame(record.data, radiotap: radiotap),
                      let obs = IEEE80211.observation(frame: frame, rssi: nil, channelFromRadio: nil, time: nil) else {
                    dropped += 1
                    continue
                }
                if obs.kind == .probeRequest {
                    guard options.includeProbeRequests else { probesLeftOut += 1; continue }
                    if options.networks != nil {
                        guard let ssid = obs.ssid, chosenSSIDs.contains(ssid) else { continue }
                    }
                } else if let networks = options.networks {
                    guard let address = obs.address, networks.contains(address) else { continue }
                }
                kept.append(record)
            }
        }
        // Stable sort, so equal times keep file order.
        let ordered = kept.enumerated().sorted { a, b in
            a.element.timestamp != b.element.timestamp ? a.element.timestamp < b.element.timestamp : a.offset < b.offset
        }
        var writer = PcapWriter(linkType: first.linkType)
        for (_, record) in ordered {
            writer.append(timestamp: record.timestamp + options.timeOffset, data: record.data, originalLength: record.originalLength)
        }
        return Result(pcap: writer.data, linkType: first.linkType, framesKept: writer.packetCount, framesDropped: dropped,
                      probeRequestsLeftOut: probesLeftOut, truncated: files.contains(where: \.truncated))
    }

    /// The 802.11 frame of a record, without its radiotap header or FCS,
    /// or nil if the record is not a management frame. Only the frame
    /// control field is looked at before deciding.
    static func managementFrame(_ data: [UInt8], radiotap: Bool) -> [UInt8]? {
        var frame = data
        if radiotap {
            guard let radio = RadiotapInfo(frame) else { return nil }
            frame = Array(frame[radio.length...])
            if radio.hasFCS, frame.count >= 4 { frame.removeLast(4) }
        }
        guard frame.count >= 24, (frame[0] >> 2) & 0x3 == 0 else { return nil }
        return frame
    }
}

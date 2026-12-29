// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// A Meshtastic packet as received: the plain header, and the body if the
/// user is a member of its channel.
public struct MeshtasticPacket: Sendable, Equatable {
    public enum Body: Sendable, Equatable {
        /// Decrypted with a channel from the user's keyring.
        case decrypted(channel: String, data: MeshtasticData)
        /// On a channel the user is not a member of: identified, not read.
        case notMember
        /// A direct message encrypted to one node's public key (channel
        /// hash 0): only that node can read it.
        case directMessage
        /// A channel matched by hash, but the body did not parse with any
        /// candidate key (a hash collision or a damaged packet).
        case undecodable
    }

    public var header: MeshtasticPacketHeader
    /// Encrypted bytes after the header.
    public var encryptedLength: Int
    public var body: Body

    /// The decoded payload of the common ports, when the body was decrypted.
    public var user: MeshtasticUser? {
        guard case .decrypted(_, let data) = body, data.port == .nodeInfo else { return nil }
        return try? MeshtasticUser(protobuf: data.payload)
    }

    public var position: MeshtasticPosition? {
        guard case .decrypted(_, let data) = body, data.port == .position else { return nil }
        return try? MeshtasticPosition(protobuf: data.payload)
    }
}

/// Turns LoRa frame payloads into Meshtastic packets.
public struct MeshtasticDecoder: Sendable {
    public var keyring: MeshtasticKeyring

    public init(keyring: MeshtasticKeyring = MeshtasticKeyring()) {
        self.keyring = keyring
    }

    public enum DecodeError: Error, Equatable {
        /// Shorter than the 16-byte header: not a Meshtastic packet.
        case tooShort(Int)
    }

    public func decode(_ bytes: [UInt8]) throws -> MeshtasticPacket {
        guard let header = MeshtasticPacketHeader(bytes: bytes) else { throw DecodeError.tooShort(bytes.count) }
        let encrypted = Array(bytes.dropFirst(MeshtasticPacketHeader.size))
        var packet = MeshtasticPacket(header: header, encryptedLength: encrypted.count, body: .notMember)
        // Public-key direct messages carry channel hash 0 and a single
        // destination; they are never decrypted here.
        if header.channelHash == 0, !header.destination.isBroadcast, keyring.candidates(hash: 0).isEmpty {
            packet.body = .directMessage
            return packet
        }
        let candidates = keyring.candidates(hash: header.channelHash)
        guard !candidates.isEmpty else { return packet }
        packet.body = .undecodable
        for channel in candidates {
            guard let plain = channel.crypt(encrypted, packetID: header.packetID, sender: header.sender),
                  let data = try? MeshtasticData(protobuf: plain) else { continue }
            packet.body = .decrypted(channel: channel.name, data: data)
            break
        }
        return packet
    }

    /// Builds the on-air bytes of a packet: for synthetic test signals only
    /// (the app never transmits).
    static func encode(header: MeshtasticPacketHeader, data: MeshtasticData, channel: MeshtasticChannel) -> [UInt8] {
        let body = channel.crypt(data.protobuf, packetID: header.packetID, sender: header.sender) ?? []
        return header.bytes + body
    }
}

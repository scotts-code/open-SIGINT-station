// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// A Meshtastic channel the user belongs to: its name and pre-shared key.
///
/// Privacy rule (requirements, "Legal and privacy"): the app decrypts only
/// channels the user is a member of. A packet on any other channel is
/// identified from its plain header and nothing more. The keyring starts
/// empty; the user adds their own channels, including the default public
/// channel if they use it.
public struct MeshtasticChannel: Equatable, Sendable {
    public var name: String
    /// The expanded AES key: 16 or 32 bytes, or empty for an unencrypted channel.
    public let key: [UInt8]

    /// The firmware's default key, which the one-byte PSK 0x01 ("AQ==", the
    /// "default" key in the apps) expands to (src/mesh/Channels.h).
    public static let defaultKey: [UInt8] = [
        0xD4, 0xF1, 0xBB, 0x3A, 0x20, 0x29, 0x07, 0x59, 0xF0, 0xBC, 0xFF, 0xAB, 0xCF, 0x4E, 0x69, 0x01,
    ]

    /// A channel from its name and PSK as the apps show it (base64 or raw
    /// bytes). Follows the firmware's expansion: an empty PSK or the single
    /// byte 0 means no encryption; a single byte n from 1 to 255 is the
    /// default key with its last byte increased by n - 1; shorter keys are
    /// zero-padded to 16 bytes, and keys of 17 to 31 bytes to 32.
    public init(name: String, psk: [UInt8]) {
        self.name = name
        switch psk.count {
        case 0:
            key = []
        case 1:
            if psk[0] == 0 {
                key = []
            } else {
                var k = Self.defaultKey
                k[15] &+= psk[0] - 1
                key = k
            }
        case 2..<16:
            key = psk + [UInt8](repeating: 0, count: 16 - psk.count)
        case 16, 32:
            key = psk
        case 17..<32:
            key = psk + [UInt8](repeating: 0, count: 32 - psk.count)
        default:
            key = Array(psk.prefix(32))
        }
    }

    /// From a base64 PSK as shown in the Meshtastic apps, for example "AQ==".
    public init?(name: String, base64PSK: String) {
        guard let data = Data(base64Encoded: base64PSK) else { return nil }
        self.init(name: name, psk: Array(data))
    }

    /// The default public channel of a preset: its display name and key 1.
    public static func defaultChannel(for preset: MeshtasticPreset) -> MeshtasticChannel {
        MeshtasticChannel(name: preset.displayName, psk: [1])
    }

    public var isEncrypted: Bool { !key.isEmpty }

    /// The channel hash in each packet header: XOR of the name's bytes,
    /// XORed with the XOR of the key's bytes (Channels::generateHash).
    public var hash: UInt8 {
        let n = name.utf8.reduce(UInt8(0), ^)
        return key.reduce(n, ^)
    }

    /// Meshtastic's AES-CTR: the initial counter block is the packet ID as
    /// a little-endian 64-bit number, then the sender's node number as a
    /// little-endian 32-bit number, then four zero bytes that count up
    /// (CryptoEngine::initNonce). Encryption and decryption are the same.
    public func crypt(_ bytes: [UInt8], packetID: UInt32, sender: MeshtasticNodeID) -> [UInt8]? {
        guard isEncrypted else { return bytes }
        var counter = [UInt8](repeating: 0, count: 16)
        for i in 0..<4 { counter[i] = UInt8(packetID >> (8 * UInt32(i)) & 0xFF) }
        for i in 0..<4 { counter[8 + i] = UInt8(sender.rawValue >> (8 * UInt32(i)) & 0xFF) }
        return AESCounterMode.apply(key: key, counter: counter, to: bytes)
    }
}

/// The channels the user is a member of. Empty by default: nothing is
/// decrypted until the user adds a channel.
public struct MeshtasticKeyring: Sendable, Equatable {
    public var channels: [MeshtasticChannel]

    public init(channels: [MeshtasticChannel] = []) {
        self.channels = channels
    }

    /// Channels whose hash matches a packet's channel hash. Several can
    /// match, since the hash is one byte.
    public func candidates(hash: UInt8) -> [MeshtasticChannel] {
        channels.filter { $0.hash == hash }
    }
}

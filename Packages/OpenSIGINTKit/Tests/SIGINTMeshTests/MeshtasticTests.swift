// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import XCTest
@testable import SIGINTMesh
import SIGINTLoRa

// Node numbers in these tests are synthetic, all in the 0x0000xxxx range the
// privacy check allows. Positions are near 0 N 0 E.

final class AESTests: XCTestCase {
    func testFIPS197Vectors() {
        // FIPS 197, appendix C.1 and C.3.
        let plain = hex("00112233445566778899aabbccddeeff")
        let aes128 = AESBlockCipher(key: hex("000102030405060708090a0b0c0d0e0f"))!
        XCTAssertEqual(aes128.encrypt(plain), hex("69c4e0d86a7b0430d8cdb78070b4c55a"))
        let aes256 = AESBlockCipher(key: hex("000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f"))!
        XCTAssertEqual(aes256.encrypt(plain), hex("8ea2b7ca516745bfeafc49904b496089"))
        XCTAssertNil(AESBlockCipher(key: [1, 2, 3]))
    }

    func testCounterModeSP800_38A() {
        // NIST SP 800-38A, F.5.1 CTR-AES128.Encrypt, first two blocks (the
        // counter's low 32 bits do not carry).
        let out = AESCounterMode.apply(
            key: hex("2b7e151628aed2a6abf7158809cf4f3c"), counter: hex("f0f1f2f3f4f5f6f7f8f9fafbfcfdfeff"),
            to: hex("6bc1bee22e409f96e93d7e117393172aae2d8a571e03ac9c9eb76fac45af8e51")
        )
        XCTAssertEqual(out, hex("874d6191b620e3261bef6864990db6ce9806f66b7970fdff8617187bb9fffdff"))
    }

    func testCounterCarriesOnlyWithinLow32Bits() {
        let key = [UInt8](repeating: 7, count: 16)
        let counter = [UInt8](repeating: 0, count: 12) + [0xFF, 0xFF, 0xFF, 0xFF]
        let data = [UInt8](repeating: 0, count: 32)
        let stream = AESCounterMode.apply(key: key, counter: counter, to: data)!
        let cipher = AESBlockCipher(key: key)!
        XCTAssertEqual(Array(stream[16..<32]), cipher.encrypt([UInt8](repeating: 0, count: 16)))
    }
}

final class MeshtasticTests: XCTestCase {
    func testLongFastDefaultSlotIs906875() {
        let us = MeshtasticRegion.us
        XCTAssertEqual(us.channelCount(bandwidthHz: 250_000), 104)
        let channel = us.channel(for: .longFast)
        XCTAssertEqual(channel + 1, 20, "Meshtastic docs: LongFast uses slot 20 in the US")
        XCTAssertEqual(us.frequencyHz(channel: channel, bandwidthHz: 250_000), 906_875_000, accuracy: 1e-3)
        XCTAssertEqual(us.channel(for: .longFast, frequencySlot: 1), 0)
        XCTAssertEqual(us.frequencyHz(channel: 0, bandwidthHz: 250_000), 902_125_000, accuracy: 1e-3)
        XCTAssertEqual(MeshtasticRegion.djb2(""), 5381)
        XCTAssertEqual(MeshtasticRegion.djb2("a"), 5381 &* 33 &+ 97)
    }

    func testPresetTable() {
        XCTAssertEqual(MeshtasticPreset.longFast.phyConfig.spreadingFactor, 11)
        XCTAssertEqual(MeshtasticPreset.longFast.bandwidthHz, 250_000)
        XCTAssertEqual(MeshtasticPreset.longFast.codingRate, .cr45)
        XCTAssertFalse(MeshtasticPreset.longFast.phyConfig.lowDataRateOptimize)
        XCTAssertTrue(MeshtasticPreset.longSlow.phyConfig.lowDataRateOptimize)
        XCTAssertEqual(MeshtasticPreset.longFast.phyConfig.syncWord, 0x2B)
        XCTAssertEqual(MeshtasticPreset.longFast.phyConfig.preambleLength, 16)
        XCTAssertEqual(MeshtasticPreset.matching(spreadingFactor: 11, bandwidthHz: 250_000), [.longFast])
        XCTAssertEqual(MeshtasticPreset.matching(spreadingFactor: 11, bandwidthHz: 500_000), [.longTurbo])
        XCTAssertEqual(MeshtasticPreset.longModerate.displayName, "LongMod")
    }

    func testDefaultChannelKeyAndHash() {
        let channel = MeshtasticChannel.defaultChannel(for: .longFast)
        XCTAssertEqual(channel.key, MeshtasticChannel.defaultKey)
        XCTAssertEqual(channel.hash, 0x08, "LongFast with the default key hashes to 8")
        XCTAssertEqual(MeshtasticChannel(name: "LongFast", base64PSK: "AQ==")?.key, MeshtasticChannel.defaultKey)
        XCTAssertEqual(MeshtasticChannel(name: "x", base64PSK: "1PG7OiApB1nwvP+rz05pAQ==")?.key, MeshtasticChannel.defaultKey)
        XCTAssertEqual(MeshtasticChannel(name: "x", psk: [3]).key.last, 0x03)
        XCTAssertFalse(MeshtasticChannel(name: "open", psk: [0]).isEncrypted)
        XCTAssertEqual(MeshtasticChannel(name: "x", psk: [1, 2]).key.count, 16)
        XCTAssertEqual(MeshtasticChannel(name: "x", psk: [UInt8](repeating: 9, count: 20)).key.count, 32)
    }

    func testHeaderBytesAndFlags() throws {
        let header = MeshtasticPacketHeader(
            destination: .broadcast, sender: MeshtasticNodeID(0x0000_1234), packetID: 0x0A0B_0C0D,
            hopLimit: 2, wantAck: true, viaMQTT: false, hopStart: 3, channelHash: 0x08, nextHop: 0, relayNode: 0x34
        )
        let bytes = header.bytes
        XCTAssertEqual(bytes, [0xFF, 0xFF, 0xFF, 0xFF, 0x34, 0x12, 0x00, 0x00, 0x0D, 0x0C, 0x0B, 0x0A, 0b011_0_1_010, 0x08, 0x00, 0x34])
        XCTAssertEqual(MeshtasticPacketHeader(bytes: bytes), header)
        XCTAssertEqual(header.hopsTaken, 1)
        XCTAssertEqual(header.sender.description, "!00001234")
        XCTAssertNil(MeshtasticPacketHeader(bytes: Array(bytes.prefix(15))))
    }

    func testProtobufReaderTypes() throws {
        var w = ProtobufWriter()
        w.varint(1, 300)
        w.fixed32(2, 0xDEAD_BEEF)
        w.string(3, "héllo")
        w.varint(4, UInt64(bitPattern: -5))
        XCTAssertEqual(Array(w.bytes.prefix(3)), [0x08, 0xAC, 0x02], "300 is AC 02")
        let fields = try ProtobufReader.fields(w.bytes)
        XCTAssertEqual(fields.map(\.number), [1, 2, 3, 4])
        XCTAssertEqual(fields[0].value.uint64, 300)
        XCTAssertEqual(fields[1].value.uint32, 0xDEAD_BEEF)
        XCTAssertEqual(fields[2].value.string, "héllo")
        XCTAssertEqual(fields[3].value.int32, -5)
        XCTAssertEqual(ProtobufReader.Value.varint(3).sint32, -2, "ZigZag 3 is -2")
        XCTAssertThrowsError(try ProtobufReader.fields([0x12, 0x05, 0x01]))
        XCTAssertThrowsError(try ProtobufReader.fields([0x0B]), "wire type 3 (groups) is not supported")
    }

    func testDecryptsOnlyMemberChannels() throws {
        let channel = MeshtasticChannel.defaultChannel(for: .longFast)
        let user = MeshtasticUser(id: "!00004242", longName: "Synthetic Node", shortName: "SYN", hardwareModel: 43)
        let header = MeshtasticPacketHeader(destination: .broadcast, sender: MeshtasticNodeID(0x0000_4242), packetID: 77, hopLimit: 3, hopStart: 3, channelHash: channel.hash)
        let bytes = MeshtasticDecoder.encode(header: header, data: MeshtasticData(port: .nodeInfo, payload: user.protobuf), channel: channel)
        XCTAssertNotEqual(Array(bytes.dropFirst(16)), MeshtasticData(port: .nodeInfo, payload: user.protobuf).protobuf, "body is encrypted")

        // No keyring: header only.
        let outsider = try MeshtasticDecoder().decode(bytes)
        XCTAssertEqual(outsider.header, header)
        XCTAssertEqual(outsider.body, .notMember)
        XCTAssertNil(outsider.user)

        // Member of the default channel.
        let member = try MeshtasticDecoder(keyring: MeshtasticKeyring(channels: [channel])).decode(bytes)
        XCTAssertEqual(member.user, user)
        guard case .decrypted(let name, let data) = member.body else { return XCTFail("not decrypted") }
        XCTAssertEqual(name, "LongFast")
        XCTAssertEqual(data.port, .nodeInfo)

        // A channel with the same hash but another key does not decode.
        var impostorKey = MeshtasticChannel.defaultKey
        impostorKey[0] ^= 0x55
        impostorKey[1] ^= 0x55
        let impostor = MeshtasticChannel(name: "LongFast", psk: impostorKey)
        XCTAssertEqual(impostor.hash, channel.hash)
        XCTAssertEqual(try MeshtasticDecoder(keyring: MeshtasticKeyring(channels: [impostor])).decode(bytes).body, .undecodable)

        // Direct messages (channel hash 0) are never opened.
        var dm = header
        dm.destination = MeshtasticNodeID(0x0000_0001)
        dm.channelHash = 0
        XCTAssertEqual(try MeshtasticDecoder(keyring: MeshtasticKeyring(channels: [channel])).decode(dm.bytes + [1, 2, 3]).body, .directMessage)
        XCTAssertThrowsError(try MeshtasticDecoder().decode([1, 2, 3]))
    }

    func testPositionRoundTrip() throws {
        let position = MeshtasticPosition(latitudeE7: 12_345, longitudeE7: -6_789, altitudeMetres: -3, time: 1_767_225_600)
        let parsed = try MeshtasticPosition(protobuf: position.protobuf)
        XCTAssertEqual(parsed, position)
        XCTAssertEqual(parsed.latitudeDegrees ?? 0, 0.0012345, accuracy: 1e-12)
        XCTAssertEqual(parsed.longitudeDegrees ?? 0, -0.0006789, accuracy: 1e-12)
    }
}

func hex(_ text: String) -> [UInt8] {
    var bytes: [UInt8] = []
    var index = text.startIndex
    while index < text.endIndex {
        let next = text.index(index, offsetBy: 2)
        bytes.append(UInt8(text[index..<next], radix: 16)!)
        index = next
    }
    return bytes
}

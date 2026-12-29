// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import XCTest
@testable import SIGINTMesh
import SIGINTLoRa
import SIGINTSynthesis

/// The Phase 3 gate, on synthetic IQ: Meshtastic nodes on LongFast are
/// listed with node ID, preset and signal level.
final class MeshtasticEndToEndTests: XCTestCase {
    let channel = MeshtasticChannel.defaultChannel(for: .longFast)
    let ownNode = MeshtasticNodeID(0x0000_A1B2)
    let farNode = MeshtasticNodeID(0x0000_C3D4)
    let strangerNode = MeshtasticNodeID(0x0000_E5F6)

    /// Four packets: our node's node info (direct), a far node's text
    /// relayed twice, a packet on a private channel, and a direct message.
    func frames() -> [String] {
        let user = MeshtasticUser(id: ownNode.description, longName: "Test Station", shortName: "TST", hardwareModel: 43)
        let nodeInfo = MeshtasticDecoder.encode(
            header: .init(destination: .broadcast, sender: ownNode, packetID: 0x0001_0001, hopLimit: 3, hopStart: 3, channelHash: channel.hash),
            data: MeshtasticData(port: .nodeInfo, payload: user.protobuf), channel: channel
        )
        let text = MeshtasticDecoder.encode(
            header: .init(destination: .broadcast, sender: farNode, packetID: 0x0001_0002, hopLimit: 1, hopStart: 3, channelHash: channel.hash, relayNode: 0xB2),
            data: MeshtasticData(port: .textMessage, payload: Array("synthetic hello".utf8)), channel: channel
        )
        let privateChannel = MeshtasticChannel(name: "Private", psk: [UInt8](repeating: 0x5A, count: 16))
        let secret = MeshtasticDecoder.encode(
            header: .init(destination: .broadcast, sender: strangerNode, packetID: 0x0001_0003, hopLimit: 3, hopStart: 3, channelHash: privateChannel.hash),
            data: MeshtasticData(port: .textMessage, payload: Array("not for us".utf8)), channel: privateChannel
        )
        let direct = MeshtasticPacketHeader(destination: ownNode, sender: strangerNode, packetID: 0x0001_0004, hopLimit: 3, hopStart: 3, channelHash: 0).bytes
            + [UInt8](repeating: 0x33, count: 24)
        return [nodeInfo, text, secret, direct].map { $0.map { String(format: "%02x", $0) }.joined() }
    }

    func render() throws -> RenderedScene {
        // LongFast slot 20 at 906.875 MHz, received at 1 MS/s centered
        // 125 kHz below it.
        let preset = MeshtasticPreset.longFast
        let scene = SynthScene(sampleRate: 1_000_000, centerFrequencyHz: 906_750_000, duration: 3.2, seed: 21, noisePowerDBFS: -40, emitters: [
            .lora(LoRaSpec(id: "mesh", label: "Meshtastic LongFast", offsetHz: 125_000 + 1_200, level: .snr(-3),
                           bandwidthHz: preset.bandwidthHz, spreadingFactor: preset.spreadingFactor, preambleSymbols: 16,
                           syncWord: Int(MeshtasticPreset.syncWord), frames: frames(), codingRate: 5,
                           packetInterval: 0.78, firstPacketTime: 0.02)),
        ])
        return try SynthRenderer.render(scene)
    }

    func testNodeListAsMemberOfDefaultChannel() throws {
        let rendered = try render()
        XCTAssertEqual(rendered.truth.emitters[0].bursts.count, 4)
        let receiver = try MeshtasticReceiver(
            preset: .longFast, sampleRate: 1_000_000, centerFrequencyHz: 906_750_000,
            keyring: MeshtasticKeyring(channels: [channel])
        )
        XCTAssertEqual(receiver.channelFrequencyHz, 906_875_000, accuracy: 1e-3)
        let observations = receiver.process(rendered.samples)
        XCTAssertEqual(observations.count, 4)
        XCTAssertEqual(observations.compactMap(\.packet).count, 4, "every frame decodes and passes its CRC")
        for obs in observations {
            XCTAssertEqual(obs.frequencyHz, 906_876_200, accuracy: 60, "1.2 kHz transmitter error measured")
            XCTAssertEqual(obs.lora.syncWord, 0x2B)
        }

        var table = MeshNodeTable()
        observations.forEach { table.record($0) }
        let nodes = table.list
        XCTAssertEqual(Set(nodes.map(\.id)), [ownNode, farNode, strangerNode])

        let own = try XCTUnwrap(table.nodes[ownNode])
        XCTAssertEqual(own.preset, .longFast)
        XCTAssertEqual(own.longName, "Test Station")
        XCTAssertEqual(own.shortName, "TST")
        XCTAssertEqual(own.hopsAway, 0)
        XCTAssertNotNil(own.directPowerDBFS)
        XCTAssertNotNil(own.directSNRDB)

        let far = try XCTUnwrap(table.nodes[farNode])
        XCTAssertEqual(far.hopsAway, 2)
        XCTAssertNil(far.directPowerDBFS, "a relayed packet measures the relay, not the sender")

        XCTAssertEqual(observations[2].packet?.body, .notMember)
        XCTAssertEqual(observations[3].packet?.body, .directMessage)
        if case .decrypted(_, let data) = observations[1].packet?.body {
            XCTAssertEqual(data.payload, Array("synthetic hello".utf8))
        } else {
            XCTFail("text not decrypted")
        }
        XCTAssertEqual(nodes.first?.id, strangerNode, "newest first")
    }

    func testWithoutKeysOnlyHeadersAreRead() throws {
        let rendered = try render()
        let receiver = try MeshtasticReceiver(preset: .longFast, sampleRate: 1_000_000, centerFrequencyHz: 906_750_000)
        let observations = receiver.process(rendered.samples)
        XCTAssertEqual(observations.compactMap(\.packet).count, 4)
        for obs in observations {
            if case .decrypted = obs.packet?.body { XCTFail("decrypted without membership") }
        }
        var table = MeshNodeTable()
        observations.forEach { table.record($0) }
        XCTAssertEqual(table.nodes.count, 3)
        XCTAssertNil(table.nodes[ownNode]?.longName)
        XCTAssertEqual(table.nodes[ownNode]?.hopsAway, 0)
    }
}

final class MeshPresetTests: XCTestCase {
    /// The sigint-synth "mesh" preset carries real Meshtastic packets.
    func testMeshPresetDecodes() throws {
        let rendered = try SynthRenderer.render(ScenePresets.mesh())
        let receiver = try MeshtasticReceiver(
            preset: .longFast, sampleRate: 1_000_000, centerFrequencyHz: 906_750_000,
            keyring: MeshtasticKeyring(channels: [.defaultChannel(for: .longFast)])
        )
        let observations = receiver.process(rendered.samples)
        XCTAssertEqual(observations.count, 2)
        let packets = observations.compactMap(\.packet)
        XCTAssertEqual(packets.map(\.header.sender), [MeshtasticNodeID(0x0000_5157), MeshtasticNodeID(0x0000_7E57)])
        XCTAssertEqual(packets[0].user?.longName, "Synthetic Node A")
        XCTAssertEqual(packets[1].header.hopsTaken, 1)
        if case .decrypted(_, let data) = packets[1].body {
            XCTAssertEqual(String(decoding: data.payload, as: UTF8.self), "open-SIGINT-station synthetic test")
        } else {
            XCTFail("text not decrypted")
        }
    }
}

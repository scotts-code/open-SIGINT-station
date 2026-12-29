// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTLoRa

/// One packet heard on a Meshtastic channel.
public struct MeshtasticObservation: Sendable {
    /// Seconds from the start of the stream to the packet's sync word.
    public var time: Double
    /// Measured center frequency in hertz: the channel plus the
    /// transmitter's error (absolute when the stream's center is known).
    public var frequencyHz: Double
    public var preset: MeshtasticPreset
    /// The LoRa layer: timing, power, SNR, frequency error, raw frame.
    public var lora: LoRaPacket
    /// nil when the LoRa frame did not decode or failed its CRC.
    public var packet: MeshtasticPacket?
}

/// Listens to one Meshtastic channel in an IQ stream: LoRa detection and
/// decoding with the preset's settings, then the Meshtastic header and,
/// for the user's own channels, the body.
public final class MeshtasticReceiver {
    public let preset: MeshtasticPreset
    public let channelFrequencyHz: Double
    public let sampleRate: Double
    public let centerFrequencyHz: Double
    public var decoder: MeshtasticDecoder
    private let demodulator: LoRaDemodulator

    /// - Parameters:
    ///   - channelName: the primary channel's name, which sets the default
    ///     frequency slot; nil or empty uses the preset's name, as the
    ///     firmware does.
    ///   - frequencySlot: Meshtastic's slot setting; 0 chooses from the name.
    public convenience init(
        preset: MeshtasticPreset, region: MeshtasticRegion = .us, channelName: String? = nil, frequencySlot: Int = 0,
        sampleRate: Double, centerFrequencyHz: Double, keyring: MeshtasticKeyring = MeshtasticKeyring()
    ) throws {
        let channel = region.channel(for: preset, channelName: channelName, frequencySlot: frequencySlot)
        let frequency = region.frequencyHz(channel: channel, bandwidthHz: preset.bandwidthHz)
        try self.init(preset: preset, channelFrequencyHz: frequency, sampleRate: sampleRate, centerFrequencyHz: centerFrequencyHz, keyring: keyring)
    }

    public init(preset: MeshtasticPreset, channelFrequencyHz: Double, sampleRate: Double, centerFrequencyHz: Double, keyring: MeshtasticKeyring = MeshtasticKeyring()) throws {
        self.preset = preset
        self.channelFrequencyHz = channelFrequencyHz
        self.sampleRate = sampleRate
        self.centerFrequencyHz = centerFrequencyHz
        decoder = MeshtasticDecoder(keyring: keyring)
        let settings = LoRaReceiverSettings(
            spreadingFactor: preset.spreadingFactor, bandwidthHz: preset.bandwidthHz,
            channelOffsetHz: channelFrequencyHz - centerFrequencyHz, syncWord: MeshtasticPreset.syncWord
        )
        demodulator = try LoRaDemodulator(settings: settings, sampleRate: sampleRate)
    }

    public func process(_ samples: [Float], startIndex: Int = 0) -> [MeshtasticObservation] {
        demodulator.demodulate(samples, startIndex: startIndex).map { lora in
            var packet: MeshtasticPacket?
            if let frame = lora.frame, frame.isIntact {
                packet = try? decoder.decode(frame.payload)
            }
            return MeshtasticObservation(
                time: lora.syncSample / sampleRate, frequencyHz: centerFrequencyHz + lora.centerOffsetHz,
                preset: preset, lora: lora, packet: packet
            )
        }
    }
}

/// What the station knows about one Meshtastic node.
public struct MeshNode: Sendable, Equatable {
    public var id: MeshtasticNodeID
    public var firstHeard: Double
    public var lastHeard: Double
    public var packetsHeard: Int
    public var preset: MeshtasticPreset
    public var frequencyHz: Double
    /// Hops the last packet had taken; 0 means heard directly.
    public var hopsAway: Int?
    /// Level and SNR of the last packet heard directly from this node, in
    /// dBFS and dB. Relayed packets measure the relay, not this node.
    /// Absolute dBm needs a receiver calibration and is not shown yet.
    public var directPowerDBFS: Double?
    public var directSNRDB: Double?
    public var longName: String?
    public var shortName: String?
    public var hardwareModel: Int?
    /// Last reported position, only from channels the user belongs to.
    public var position: MeshtasticPosition?
}

/// The node list: every sender heard, newest first.
public struct MeshNodeTable: Sendable {
    public private(set) var nodes: [MeshtasticNodeID: MeshNode] = [:]

    public init() {}

    public mutating func record(_ observation: MeshtasticObservation) {
        guard let packet = observation.packet else { return }
        let id = packet.header.sender
        var node = nodes[id] ?? MeshNode(
            id: id, firstHeard: observation.time, lastHeard: observation.time, packetsHeard: 0,
            preset: observation.preset, frequencyHz: observation.frequencyHz
        )
        node.lastHeard = max(node.lastHeard, observation.time)
        node.packetsHeard += 1
        node.preset = observation.preset
        node.frequencyHz = observation.frequencyHz
        node.hopsAway = packet.header.hopsTaken
        if packet.header.hopsTaken == 0 {
            node.directPowerDBFS = observation.lora.signalPowerDBFS
            node.directSNRDB = observation.lora.snrDB
        }
        if let user = packet.user {
            node.longName = user.longName
            node.shortName = user.shortName
            node.hardwareModel = user.hardwareModel
        }
        if let position = packet.position { node.position = position }
        nodes[id] = node
    }

    /// Nodes, most recently heard first.
    public var list: [MeshNode] {
        nodes.values.sorted { ($0.lastHeard, $1.id) > ($1.lastHeard, $0.id) }
    }
}

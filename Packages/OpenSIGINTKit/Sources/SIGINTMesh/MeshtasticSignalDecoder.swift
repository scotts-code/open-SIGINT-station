// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTDecode
import SIGINTLoRa

/// Meshtastic as a decoder plug-in, so the app runs it through
/// `DecoderRegistry` and its privacy check like every other decoder (N-12).
///
/// The input band is one Meshtastic channel: its center is the channel
/// frequency. The block's sample rate must be a whole multiple of the
/// preset's bandwidth (the LoRa demodulator's rule).
///
/// Decryption follows the existing policy: only channels in `keyring`,
/// which is empty unless the user adds channels; direct messages encrypted
/// to a node's public key are never read.
public struct MeshtasticSignalDecoder: SignalDecoder {
    public static let id = "meshtastic"

    public let preset: MeshtasticPreset
    public let keyring: MeshtasticKeyring

    public var descriptor: DecoderDescriptor {
        DecoderDescriptor(
            id: Self.id, name: "Meshtastic", modes: ["meshtastic", "lora"], minimumSampleRate: 2 * preset.bandwidthHz,
            summary: "Meshtastic LoRa mesh: headers of every packet; bodies only on channels you added"
        )
    }

    public init(preset: MeshtasticPreset, keyring: MeshtasticKeyring = MeshtasticKeyring()) {
        self.preset = preset
        self.keyring = keyring
    }

    public func decode(_ input: DecoderInput, clearance: DecodeClearance) throws -> [DecodedMessage] {
        guard let fc = input.block.centerFrequency else { return [] }
        let channel = (input.lowerHz + input.upperHz) / 2
        let receiver = try MeshtasticReceiver(preset: preset, channelFrequencyHz: channel, sampleRate: input.block.sampleRate,
                                              centerFrequencyHz: fc, keyring: keyring)
        return receiver.process(input.block.samples).map(Self.message)
    }

    /// One observation in the shared message schema. `fields` carries what
    /// the node list needs; positions only appear for channels the user
    /// added, because only those are decrypted.
    public static func message(_ observation: MeshtasticObservation) -> DecodedMessage {
        let lora = observation.lora
        var fields: [String: String] = [
            "preset": observation.preset.displayName,
            "sf": String(lora.spreadingFactor),
            "powerDBFS": String(format: "%.1f", lora.signalPowerDBFS),
            "frequencyErrorHz": String(format: "%.0f", lora.frequencyErrorHz),
        ]
        guard let packet = observation.packet else {
            let reason: String
            if let failure = lora.failure {
                reason = String(describing: failure)
            } else if let frame = lora.frame, !frame.isIntact {
                reason = "CRC failed"
            } else {
                reason = "not a Meshtastic packet"
            }
            fields["status"] = "undecoded"
            return DecodedMessage(decoderID: id, timeOffset: observation.time, frequencyHz: observation.frequencyHz,
                                  snrDB: lora.snrDB, text: "LoRa packet, not decoded: \(reason)", fields: fields)
        }
        let header = packet.header
        fields["sender"] = header.sender.description
        fields["destination"] = header.destination.isBroadcast ? "broadcast" : header.destination.description
        fields["packetID"] = String(format: "%08x", header.packetID)
        fields["channelHash"] = String(format: "%02x", header.channelHash)
        if let hops = header.hopsTaken { fields["hops"] = String(hops) }
        let to = header.destination.isBroadcast ? "everyone" : header.destination.description
        var text = "\(header.sender) to \(to): "
        switch packet.body {
        case let .decrypted(channel, data):
            fields["status"] = "decrypted"
            fields["channel"] = channel
            fields["port"] = data.port.description
            switch data.port {
            case .textMessage:
                let message = String(decoding: data.payload, as: UTF8.self)
                fields["message"] = message
                text += "\"\(message)\""
            case .nodeInfo:
                if let user = packet.user {
                    fields["longName"] = user.longName
                    fields["shortName"] = user.shortName
                    fields["hardwareModel"] = String(user.hardwareModel)
                    text += "node info, \(user.longName) (\(user.shortName))"
                } else {
                    text += "node info"
                }
            case .position:
                if let p = packet.position, let lat = p.latitudeDegrees, let lon = p.longitudeDegrees {
                    fields["latitude"] = String(format: "%.5f", lat)
                    fields["longitude"] = String(format: "%.5f", lon)
                    text += String(format: "position %.4f, %.4f", lat, lon)
                } else {
                    text += "position"
                }
            default:
                text += data.port.description
            }
            text += " [\(channel)]"
        case .notMember:
            fields["status"] = "notMember"
            text += "on a channel you have not added (\(packet.encryptedLength) bytes, not read)"
        case .directMessage:
            fields["status"] = "directMessage"
            text += "direct message (encrypted to the recipient, never read)"
        case .undecodable:
            fields["status"] = "undecodable"
            text += "channel hash matches one you added, but it did not decrypt"
        }
        return DecodedMessage(decoderID: id, timeOffset: observation.time, frequencyHz: observation.frequencyHz,
                              snrDB: lora.snrDB, text: text, fields: fields)
    }
}

extension MeshtasticPreset {
    /// Longest time on air of one packet (255-byte payload), seconds, from
    /// Semtech's formula (AN1200.13): 16 preamble symbols plus 4.25, then
    /// the header and payload symbols. Low data rate optimization is on
    /// when a symbol lasts more than 16 ms.
    public var longestPacketSeconds: Double {
        let sf = Double(spreadingFactor)
        let symbol = pow(2, sf) / bandwidthHz
        let de: Double = symbol > 0.016 ? 1 : 0
        let cr = Double(codingRate.rawValue)
        let payloadBytes = 255.0
        let numerator = 8 * payloadBytes - 4 * sf + 28 + 16
        let payloadSymbols = 8 + max(((numerator) / (4 * (sf - 2 * de))).rounded(.up) * (cr + 4), 0)
        return (16 + 4.25 + payloadSymbols) * symbol
    }

    /// Length of the preamble and sync word, seconds.
    public var preambleSeconds: Double { (16 + 4.25) * pow(2, Double(spreadingFactor)) / bandwidthHz }
}

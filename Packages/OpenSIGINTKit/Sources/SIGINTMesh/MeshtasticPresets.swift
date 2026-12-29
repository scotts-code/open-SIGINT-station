// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTLoRa

/// Meshtastic modem presets: named LoRa settings shared by a mesh.
///
/// Values from the Meshtastic firmware (src/mesh/MeshRadio.h,
/// modemPresetToParams, and src/DisplayFormatters.cpp), checked December
/// 2026. The raw values are the protobuf enum (config.proto, ModemPreset).
public enum MeshtasticPreset: Int, CaseIterable, Codable, Sendable {
    case longFast = 0
    case longSlow = 1
    case mediumSlow = 3
    case mediumFast = 4
    case shortSlow = 5
    case shortFast = 6
    case longModerate = 7
    case shortTurbo = 8
    case longTurbo = 9

    /// The name the firmware hashes to choose the default frequency slot,
    /// and shows on screen.
    public var displayName: String {
        switch self {
        case .longFast: return "LongFast"
        case .longSlow: return "LongSlow"
        case .mediumSlow: return "MediumSlow"
        case .mediumFast: return "MediumFast"
        case .shortSlow: return "ShortSlow"
        case .shortFast: return "ShortFast"
        case .longModerate: return "LongMod"
        case .shortTurbo: return "ShortTurbo"
        case .longTurbo: return "LongTurbo"
        }
    }

    public var spreadingFactor: Int {
        switch self {
        case .shortTurbo, .shortFast: return 7
        case .shortSlow: return 8
        case .mediumFast: return 9
        case .mediumSlow: return 10
        case .longFast, .longModerate, .longTurbo: return 11
        case .longSlow: return 12
        }
    }

    /// Bandwidth in hertz, in regions without wide LoRa (all sub-GHz ones).
    public var bandwidthHz: Double {
        switch self {
        case .shortTurbo, .longTurbo: return 500_000
        case .shortFast, .shortSlow, .mediumFast, .mediumSlow, .longFast: return 250_000
        case .longModerate, .longSlow: return 125_000
        }
    }

    public var codingRate: LoRaCodingRate {
        switch self {
        case .longTurbo, .longModerate, .longSlow: return .cr48
        default: return .cr45
        }
    }

    /// The LoRa settings on air: sync word 0x2B, a 16-symbol preamble below
    /// 1 GHz, explicit header with CRC.
    public var phyConfig: LoRaPHYConfig {
        LoRaPHYConfig(
            spreadingFactor: spreadingFactor, bandwidthHz: bandwidthHz, codingRate: codingRate,
            hasCRC: true, explicitHeader: true, syncWord: MeshtasticPreset.syncWord, preambleLength: 16
        )
    }

    public static let syncWord: UInt8 = 0x2B

    /// The preset whose SF and bandwidth match, if any. Coding rate is not
    /// used: it can be changed per node and is read from each header.
    public static func matching(spreadingFactor: Int, bandwidthHz: Double) -> [MeshtasticPreset] {
        allCases.filter { $0.spreadingFactor == spreadingFactor && abs($0.bandwidthHz - bandwidthHz) < 1 }
    }
}

/// A Meshtastic frequency region: the band the mesh divides into channels.
public struct MeshtasticRegion: Sendable, Equatable {
    public var name: String
    public var startMHz: Double
    public var endMHz: Double
    /// Extra spacing between channels, in MHz (zero in most regions).
    public var spacingMHz: Double

    public init(name: String, startMHz: Double, endMHz: Double, spacingMHz: Double = 0) {
        self.name = name
        self.startMHz = startMHz
        self.endMHz = endMHz
        self.spacingMHz = spacingMHz
    }

    /// United States, 902 to 928 MHz.
    public static let us = MeshtasticRegion(name: "US", startMHz: 902, endMHz: 928)
    /// European 868 MHz band, 869.4 to 869.65 MHz.
    public static let eu868 = MeshtasticRegion(name: "EU_868", startMHz: 869.4, endMHz: 869.65)

    /// Channels of this bandwidth that fit in the region.
    public func channelCount(bandwidthHz: Double) -> Int {
        Int(((endMHz - startMHz) / (spacingMHz + bandwidthHz / 1e6)).rounded(.down))
    }

    /// Center frequency of a zero-based channel, in hertz.
    public func frequencyHz(channel: Int, bandwidthHz: Double) -> Double {
        (startMHz + bandwidthHz / 2e6 + Double(channel) * (bandwidthHz / 1e6)) * 1e6
    }

    /// The zero-based channel a mesh uses. Meshtastic's "frequency slot" is
    /// this plus one; slot 0 means "choose from the channel name", which is
    /// the djb2 hash of the primary channel's name (the preset's display
    /// name when the name is empty) modulo the channel count.
    public func channel(for preset: MeshtasticPreset, channelName: String? = nil, frequencySlot: Int = 0) -> Int {
        let count = channelCount(bandwidthHz: preset.bandwidthHz)
        guard count > 0 else { return 0 }
        if frequencySlot > 0 { return (frequencySlot - 1) % count }
        let name = (channelName?.isEmpty ?? true) ? preset.displayName : channelName!
        return Int(Self.djb2(name) % UInt32(count))
    }

    /// Dan Bernstein's djb2 string hash, as the firmware computes it in
    /// 32 bits: h = h * 33 + byte, starting at 5381.
    public static func djb2(_ text: String) -> UInt32 {
        text.utf8.reduce(UInt32(5381)) { ($0 << 5) &+ $0 &+ UInt32($1) }
    }
}

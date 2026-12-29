// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore

/// Stores receiver and antenna profiles and receiver settings in SigMF
/// metadata, so a later analysis knows the limits a recording was made
/// under (requirements R-05 and AN-05).
///
/// Fields, in the recording's `global` object:
///
///     oss:receiver_profile   ReceiverProfile
///     oss:receiver_settings  ReceiverSettings
///     oss:antenna_profile    AntennaProfile
///     oss:signal_chain       SignalChain (components between antenna and receiver)
///     oss:frequency_reference FrequencyReference (clock, lock state, ppm correction)
///     oss:level_calibration  LevelCalibration (dBFS to dBm, tier, uncertainty)
///
/// Privacy: the receiver's serial number and the antenna's site (location)
/// are removed unless the caller asks to keep them, because recordings may
/// be shared and the repository's privacy check rejects locations.
public enum ProfileMetadata {
    public static let receiverProfileKey = "oss:receiver_profile"
    public static let receiverSettingsKey = "oss:receiver_settings"
    public static let antennaProfileKey = "oss:antenna_profile"
    public static let signalChainKey = "oss:signal_chain"
    public static let frequencyReferenceKey = "oss:frequency_reference"
    public static let levelCalibrationKey = "oss:level_calibration"

    public struct PrivacyOptions: Sendable, Equatable {
        public var includeSerialNumber: Bool
        public var includeAntennaSite: Bool

        public init(includeSerialNumber: Bool = false, includeAntennaSite: Bool = false) {
            self.includeSerialNumber = includeSerialNumber
            self.includeAntennaSite = includeAntennaSite
        }
    }

    /// Global fields to add to a recording, for example through
    /// `SigMFWriter(extraGlobal:)`. Also sets `core:hw` to a readable
    /// description and declares the `oss` extension.
    public static func globalFields(
        receiver: ReceiverProfile, settings: ReceiverSettings, antenna: AntennaProfile?,
        chain: SignalChain? = nil, frequencyReference: FrequencyReference? = nil, levelCalibration: LevelCalibration? = nil,
        privacy: PrivacyOptions = .init()
    ) throws -> [String: JSONValue] {
        var receiver = receiver
        if !privacy.includeSerialNumber { receiver.serialNumber = nil }
        var chain = chain
        if !privacy.includeSerialNumber, var stripped = chain {
            for index in stripped.stages.indices { stripped.stages[index].component.serialNumber = nil }
            chain = stripped
        }
        var fields: [String: JSONValue] = [
            receiverProfileKey: try JSONValue(encoding: receiver),
            receiverSettingsKey: try JSONValue(encoding: settings),
        ]
        var hardware = receiver.name
        if let input = settings.inputName { hardware += ", input \(input)" }
        if var antenna {
            if !privacy.includeAntennaSite { antenna.site = nil }
            fields[antennaProfileKey] = try JSONValue(encoding: antenna)
            hardware += ", antenna \(antenna.name)"
        }
        if let chain {
            fields[signalChainKey] = try JSONValue(encoding: chain)
            let parts = chain.activeComponents.map(\.name)
            if !parts.isEmpty { hardware += ", chain " + parts.joined(separator: " > ") }
        }
        let filters = receiver.activeFilters(for: settings).map(\.name)
        if !filters.isEmpty { hardware += ", " + filters.joined(separator: ", ") + " on" }
        fields[frequencyReferenceKey] = try JSONValue(encoding: frequencyReference ?? receiver.effectiveFrequencyReference)
        if let levelCalibration { fields[levelCalibrationKey] = try JSONValue(encoding: levelCalibration) }
        fields["core:hw"] = .string(hardware)
        SigMFMetadata.declareExtension(in: &fields, name: SigMFMetadata.projectNamespace, version: SigMFMetadata.projectNamespaceVersion)
        return fields
    }

    /// The chain, reference and level calibration stored in a recording.
    public static func readCalibration(from metadata: SigMFMetadata)
        -> (chain: SignalChain?, reference: FrequencyReference?, level: LevelCalibration?) {
        (
            try? metadata.global[signalChainKey]?.decode(as: SignalChain.self),
            try? metadata.global[frequencyReferenceKey]?.decode(as: FrequencyReference.self),
            try? metadata.global[levelCalibrationKey]?.decode(as: LevelCalibration.self)
        )
    }

    /// The profiles and settings stored in a recording, where present.
    public static func read(from metadata: SigMFMetadata) -> (receiver: ReceiverProfile?, settings: ReceiverSettings?, antenna: AntennaProfile?) {
        (
            try? metadata.global[receiverProfileKey]?.decode(as: ReceiverProfile.self),
            try? metadata.global[receiverSettingsKey]?.decode(as: ReceiverSettings.self),
            try? metadata.global[antennaProfileKey]?.decode(as: AntennaProfile.self)
        )
    }
}

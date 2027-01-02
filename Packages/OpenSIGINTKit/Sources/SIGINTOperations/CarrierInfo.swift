// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTDetect
import SIGINTDisplay

/// What was measured about one carrier.
public struct CarrierInfo: Sendable, Equatable {
    public var transmission = UUID()
    public var estimate: ModulationEstimate?
    public var fingerprint: CarrierFingerprint?
    public var user: String?
    public var confidence: UserMatchConfidence?
    /// Other users that also fit ("A or B").
    public var alternatives: [String] = []
    /// Where its data was saved, if it was.
    public var saved: URL?
    public var saveRequested = false
}

/// Saves the data of carriers that match: their raw signal (narrowed to the
/// carrier) and a picture of the waterfall around them.
public struct CarrierSaveRule: Codable, Sendable, Equatable, Identifiable {
    public var id = UUID()
    public var name = "New rule"
    public var enabled = true
    /// Empty matches any.
    public var modulations: Set<ModulationClass> = []
    public var statuses: Set<CarrierStatus> = []
    public var lowerFrequencyHz: Double?
    public var upperFrequencyHz: Double?
    public var maximumBandwidthHz: Double?
    public var saveIQ = true
    public var saveImage = true

    public init() {}

    /// The rule's carriers in the criteria model the alert rules share.
    public var criteria: CarrierCriteria {
        get {
            CarrierCriteria(lowerFrequencyHz: lowerFrequencyHz, upperFrequencyHz: upperFrequencyHz, modulations: modulations,
                            statuses: statuses, maximumBandwidthHz: maximumBandwidthHz)
        }
        set {
            lowerFrequencyHz = newValue.lowerFrequencyHz
            upperFrequencyHz = newValue.upperFrequencyHz
            modulations = newValue.modulations
            statuses = newValue.statuses
            maximumBandwidthHz = newValue.maximumBandwidthHz
        }
    }

    public func matches(_ carrier: TrackedCarrier, modulation: ModulationClass) -> Bool {
        guard enabled else { return false }
        return criteria.matches(frequency: carrier.centerFrequency, bandwidth: carrier.bandwidth, status: carrier.status,
                                modulation: modulation, snrDB: Double(carrier.snrDB))
    }
}

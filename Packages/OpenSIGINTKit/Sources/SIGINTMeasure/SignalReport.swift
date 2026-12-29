// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// Pulse-level results for one emitter.
public struct PulseTrainReport: Sendable, Codable, Equatable {
    public var pulseCount: Int
    public var pulseWidth: Parameter
    public var riseTime: Parameter
    /// Median pulse-top power, dBFS.
    public var amplitude: Parameter
    /// Linear FM inside each pulse, Hz/s (median over pulses).
    public var intrapulseChirpRate: Parameter
    /// Standard deviation of the pulse carrier frequency across pulses, Hz:
    /// near the measurement noise for a fixed-frequency radar, large for a
    /// frequency-agile one.
    public var pulseToPulseFrequencySpread: Parameter
    public var pri: PRIAnalysis
    /// How the pulses were grouped into this emitter.
    public var groupingBasis: String
    /// Pulses whose tops reached the receiver's full scale. They are left
    /// out of the amplitude and scan fit when at least three others remain.
    /// nil when clipping was not checked.
    public var clippedPulses: Int?

    public init(pulseCount: Int, pulseWidth: Parameter, riseTime: Parameter, amplitude: Parameter,
                intrapulseChirpRate: Parameter, pulseToPulseFrequencySpread: Parameter, pri: PRIAnalysis,
                groupingBasis: String, clippedPulses: Int? = nil) {
        self.pulseCount = pulseCount
        self.pulseWidth = pulseWidth
        self.riseTime = riseTime
        self.amplitude = amplitude
        self.intrapulseChirpRate = intrapulseChirpRate
        self.pulseToPulseFrequencySpread = pulseToPulseFrequencySpread
        self.pri = pri
        self.groupingBasis = groupingBasis
        self.clippedPulses = clippedPulses
    }
}

/// Where a line that moves was, hertz (in the frame of `centerFrequency`,
/// which is then the mean of its track).
public struct FrequencyDrift: Sendable, Codable, Equatable {
    public var start: Double
    public var end: Double
    public var lowest: Double
    public var highest: Double
    public var standardUncertainty: Double

    public init(start: Double, end: Double, lowest: Double, highest: Double, standardUncertainty: Double) {
        self.start = start
        self.end = end
        self.lowest = lowest
        self.highest = highest
        self.standardUncertainty = standardUncertainty
    }
}

/// The measurement report for one emission or emitter (requirement A-06):
/// every parameter with its uncertainty, or the reason it was not measured.
public struct SignalReport: Sendable, Codable, Equatable, Identifiable {
    public var id: Int
    public var family: SignalFamily
    /// Why the family was chosen, in plain language.
    public var familyReason: String
    /// When the emission was seen, seconds from the start of the analyzed data.
    public var firstSeen: Double
    public var lastSeen: Double
    /// Carrier or center frequency, hertz (absolute when the capture's center
    /// frequency is known).
    public var centerFrequency: Parameter
    public var bandwidth: BandwidthMeasurement?
    /// Mean power while on, dBFS, and its ratio to the noise in the same
    /// bandwidth, dB.
    public var power: Parameter
    public var snr: Parameter
    public var pulses: PulseTrainReport?
    public var sweep: SweepAnalysis?
    public var scan: ScanAnalysis?
    /// Set for a narrow line that moved while it was on.
    public var drift: FrequencyDrift?
    /// What a steady signal looks like, where that was found out: "carrier"
    /// or "narrowband FM". No claim about who sends it.
    public var shapeName: String?
    /// True when the receiver profile lists a spur at this frequency.
    public var possibleSpur: Bool
    public var notes: [String]

    public init(id: Int, family: SignalFamily, familyReason: String, firstSeen: Double, lastSeen: Double,
                centerFrequency: Parameter, bandwidth: BandwidthMeasurement? = nil, power: Parameter, snr: Parameter,
                pulses: PulseTrainReport? = nil, sweep: SweepAnalysis? = nil, scan: ScanAnalysis? = nil,
                possibleSpur: Bool = false, notes: [String] = []) {
        self.id = id
        self.family = family
        self.familyReason = familyReason
        self.firstSeen = firstSeen
        self.lastSeen = lastSeen
        self.centerFrequency = centerFrequency
        self.bandwidth = bandwidth
        self.power = power
        self.snr = snr
        self.pulses = pulses
        self.sweep = sweep
        self.scan = scan
        self.possibleSpur = possibleSpur
        self.notes = notes
    }
}

public extension Array where Element == SignalReport {
    /// Pretty-printed JSON for export (requirement A-10).
    func jsonData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }
}

// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore

/// An absolute time in a file: whole seconds since 1970 (UTC) and a
/// fraction. One double for both only steps by about 0.24 µs, too coarse for
/// pulses.
public struct RecordTime: Sendable, Codable, Equatable {
    public var wholeSeconds: Int64
    /// 0 up to 1.
    public var fraction: Double
    /// Standard uncertainty (k = 1), seconds.
    public var uncertainty: Double
    public var source: TimeSource

    enum CodingKeys: String, CodingKey {
        case wholeSeconds = "utc_s"
        case fraction = "fraction_s"
        case uncertainty = "u_s"
        case source
    }

    public init(wholeSeconds: Int64, fraction: Double, uncertainty: Double, source: TimeSource) {
        let carry = fraction.rounded(.down)
        self.wholeSeconds = wholeSeconds + Int64(carry)
        self.fraction = fraction - carry
        self.uncertainty = uncertainty
        self.source = source
    }

    /// The time of a sample, from a time anchor of the same stream.
    public init(ofSample index: Int, anchor: TimeAnchor) {
        let whole = anchor.time.rounded(.down)
        let offset = anchor.sampleRate > 0 ? Double(index - anchor.sampleIndex) / anchor.sampleRate : 0
        self.init(wholeSeconds: Int64(whole), fraction: (anchor.time - whole) + offset,
                  uncertainty: anchor.uncertainty, source: anchor.source)
    }

    /// This time plus some seconds, by the same clock.
    public func adding(_ seconds: Double) -> RecordTime {
        RecordTime(wholeSeconds: wholeSeconds, fraction: fraction + seconds, uncertainty: uncertainty, source: source)
    }
}

/// The stretch of a recording that something was measured in.
public struct RecordingReference: Sendable, Codable, Equatable {
    /// File name of the SigMF metadata, without its folder.
    public var file: String
    public var sampleStart: Int
    public var sampleCount: Int

    enum CodingKeys: String, CodingKey {
        case file
        case sampleStart = "sample_start"
        case sampleCount = "sample_count"
    }

    public init(file: String, sampleStart: Int, sampleCount: Int) {
        self.file = file
        self.sampleStart = sampleStart
        self.sampleCount = sampleCount
    }
}

/// Samples analyzed while a recording played. Playback can loop, so they may
/// run past the end of the file and on from its start.
public struct RecordingPlayback: Sendable, Equatable {
    /// File name of the SigMF metadata, without its folder.
    public var file: String
    /// Samples in the whole file.
    public var fileSamples: Int
    /// The first analyzed sample, within the file.
    public var start: Int
    /// Samples analyzed, which can be more than the file holds.
    public var count: Int

    /// `startIndex` may count on past the end of a file that looped.
    public init(file: String, fileSamples: Int, startIndex: Int, count: Int) {
        self.file = file
        self.fileSamples = max(fileSamples, 1)
        start = startIndex % self.fileSamples
        self.count = count
    }

    /// Where a stretch of the analyzed samples is in the file; all of them
    /// by default. A stretch that runs over the file's end is not one range
    /// of it, so it gives the whole file.
    public func reference(offset: Int = 0, count: Int? = nil) -> RecordingReference {
        let first = (start + offset) % fileSamples
        let length = max(1, count ?? self.count)
        guard first + length <= fileSamples else {
            return RecordingReference(file: file, sampleStart: 0, sampleCount: fileSamples)
        }
        return RecordingReference(file: file, sampleStart: first, sampleCount: length)
    }
}

/// How levels in dBFS become dBm, when a level calibration applied.
public struct LevelReference: Sendable {
    /// dB to add at a frequency; nil where the calibration says nothing.
    public var offset: @Sendable (Double) -> Double?
    /// Where the dBm are referred to: "antennaTerminals" or "receiverInput".
    public var plane: String
    /// Standard uncertainty of the calibration, dB, when known.
    public var uncertainty: Double?

    public init(plane: String, uncertainty: Double?, offset: @escaping @Sendable (Double) -> Double?) {
        self.plane = plane
        self.uncertainty = uncertainty
        self.offset = offset
    }
}

/// One signal, seen once, with everything measured about it: the
/// `oss-observation` JSON record. It says what was measured, not what the
/// signal is; allowed ranges belong to signal types.
public struct SignalObservation: Sendable, Equatable, Identifiable {
    public static let format = "oss-observation"
    public static let version = 1

    public var id: UUID
    /// The recording it was measured in; nil for live signals.
    public var recording: RecordingReference?
    /// When it was first seen; nil when the clock time is unknown.
    public var start: RecordTime?
    /// First to last sight of the signal, seconds.
    public var observedSeconds: Double
    public var family: SignalFamily
    public var characteristics: [SignalCharacteristic: CharacteristicValue]
    /// The emitter's id in the pulse table written with it.
    public var emitterID: Int?
    public var pulseCount: Int?
    public var clippedPulseCount: Int?
    /// True when the receiver profile lists a spur at this frequency.
    public var possibleSpur: Bool
    public var notes: [String]

    public init(id: UUID = UUID(), recording: RecordingReference? = nil, start: RecordTime? = nil, observedSeconds: Double,
                family: SignalFamily, characteristics: [SignalCharacteristic: CharacteristicValue], emitterID: Int? = nil,
                pulseCount: Int? = nil, clippedPulseCount: Int? = nil, possibleSpur: Bool = false, notes: [String] = []) {
        self.id = id
        self.recording = recording
        self.start = start
        self.observedSeconds = observedSeconds
        self.family = family
        self.characteristics = characteristics
        self.emitterID = emitterID
        self.pulseCount = pulseCount
        self.clippedPulseCount = clippedPulseCount
        self.possibleSpur = possibleSpur
        self.notes = notes
    }

    /// An observation of a measured signal. `start` is the time of the
    /// analyzed data's first sample.
    public init(id: UUID = UUID(), report: SignalReport, recording: RecordingReference? = nil, start: RecordTime? = nil,
                level: LevelReference? = nil) {
        self.init(id: id, recording: recording, start: start?.adding(report.firstSeen),
                  observedSeconds: max(0, report.lastSeen - report.firstSeen), family: report.family,
                  characteristics: report.characteristics(level: level), pulseCount: report.pulses?.pulseCount,
                  clippedPulseCount: report.pulses?.clippedPulses, possibleSpur: report.possibleSpur, notes: report.notes)
    }
}

extension SignalObservation: Codable {
    enum CodingKeys: String, CodingKey {
        case format, version, id, recording, start, family, characteristics, notes
        case observedSeconds = "observed_s"
        case emitterID = "emitter_id"
        case pulseCount = "pulse_count"
        case clippedPulseCount = "clipped_pulse_count"
        case possibleSpur = "possible_spur"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let format = try c.decode(String.self, forKey: .format)
        guard format == Self.format else {
            throw DecodingError.dataCorruptedError(forKey: .format, in: c, debugDescription: "Not a signal observation: \(format)")
        }
        let version = try c.decode(Int.self, forKey: .version)
        guard version == Self.version else {
            throw DecodingError.dataCorruptedError(forKey: .version, in: c,
                                                   debugDescription: "Observation version \(version) is not supported")
        }
        // Names this version doesn't know are skipped: later versions may
        // add characteristics without a new version number.
        let named = try c.decode([String: JSONValue].self, forKey: .characteristics)
        var known: [SignalCharacteristic: CharacteristicValue] = [:]
        for (name, value) in named {
            guard let characteristic = SignalCharacteristic(rawValue: name) else { continue }
            known[characteristic] = try value.decode(as: CharacteristicValue.self)
        }
        self.init(id: try c.decode(UUID.self, forKey: .id),
                  recording: try c.decodeIfPresent(RecordingReference.self, forKey: .recording),
                  start: try c.decodeIfPresent(RecordTime.self, forKey: .start),
                  observedSeconds: try c.decode(Double.self, forKey: .observedSeconds),
                  family: try c.decode(SignalFamily.self, forKey: .family),
                  characteristics: known,
                  emitterID: try c.decodeIfPresent(Int.self, forKey: .emitterID),
                  pulseCount: try c.decodeIfPresent(Int.self, forKey: .pulseCount),
                  clippedPulseCount: try c.decodeIfPresent(Int.self, forKey: .clippedPulseCount),
                  possibleSpur: try c.decodeIfPresent(Bool.self, forKey: .possibleSpur) ?? false,
                  notes: try c.decodeIfPresent([String].self, forKey: .notes) ?? [])
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(Self.format, forKey: .format)
        try c.encode(Self.version, forKey: .version)
        // Lowercase, as RFC 9562 and SigMF's core:uuid write them.
        try c.encode(id.uuidString.lowercased(), forKey: .id)
        try c.encodeIfPresent(recording, forKey: .recording)
        try c.encodeIfPresent(start, forKey: .start)
        try c.encode(observedSeconds, forKey: .observedSeconds)
        try c.encode(family, forKey: .family)
        try c.encode(Dictionary(uniqueKeysWithValues: characteristics.map { ($0.key.rawValue, $0.value) }), forKey: .characteristics)
        try c.encodeIfPresent(emitterID, forKey: .emitterID)
        try c.encodeIfPresent(pulseCount, forKey: .pulseCount)
        try c.encodeIfPresent(clippedPulseCount, forKey: .clippedPulseCount)
        if possibleSpur { try c.encode(true, forKey: .possibleSpur) }
        if !notes.isEmpty { try c.encode(notes, forKey: .notes) }
    }
}

public extension Array where Element == SignalObservation {
    /// A JSON array of observations, for export.
    func jsonData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }
}

// MARK: - From measurement reports

public extension SignalReport {
    /// The report's measurements under their dictionary names. With a level
    /// calibration, `power` also carries dBm.
    func characteristics(level: LevelReference? = nil) -> [SignalCharacteristic: CharacteristicValue] {
        var result: [SignalCharacteristic: CharacteristicValue] = [:]
        result[.centerFrequency] = CharacteristicValue(centerFrequency, as: .centerFrequency)
        if let bandwidth {
            result[.occupiedBandwidth] = CharacteristicValue(bandwidth.occupied99, as: .occupiedBandwidth)
            result[.bandwidth3dB] = CharacteristicValue(bandwidth.minus3dB, as: .bandwidth3dB)
            result[.bandwidth26dB] = CharacteristicValue(bandwidth.minus26dB, as: .bandwidth26dB)
        }
        result[.power] = CharacteristicValue(power, as: .power, details: calibratedPower(level))
        result[.snr] = CharacteristicValue(snr, as: .snr)
        if let pulses { result.merge(pulses.characteristics) { _, new in new } }
        if let sweep {
            result[.sweepSpan] = CharacteristicValue(sweep.span, as: .sweepSpan)
            result[.sweepRate] = CharacteristicValue(sweep.rate, as: .sweepRate, details: ["shape": .string(sweep.shape.rawValue)])
            result[.sweepRepetitionFrequency] = CharacteristicValue(sweep.repetitionFrequency, as: .sweepRepetitionFrequency)
        }
        if let scan { result.merge(scan.characteristics) { _, new in new } }
        return result
    }

    private func calibratedPower(_ level: LevelReference?) -> [String: JSONValue] {
        guard let level, let power = power.value, let frequency = centerFrequency.value?.value,
              let offset = level.offset(frequency) else { return [:] }
        var details: [String: JSONValue] = [:]
        details.setNumber("dbm", power.value + offset)
        details["reference_plane"] = .string(level.plane)
        // Without the calibration's own uncertainty a dBm uncertainty would
        // look better than it is, so none is given.
        if let u = level.uncertainty { details.setNumber("dbm_u_db", quadratureSum(power.standardUncertainty, u)) }
        return details
    }
}

extension PulseTrainReport {
    var characteristics: [SignalCharacteristic: CharacteristicValue] {
        var result: [SignalCharacteristic: CharacteristicValue] = [:]
        result[.pulseWidth] = CharacteristicValue(pulseWidth, as: .pulseWidth)
        result[.riseTime] = CharacteristicValue(riseTime, as: .riseTime)
        result[.chirpRate] = CharacteristicValue(intrapulseChirpRate, as: .chirpRate)
        result[.pri] = CharacteristicValue(pri.meanPRI, as: .pri)
        result[.priPattern] = pri.patternCharacteristic
        return result
    }
}

extension PRIAnalysis {
    /// The pattern with the values that describe it.
    var patternCharacteristic: CharacteristicValue {
        // Without a PRI there was too little to see a pattern in.
        if let reason = meanPRI.reason { return CharacteristicValue(.notMeasured(reason: reason)) }
        var details: [String: JSONValue] = [:]
        switch pattern {
        case .constant: break
        case .jitter, .irregular:
            details.setMeasurement("jitter_percent", uncertainty: "jitter_u_percent", jitterPercent.value)
        case .stagger:
            details["levels_s"] = .array(staggerLevels.map { .double($0.value) })
            details["levels_u_s"] = .array(staggerLevels.map { .double($0.standardUncertainty) })
            details.setMeasurement("frame_period_s", uncertainty: "frame_period_u_s", framePeriod.value)
        case .dwellSwitch:
            details["dwells"] = .array(dwells.map { dwell in
                var fields: [String: JSONValue] = ["pulses": .int(Int64(dwell.pulses))]
                fields.setMeasurement("pri_s", uncertainty: "pri_u_s", dwell.pri)
                return .object(fields)
            })
        case .sliding:
            details.setMeasurement("slide_s_per_pulse", uncertainty: "slide_u_s_per_pulse", slideRate.value)
        }
        return CharacteristicValue(.name(pattern.fileName), details: details)
    }
}

public extension PRIPattern {
    /// The pattern's name in files.
    var fileName: String {
        switch self {
        case .dwellSwitch: return "dwell-switch"
        case .constant, .jitter, .stagger, .sliding, .irregular: return rawValue
        }
    }
}

extension ScanAnalysis {
    var characteristics: [SignalCharacteristic: CharacteristicValue] {
        var details: [String: JSONValue] = [:]
        if beamHits > 0 { details["beam_hits"] = .int(Int64(beamHits)) }
        details.setMeasurement("illumination_time_s", uncertainty: "illumination_time_u_s", illuminationTime.value)
        details.setMeasurement("modulation_depth_db", uncertainty: "modulation_depth_u_db", modulationDepth.value)
        let kind: CharacteristicValue = type == .unknown
            ? CharacteristicValue(.notMeasured(reason: explanation))
            : CharacteristicValue(.name(type.rawValue), details: details)
        return [.scanType: kind, .scanPeriod: CharacteristicValue(period, as: .scanPeriod)]
    }
}

public extension Dictionary where Key == String, Value == JSONValue {
    /// Sets a number, if it is one JSON can hold.
    mutating func setNumber(_ key: String, _ value: Double?) {
        if let value, value.isFinite { self[key] = .double(value) }
    }

    /// Sets a measured value and its standard uncertainty, if there is one.
    mutating func setMeasurement(_ key: String, uncertainty: String, _ measured: MeasuredValue?) {
        guard let measured else { return }
        setNumber(key, measured.value)
        setNumber(uncertainty, measured.standardUncertainty)
    }
}

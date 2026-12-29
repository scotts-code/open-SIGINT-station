// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore

/// Standard uncertainties (k = 1) of one pulse's values; nil where the value
/// is not a measurement, such as the width of a pulse cut by the data's end.
public struct PulseUncertainty: Sendable, Equatable {
    public var timeOfArrival: Double?
    public var pulseWidth: Double?
    public var frequency: Double?
    /// Of the level in dBFS, dB, without any level calibration's part.
    public var level: Double?

    public init(timeOfArrival: Double? = nil, pulseWidth: Double? = nil, frequency: Double? = nil, level: Double? = nil) {
        self.timeOfArrival = timeOfArrival
        self.pulseWidth = pulseWidth
        self.frequency = frequency
        self.level = level
    }

    /// What the receiver allows for one pulse at its own signal-to-noise
    /// ratio. `accuracy` must be at the rate the pulse was measured at.
    ///
    /// `edgeBias` is the largest bias of interpolating a 50% crossing
    /// between samples, in samples, as `SignalAnalyzer` uses for the mean
    /// pulse width.
    public init(_ pulse: PulseDescriptor, accuracy: some AccuracyModeling, edgeBias: Double) {
        let samples = max(0, Int(min(pulse.pulseWidth * accuracy.sampleRate, 1e9)))
        let bias = accuracy.sampleRate > 0 ? edgeBias / accuracy.sampleRate : 0
        if !pulse.truncated {
            timeOfArrival = accuracy.timeOfArrival(snrDB: pulse.snrDB, riseTime: pulse.riseTime).standard.map { quadratureSum($0, bias) }
            pulseWidth = accuracy.pulseWidth(pulse.pulseWidth, snrDB: pulse.snrDB, riseTime: pulse.riseTime).standard
                .map { quadratureSum($0, bias) }
        }
        if samples >= 2 {
            // The scatter inside the pulse catches what the model misses,
            // such as modulation (see SignalAnalyzer.measurePulseGroup).
            let segments = min(16, samples / 8)
            let within = segments >= 3 ? pulse.frequencyResidual / Double(segments).squareRoot() : 0
            // The profile's model caps its estimate at the bin width of a
            // long FFT, which a short pulse can't reach: use the Cramér-Rao
            // bound for the pulse's own samples (Rife and Boorstyn, 1974).
            let n = Double(samples)
            let snr = pow(10, pulse.snrDB / 10)
            let bound = accuracy.sampleRate / (2 * Double.pi) * (6 / (snr * n * (n * n - 1))).squareRoot()
            frequency = accuracy.frequency(atHz: pulse.frequency, snrDB: pulse.snrDB, samples: samples).standard
                .map { quadratureSum(max($0, bound), within) }
        }
        // A clipped level is only a lower bound.
        if pulse.clipped != true {
            level = accuracy.amplitude(snrDB: pulse.snrDB, samples: max(1, samples)).standard
        }
    }

    /// One per pulse, in order.
    public static func all(_ pulses: [PulseDescriptor], accuracy: some AccuracyModeling, edgeBias: Double) -> [PulseUncertainty] {
        guard let first = pulses.first else { return [] }
        // Pulses mostly share a rate, so the model is only rebuilt when it changes.
        var rate = first.sampleRate ?? accuracy.sampleRate
        var model = accuracy.withSampleRate(rate)
        return pulses.map { pulse in
            let own = pulse.sampleRate ?? accuracy.sampleRate
            if own != rate {
                rate = own
                model = accuracy.withSampleRate(own)
            }
            return PulseUncertainty(pulse, accuracy: model, edgeBias: edgeBias)
        }
    }
}

/// One row of the pulse table: a pulse descriptor word and what was worked
/// out about it.
public struct PulseTableRow: Sendable, Equatable {
    /// From 1, in time order.
    public var id: Int
    /// The emitter the pulse was sorted into; nil when it joined none.
    public var emitterID: Int?
    public var pulse: PulseDescriptor
    public var uncertainty: PulseUncertainty
    /// Level at the calibration's reference plane, when calibrated.
    public var levelDBm: Double?
    /// Modulation on pulse, when this pulse was analyzed for it.
    public var modulation: String?
    /// Since the previous pulse of the same emitter, seconds.
    public var interval: Double?

    public init(id: Int, emitterID: Int? = nil, pulse: PulseDescriptor, uncertainty: PulseUncertainty = PulseUncertainty(),
                levelDBm: Double? = nil, modulation: String? = nil, interval: Double? = nil) {
        self.id = id
        self.emitterID = emitterID
        self.pulse = pulse
        self.uncertainty = uncertainty
        self.levelDBm = levelDBm
        self.modulation = modulation
        self.interval = interval
    }
}

/// The pulse table, version 1: a CSV file with one row per pulse, and a
/// small JSON file beside it with what the rows leave open (when time zero
/// was, what the levels refer to). The guide is
/// `Docs/signal-characteristics-format.md`.
public struct PulseTable: Sendable, Equatable {
    /// The CSV's columns, in order. Changing them needs a new version.
    public static let columns = [
        "pulse_id", "emitter_id", "toa_s", "pw_s", "rise_s", "fall_s", "freq_hz", "level_dbfs", "level_dbm", "snr_db",
        "mop", "chirp_hz_per_s", "freq_residual_hz", "toa_u_s", "pw_u_s", "freq_u_hz", "level_u_db", "interval_s",
        "clipped", "truncated", "bearing_deg", "bearing_u_deg",
    ]

    public var rows: [PulseTableRow]
    public var description: PulseTableDescription

    public init(rows: [PulseTableRow], description: PulseTableDescription) {
        self.rows = rows
        self.description = description
    }

    /// The table as CSV (RFC 4180, with line feeds). An empty field means
    /// not measured or not checked.
    public func csv() -> String {
        var text = Self.columns.joined(separator: ",") + "\n"
        for row in rows { text += Self.line(row) + "\n" }
        return text
    }

    static func line(_ row: PulseTableRow) -> String {
        let p = row.pulse, u = row.uncertainty
        var fields: [String] = []
        fields.append(String(row.id))
        fields.append(row.emitterID.map { String($0) } ?? "")
        fields.append(number(p.timeOfArrival, "%.12f"))
        fields.append(number(p.pulseWidth, "%.6e"))
        fields.append(number(p.riseTime, "%.3e"))
        fields.append(number(p.fallTime, "%.3e"))
        fields.append(number(p.frequency, "%.1f"))
        fields.append(number(p.amplitudeDBFS, "%.2f"))
        fields.append(number(row.levelDBm, "%.2f"))
        fields.append(number(p.snrDB, "%.1f"))
        fields.append(quoted(row.modulation ?? ""))
        fields.append(number(p.hasFrequencyFit ? p.chirpRate : nil, "%.6e"))
        fields.append(number(p.hasFrequencyFit ? p.frequencyResidual : nil, "%.1f"))
        fields.append(number(u.timeOfArrival, "%.2e"))
        fields.append(number(u.pulseWidth, "%.2e"))
        fields.append(number(u.frequency, "%.2e"))
        fields.append(number(u.level, "%.3f"))
        fields.append(number(row.interval, "%.9e"))
        fields.append(flag(p.clipped))
        fields.append(flag(p.truncated))
        // Bearings need hardware the app does not support yet.
        fields.append("")
        fields.append("")
        return fields.joined(separator: ",")
    }

    private static func number(_ value: Double?, _ format: String) -> String {
        guard let value, value.isFinite else { return "" }
        return String(format: format, value)
    }

    private static func flag(_ value: Bool?) -> String {
        value.map { $0 ? "1" : "0" } ?? ""
    }

    private static func quoted(_ text: String) -> String {
        guard text.contains(where: { $0 == "," || $0 == "\"" || $0.isNewline }) else { return text }
        return "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}

/// The JSON file beside a pulse table.
public struct PulseTableDescription: Sendable, Codable, Equatable {
    public static let format = "oss-pulse-table"
    public static let version = 1

    public var format = PulseTableDescription.format
    public var version = PulseTableDescription.version
    /// The CSV file's name, without its folder.
    public var table: String
    public var columns = PulseTable.columns
    /// The time of `toa_s` = 0; nil when the clock time is unknown.
    public var start: RecordTime?
    /// Samples per second of the analyzed signal.
    public var sampleRate: Double
    /// "absolute", or "capture center" when the center's radio frequency is
    /// unknown and `freq_hz` counts from it.
    public var frequencyReference: String
    /// The receiver's model, never a serial number.
    public var receiver: String?
    /// The recording the pulses came from; nil for live signals.
    public var recording: RecordingReference?
    /// Where `level_dbm` is referred to; nil when not calibrated.
    public var levelPlane: String?
    /// Standard uncertainty of the level calibration, dB. `level_u_db`
    /// leaves it out, since it is the same for every pulse.
    public var levelCalibrationUncertainty: Double?
    public var pulseWidthDefinition = "50% to 50% of pulse-top amplitude (-6 dB)"
    public var riseFallDefinition = "10% to 90% and 90% to 10% of pulse-top amplitude"
    public var notes: [String]?

    enum CodingKeys: String, CodingKey {
        case format, version, table, columns, start, receiver, recording, notes
        case sampleRate = "sample_rate_hz"
        case frequencyReference = "freq_reference"
        case levelPlane = "level_dbm_plane"
        case levelCalibrationUncertainty = "level_calibration_u_db"
        case pulseWidthDefinition = "pulse_width_definition"
        case riseFallDefinition = "rise_fall_definition"
    }

    public init(table: String, start: RecordTime?, sampleRate: Double, frequencyIsAbsolute: Bool, receiver: String? = nil,
                recording: RecordingReference? = nil, levelPlane: String? = nil, levelCalibrationUncertainty: Double? = nil,
                notes: [String]? = nil) {
        self.table = table
        self.start = start
        self.sampleRate = sampleRate
        frequencyReference = frequencyIsAbsolute ? "absolute" : "capture center"
        self.receiver = receiver
        self.recording = recording
        self.levelPlane = levelPlane
        self.levelCalibrationUncertainty = levelCalibrationUncertainty
        self.notes = notes
    }

    public func jsonData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }
}

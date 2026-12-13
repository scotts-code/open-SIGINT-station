// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// A pulse descriptor word (PDW): the externals of one pulse, as in ELINT
/// practice (Wiley, "ELINT: The Interception and Analysis of Radar
/// Signals", ch. 2). Angle of arrival and polarization need hardware v1 does
/// not have, so they are absent rather than zero.
public struct PulseDescriptor: Sendable, Codable, Equatable {
    /// Leading-edge 50% amplitude time, seconds from the start of the analyzed data.
    public var timeOfArrival: Double
    /// 50% to 50% width, seconds.
    public var pulseWidth: Double
    /// Carrier frequency, hertz: absolute when the capture's center frequency
    /// is known, otherwise relative to the center.
    public var frequency: Double
    /// Pulse-top power, dBFS.
    public var amplitudeDBFS: Double
    /// Pulse-top power over the noise in the analyzed channel, dB.
    public var snrDB: Double
    /// 10-90% rise and 90-10% fall times, seconds, when measurable.
    public var riseTime: Double?
    public var fallTime: Double?
    /// Linear FM slope inside the pulse, Hz/s (0 for an unmodulated pulse).
    public var chirpRate: Double
    /// Scatter of the intrapulse frequency about a straight line, hertz.
    public var frequencyResidual: Double
    /// The pulse was cut by the start or end of the data, so its width and
    /// possibly its TOA are not the true ones.
    public var truncated: Bool
    /// Sample rate of the channel the pulse was measured in, if known: it
    /// sets the timing resolution.
    public var sampleRate: Double?
    /// The pulse reached the receiver's full scale (its top is clipped), so
    /// its amplitude is only a lower bound. nil when it was not checked (the
    /// check needs the receiver's raw samples, not a filtered channel).
    public var clipped: Bool?

    public init(timeOfArrival: Double, pulseWidth: Double, frequency: Double, amplitudeDBFS: Double,
                snrDB: Double, riseTime: Double? = nil, fallTime: Double? = nil, chirpRate: Double = 0,
                frequencyResidual: Double = 0, truncated: Bool = false, sampleRate: Double? = nil,
                clipped: Bool? = nil) {
        self.timeOfArrival = timeOfArrival
        self.pulseWidth = pulseWidth
        self.frequency = frequency
        self.amplitudeDBFS = amplitudeDBFS
        self.snrDB = snrDB
        self.riseTime = riseTime
        self.fallTime = fallTime
        self.chirpRate = chirpRate
        self.frequencyResidual = frequencyResidual
        self.truncated = truncated
        self.sampleRate = sampleRate
        self.clipped = clipped
    }
}

public extension Array where Element == PulseDescriptor {
    /// CSV with a header row, one pulse per line (requirement A-10). Times in
    /// seconds, frequencies in hertz; empty fields where not measured.
    func csv() -> String {
        var lines = ["toa_s,pw_s,frequency_hz,amplitude_dbfs,snr_db,rise_s,fall_s,chirp_hz_per_s,frequency_residual_hz,truncated"]
        for p in self {
            let fields: [String] = [
                String(format: "%.9f", p.timeOfArrival),
                String(format: "%.9f", p.pulseWidth),
                String(format: "%.3f", p.frequency),
                String(format: "%.2f", p.amplitudeDBFS),
                String(format: "%.2f", p.snrDB),
                p.riseTime.map { String(format: "%.9f", $0) } ?? "",
                p.fallTime.map { String(format: "%.9f", $0) } ?? "",
                String(format: "%.1f", p.chirpRate),
                String(format: "%.1f", p.frequencyResidual),
                p.truncated ? "1" : "0",
            ]
            lines.append(fields.joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }
}

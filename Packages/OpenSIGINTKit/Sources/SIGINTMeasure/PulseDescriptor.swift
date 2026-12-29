// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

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

    /// Whether the slope and scatter of the frequency inside the pulse were
    /// measured. A pulse too short for the fit has 0 for both, which a real
    /// fit to noisy samples never gives.
    public var hasFrequencyFit: Bool { chirpRate != 0 || frequencyResidual != 0 }
}

// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import CDSPCore
import SIGINTCore

/// What the demodulator listens to and how.
public struct DemodSettings: Equatable, Sendable, Codable {
    public var mode: DemodMode
    /// The frequency being listened to, Hz (absolute, not an offset).
    public var vfoFrequency: Double
    /// Filter width, Hz (see `DemodMode.bandwidthRange`).
    public var bandwidth: Double
    public var agc: AudioAGC
    /// Squelch threshold on the channel power, dBFS; nil keeps it open.
    public var squelchDB: Double?
    /// Tone squelch: silence in narrowband FM until this access tone
    /// (CTCSS), Hz, is there; nil is off.
    public var toneSquelchHz: Double?
    /// CW tone for a carrier exactly on the VFO, Hz.
    public var cwPitch: Double
    /// WFM de-emphasis, microseconds: 75 in the Americas, 50 elsewhere.
    public var deemphasisMicroseconds: Double
    /// Fixed audio gain when the AGC is off (AM, SSB, CW), dB.
    public var manualGainDB: Double

    public init(mode: DemodMode = .am, vfoFrequency: Double = 0, bandwidth: Double? = nil, agc: AudioAGC = .slow,
                squelchDB: Double? = nil, cwPitch: Double = 700, deemphasisMicroseconds: Double = 75, manualGainDB: Double = 60, toneSquelchHz: Double? = nil) {
        self.mode = mode
        self.vfoFrequency = vfoFrequency
        self.bandwidth = bandwidth ?? mode.defaultBandwidth
        self.agc = agc
        self.squelchDB = squelchDB
        self.toneSquelchHz = toneSquelchHz
        self.cwPitch = cwPitch
        self.deemphasisMicroseconds = deemphasisMicroseconds
        self.manualGainDB = manualGainDB
    }
}

extension DemodSettings {
    /// Why these settings may not be listened to, or nil when they may. Only
    /// the filter's passband counts, not the rest of the capture.
    public func privacyBlock(_ policy: PrivacyPolicy) -> PrivacyBlock? {
        let band = mode.passband(bandwidth: bandwidth)
        return policy.listeningBlock(lowerHz: vfoFrequency + band.low, upperHz: vfoFrequency + band.high)
    }
}

/// Turns the channel under the VFO into mono audio, through the C++ core
/// (`dsp_demod.h`). Feed it IQ blocks in order; it follows retunes and
/// sample-rate changes on its own.
///
/// All audio, on the speakers and in WAV files, is made here, so this is
/// where the privacy policy is applied: while the filter's passband touches
/// a blocked band nothing is demodulated and the output is silence.
///
/// Not thread-safe: use one per task.
public final class AudioDemodulator {
    /// Lowest audio frequency SSB passes, Hz.
    public static let ssbLowCut = 200.0

    public let audioRate: Double
    public private(set) var settings: DemodSettings
    private var handle: OpaquePointer?
    private var inputRate = 0.0
    private var center: Double?
    private var nextIndex: Int?
    private var output: [Float] = []
    private let policy: PrivacyPolicy
    /// True while the filter touches a blocked band.
    public private(set) var isBlocked = false
    /// Audio samples owed as silence, with the fraction left over.
    private var silence = 0.0

    public init(settings: DemodSettings, audioRate: Double = 48_000, policy: PrivacyPolicy = .usDefault) {
        self.policy = policy
        self.settings = settings
        self.audioRate = audioRate
        isBlocked = settings.privacyBlock(policy) != nil
    }

    deinit {
        if let handle { dsp_demod_destroy(handle) }
    }

    /// Smoothed channel power, dBFS.
    public var levelDB: Double { isBlocked ? -200 : handle.map { dsp_demod_level_db($0) } ?? -200 }

    /// False while the squelch, or the privacy policy, holds the audio muted.
    public var squelchOpen: Bool { isBlocked ? false : handle.map { dsp_demod_squelch_open($0) != 0 } ?? true }

    public func update(_ settings: DemodSettings) {
        guard settings != self.settings else { return }
        self.settings = settings
        isBlocked = settings.privacyBlock(policy) != nil
        configure()
    }

    /// True when the VFO lies inside the capture of `block`.
    public static func covers(_ block: IQBlock, frequency: Double) -> Bool {
        guard let center = block.centerFrequency else { return true }
        return abs(frequency - center) < block.sampleRate / 2
    }

    /// Demodulates one block; returns the audio samples it produced.
    public func process(_ block: IQBlock) -> [Float] {
        guard block.count > 0, block.sampleRate > 0 else { return [] }
        // Without a frequency (some imported files) there is nothing to check.
        if isBlocked, block.centerFrequency != nil {
            // Silence of the same length keeps a WAV file in step. The
            // demodulator starts afresh afterwards.
            nextIndex = -1
            silence += Double(block.count) / block.sampleRate * audioRate
            let count = Int(silence)
            silence -= Double(count)
            return [Float](repeating: 0, count: count)
        }
        if block.sampleRate != inputRate || block.centerFrequency != center || handle == nil {
            inputRate = block.sampleRate
            center = block.centerFrequency
            configure()
        }
        guard let handle else { return [] }
        if let nextIndex, block.startIndex != nextIndex {
            // A gap or a restart: old filter history no longer joins up.
            dsp_demod_reset(handle)
        }
        nextIndex = block.startIndex + block.count
        let capacity = dsp_demod_max_output(handle, block.count)
        if output.count < capacity { output = [Float](repeating: 0, count: capacity) }
        let written = block.samples.withUnsafeBufferPointer { iq in
            output.withUnsafeMutableBufferPointer { audio in
                dsp_demod_process(handle, iq.baseAddress, block.count, audio.baseAddress, capacity)
            }
        }
        // Outside the capture there is nothing to hear.
        guard Self.covers(block, frequency: settings.vfoFrequency) else {
            return [Float](repeating: 0, count: written)
        }
        return Array(output.prefix(written))
    }

    private func configure() {
        guard inputRate > 0 else { return }
        var config = dsp_demod_config()
        dsp_demod_default_config(settings.mode.cValue, inputRate, &config)
        config.offset_hz = settings.vfoFrequency - (center ?? settings.vfoFrequency)
        config.bandwidth_hz = settings.bandwidth
        config.cw_pitch_hz = settings.cwPitch
        config.audio_rate = audioRate
        config.agc = settings.agc.cValue
        config.manual_gain_db = settings.manualGainDB
        config.squelch_db = settings.squelchDB ?? -300
        config.deemphasis_us = settings.mode == .wfm ? settings.deemphasisMicroseconds : 0
        if let handle {
            _ = dsp_demod_configure(handle, &config)
        } else {
            handle = dsp_demod_create(&config)
        }
    }
}

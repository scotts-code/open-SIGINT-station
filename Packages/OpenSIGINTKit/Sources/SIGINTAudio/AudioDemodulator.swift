// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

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
    /// CW tone for a carrier exactly on the VFO, Hz.
    public var cwPitch: Double
    /// WFM de-emphasis, microseconds: 75 in the Americas, 50 elsewhere.
    public var deemphasisMicroseconds: Double
    /// Fixed audio gain when the AGC is off (AM, SSB, CW), dB.
    public var manualGainDB: Double

    public init(mode: DemodMode = .am, vfoFrequency: Double = 0, bandwidth: Double? = nil, agc: AudioAGC = .slow,
                squelchDB: Double? = nil, cwPitch: Double = 700, deemphasisMicroseconds: Double = 75, manualGainDB: Double = 60) {
        self.mode = mode
        self.vfoFrequency = vfoFrequency
        self.bandwidth = bandwidth ?? mode.defaultBandwidth
        self.agc = agc
        self.squelchDB = squelchDB
        self.cwPitch = cwPitch
        self.deemphasisMicroseconds = deemphasisMicroseconds
        self.manualGainDB = manualGainDB
    }
}

/// Turns the channel under the VFO into mono audio, through the C++ core
/// (`dsp_demod.h`). Feed it IQ blocks in order; it follows retunes and
/// sample-rate changes on its own.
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

    public init(settings: DemodSettings, audioRate: Double = 48_000) {
        self.settings = settings
        self.audioRate = audioRate
    }

    deinit {
        if let handle { dsp_demod_destroy(handle) }
    }

    /// Smoothed channel power, dBFS.
    public var levelDB: Double { handle.map { dsp_demod_level_db($0) } ?? -200 }

    /// False while the squelch holds the audio muted.
    public var squelchOpen: Bool { handle.map { dsp_demod_squelch_open($0) != 0 } ?? true }

    public func update(_ settings: DemodSettings) {
        guard settings != self.settings else { return }
        self.settings = settings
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

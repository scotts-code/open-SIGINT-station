// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import CDSPCore
import Foundation
import SIGINTCore

/// A stretch of one channel's samples: the channel's centre is at 0 Hz.
public struct ChannelBlock: Sendable {
    /// Interleaved IQ at `sampleRate`.
    public var samples: [Float]
    public var sampleRate: Double
    /// Radio frequency at the channel's 0 Hz, Hz.
    public var centerFrequency: Double
    /// Index of the first sample on the channel's own count (from when it
    /// was opened or last started again).
    public var startIndex: Int
    /// The capture sample the first sample corresponds to (the filter's
    /// delay taken out). Later samples are `decimation` capture samples apart.
    public var captureIndex: Int
    public var decimation: Int
    public var tuner: Int
    /// False when the channel's centre lies outside the capture.
    public var insideCapture: Bool

    public var count: Int { samples.count / 2 }

    /// As an IQ block, for code that takes blocks (the demodulator, Listen
    /// Zoom): its sample indices are the channel's own.
    public var block: IQBlock {
        IQBlock(samples: samples, sampleRate: sampleRate, centerFrequency: centerFrequency, startIndex: startIndex, channel: tuner)
    }
}

/// One channel cut out of one tuner's stream, block after block, by the
/// C++ down-converter (`dsp_ddc.h`): mixed to 0 Hz, decimated by half-band
/// stages first and then by one low-pass at the channel's width.
///
/// Follows the stream on its own: a new sample rate, a retune of the
/// capture or a gap starts it again (its own sample count too); moving the
/// channel keeps it running with no jump in phase. Not thread-safe: one
/// per task.
public final class ChannelTap {
    public private(set) var centerFrequency: Double
    public let bandwidth: Double
    /// Lowest output rate wanted (0: at least 2.5 times the bandwidth).
    public let minimumRate: Double
    public let tuner: Int
    /// A decimation fixed by the user of the channel (a decoder that needs
    /// an exact rate); nil picks one from the width and minimum rate.
    public let fixedDecimation: Int?

    private var handle: OpaquePointer?
    private var inputRate = 0.0
    private var captureCenter: Double?
    private var nextInput: Int?
    /// Capture index of the first input sample since the last start.
    private var firstInput = 0
    /// Output samples since the last start.
    private var produced = 0
    private var output: [Float] = []

    public init(spec: ChannelSpec, decimation: Int? = nil) {
        centerFrequency = spec.centerFrequencyHz
        bandwidth = spec.bandwidthHz
        minimumRate = spec.outputRate
        tuner = spec.tuner.tuner
        fixedDecimation = decimation.map { max(1, $0) }
    }

    public convenience init(tuner: Int = 0, centerFrequency: Double, bandwidth: Double, minimumRate: Double = 0,
                            decimation: Int? = nil) {
        self.init(spec: ChannelSpec(tuner: TunerRef(source: SourceID("local"), tuner: tuner), centerFrequencyHz: centerFrequency,
                                    bandwidthHz: bandwidth, outputRate: minimumRate), decimation: decimation)
    }

    /// The decimation a channel of `bandwidth` needs to deliver at least
    /// `minimumRate` (0: 2.5 times the width), favouring half-band stages.
    public static func preferredDecimation(inputRate: Double, bandwidth: Double, minimumRate: Double = 0) -> Int {
        let wanted = max(minimumRate, 2.5 * min(bandwidth, inputRate))
        return Int(dsp_ddc_preferred_decimation(inputRate, bandwidth, wanted))
    }

    deinit {
        if let handle { dsp_ddc_destroy(handle) }
    }

    /// Decimation and output rate in force (0 before the first block).
    public var decimation: Int { handle.map { Int(dsp_ddc_decimation($0)) } ?? 0 }
    public var outputRate: Double { handle.map { dsp_ddc_output_rate($0) } ?? 0 }
    /// The filters' delay, in capture samples.
    public var delay: Int { handle.map { Int(dsp_ddc_delay($0)) } ?? 0 }

    /// Moves the channel (phase-continuous).
    public func move(to frequency: Double) {
        guard frequency != centerFrequency else { return }
        centerFrequency = frequency
        if let handle, let captureCenter { dsp_ddc_set_offset(handle, frequency - captureCenter) }
    }

    /// The decimation used for a capture at `inputRate`.
    public func decimation(forInputRate inputRate: Double) -> Int {
        fixedDecimation ?? Self.preferredDecimation(inputRate: inputRate, bandwidth: bandwidth, minimumRate: minimumRate)
    }

    /// The channel's samples from one capture block (of its tuner; blocks of
    /// other tuners give nil).
    public func process(_ block: IQBlock) -> ChannelBlock? {
        guard block.channel == tuner, block.count > 0, block.sampleRate > 0 else { return nil }
        let center = block.centerFrequency ?? 0
        if handle == nil || block.sampleRate != inputRate || center != captureCenter {
            start(rate: block.sampleRate, center: center, at: block.startIndex)
        } else if block.startIndex != nextInput || block.startsStream {
            // A gap or a restart: the filters' history no longer joins up.
            restart(at: block.startIndex)
        }
        guard let handle else { return nil }
        nextInput = block.startIndex + block.count
        let capacity = dsp_ddc_max_output(handle, block.count)
        if output.count < 2 * capacity { output = [Float](repeating: 0, count: 2 * capacity) }
        let written = block.samples.withUnsafeBufferPointer { iq in
            output.withUnsafeMutableBufferPointer { out in
                dsp_ddc_process(handle, iq.baseAddress, block.count, out.baseAddress, capacity)
            }
        }
        let d = Int(dsp_ddc_decimation(handle))
        let result = ChannelBlock(samples: Array(output.prefix(2 * written)), sampleRate: dsp_ddc_output_rate(handle),
                                  centerFrequency: centerFrequency, startIndex: produced,
                                  captureIndex: firstInput + produced * d - Int(dsp_ddc_delay(handle)), decimation: d,
                                  tuner: tuner, insideCapture: abs(centerFrequency - center) < block.sampleRate / 2)
        produced += written
        return result
    }

    private func start(rate: Double, center: Double, at index: Int) {
        if let handle { dsp_ddc_destroy(handle) }
        var config = dsp_ddc_config(input_rate: rate, offset_hz: centerFrequency - center, bandwidth_hz: bandwidth,
                                    decimation: Int32(decimation(forInputRate: rate)))
        handle = dsp_ddc_create(&config)
        inputRate = rate
        captureCenter = center
        firstInput = index
        produced = 0
    }

    private func restart(at index: Int) {
        if let handle { dsp_ddc_reset(handle) }
        firstInput = index
        produced = 0
    }
}

/// The channels open on one source: one tap each, fed every block of the
/// source's tuners. Listening, Listen Zoom and live decoders use channels
/// from here instead of each mixing and filtering the capture themselves.
/// Not thread-safe: one per task.
public final class Channelizer {
    private var taps: [ChannelID: ChannelTap] = [:]
    private var order: [ChannelID] = []

    public init() {}

    public var ids: [ChannelID] { order }

    public func tap(_ id: ChannelID) -> ChannelTap? { taps[id] }

    /// Opens a channel, or replaces one (a new width or rate starts again;
    /// a new centre alone moves it).
    @discardableResult
    public func open(_ spec: ChannelSpec, id: ChannelID = .make()) -> ChannelID {
        if let existing = taps[id], existing.tuner == spec.tuner.tuner, existing.bandwidth == spec.bandwidthHz,
           existing.minimumRate == spec.outputRate {
            existing.move(to: spec.centerFrequencyHz)
            return id
        }
        if taps[id] == nil { order.append(id) }
        taps[id] = ChannelTap(spec: spec)
        return id
    }

    public func close(_ id: ChannelID) {
        taps[id] = nil
        order.removeAll { $0 == id }
    }

    /// Each open channel's samples from a block (channels of other tuners
    /// are skipped).
    public func process(_ block: IQBlock) -> [(ChannelID, ChannelBlock)] {
        order.compactMap { id in taps[id]?.process(block).map { (id, $0) } }
    }
}

// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// The exact parameters of everything in a rendered scene: the answer key
/// that detection and measurement code is tested against.
public struct GroundTruth: Codable, Sendable, Equatable {
    public var sampleRate: Double
    public var centerFrequencyHz: Double
    public var duration: Double
    public var sampleCount: Int
    public var noisePowerDBFS: Double?
    public var emitters: [EmitterTruth]
    /// The receiver the samples imitate, if any.
    public var receiver: ReceiverModel?
    /// Quantization noise power added by the receiver's ADC, in dBFS, on top
    /// of `noisePowerDBFS`; nil without quantization.
    public var quantizationNoiseDBFS: Double?

    public init(sampleRate: Double, centerFrequencyHz: Double, duration: Double, sampleCount: Int,
                noisePowerDBFS: Double?, emitters: [EmitterTruth],
                receiver: ReceiverModel? = nil, quantizationNoiseDBFS: Double? = nil) {
        self.sampleRate = sampleRate
        self.centerFrequencyHz = centerFrequencyHz
        self.duration = duration
        self.sampleCount = sampleCount
        self.noisePowerDBFS = noisePowerDBFS
        self.emitters = emitters
        self.receiver = receiver
        self.quantizationNoiseDBFS = quantizationNoiseDBFS
    }

    public func emitter(id: String) -> EmitterTruth? {
        emitters.first { $0.id == id }
    }
}

/// Signal families, by shape alone, as in the requirements' detection step.
public enum SignalFamily: String, Codable, Sendable {
    case continuous
    case pulsed
    case burst
    case swept
}

/// The truth for one emitter. Times are in seconds from the start of the
/// scene; frequencies in hertz; powers in dBFS.
public struct EmitterTruth: Codable, Sendable, Equatable {
    public var id: String
    public var label: String
    public var kind: EmitterKind
    public var family: SignalFamily
    /// Absolute carrier (or center) frequency: scene center plus offset.
    public var carrierHz: Double
    public var carrierOffsetHz: Double
    /// Nominal occupied bandwidth: 0 for CW, 2 x modulating frequency for AM,
    /// Carson's rule 2 (deviation + modulating frequency) for FM, the chirp
    /// span for swept and LoRa signals, and for pulses the chirp bandwidth or
    /// otherwise 2 / PW (the null-to-null width of the sinc spectrum).
    public var bandwidthHz: Double
    /// Power while on: carrier power for CW/AM/FM, in-pulse power before scan
    /// modulation for pulsed, in-burst power for LoRa.
    public var powerDBFS: Double
    /// `powerDBFS` relative to the total noise power in the full sample band.
    public var snrDB: Double?
    /// When the emitter is on.
    public var startTime: Double
    public var endTime: Double

    // AM and FM
    public var modulationIndex: Double?
    public var deviationHz: Double?
    public var modulatingHz: Double?

    // Pulsed
    public var pulseWidth: Double?
    public var riseTime: Double?
    public var fallTime: Double?
    public var intrapulse: IntrapulseModulation?
    /// For Costas intrapulse modulation: whether the hop sequence has the
    /// Costas property (distinct displacement vectors).
    public var isCostasArray: Bool? = nil
    public var priPattern: PRIPattern?
    public var scan: ScanTruth?
    /// Every pulse, in time order.
    public var pulses: [PulseTruth]

    // Swept
    public var sweep: SweepTruth?

    // LoRa
    public var lora: LoRaTruth?

    // Digital packets
    public var packet: PacketTruth? = nil

    /// Every burst (a LoRa packet, or one copy of a digital packet), in
    /// time order.
    public var bursts: [BurstTruth]

    init(
        id: String, label: String, kind: EmitterKind, family: SignalFamily,
        carrierHz: Double, carrierOffsetHz: Double, bandwidthHz: Double,
        powerDBFS: Double, snrDB: Double?, startTime: Double, endTime: Double
    ) {
        self.id = id
        self.label = label
        self.kind = kind
        self.family = family
        self.carrierHz = carrierHz
        self.carrierOffsetHz = carrierOffsetHz
        self.bandwidthHz = bandwidthHz
        self.powerDBFS = powerDBFS
        self.snrDB = snrDB
        self.startTime = startTime
        self.endTime = endTime
        pulses = []
        bursts = []
    }

    /// Lowest and highest absolute frequency the emitter occupies.
    public var frequencyEdges: (lower: Double, upper: Double) {
        if let sweep {
            return (min(sweep.startHz, sweep.stopHz), max(sweep.startHz, sweep.stopHz))
        }
        return (carrierHz - bandwidthHz / 2, carrierHz + bandwidthHz / 2)
    }
}

/// One pulse, as a perfect pulse descriptor word (PDW) would record it.
public struct PulseTruth: Codable, Sendable, Equatable {
    /// Index of the pulse within its emitter, from 0.
    public var index: Int
    /// Time of arrival: the 50% amplitude point of the leading edge.
    public var toa: Double
    /// The same time in (fractional) samples.
    public var toaSample: Double
    /// Width between the 50% amplitude points.
    public var width: Double
    public var carrierHz: Double
    /// In-pulse power including scan modulation.
    public var amplitudeDBFS: Double
    /// Interval from the previous pulse's TOA; nil for the first pulse.
    public var priBefore: Double?
    /// Whether the pulse on its own reaches the ADC's clip level (its
    /// envelope amplitude, with scan gain, is at or above full scale on I
    /// or Q at some phase); nil when the scene has no receiver model.
    /// Noise and overlapping emitters can clip a pulse marked false.
    public var clipped: Bool?
    /// The elevation cut the pulse was sent in (from 0), for scans made of
    /// elevation cuts.
    public var cut: Int?
}

/// One burst, such as a LoRa packet.
public struct BurstTruth: Codable, Sendable, Equatable {
    public var index: Int
    public var start: Double
    public var duration: Double
    public var startSample: Double
    /// LoRa payload symbol values, in order.
    public var payloadSymbols: [Int]
    /// The LoRa frame this packet carries, as hex, when the payload is coded.
    public var frameHex: String?
    /// Digital packets: the frame bits ("0" and "1"), before the line code.
    public var bits: String? = nil
    /// Digital packets: the payload bytes as hex, without sync or CRC.
    public var payloadHex: String? = nil
    /// Digital packets: which packet this copy belongs to, and which copy.
    public var packetIndex: Int? = nil
    public var copyIndex: Int? = nil

    public init(index: Int, start: Double, duration: Double, startSample: Double, payloadSymbols: [Int], frameHex: String? = nil) {
        self.index = index
        self.start = start
        self.duration = duration
        self.startSample = startSample
        self.payloadSymbols = payloadSymbols
        self.frameHex = frameHex
    }
}

/// Scan modulation truth.
public struct ScanTruth: Codable, Sendable, Equatable {
    public var kind: ScanKind
    /// Time between main-beam peaks (circular) or the modulation period (conical).
    public var period: Double
    /// Main-beam -3 dB duration (circular scans only).
    public var illuminationTime: Double?
    /// Times of each main-beam peak within the scene.
    public var peakTimes: [Double]
    /// Scan gain at each main-beam peak, in dB, for scans whose peaks
    /// differ (elevation cuts); nil when every peak is 0 dB.
    public var peakLevelsDB: [Double]?
    /// For elevation cuts: when each cut starts within the scene, its
    /// elevation cut index (from 0) and its rotation period.
    public var cuts: [ScanCutTruth]?
}

/// One elevation cut of a volume scan, as it happened in the scene.
public struct ScanCutTruth: Codable, Sendable, Equatable {
    public var index: Int
    public var startTime: Double
    public var endTime: Double
    public var rotationPeriod: Double
    public var levelDB: Double
    public var label: String?
}

public enum ScanKind: String, Codable, Sendable {
    case circular
    case conical
    /// A volume scan: circular rotations at a sequence of elevation cuts,
    /// each with its own rotation period and received main-beam level.
    case elevationCuts
}

/// Swept-signal truth (FMCW and OTH radars, ionosondes).
public struct SweepTruth: Codable, Sendable, Equatable {
    public var startHz: Double
    public var stopHz: Double
    public var bandwidthHz: Double
    /// Slope of the start-to-stop segment, in Hz per second (negative for a
    /// down-sweep). A triangle sweep returns at the same magnitude.
    public var rateHzPerSecond: Double
    /// Sweeps per second (the PRF equivalent).
    public var repetitionHz: Double
    public var period: Double
    public var shape: SweepShape
    /// Start time of each sweep within the scene.
    public var sweepStartTimes: [Double]
    /// For a sweep wider than the receiver's passband: the lowest and
    /// highest absolute frequency received, at the 50% amplitude points of
    /// the passband's skirts. nil when the whole sweep is received.
    public var observedLowerHz: Double?
    public var observedUpperHz: Double?
    /// For a sweep wider than the passband: the time between the 50%
    /// amplitude points of each crossing of the passband.
    public var crossingDuration: Double?
}

/// LoRa physical-layer truth.
public struct LoRaTruth: Codable, Sendable, Equatable {
    public var spreadingFactor: Int
    public var bandwidthHz: Double
    /// 2^SF / bandwidth.
    public var symbolDuration: Double
    /// bandwidth / symbol duration, in Hz per second.
    public var chirpRateHzPerSecond: Double
    public var preambleSymbols: Int
    public var syncWord: Int
    public var payloadSymbolCount: Int
    /// Duration of the longest packet.
    public var packetDuration: Double
    public var packetInterval: Double
    /// Coding rate denominator (5 to 8), when packets carry coded frames.
    public var codingRate: Int? = nil
    /// Whether coded frames carry a CRC.
    public var crc: Bool? = nil
    /// Whether coded frames use low data rate optimization.
    public var lowDataRateOptimize: Bool? = nil
}

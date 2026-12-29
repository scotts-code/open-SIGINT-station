// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTMeasure

/// Which carrier loop the Traces tab runs.
public enum CarrierLoopChoice: String, Codable, Sendable, CaseIterable, Identifiable {
    /// BPSK loop when the channel measures as PSK, otherwise none.
    case automatic
    case off
    case bpsk
    case qpsk

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .automatic: return "Automatic"
        case .off: return "Off"
        case .bpsk: return "BPSK Costas loop"
        case .qpsk: return "QPSK Costas loop"
        }
    }
}

/// Which symbol timing loop the Traces tab runs.
public enum TimingLoopChoice: String, Codable, Sendable, CaseIterable, Identifiable {
    /// Gardner whenever a chip rate is measured or set.
    case automatic
    case off
    case gardner
    case muellerMuller

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .automatic: return "Automatic"
        case .off: return "Off"
        case .gardner: return "Gardner"
        case .muellerMuller: return "Mueller and Muller"
        }
    }
}

public struct LockSettings: Codable, Sendable, Equatable {
    public var carrier: CarrierLoopChoice
    public var timing: TimingLoopChoice
    /// Carrier loop bandwidth, fraction of the symbol rate.
    public var carrierBandwidth: Double
    /// Timing loop bandwidth, fraction of the symbol rate.
    public var timingBandwidth: Double

    public init(carrier: CarrierLoopChoice = .automatic, timing: TimingLoopChoice = .automatic,
                carrierBandwidth: Double = 0.02, timingBandwidth: Double = 0.01) {
        self.carrier = carrier
        self.timing = timing
        self.carrierBandwidth = carrierBandwidth
        self.timingBandwidth = timingBandwidth
    }

    public static let bandwidthRange: ClosedRange<Double> = 0.002 ... 0.1
}

/// Carrier and symbol lock on a channel the bits workspace has measured:
/// what the Traces tab shows beside the raw traces.
public struct SignalLock: Sendable, Equatable {
    public var settings: LockSettings
    public var carrierOrder: CarrierLoopOrder?
    public var detector: TimingDetector?
    public var carrier: CarrierRecovery?
    public var timing: SymbolTiming?
    /// Symbol instants only, unit RMS (empty without a timing loop). Real
    /// decision traces (OOK, ASK, FSK) sit on the I axis.
    public var constellation: [ConstellationPoint]
    /// Why a loop did not run, in plain words.
    public var notes: [String]

    public static func analyze(samples: [Float], sampleRate: Double, traces: SignalTraces, measurement: ChannelMeasurement,
                               settings: LockSettings) -> SignalLock {
        let bursts = measurement.search.bursts
        let rate = measurement.symbolRate.value?.value
        var notes: [String] = []
        var lock = SignalLock(settings: settings, carrierOrder: nil, detector: nil, carrier: nil, timing: nil,
                              constellation: [], notes: [])
        guard !bursts.isEmpty else {
            lock.notes = ["No bursts to lock onto."]
            return lock
        }

        switch settings.carrier {
        case .off: lock.carrierOrder = nil
        case .bpsk: lock.carrierOrder = .bpsk
        case .qpsk: lock.carrierOrder = .qpsk
        case .automatic:
            lock.carrierOrder = measurement.modulation == .psk ? .bpsk : nil
            if measurement.modulation != .psk {
                notes.append("Carrier loop off: it locks to phase-shift keying, and this channel measures as \(measurement.modulation?.title ?? "unknown"). Choose a loop to try anyway.")
            }
        }
        if let order = lock.carrierOrder {
            let loop = CarrierLoopSettings(order: order, bandwidth: settings.carrierBandwidth)
            let result = CarrierLoop.run(samples: samples, sampleRate: sampleRate, symbolRate: rate, bursts: bursts, settings: loop)
            lock.carrier = result
            if rate == nil {
                notes.append("No chip rate yet, so the carrier loop bandwidth is set from the sample rate.")
            }
        }

        switch settings.timing {
        case .off: lock.detector = nil
        case .gardner: lock.detector = .gardner
        case .muellerMuller: lock.detector = .muellerMuller
        case .automatic: lock.detector = rate == nil ? nil : .gardner
        }
        if let detector = lock.detector {
            if let rate {
                let loop = TimingLoopSettings(detector: detector, bandwidth: settings.timingBandwidth)
                let timing: SymbolTiming
                if let modulation = measurement.modulation, modulation != .psk, lock.carrier == nil {
                    // Time the decision trace: amplitude for OOK and ASK,
                    // frequency for FSK, each about its own threshold.
                    let trace = modulation == .fsk ? traces.frequency : traces.amplitude
                    timing = SymbolSynchronizer.run(trace: trace, centers: measurement.thresholds, sampleRate: sampleRate,
                                                    nominalRate: rate, bursts: bursts, settings: loop)
                } else {
                    let input = lock.carrier?.samples ?? removingOffset(samples, measurement: measurement, sampleRate: sampleRate)
                    timing = SymbolSynchronizer.run(samples: input, sampleRate: sampleRate, nominalRate: rate, bursts: bursts,
                                                    settings: loop)
                }
                lock.timing = timing
                lock.constellation = Constellation.points(strobeValues: timing.values)
                if detector == .muellerMuller, lock.carrier == nil, measurement.modulation == .psk {
                    notes.append("Mueller and Muller timing makes decisions, so it works best with the carrier loop on.")
                }
            } else {
                notes.append("Timing loop off: it needs a chip rate to start from. Set one in the Bits tab or place the symbol cursors.")
            }
        }
        lock.notes = notes
        return lock
    }

    /// A PSK channel with the fixed squared-line offset taken out, for the
    /// timing loop when no carrier loop runs.
    static func removingOffset(_ samples: [Float], measurement: ChannelMeasurement, sampleRate: Double) -> [Float] {
        guard measurement.modulation == .psk, let offset = measurement.tones.first, offset != 0 else { return samples }
        var out = samples
        let step = -2 * Double.pi * offset / sampleRate
        for i in 0 ..< samples.count / 2 {
            let c = cos(step * Double(i)), s = sin(step * Double(i))
            let re = Double(samples[2 * i]), im = Double(samples[2 * i + 1])
            out[2 * i] = Float(re * c - im * s)
            out[2 * i + 1] = Float(re * s + im * c)
        }
        return out
    }
}

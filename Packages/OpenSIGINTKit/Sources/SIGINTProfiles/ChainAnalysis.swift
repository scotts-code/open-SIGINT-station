// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// The whole path from the antenna terminals to the samples: a signal
/// chain, then the receiver's switchable filters that are on, then the
/// receiver. Gives level corrections, the system noise figure and the
/// stopbands to shade on the display.
public struct ChainAnalysis: Sendable {
    public let chain: SignalChain?
    public let receiver: ReceiverProfile
    public let settings: ReceiverSettings
    /// The antenna at the start of the path, for its match (mismatch loss).
    public let antenna: AntennaProfile?

    public init(chain: SignalChain?, receiver: ReceiverProfile, settings: ReceiverSettings, antenna: AntennaProfile? = nil) {
        self.chain = chain
        self.receiver = receiver
        self.settings = settings
        self.antenna = antenna
    }

    /// External components then the receiver's active internal filters, in
    /// signal order.
    public var components: [ChainComponent] {
        (chain?.activeComponents ?? []) + receiver.activeFilters(for: settings).map(\.asComponent)
    }

    /// Gain from the antenna terminals to the receiver's tuner, in dB, for
    /// a 50-ohm source: the external chain cascaded as two-ports (so the
    /// reflections between mismatched parts, and between the last part and
    /// the receiver when its match is known, are counted), then the
    /// receiver's own switchable filters. Equal to the stages' gains added
    /// when every part is matched (datasheet figures only).
    ///
    /// The receiver is calibrated with a 50-ohm generator, so it reads the
    /// wave arriving at its input; its own reflection is already inside that
    /// calibration. What the chain changes is the wave it sends back:
    /// |S21|^2 / |1 - S22 GL|^2.
    public func gainDB(atHz frequency: Double) -> Double {
        let internalGain = receiver.activeFilters(for: settings).reduce(0) { $0 + $1.asComponent.gainDB(atHz: frequency) }
        guard let chain else { return internalGain }
        guard chain.hasNetworkData else { return chain.gainDB(atHz: frequency) + internalGain }
        let net = chain.network(atHz: frequency)
        let g = net.availableToIncidentGain(source: .zero, load: receiverReflection(atHz: frequency))
        return 10 * Foundation.log10(max(g, 1e-30)) + internalGain
    }

    /// The gain the cascade loses or gains over adding the stages' gains, in
    /// dB: the effect of the reflections between parts (0 when every part is
    /// matched).
    public func interstageMismatchDB(atHz frequency: Double) -> Double {
        let added = components.reduce(0) { $0 + $1.gainDB(atHz: frequency) }
        return gainDB(atHz: frequency) - added
    }

    /// Add this to a level at the receiver input to refer it to the antenna
    /// terminals.
    public func levelCorrectionDB(atHz frequency: Double) -> Double { -gainDB(atHz: frequency) }

    /// Standard uncertainty of the correction, in dB.
    public func levelUncertaintyDB(atHz frequency: Double) -> Double {
        components.reduce(0) { total, part in
            let u = part.levelUncertaintyDB(atHz: frequency)
            return total + u * u
        }.squareRoot()
    }

    /// The receiver input's reflection from its `.s1p` match, 0 (a perfect
    /// 50 ohms) without one.
    public func receiverReflection(atHz frequency: Double) -> Complex {
        chain?.receiverMatch?.gamma(atHz: frequency) ?? .zero
    }

    /// The chain's input match worked out from the cascade (what the
    /// antenna sees looking into the chain, receiver connected), or nil
    /// when nothing in the chain has phase data to work it out from.
    public func computedInputReflection(atHz frequency: Double) -> Complex? {
        guard let chain, chain.hasNetworkData else { return nil }
        return chain.network(atHz: frequency).inputReflection(load: receiverReflection(atHz: frequency))
    }

    /// What the antenna sees looking into the chain: the measured input
    /// match if there is one, otherwise the computed one, otherwise nil (a
    /// perfect 50 ohms).
    public func chainInputReflection(atHz frequency: Double) -> Complex? {
        chain?.inputMatch?.gamma(atHz: frequency) ?? computedInputReflection(atHz: frequency)
    }

    /// Mismatch loss between the antenna and the chain, in dB: how much
    /// less reaches the receiver from this antenna than from a 50-ohm
    /// source with the same available power. From the antenna's `.s1p`
    /// match and the chain's input match (measured, else computed):
    ///
    ///     -10 log10[(1 - |Ga|^2) / |1 - Ga Gin|^2]
    ///
    /// The chain's gain already holds its own 50-ohm input reflection, so
    /// only this ratio is added. It can be negative: an antenna whose
    /// mismatch partly cancels the chain's delivers more than a 50-ohm
    /// source would. nil without antenna match data at that frequency.
    public func mismatchLossDB(atHz frequency: Double) -> Double? {
        guard let source = antenna?.match?.gamma(atHz: frequency) else { return nil }
        return AntennaMismatch.lossDB(antenna: source, chainInput: chainInputReflection(atHz: frequency))
    }

    /// Standard uncertainty of `mismatchLossDB`, in dB.
    public func mismatchUncertaintyDB(atHz frequency: Double) -> Double {
        let input: PortMatch? = chain?.inputMatch ?? (computedInputReflection(atHz: frequency) != nil
            ? PortMatch(points: [], uncertaintyDB: PortMatch.planningUncertaintyDB) : nil)
        return AntennaMismatch.uncertaintyDB(antenna: antenna?.match, chainInput: input)
    }

    /// Add this to a level at the receiver input to get the power the
    /// antenna had available: the chain's correction plus the mismatch loss.
    /// Equal to `levelCorrectionDB` without antenna match data.
    public func antennaCorrectionDB(atHz frequency: Double) -> Double {
        levelCorrectionDB(atHz: frequency) + (mismatchLossDB(atHz: frequency) ?? 0)
    }

    /// Standard uncertainty of `antennaCorrectionDB`, in dB.
    public func antennaCorrectionUncertaintyDB(atHz frequency: Double) -> Double {
        let chainU = levelUncertaintyDB(atHz: frequency)
        guard mismatchLossDB(atHz: frequency) != nil else { return chainU }
        let m = mismatchUncertaintyDB(atHz: frequency)
        return (chainU * chainU + m * m).squareRoot()
    }

    /// Noise figure of the whole system at the antenna terminals, by the
    /// Friis cascade formula (H. T. Friis, "Noise Figures of Radio
    /// Receivers", Proc. IRE 32(7), 1944):
    ///
    ///     F = F1 + (F2 - 1) / G1 + (F3 - 1) / (G1 G2) + ...
    ///
    /// with the receiver's datasheet noise figure as the last stage. nil if
    /// the receiver's noise figure is unknown.
    public func systemNoiseFigureDB(atHz frequency: Double) -> Double? {
        guard let receiverNF = receiver.noiseFigureDB(atHz: frequency) else { return nil }
        var stages: [(nf: Double, gain: Double)] = components.map {
            ($0.noiseFigureDB(atHz: frequency), $0.gainDB(atHz: frequency))
        }
        stages.append((receiverNF, 0))
        return Self.friis(stages)
    }

    /// Friis cascade of (noise figure dB, gain dB) stages, in order.
    public static func friis(_ stages: [(nf: Double, gain: Double)]) -> Double {
        var total = 0.0
        var gainSoFar = 1.0
        for (index, stage) in stages.enumerated() {
            let f = Foundation.pow(10, stage.nf / 10)
            total += index == 0 ? f : (f - 1) / gainSoFar
            gainSoFar *= Foundation.pow(10, stage.gain / 10)
        }
        return 10 * Foundation.log10(max(total, 1))
    }

    /// Regions in a span where something in the path cuts the signal by
    /// at least `thresholdDB`, for shading on the spectrum and waterfall.
    /// Found by sampling the span (`points` steps) and merging runs.
    public func stopbands(in span: FrequencyRange, thresholdDB: Double = 10, points: Int = 512) -> [ShadedStopband] {
        let parts = components
        guard !parts.isEmpty, span.widthHz > 0, points > 1 else { return [] }
        var result: [ShadedStopband] = []
        var runStart: Double?
        var runDepth = 0.0
        var runNames = Set<String>()
        let step = span.widthHz / Double(points - 1)
        func close(at end: Double) {
            if let start = runStart {
                result.append(ShadedStopband(range: FrequencyRange(lowerHz: start, upperHz: end), attenuationDB: runDepth,
                                             components: runNames.sorted()))
            }
            runStart = nil
            runDepth = 0
            runNames = []
        }
        for i in 0..<points {
            let f = span.lowerHz + Double(i) * step
            var depth = 0.0
            var names: [String] = []
            for part in parts {
                let cut = part.rejectionDB(atHz: f)
                if cut >= thresholdDB { names.append(part.name) }
                depth += cut
            }
            if depth >= thresholdDB, !names.isEmpty {
                if runStart == nil { runStart = f }
                runDepth = max(runDepth, depth)
                runNames.formUnion(names)
            } else {
                close(at: max(span.lowerHz, f - step))
            }
        }
        close(at: span.upperHz)
        return result
    }
}

/// A region to shade: where the path attenuates by at least a threshold.
public struct ShadedStopband: Sendable, Equatable {
    public var range: FrequencyRange
    /// Deepest attenuation in the region, in dB (datasheet minimums, so the
    /// real figure may be larger).
    public var attenuationDB: Double
    /// The components responsible.
    public var components: [String]

    public init(range: FrequencyRange, attenuationDB: Double, components: [String]) {
        self.range = range
        self.attenuationDB = attenuationDB
        self.components = components
    }

    public var label: String {
        String(format: "%@: at least %.0f dB down", components.joined(separator: ", "), attenuationDB)
    }
}

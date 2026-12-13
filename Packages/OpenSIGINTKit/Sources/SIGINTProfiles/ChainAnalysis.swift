// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// The whole path from the antenna terminals to the samples: a signal
/// chain, then the receiver's switchable filters that are on, then the
/// receiver. Gives level corrections, the system noise figure and the
/// stopbands to shade on the display.
public struct ChainAnalysis: Sendable {
    public let chain: SignalChain?
    public let receiver: ReceiverProfile
    public let settings: ReceiverSettings

    public init(chain: SignalChain?, receiver: ReceiverProfile, settings: ReceiverSettings) {
        self.chain = chain
        self.receiver = receiver
        self.settings = settings
    }

    /// External components then the receiver's active internal filters, in
    /// signal order.
    public var components: [ChainComponent] {
        (chain?.activeComponents ?? []) + receiver.activeFilters(for: settings).map(\.asComponent)
    }

    /// Gain from the antenna terminals to the receiver's tuner, in dB.
    public func gainDB(atHz frequency: Double) -> Double {
        components.reduce(0) { $0 + $1.gainDB(atHz: frequency) }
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

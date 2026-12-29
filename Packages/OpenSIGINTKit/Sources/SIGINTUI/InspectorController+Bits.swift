// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import SIGINTCore
import SIGINTDecode
import SIGINTFrames
import SIGINTMeasure

/// The inspector's views.
public enum InspectorTab: String, CaseIterable, Identifiable, Sendable {
    case signal = "Signal"
    case traces = "Traces"
    case bits = "Bits"
    case background = "Background"
    public var id: String { rawValue }
}

/// Line codes offered in the Bits tab. Each becomes the first step of the
/// line decoding chain.
public enum LineCodeChoice: String, CaseIterable, Identifiable, Sendable {
    case none = "None (NRZ)"
    case manchesterIEEE = "Manchester (IEEE)"
    case manchesterThomas = "Manchester (Thomas)"
    case pwm = "Pulse width"
    case differential = "NRZ-I"
    public var id: String { rawValue }

    var step: LineStep? {
        switch self {
        case .none: return nil
        case .manchesterIEEE: return .manchester(ieee: true)
        case .manchesterThomas: return .manchester(ieee: false)
        case .pwm: return .pwm
        case .differential: return .differential
        }
    }
}

extension InspectorController {
    /// The settings the Bits tab's controls describe.
    public var effectiveBitsSettings: BitsSettings {
        var settings = bitsSettings
        var steps: [LineStep] = []
        if let step = lineCode.step { steps.append(step) }
        if lsbFirst { steps.append(.lsbFirst) }
        settings.steps = steps + settings.steps.filter { step in
            switch step {
            case .manchester, .pwm, .differential, .lsbFirst: return false
            default: return true
            }
        }
        return settings
    }

    /// Measures the region's traces, bursts, modulation and chip rate, and
    /// slices bits where the privacy policy allows. A live inspector takes
    /// a snapshot first.
    public func analyzeFrames() async {
        if source == .live { await snapshot() }
        guard let extracted = extract, let station else { return }
        isWorking = true
        defer { isWorking = false }
        let settings = effectiveBitsSettings
        let policy = station.privacyPolicy
        let center: Double? = extracted.centerKnown ? extracted.centerFrequency : nil
        let lockSettings = lockSettings
        let result = await Task.detached(priority: .userInitiated) { () -> (FrameAnalysis, [ConstellationPoint], [TraceOverview], LockOutcome) in
            let analysis = FrameAnalyzer.analyze(samples: extracted.samples, sampleRate: extracted.sampleRate,
                                                 centerFrequency: center, bandwidth: extracted.bandwidth,
                                                 settings: settings, policy: policy)
            let offset = analysis.measurement.modulation == .psk ? (analysis.measurement.tones.first ?? 0) : 0
            let points = Constellation.points(samples: extracted.samples, sampleRate: extracted.sampleRate,
                                              bursts: analysis.measurement.search.bursts, offsetHz: offset)
            let traces = analysis.traces
            let overviews = [TraceOverview(traces.amplitude), TraceOverview(traces.frequency),
                             TraceOverview(phase: traces.phase, amplitude: traces.amplitude)]
            let lock = InspectorController.lock(samples: extracted.samples, sampleRate: extracted.sampleRate, analysis: analysis, settings: lockSettings)
            return (analysis, points, overviews, lock)
        }.value
        traceOverviews = result.2
        frameAnalysis = result.0
        constellation = result.1
        signalLock = result.3.lock
        lockOverviews = result.3.overviews
        if cursors == nil {
            cursors = defaultCursors(for: result.0, sampleRate: extracted.sampleRate)
            if let cursors { zoomTraces(to: cursors) }
        }
    }

    typealias LockOutcome = (lock: SignalLock, overviews: [TraceOverview])

    /// Runs the carrier and timing loops on a measured channel.
    nonisolated static func lock(samples: [Float], sampleRate: Double, analysis: FrameAnalysis, settings: LockSettings) -> LockOutcome {
        let lock = SignalLock.analyze(samples: samples, sampleRate: sampleRate, traces: analysis.traces,
                                      measurement: analysis.measurement, settings: settings)
        var overviews: [TraceOverview] = []
        if let carrier = lock.carrier {
            let amplitude = analysis.traces.amplitude
            overviews = [TraceOverview(phase: carrier.phase, amplitude: amplitude), TraceOverview(carrier.frequency)]
        }
        return (lock, overviews)
    }

    /// Runs the loops again after a change in the Traces tab's lock
    /// controls, without measuring the channel again.
    public func updateLock() async {
        guard let analysis = frameAnalysis, let extracted = extract else { return }
        let settings = lockSettings
        isWorking = true
        defer { isWorking = false }
        let outcome = await Task.detached(priority: .userInitiated) {
            InspectorController.lock(samples: extracted.samples, sampleRate: extracted.sampleRate, analysis: analysis, settings: settings)
        }.value
        // A newer change may have started its own run meanwhile.
        guard settings == lockSettings else { return }
        signalLock = outcome.lock
        lockOverviews = outcome.overviews
    }

    /// Cursors over the first 16 chips of the first burst at the measured
    /// rate, as a starting point for the user to adjust.
    func defaultCursors(for analysis: FrameAnalysis, sampleRate: Double) -> SymbolCursors? {
        guard let rate = analysis.measurement.symbolRate.value?.value, rate > 0,
              let burst = analysis.measurement.search.bursts.first else { return nil }
        let start = Double(burst.start) / sampleRate
        let chips = max(Int((Double(burst.duration) / sampleRate * rate).rounded(.down)), 1)
        return SymbolCursors(start: start, rate: rate, cells: min(16, chips))
    }

    /// Zooms the traces to the cursors with a margin either side, so their
    /// edges can be placed to better than a pixel of the whole region.
    public func zoomTraces(to cursors: SymbolCursors) {
        guard let duration = extract?.duration, duration > 0 else { return }
        let margin = max(cursors.span * 0.25, 1e-6)
        let low = max(0, cursors.start - margin), high = min(duration, cursors.end + margin)
        traceWindow = high > low ? low ... high : nil
    }

    /// Finest step a cursor edge can be placed to: one sample, or one
    /// screen pixel when that is coarser.
    public func cursorResolution(secondsPerPixel: Double) -> Double {
        guard let extracted = extract, extracted.sampleRate > 0 else { return secondsPerPixel }
        return max(1 / extracted.sampleRate, secondsPerPixel)
    }

    // MARK: Saving

    /// Decoded frames as CSV. Throws `FrameExport.ExportError.savingOff`
    /// unless Save decoded bits is on.
    public func bitsCSV() throws -> String {
        guard let analysis = frameAnalysis, let extracted = extract, let station else { return "" }
        return try FrameExport.csv(analysis.bits.messages, sampleRate: extracted.sampleRate, saving: station.bitsSaving)
    }

    /// Decoded frames as a pcap for Wireshark (with Tools/wireshark/oss_bits.lua).
    public func bitsPcap() throws -> Data {
        guard let analysis = frameAnalysis, let extracted = extract, let station else { return Data() }
        return try FrameExport.pcap(analysis.bits.messages, sampleRate: extracted.sampleRate,
                                    startTime: extracted.startTime + Date.timeIntervalBetween1970AndReferenceDate,
                                    centerFrequency: extracted.centerFrequency,
                                    symbolRate: analysis.measurement.symbolRate.value?.value,
                                    modulation: analysis.measurement.modulation, saving: station.bitsSaving)
    }
}

extension StationController {
    /// Whether decoded bits may be written to disk: Save decoded bits,
    /// off by default.
    public var bitsSaving: BitsSaving { BitsSaving(enabled: historySettings.saveDecodedBits) }

    /// Opens an inspector on the selection with the Bits tab showing; the
    /// analysis starts once the region is cut out.
    @discardableResult
    public func openBits(for region: WaterfallRegion) -> Int {
        openInspector(for: region, tab: .bits)
    }
}
#endif

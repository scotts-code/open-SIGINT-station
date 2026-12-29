// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(MetalKit) && canImport(SwiftUI)
import Charts
import SIGINTProfiles
import SwiftUI
import UniformTypeIdentifiers

/// The Calibration window's Antenna tab: the antenna's match from a
/// NanoVNA `.s1p` sweep (return loss, SWR, impedance and the mismatch loss
/// that levels at the antenna take out), the chain's input match, and an
/// antenna factor table for field strength.
struct AntennaCalibrationView: View {
    @Bindable var controller: StationController
    @State private var probeMHz = 7.0
    @State private var importing: ImportTarget?
    @State private var factorUncertainty = 1.0
    /// The chain part the antenna sweep was made through, to de-embed on
    /// import; nil when the analyzer was calibrated at the antenna end.
    @State private var sweptThrough: String?

    enum ImportTarget: String, Identifiable {
        case antennaMatch, chainMatch, receiverMatch, antennaFactor
        var id: String { rawValue }
    }

    var body: some View {
        Form {
            Section("Antenna") {
                if let antenna = controller.activeAntenna {
                    LabeledContent("Profile", value: antenna.name)
                } else {
                    Text("No antenna profile on this input. Choose or make one under Receiver in the sidebar's Radio tab first.")
                        .foregroundStyle(.secondary)
                }
                NumberField(title: "Frequency", value: $probeMHz, unit: "MHz",
                            help: "Where the figures below are read.", markerScale: 1e6)
            }
            matchSection
            chainMatchSection
            receiverMatchSection
            factorSection
        }
        .formStyle(.grouped)
        .fileImporter(isPresented: Binding(get: { importing != nil }, set: { if !$0 { importing = nil } }),
                      allowedContentTypes: importing == .antennaFactor ? Self.csvTypes : Self.s1pTypes) { result in
            guard case .success(let url) = result, let target = importing else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            switch target {
            case .antennaMatch: controller.importAntennaMatch(from: url, deembedding: sweptThrough)
            case .chainMatch: controller.importChainInputMatch(from: url)
            case .receiverMatch: controller.importReceiverMatch(from: url)
            case .antennaFactor: controller.importAntennaFactor(from: url, uncertaintyDB: factorUncertainty)
            }
            if scoped { url.stopAccessingSecurityScopedResource() }
            importing = nil
        }
    }

    static var s1pTypes: [UTType] {
        var types: [UTType] = [.plainText]
        if let s1p = UTType(filenameExtension: "s1p") { types.append(s1p) }
        return types
    }

    static var csvTypes: [UTType] { [.commaSeparatedText, .plainText] }

    // MARK: Antenna match

    @ViewBuilder private var matchSection: some View {
        Section("Antenna match (S11)") {
            Text("Sweep the antenna on the NanoVNA's S11 port (CH0) and save a one-port Touchstone (.s1p) file. Calibrate (open, short, load) at the end of the cable you sweep through, or calibrate at the NanoVNA and choose that cable under Swept Through so the app removes it. Levels at the antenna then add back the mismatch loss: the share of the signal the antenna reflects instead of passing on.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Picker("Swept through", selection: $sweptThrough) {
                Text("Nothing (calibrated at the antenna end)").tag(String?.none)
                ForEach(controller.deembeddableComponents) { part in
                    Text(part.name).tag(Optional(part.id))
                }
            }
            .help("A part of this chain that sat between the NanoVNA's calibrated port and the antenna, usually the feedline. Only parts with a NanoVNA .s2p sweep, or cables with a length and velocity factor, are listed: removing a part needs its phase.")
            if let match = controller.activeAntenna?.match {
                MatchReadout(match: match, analysis: controller.chainAnalysis, frequencyHz: probeMHz * 1e6)
                MatchChart(match: match, analysis: controller.chainAnalysis, probeHz: probeMHz * 1e6)
                HStack {
                    Button("Replace…") { importing = .antennaMatch }
                    Button("Remove", role: .destructive) { controller.clearAntennaMatch() }
                }
            } else {
                Button("Import .s1p…") { importing = .antennaMatch }
                    .disabled(controller.activeAntenna == nil)
            }
        }
    }

    // MARK: Chain input match

    @ViewBuilder private var chainMatchSection: some View {
        Section("Chain input match (optional)") {
            Text("What the antenna sees looking into the feedline towards the receiver: sweep S11 at the antenna end of the cable with the receiver connected and running. Without it the chain is taken as a perfect 50 ohms.")
                .font(.caption)
                .foregroundStyle(.secondary)
            if let chain = controller.activeChain {
                if let match = chain.inputMatch {
                    let f = probeMHz * 1e6
                    LabeledContent("File", value: match.fileName ?? "imported")
                    if let rl = match.returnLossDB(atHz: f), let swr = match.vswr(atHz: f) {
                        LabeledContent("At \(CalibrationFormat.mhz(f))", value: String(format: "return loss %.1f dB, SWR %.2f", rl, swr))
                    } else {
                        Text("Outside the sweep.").foregroundStyle(.secondary)
                    }
                    HStack {
                        Button("Replace…") { importing = .chainMatch }
                        Button("Remove", role: .destructive) { controller.clearChainInputMatch() }
                    }
                } else {
                    Button("Import .s1p…") { importing = .chainMatch }
                }
            } else {
                Text("No signal chain on this input yet (Signal Chain tab).")
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Receiver input match

    @ViewBuilder private var receiverMatchSection: some View {
        Section("Receiver input match (optional)") {
            Text("The receiver's own antenna socket: sweep S11 straight into it with the receiver on and set up as you use it. With it, and NanoVNA .s2p sweeps of the parts, the chain works out its own input match and counts the reflections between its last part and the receiver.")
                .font(.caption)
                .foregroundStyle(.secondary)
            if let chain = controller.activeChain {
                if let match = chain.receiverMatch {
                    let f = probeMHz * 1e6
                    LabeledContent("File", value: match.fileName ?? "imported")
                    if let rl = match.returnLossDB(atHz: f), let swr = match.vswr(atHz: f) {
                        LabeledContent("At \(CalibrationFormat.mhz(f))", value: String(format: "return loss %.1f dB, SWR %.2f", rl, swr))
                    } else {
                        Text("Outside the sweep: taken as 50 ohms there.").foregroundStyle(.secondary)
                    }
                    HStack {
                        Button("Replace…") { importing = .receiverMatch }
                        Button("Remove", role: .destructive) { controller.clearReceiverMatch() }
                    }
                } else {
                    Button("Import .s1p…") { importing = .receiverMatch }
                }
            } else {
                Text("No signal chain on this input yet (Signal Chain tab).")
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Antenna factor

    @ViewBuilder private var factorSection: some View {
        Section("Antenna factor (field strength)") {
            Text("From the antenna maker's calibration: a CSV of frequency and antenna factor in dB/m (header \"MHz,AF\" sets the unit). With it, readouts at the antenna also show field strength in dBµV/m. A NanoVNA cannot measure this; it needs a reference antenna and a test range.")
                .font(.caption)
                .foregroundStyle(.secondary)
            if let antenna = controller.activeAntenna, antenna.isCalibrated {
                let f = probeMHz * 1e6
                LabeledContent("Table", value: "\(antenna.antennaFactorSource ?? "imported"), \(antenna.antennaFactorDBPerMeter.count) points")
                if let af = antenna.antennaFactor(atHz: f) {
                    LabeledContent("At \(CalibrationFormat.mhz(f))", value: String(format: "%.1f dB/m", af))
                    LabeledContent("-80 dBm at the antenna is",
                                   value: String(format: "%.1f dBµV/m", AntennaFactorImport.dBuV(fromDBm: -80) + af))
                } else {
                    Text("Outside the table: no field strength here.").foregroundStyle(.secondary)
                }
                HStack {
                    Button("Replace…") { importing = .antennaFactor }
                    Button("Remove", role: .destructive) { controller.clearAntennaFactor() }
                }
            } else {
                NumberField(title: "Stated accuracy", value: $factorUncertainty, unit: "dB (1σ)",
                            help: "The maker's tolerance as a standard uncertainty: ±2 dB is about 1.2 dB.")
                Button("Import Antenna Factor CSV…") { importing = .antennaFactor }
                    .disabled(controller.activeAntenna == nil)
            }
        }
    }
}

/// Return loss, SWR, impedance and mismatch loss at one frequency.
struct MatchReadout: View {
    let match: PortMatch
    let analysis: ChainAnalysis?
    let frequencyHz: Double

    var body: some View {
        LabeledContent("File", value: match.fileName ?? "imported")
        if let removed = match.deembeddedThrough {
            LabeledContent("Reference plane", value: "Antenna feed point (\(removed) removed)")
        }
        if let span = match.span {
            LabeledContent("Sweep", value: "\(CalibrationFormat.mhz(span.lowerHz)) to \(CalibrationFormat.mhz(span.upperHz)), \(match.points.count) points")
        }
        if let best = match.bestMatch {
            let swr = (1 + best.gamma.magnitude) / max(1 - best.gamma.magnitude, 1e-9)
            LabeledContent("Best match", value: String(format: "%@, SWR %.2f", CalibrationFormat.mhz(best.frequencyHz), swr))
                .help("The frequency with the lowest reflection: for a resonant antenna, its resonance.")
        }
        if let rl = match.returnLossDB(atHz: frequencyHz) {
            LabeledContent("Return loss", value: String(format: "%.1f dB", rl))
            LabeledContent("SWR", value: match.vswr(atHz: frequencyHz).map { String(format: "%.2f", $0) } ?? "∞")
            if let z = match.impedance(atHz: frequencyHz) {
                LabeledContent("Impedance", value: String(format: "%.1f %@ j%.1f ohms", z.re, z.im < 0 ? "−" : "+", abs(z.im)))
                    .help("Resistance plus reactance. Positive reactance is inductive (a small loop), negative is capacitive (a short whip).")
            }
            if let gamma = match.gamma(atHz: frequencyHz) {
                let input = analysis?.chainInputReflection(atHz: frequencyHz)
                LabeledContent("Mismatch loss", value: String(format: "%.2f dB", AntennaMismatch.lossDB(antenna: gamma, chainInput: input)))
                    .help(helpText(hasInput: input != nil))
            }
        } else {
            Text("\(CalibrationFormat.mhz(frequencyHz)) is outside the sweep: no mismatch correction there.")
                .foregroundStyle(.secondary)
        }
    }

    private func helpText(hasInput: Bool) -> String {
        guard hasInput else { return "1 − |Γ|², with the chain taken as 50 ohms." }
        if analysis?.chain?.inputMatch != nil { return "Against the chain's measured input match. Negative when the two mismatches partly cancel." }
        return "Against the chain's input match worked out from its parts' S-parameters. Negative when the two mismatches partly cancel."
    }
}

/// Return loss and mismatch loss across the sweep.
struct MatchChart: View {
    let match: PortMatch
    let analysis: ChainAnalysis?
    let probeHz: Double

    private struct Sample: Identifiable {
        let id: Int
        let mhz: Double
        let value: Double
        let series: String
    }

    var body: some View {
        let samples = makeSamples()
        Chart {
            ForEach(samples) { sample in
                LineMark(x: .value("MHz", sample.mhz), y: .value("dB", sample.value))
                    .foregroundStyle(by: .value("Series", sample.series))
            }
            if let span = match.span, span.contains(probeHz) {
                RuleMark(x: .value("MHz", probeHz / 1e6))
                    .foregroundStyle(.secondary)
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
            }
        }
        .chartXAxisLabel("MHz")
        .chartYAxisLabel("dB")
        .frame(height: 180)
    }

    private func makeSamples() -> [Sample] {
        var result: [Sample] = []
        let step = max(1, match.points.count / 400)
        var index = 0
        var id = 0
        while index < match.points.count {
            let point = match.points[index]
            let gamma = point.gamma
            result.append(Sample(id: id, mhz: point.frequencyHz / 1e6, value: -gamma.decibels, series: "Return loss"))
            id += 1
            let loss = AntennaMismatch.lossDB(antenna: gamma, chainInput: analysis?.chainInputReflection(atHz: point.frequencyHz))
            result.append(Sample(id: id, mhz: point.frequencyHz / 1e6, value: loss, series: "Mismatch loss"))
            id += 1
            index += step
        }
        return result
    }
}
#endif

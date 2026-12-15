// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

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

    enum ImportTarget: String, Identifiable {
        case antennaMatch, chainMatch, antennaFactor
        var id: String { rawValue }
    }

    var body: some View {
        Form {
            Section("Antenna") {
                if let antenna = controller.activeAntenna {
                    LabeledContent("Profile", value: antenna.name)
                } else {
                    Text("No antenna profile on this input. Choose or make one in the sidebar's Antenna section first.")
                        .foregroundStyle(.secondary)
                }
                NumberField(title: "Frequency", value: $probeMHz, unit: "MHz",
                            help: "Where the figures below are read.", markerScale: 1e6)
            }
            matchSection
            chainMatchSection
            factorSection
        }
        .formStyle(.grouped)
        .fileImporter(isPresented: Binding(get: { importing != nil }, set: { if !$0 { importing = nil } }),
                      allowedContentTypes: importing == .antennaFactor ? Self.csvTypes : Self.s1pTypes) { result in
            guard case .success(let url) = result, let target = importing else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            switch target {
            case .antennaMatch: controller.importAntennaMatch(from: url)
            case .chainMatch: controller.importChainInputMatch(from: url)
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
            Text("Sweep the antenna on the NanoVNA's S11 port (CH0) after an open-short-load calibration at the end of the cable you sweep through, and save a one-port Touchstone (.s1p) file. Levels at the antenna then add back the mismatch loss: the share of the signal the antenna reflects instead of passing on.")
                .font(.caption)
                .foregroundStyle(.secondary)
            if let match = controller.activeAntenna?.match {
                MatchReadout(match: match, chainInput: controller.activeChain?.inputMatch, frequencyHz: probeMHz * 1e6)
                MatchChart(match: match, chainInput: controller.activeChain?.inputMatch, probeHz: probeMHz * 1e6)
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
    let chainInput: PortMatch?
    let frequencyHz: Double

    var body: some View {
        LabeledContent("File", value: match.fileName ?? "imported")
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
            if let loss = AntennaMismatch.lossDB(antenna: match, chainInput: chainInput, atHz: frequencyHz) {
                LabeledContent("Mismatch loss", value: String(format: "%.2f dB", loss))
                    .help(chainInput == nil ? "1 − |Γ|², with the chain taken as 50 ohms." : "Between the antenna and the chain's measured input.")
            }
        } else {
            Text("\(CalibrationFormat.mhz(frequencyHz)) is outside the sweep: no mismatch correction there.")
                .foregroundStyle(.secondary)
        }
    }
}

/// Return loss and mismatch loss across the sweep.
struct MatchChart: View {
    let match: PortMatch
    let chainInput: PortMatch?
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
            let loss = PortMatch.mismatchLossDB(source: gamma, load: chainInput?.gamma(atHz: point.frequencyHz))
            result.append(Sample(id: id, mhz: point.frequencyHz / 1e6, value: loss, series: "Mismatch loss"))
            id += 1
            index += step
        }
        return result
    }
}
#endif

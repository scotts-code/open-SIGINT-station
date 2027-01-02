// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(MetalKit) && canImport(SwiftUI)
import SIGINTProfiles
import SwiftUI

/// The Levels tab's guided signal-source calibration: a table of dBm for
/// 0 dBFS per frequency and per LNA state, measured by stepping through
/// them with a CW source such as a tinySA Ultra+.
struct GuidedLevelCalibrationSection: View {
    @Bindable var controller: StationController
    @State private var sourceID = CalibrationSource.tinySAUltraPlus.id
    @State private var sourceDBm = -60.0
    @State private var frequenciesText = GuidedLevelCalibrationSection.defaultFrequencies
    @State private var cableComponentID = ""
    @State private var allLNAStates = true

    static let defaultFrequencies = GuidedLevelPlan.defaultFrequenciesHz
        .map { String(format: "%g", $0 / 1e6) }.joined(separator: ", ")

    var body: some View {
        Section("Guided calibration with a signal source") {
            if let run = controller.guidedRun, run.kind == .level {
                GuidedRunPanel(controller: controller, run: run)
            } else {
                setup
            }
        }
        if let run = controller.guidedRun, run.kind == .level, !run.readings.isEmpty {
            Section("Readings: dBm for 0 dBFS") {
                GuidedReadingsTable(run: run, sourceDBm: sourceDBm, cableLoss: cableLoss)
            }
        }
    }

    @ViewBuilder private var setup: some View {
        Text("Connect the source's output straight to the receiver input (through your measured jumper cable if you have one) and start the receiver at a fixed gain. For each frequency you set the source and click Measure; the app steps the LNA states itself and saves one calibration per state.")
            .font(.caption)
            .foregroundStyle(.secondary)
        LabeledContent("Receiver") {
            Text(controller.calibrationUnitName)
            Button("Change…") { controller.receivers.askAgain() }
                .disabled(controller.receiver == nil)
        }
        .help("The name you gave this receiver. The app never stores serial numbers.")
        Picker("Source", selection: $sourceID) {
            ForEach(CalibrationSource.builtIn) { source in
                Text(source.name).tag(source.id)
            }
        }
        if let note = source.note {
            Text(note).font(.caption).foregroundStyle(.secondary)
        }
        NumberField(title: "Source level", value: $sourceDBm, unit: "dBm",
                    help: "-60 dBm suits every RSPduo LNA state: strong enough over the noise, far from overload.")
        Picker("Jumper cable", selection: $cableComponentID) {
            Text("None, or loss negligible").tag("")
            ForEach(controller.components.filter { $0.kind == .cable || $0.kind == .attenuator }) { part in
                Text(part.name + (part.measured != nil ? " (measured)" : "")).tag(part.id)
            }
        }
        .help("The cable or pad between source and receiver, from the component library. A NanoVNA .s2p sweep of it makes its loss a measured figure.")
        TextField("Frequencies (MHz)", text: $frequenciesText, axis: .vertical)
            .help("Comma-separated, in MHz. Two or more per LNA band (below 60, 60-420, 420-1000, 1000-2000 MHz).")
        if controller.hasLNAStates {
            Toggle("Step through every LNA state", isOn: $allLNAStates)
                .help("Off: only the LNA state in use now.")
        }
        HStack {
            Text(conditionsNote)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Button("Start Guided Calibration") { start() }
                .disabled(controller.receiver == nil || frequencies.isEmpty)
        }
    }

    private var source: CalibrationSource {
        CalibrationSource.builtIn.first { $0.id == sourceID } ?? .tinySAUltraPlus
    }

    private var frequencies: [Double] {
        frequenciesText.split(whereSeparator: { $0 == "," || $0 == " " || $0.isNewline })
            .compactMap { Double($0) }.map { $0 * 1e6 }.filter { $0 > 0 }
    }

    private func cableLoss(atHz frequency: Double) -> Double {
        guard let part = controller.components.first(where: { $0.id == cableComponentID }) else { return 0 }
        return -part.gainDB(atHz: frequency)
    }

    private var conditionsNote: String {
        guard let settings = controller.displayedSettings else { return "Start the receiver first." }
        guard case .fixed(let gain) = settings.gain else { return "Turn AGC off: calibration needs a fixed gain." }
        return String(format: "Holds for gain setting %.0f dB at %g MS/s on %@.", gain, settings.sampleRate / 1e6,
                      settings.inputName ?? "this input")
    }

    private func start() {
        let fs = frequencies
        let lossTable = fs.map { FrequencyPoint(frequencyHz: $0, value: cableLoss(atHz: $0)) }
        let part = controller.components.first { $0.id == cableComponentID }
        let lossU = part.map { $0.levelUncertaintyDB(atHz: fs.first ?? 10e6) } ?? 0.1
        var states: [Int] = []
        if controller.hasLNAStates, !allLNAStates {
            states = [Int(controller.displayedSettings?.driverOptions?[StationController.lnaStateOption] ?? 0)]
        }
        let plan = GuidedLevelPlan(unitName: controller.calibrationUnitName, source: source, sourceDBm: sourceDBm,
                                   cableLossDB: lossTable, cableLossUncertaintyDB: lossU, frequenciesHz: fs, lnaStates: states)
        controller.startGuidedLevelCalibration(plan)
    }
}

/// Instructions and buttons while a guided run is going.
struct GuidedRunPanel: View {
    let controller: StationController
    let run: GuidedRunStatus

    var body: some View {
        HStack(alignment: .top) {
            if run.measuring { ProgressView().controlSize(.small) }
            Text(run.message)
                .fixedSize(horizontal: false, vertical: true)
        }
        if run.kind == .level, !run.finished {
            ProgressView(value: Double(run.frequencyIndex), total: Double(max(run.frequencyCount, 1)))
        }
        HStack {
            if run.finished {
                Button("Done") { controller.dismissGuidedRun() }
            } else {
                Button("Cancel", role: .cancel) { controller.cancelGuidedRun() }
                Spacer()
                if run.kind == .level {
                    Button("Skip This Frequency") { controller.skipGuidedStep() }
                        .disabled(!run.waitingForUser)
                }
                Button("Measure") { controller.measureGuidedStep() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!run.waitingForUser)
            }
        }
    }
}

/// Readings as a grid: a row per frequency, a column per LNA state, each
/// cell the dBm that reads 0 dBFS (source level minus cable loss minus the
/// reading). Unusable readings show a warning sign with the reason.
struct GuidedReadingsTable: View {
    let run: GuidedRunStatus
    let sourceDBm: Double
    let cableLoss: (Double) -> Double

    var body: some View {
        let states = Array(Set(run.readings.compactMap(\.lnaState))).sorted()
        let freqs = Array(Set(run.readings.map(\.frequencyHz))).sorted()
        ScrollView(.horizontal) {
            Grid(alignment: .trailing, horizontalSpacing: 10, verticalSpacing: 4) {
                GridRow {
                    Text("MHz").font(.caption.bold())
                    if states.isEmpty {
                        Text("Full scale").font(.caption.bold())
                    }
                    ForEach(states, id: \.self) { state in
                        Text("LNA \(state)").font(.caption.bold())
                    }
                }
                ForEach(freqs, id: \.self) { f in
                    GridRow {
                        Text(String(format: "%g", f / 1e6)).font(.caption.monospacedDigit())
                        if states.isEmpty {
                            cell(run.readings.first { $0.frequencyHz == f })
                        }
                        ForEach(states, id: \.self) { state in
                            cell(run.readings.first { $0.frequencyHz == f && $0.lnaState == state })
                        }
                    }
                }
            }
        }
        Text("Each LNA state step should be close to the datasheet step (about 6 dB for the first ones); a big surprise usually means a loose connector or the wrong source level.")
            .font(.caption)
            .foregroundStyle(.secondary)
    }

    @ViewBuilder private func cell(_ reading: GuidedReading?) -> some View {
        if let reading {
            if let problem = reading.problem {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                    .help(problem)
            } else {
                let fullScale = sourceDBm - cableLoss(reading.frequencyHz) - reading.readingDBFS
                Text(String(format: "%.1f", fullScale))
                    .font(.caption.monospacedDigit())
                    .help(String(format: "Read %.1f dBFS, %.0f dB over the noise", reading.readingDBFS, reading.snrDB))
            }
        } else {
            Text("–").foregroundStyle(.secondary)
        }
    }
}

/// Measures and shows the roll-off near the edges of the sampled band.
struct PassbandSection: View {
    @Bindable var controller: StationController
    @State private var frequencyMHz = 100.0
    @State private var sourceDBm = -60.0

    var body: some View {
        Section("Band-edge roll-off") {
            Text("Signals near the edges of the sampled band read low because the receiver's filters roll off there. With the source fixed, the app retunes so the tone visits the whole band, and readings near the edges are corrected (by up to \(Int(PassbandResponse.maximumCorrectionDB)) dB). Measured once per sample rate and IF filter.")
                .font(.caption)
                .foregroundStyle(.secondary)
            if let run = controller.guidedRun, run.kind == .passband {
                GuidedRunPanel(controller: controller, run: run)
                if !run.passbandPoints.isEmpty {
                    PassbandPlot(points: Self.normalised(run.passbandPoints))
                }
            } else {
                if let response = controller.activePassband {
                    LabeledContent("In use", value: summary(response))
                    PassbandPlot(points: response.relativeDB)
                    Button("Remove", role: .destructive) { controller.deletePassbandResponse(id: response.id) }
                } else {
                    Text("None measured for these settings: levels near the band edges are not corrected.")
                        .foregroundStyle(.secondary)
                }
                NumberField(title: "Source frequency", value: $frequencyMHz, unit: "MHz", markerScale: 1e6)
                NumberField(title: "Source level", value: $sourceDBm, unit: "dBm")
                Button("Measure Band-Edge Roll-Off") {
                    controller.startPassbandMeasurement(frequencyHz: frequencyMHz * 1e6, sourceDBm: sourceDBm)
                }
                .disabled(controller.receiver == nil || controller.guidedRun?.measuring == true)
            }
        }
    }

    /// Live readings relative to the strongest one so far.
    static func normalised(_ points: [FrequencyPoint]) -> [FrequencyPoint] {
        let top: Double = points.map(\.value).max() ?? 0
        return points.map { (point: FrequencyPoint) -> FrequencyPoint in
            FrequencyPoint(frequencyHz: point.frequencyHz, value: point.value - top)
        }
    }

    private func summary(_ response: PassbandResponse) -> String {
        var text = String(format: "%g MS/s", response.sampleRate / 1e6)
        if let bw = response.bandwidthKHz { text += String(format: ", IF %g kHz", bw) }
        if let usable = response.usableFraction() { text += String(format: ", flat to 1 dB over %.0f %%", usable * 100) }
        return text
    }
}

/// A small plot of relative level against offset across the band.
struct PassbandPlot: View {
    let points: [FrequencyPoint]

    var body: some View {
        Canvas { context, size in
            guard points.count > 1 else { return }
            let floor = -12.0
            func position(_ point: FrequencyPoint) -> CGPoint {
                let x = (point.frequencyHz + 0.5) * size.width
                let y = (min(max(point.value, floor), 1) - 1) / (floor - 1) * size.height
                return CGPoint(x: x, y: y)
            }
            var grid = Path()
            for db in [0.0, -3.0, -6.0, -10.0] {
                let y = (db - 1) / (floor - 1) * size.height
                grid.move(to: CGPoint(x: 0, y: y))
                grid.addLine(to: CGPoint(x: size.width, y: y))
            }
            context.stroke(grid, with: .color(.secondary.opacity(0.3)), lineWidth: 0.5)
            var line = Path()
            let sorted = points.sorted { $0.frequencyHz < $1.frequencyHz }
            line.move(to: position(sorted[0]))
            for point in sorted.dropFirst() { line.addLine(to: position(point)) }
            context.stroke(line, with: .color(.accentColor), lineWidth: 1.5)
        }
        .frame(height: 80)
        .overlay(alignment: .topLeading) {
            Text("0, -3, -6, -10 dB across the band").font(.caption2).foregroundStyle(.secondary)
        }
    }
}
#endif

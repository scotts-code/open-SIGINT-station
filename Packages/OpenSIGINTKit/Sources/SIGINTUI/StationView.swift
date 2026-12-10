// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(MetalKit) && canImport(SwiftUI)
import SIGINTAnalysis
import SIGINTCore
import SIGINTDisplay
import SIGINTMeasure
import SIGINTProfiles
import SIGINTSDRplay
import SIGINTSources
import SwiftUI

/// The Phase 1 main screen: a receiver or a recording on a live Metal
/// waterfall, with tuning, gain, antenna, analysis band and recording
/// controls.
public struct StationView: View {
    @State private var controller = StationController()
    @State private var showingImporter = false

    public init() {}

    public var body: some View {
        HStack(spacing: 0) {
            ScrollView {
                StationControls(controller: controller, showingImporter: $showingImporter)
                    .padding(12)
            }
            .frame(width: 290)
            Divider()
            VStack(spacing: 0) {
                StatusBar(controller: controller)
                Divider()
                if controller.sourceName == nil {
                    emptyState
                } else {
                    WaterfallView(controller: controller)
                }
                if controller.fileSource != nil {
                    Divider()
                    FileTransport(controller: controller)
                }
            }
        }
        .onAppear { controller.scanReceivers() }
        .fileImporter(isPresented: $showingImporter, allowedContentTypes: [.sigmfMeta, .sigmfData, .data]) { result in
            if case .success(let url) = result { controller.openRecording(url: url) }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first else { return false }
            controller.openRecording(url: url)
            return true
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "dot.radiowaves.left.and.right")
                .font(.system(size: 48))
                .foregroundStyle(.secondary)
            Text("Choose a receiver or open a recording")
                .font(.title2)
            Text("Receivers are listed on the left. The simulated receiver works without hardware.")
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }
}

// MARK: Status

private struct StatusBar: View {
    let controller: StationController

    var body: some View {
        HStack(spacing: 16) {
            Text(controller.sourceName ?? "No source").font(.headline).lineLimit(1)
            if let center = controller.captureCenter {
                Text(FrequencyFormatting.string(hertz: center)).monospacedDigit()
            }
            if controller.captureRate > 0 {
                Text(FrequencyFormatting.sampleRate(controller.captureRate)).monospacedDigit().foregroundStyle(.secondary)
            }
            if controller.overloaded {
                Label("Overload", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
            }
            if controller.droppedSamples > 0 {
                Text("\(controller.droppedSamples) samples dropped").foregroundStyle(.orange)
            }
            if controller.isRecording {
                Label(String(format: "Recording %.1f s", controller.recordingSeconds), systemImage: "record.circle")
                    .foregroundStyle(.red)
            }
            Spacer()
            if let message = controller.errorMessage {
                Text(message).foregroundStyle(.red).lineLimit(2)
            }
        }
        .font(.callout)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }
}

private struct FileTransport: View {
    let controller: StationController

    var body: some View {
        HStack(spacing: 12) {
            Button {
                controller.toggleFilePlayback()
            } label: {
                Image(systemName: controller.isPlayingFile ? "pause.fill" : "play.fill").frame(width: 20)
            }
            .keyboardShortcut(.space, modifiers: [])
            Slider(value: Binding(get: { controller.fileProgress }, set: { controller.seekFile(toFraction: $0) }), in: 0 ... 1)
        }
        .padding(10)
    }
}

// MARK: Controls

private struct StationControls: View {
    @Bindable var controller: StationController
    @Binding var showingImporter: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SourceSection(controller: controller, showingImporter: $showingImporter)
            if controller.receiver != nil {
                TuningSection(controller: controller)
                AntennaSection(controller: controller)
            }
            DisplaySection(controller: controller)
            AnalysisBandSection(controller: controller)
            if controller.receiver != nil {
                RecordingSection(controller: controller)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct SectionTitle: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(.headline) }
}

private struct SourceSection: View {
    let controller: StationController
    @Binding var showingImporter: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionTitle("Source")
            ForEach(controller.catalog, id: \.driverName) { entry in
                if let problem = entry.problem {
                    Text("\(entry.driverName): \(problem)").font(.caption).foregroundStyle(.secondary)
                }
                ForEach(entry.devices) { device in
                    Button(device.name) { controller.open(device) }
                }
            }
            HStack {
                Button("Rescan") { controller.scanReceivers() }
                Button("Open Recording…") { showingImporter = true }
                    .keyboardShortcut("o", modifiers: .command)
            }
            if controller.sourceName != nil {
                Button("Stop", role: .destructive) { controller.close() }
            }
        }
    }
}

private struct TuningSection: View {
    @Bindable var controller: StationController
    @State private var frequencyText = ""

    private var channel: Int { min(controller.displayedChannel, max(controller.channelSettings.count - 1, 0)) }
    private var isDual: Bool { controller.channelSettings.count > 1 }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle("Receiver")
            if hasDualMode {
                Toggle("Dual tuner", isOn: Binding(get: { isDual }, set: { controller.setDualTuner($0) }))
            }
            if isDual {
                Picker("Show", selection: $controller.displayedChannel) {
                    Text("Tuner 1").tag(0)
                    Text("Tuner 2").tag(1)
                }
                .pickerStyle(.segmented)
            }
            if controller.channelSettings.indices.contains(channel) {
                frequencyRow
                inputPicker
                if !isDual { sampleRatePicker }
                gainControls
                ForEach(issues, id: \.self) { issue in
                    Text(issue).font(.caption).foregroundStyle(.orange)
                }
            }
        }
        .onAppear { syncFrequencyText() }
        .onChange(of: controller.displayedChannel) { syncFrequencyText() }
        .onChange(of: controller.captureCenter) { syncFrequencyText() }
    }

    private var hasDualMode: Bool {
        controller.receiver?.profile.operatingModes.contains { $0.channels == 2 } ?? false
    }

    private var issues: [String] {
        guard let profile = controller.receiver?.profile else { return [] }
        return profile.issues(with: controller.channelSettings[channel]).map(\.description)
    }

    private func syncFrequencyText() {
        guard controller.channelSettings.indices.contains(channel) else { return }
        frequencyText = String(format: "%.6f", controller.channelSettings[channel].centerFrequencyHz / 1e6)
    }

    private var frequencyRow: some View {
        HStack {
            Text("MHz")
            TextField("Frequency", text: $frequencyText)
                .textFieldStyle(.roundedBorder)
                .monospacedDigit()
                .onSubmit {
                    if let mhz = Double(frequencyText) { controller.tune(to: mhz * 1e6) }
                    syncFrequencyText()
                }
            Stepper("Tune", onIncrement: { tune(by: step) }, onDecrement: { tune(by: -step) })
                .labelsHidden()
        }
    }

    private func tune(by hertz: Double) {
        let current: Double = controller.channelSettings[channel].centerFrequencyHz
        controller.tune(to: current + hertz)
        syncFrequencyText()
    }

    /// Tuning step: a tenth of the sample rate.
    private var step: Double { controller.channelSettings[channel].sampleRate / 10 }

    private var inputPicker: some View {
        Picker("Input", selection: Binding(
            get: { controller.channelSettings[channel].inputName ?? "" },
            set: { name in
                controller.channelSettings[channel].inputName = name
                controller.applyReceiverSettings()
            }
        )) {
            ForEach(inputs, id: \.self) { Text($0).tag($0) }
        }
    }

    /// In dual-tuner mode each channel is tied to its tuner's inputs.
    private var inputs: [String] {
        let names = controller.receiver?.profile.inputs.map(\.name) ?? []
        guard isDual else { return names }
        return channel == 0 ? names.filter { $0.hasPrefix("Tuner 1") } : names.filter { $0.hasPrefix("Tuner 2") }
    }

    private var sampleRatePicker: some View {
        Picker("Sample rate", selection: Binding(
            get: { controller.channelSettings[0].sampleRate },
            set: { rate in
                controller.channelSettings[0].sampleRate = rate
                controller.restartReceiver()
            }
        )) {
            ForEach(sampleRates, id: \.self) { rate in
                Text(FrequencyFormatting.sampleRate(rate)).tag(rate)
            }
        }
    }

    private var sampleRates: [Double] {
        guard let mode = controller.receiver?.profile.mode(named: controller.channelSettings[0].modeName) else { return [] }
        switch mode.sampleRates {
        case .discrete(let rates): return rates
        case .range(let low, let high):
            let candidates: [Double] = [2e6, 3e6, 4e6, 5e6, 6e6, 8e6, 10e6]
            return candidates.filter { $0 >= low && $0 <= high }
        }
    }

    private var gainControls: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle("AGC", isOn: Binding(
                get: { !controller.channelSettings[channel].gain.isFixed },
                set: { on in
                    controller.channelSettings[channel].gain = on ? .agc : .fixed(dB: 40)
                    controller.applyReceiverSettings()
                }
            ))
            if case .fixed(let dB) = controller.channelSettings[channel].gain {
                HStack {
                    Text("Gain reduction")
                    Slider(value: Binding(
                        get: { dB },
                        set: { value in
                            controller.channelSettings[channel].gain = .fixed(dB: value.rounded())
                            controller.applyReceiverSettings()
                        }
                    ), in: gainRange)
                    Text("\(Int(dB)) dB").monospacedDigit().frame(width: 44, alignment: .trailing)
                }
            }
            if controller.receiver is SDRplayReceiver || controller.receiver?.profile.id == ReceiverProfile.rspduo.id {
                Stepper("LNA state \(lnaState)", value: Binding(
                    get: { lnaState },
                    set: { value in
                        var options = controller.channelSettings[channel].driverOptions ?? [:]
                        options[SDRplayConfiguration.Option.lnaState] = Double(value)
                        controller.channelSettings[channel].driverOptions = options
                        controller.applyReceiverSettings()
                    }
                ), in: 0 ... 9)
            }
        }
    }

    private var gainRange: ClosedRange<Double> {
        let range = controller.receiver?.profile.gainControl.manualGainRangeDB
        return (range?.minimum ?? 0) ... (range?.maximum ?? 60)
    }

    private var lnaState: Int {
        Int(controller.channelSettings[channel].driverOptions?[SDRplayConfiguration.Option.lnaState] ?? 0)
    }
}

private struct AntennaSection: View {
    let controller: StationController
    @State private var showingEditor = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionTitle("Antenna")
            if controller.antennas.isEmpty {
                Text("No antenna profiles yet.").font(.caption).foregroundStyle(.secondary)
            } else {
                Picker("On this input", selection: Binding(
                    get: { controller.activeAntenna?.id ?? "" },
                    set: { id in if !id.isEmpty { controller.switchAntenna(to: id) } }
                )) {
                    Text("None").tag("")
                    ForEach(controller.antennas) { antenna in
                        Text(antenna.name).tag(antenna.id)
                    }
                }
            }
            Button("New Antenna Profile…") { showingEditor = true }
        }
        .sheet(isPresented: $showingEditor) {
            AntennaEditor { antenna in
                controller.saveAntenna(antenna)
                controller.switchAntenna(to: antenna.id)
            }
        }
    }
}

/// A short form for a new antenna profile (AN-01, AN-02). The location is
/// left out here on purpose: it is optional and private.
private struct AntennaEditor: View {
    let onSave: (AntennaProfile) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var type: AntennaType = .randomWire
    @State private var lowerMHz = 0.1
    @State private var upperMHz = 30.0
    @State private var lengthMeters = ""
    @State private var notes = ""

    var body: some View {
        Form {
            TextField("Name", text: $name)
            Picker("Type", selection: $type) {
                ForEach(AntennaType.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            TextField("Lowest MHz", value: $lowerMHz, format: .number)
            TextField("Highest MHz", value: $upperMHz, format: .number)
            TextField("Length (m)", text: $lengthMeters)
            TextField("Notes", text: $notes)
            HStack {
                Button("Cancel", role: .cancel) { dismiss() }
                Spacer()
                Button("Save") {
                    onSave(profile)
                    dismiss()
                }
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || upperMHz <= lowerMHz)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding()
        .frame(minWidth: 360)
    }

    private var profile: AntennaProfile {
        let characters: [String] = name.lowercased().map { (character: Character) -> String in
            character.isLetter || character.isNumber ? String(character) : "-"
        }
        let id = characters.joined()
        return AntennaProfile(id: id.isEmpty ? "antenna" : id, name: name, type: type,
                              usableRange: FrequencyRange(lowerHz: lowerMHz * 1e6, upperHz: upperMHz * 1e6),
                              lengthMeters: Double(lengthMeters), notes: notes.isEmpty ? nil : notes)
    }
}

private struct DisplaySection: View {
    @Bindable var controller: StationController

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionTitle("Display")
            Picker("FFT size", selection: $controller.waterfall.fftSize) {
                ForEach(SpectrumAnalyzer.supportedSizes, id: \.self) { Text("\($0)").tag($0) }
            }
            Picker("Window", selection: $controller.waterfall.window) {
                ForEach(SpectrumWindow.allCases) { Text($0.name).tag($0) }
            }
            HStack {
                Text("Average")
                Slider(value: averaging, in: 0 ... 0.98)
            }
            Picker("Colours", selection: $controller.waterfall.colorMap) {
                ForEach(ColorMap.allCases) { Text($0.name).tag($0) }
            }
            Picker("Lines per second", selection: $controller.waterfall.rowsPerSecond) {
                ForEach([10.0, 20.0, 30.0, 60.0], id: \.self) { Text("\(Int($0))").tag($0) }
            }
            Toggle("Peak hold", isOn: $controller.waterfall.showPeakHold)
            Toggle("Auto range", isOn: $controller.waterfall.autoScale)
            if !controller.waterfall.autoScale {
                Stepper("Floor \(Int(controller.waterfall.scale.floorDB)) dB",
                        value: $controller.waterfall.scale.floorDB, in: -200 ... 0, step: 5)
                Stepper("Ceiling \(Int(controller.waterfall.scale.ceilingDB)) dB",
                        value: $controller.waterfall.scale.ceilingDB, in: -150 ... 20, step: 5)
            }
            HStack {
                Text("Zoom")
                Button { zoom(2) } label: { Image(systemName: "plus.magnifyingglass") }
                Button { zoom(0.5) } label: { Image(systemName: "minus.magnifyingglass") }
                Button("All") { controller.viewport.showAll() }
            }
            Text(resolution).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
    }

    private func zoom(_ factor: Double) {
        let view = controller.viewport
        controller.viewport.zoom(by: factor, around: view.frequency(atFraction: 0.5))
    }

    /// Slider position 0 is no averaging; higher is smoother.
    private var averaging: Binding<Float> {
        Binding(
            get: { 1 - controller.waterfall.averaging },
            set: { controller.waterfall.averaging = max(1 - $0, 0.02) }
        )
    }

    private var resolution: String {
        guard controller.captureRate > 0 else { return "" }
        let size = controller.waterfall.fftSize
        let binWidth = controller.captureRate / Double(size)
        let rbw = binWidth * controller.waterfall.window.enbwBins(size: size)
        return "Bin " + FrequencyFormatting.string(hertz: binWidth, decimals: 1)
            + " · RBW " + FrequencyFormatting.string(hertz: rbw, decimals: 1)
    }
}

private struct AnalysisBandSection: View {
    @Bindable var controller: StationController
    @State private var lowerText = ""
    @State private var upperText = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionTitle("Analysis band")
            Toggle("Auto (whole capture)", isOn: Binding(
                get: { controller.analysisBand.mode == .auto },
                set: { auto in
                    if auto {
                        controller.analysisBand.mode = .auto
                    } else {
                        let view = controller.viewport
                        let quarter = view.visibleWidth / 4
                        let middle = view.frequency(atFraction: 0.5)
                        controller.analysisBand.mode = .manual(lower: middle - quarter, upper: middle + quarter)
                    }
                }
            ))
            if case .manual = controller.analysisBand.mode {
                HStack {
                    TextField("Lower MHz", text: $lowerText).textFieldStyle(.roundedBorder).onSubmit(commit)
                    Text("to")
                    TextField("Upper MHz", text: $upperText).textFieldStyle(.roundedBorder).onSubmit(commit)
                }
                .monospacedDigit()
                Button("Zoom to band") {
                    if case .manual(let lower, let upper) = controller.analysisBand.mode {
                        let margin = (upper - lower) * 0.1
                        controller.viewport.show((lower - margin) ... (upper + margin))
                    }
                }
            } else {
                Text("Drag across the waterfall to choose a band.").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(controller.analysisBandNotes, id: \.self) { note in
                Text(note).font(.caption).foregroundStyle(.orange)
            }
        }
        .onAppear(perform: sync)
        .onChange(of: controller.analysisBand) { sync() }
    }

    private func sync() {
        guard case .manual(let lower, let upper) = controller.analysisBand.mode else { return }
        lowerText = String(format: "%.6f", lower / 1e6)
        upperText = String(format: "%.6f", upper / 1e6)
    }

    private func commit() {
        if let lower = Double(lowerText), let upper = Double(upperText), upper > lower {
            controller.analysisBand.mode = .manual(lower: lower * 1e6, upper: upper * 1e6)
        }
        sync()
    }
}

private struct RecordingSection: View {
    @Bindable var controller: StationController

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionTitle("Recording")
            HStack {
                if controller.isRecording {
                    Button("Stop Recording") { controller.stopRecording() }
                } else {
                    Button("Record") { controller.startRecording() }
                    Button("Save Last \(Int(controller.rollingBufferSeconds)) s") {
                        controller.recordFromBuffer(seconds: controller.rollingBufferSeconds)
                    }
                }
            }
            Picker("Keep in memory", selection: $controller.rollingBufferSeconds) {
                ForEach([10.0, 30.0, 60.0], id: \.self) { Text("\(Int($0)) s").tag($0) }
            }
            if let url = controller.lastRecording {
                Text(url.lastPathComponent).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }
}
#endif

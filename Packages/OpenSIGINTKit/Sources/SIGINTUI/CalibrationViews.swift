// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(MetalKit) && canImport(SwiftUI)
import SIGINTCore
import SIGINTProfiles
import SwiftUI
import UniformTypeIdentifiers

// MARK: Menu and window

/// The Calibration menu's items (the menu itself is in `StationCommands`):
/// the signal chain, the component library, the frequency reference and
/// level calibrations, each a tab of one Calibration window.
public struct CalibrationMenuItems: View {
    @Bindable var controller: StationController
    @Environment(\.openWindow) private var openWindow

    public init(controller: StationController) { self.controller = controller }

    public var body: some View {
        Button("Signal Chain…") { open("chain") }
        Button("Component Library…") { open("components") }
        Button("Antenna Match and Antenna Factor…") { open("antenna") }
        Divider()
        Button("Frequency Reference…") { open("reference") }
        Button("Correct Frequency Against a Known Signal…") { open("reference") }
        Divider()
        Button("Level Calibration…") { open("levels") }
        Divider()
        #if !os(macOS)
        Toggle("Show Filter Stopbands", isOn: $controller.shadeStopbands)
        #endif
        Picker("Measured Levels", selection: $controller.levelPlane) {
            Text("At the Antenna").tag(ReferencePlane.antennaTerminals)
            Text("At the Receiver Input").tag(ReferencePlane.receiverInput)
        }
    }

    private func open(_ tab: String) {
        controller.calibrationTab = tab
        openWindow(id: CalibrationScene.windowID, value: CalibrationScene.windowValue)
    }
}

/// The Calibration window. Add it to the app's scenes next to the inspector.
public struct CalibrationScene: Scene {
    public static let windowID = "calibration"
    static let windowValue = "calibration"
    let controller: StationController

    public init(controller: StationController) { self.controller = controller }

    public var body: some Scene {
        WindowGroup("Calibration", id: Self.windowID, for: String.self) { _ in
            CalibrationWindow(controller: controller)
                .secondaryWindow()
                .environment(controller)
                #if os(macOS)
                .frame(minWidth: 640, minHeight: 520)
                #endif
        }
        #if os(macOS)
        .defaultSize(width: 760, height: 640)
        #endif
    }
}

struct CalibrationWindow: View {
    @Bindable var controller: StationController

    var body: some View {
        VStack(spacing: 0) {
            TabView(selection: $controller.calibrationTab) {
                ChainEditorView(controller: controller)
                    .tabItem { Label("Signal Chain", systemImage: "link") }
                    .tag("chain")
                ComponentLibraryView(controller: controller)
                    .tabItem { Label("Components", systemImage: "square.stack.3d.up") }
                    .tag("components")
                AntennaCalibrationView(controller: controller)
                    .tabItem { Label("Antenna", systemImage: "antenna.radiowaves.left.and.right") }
                    .tag("antenna")
                ReferenceView(controller: controller)
                    .tabItem { Label("Frequency Reference", systemImage: "clock") }
                    .tag("reference")
                LevelCalibrationView(controller: controller)
                    .tabItem { Label("Levels", systemImage: "speedometer") }
                    .tag("levels")
            }
            if let message = controller.errorMessage {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .padding(6)
            }
        }
        .padding()
        .navigationTitle("Calibration")
        .onAppear { controller.refreshCalibration() }
    }
}

// MARK: Formatting helpers

enum CalibrationFormat {
    static func mhz(_ hz: Double) -> String { String(format: "%.4f MHz", hz / 1e6) }
    static func db(_ value: Double) -> String { String(format: "%+.1f dB", value) }

    /// A binding that shows hertz as megahertz.
    static func megahertz(_ binding: Binding<Double>) -> Binding<Double> {
        Binding<Double>(get: { binding.wrappedValue / 1e6 }, set: { binding.wrappedValue = $0 * 1e6 })
    }

    /// A binding for an optional number: nil shows as 0 until edited.
    static func orZero(_ binding: Binding<Double?>, default value: Double = 0) -> Binding<Double> {
        Binding<Double>(get: { binding.wrappedValue ?? value }, set: { binding.wrappedValue = $0 })
    }
}

/// A labelled number field.
struct NumberField: View {
    let title: String
    @Binding var value: Double
    var unit: String = ""
    var help: String = ""
    /// For a frequency field: Hz per unit (1e6 for MHz). Adds a menu that
    /// fills the field from a marker.
    var markerScale: Double?

    var body: some View {
        HStack {
            // The help goes on the parts: on the row it covers the marker menu's.
            Text(title)
                .help(help)
            Spacer()
            // The title is already shown on the left; hide the field's own
            // label so a grouped form does not repeat it beside the value.
            TextField(title, value: $value, format: .number)
                .labelsHidden()
                .multilineTextAlignment(.trailing)
                .frame(width: 110)
                .help(help)
            if let markerScale {
                MarkerFrequencyMenu { value = $0 / markerScale }
            }
            Text(unit)
                .foregroundStyle(.secondary)
                .frame(width: 60, alignment: .leading)
                .help(help)
        }
    }
}

// MARK: Signal chain

struct ChainEditorView: View {
    @Bindable var controller: StationController
    @State private var newName = ""
    @State private var probeMHz = 10.0

    var body: some View {
        Form {
            Section("Input") {
                Text(inputDescription)
                    .foregroundStyle(.secondary)
                Picker("Chain on this input", selection: chainSelection) {
                    Text("None").tag("")
                    ForEach(controller.chains) { chain in
                        Text(chain.name).tag(chain.id)
                    }
                }
                .help("The chain describes what sits between the antenna and this receiver input. Levels are corrected through it.")
                HStack {
                    TextField("New chain name", text: $newName)
                    Button("New Chain") {
                        controller.newChain(name: newName.isEmpty ? "Chain" : newName)
                        newName = ""
                    }
                    .disabled(controller.receiver == nil)
                }
            }
            if let chain = controller.activeChain {
                ChainStagesSection(controller: controller, chain: chain, probeHz: probeMHz * 1e6)
            }
            ReceiverFiltersSection(controller: controller)
            LevelPlaneSection(controller: controller)
            ChainSummarySection(controller: controller, probeMHz: $probeMHz)
            ChainResponseSection(controller: controller, probeMHz: $probeMHz)
        }
        .formStyle(.grouped)
    }

    private var inputDescription: String {
        guard let profile = controller.receiver?.profile else { return "No receiver open. Open one from the Source menu." }
        let input = controller.displayedSettings?.inputName ?? "default input"
        let antenna = controller.activeAntenna?.name ?? "no antenna profile"
        return "\(profile.name), \(input), \(antenna)"
    }

    private var chainSelection: Binding<String> {
        Binding<String>(
            get: { controller.activeChain?.id ?? "" },
            set: { controller.useChain(id: $0.isEmpty ? nil : $0) }
        )
    }
}

struct ChainStagesSection: View {
    let controller: StationController
    let chain: SignalChain
    /// The frequency set under "At a frequency", for cable losses.
    let probeHz: Double

    var body: some View {
        Section("Stages, from the antenna") {
            ChainDiagram(controller: controller, chain: chain, probeHz: probeHz) { action, index in
                apply(action, at: index)
            }
            Menu("Add Component") {
                if controller.components.isEmpty {
                    Text("The library is empty. Add components in the Components tab.")
                }
                ForEach(controller.components) { component in
                    Button(component.name) { controller.append(componentID: component.id, toChain: chain.id) }
                }
            }
            Button("Delete This Chain", role: .destructive) { controller.deleteChain(id: chain.id) }
        }
    }

    private func apply(_ action: StageRow.Action, at index: Int) {
        var edited = chain
        switch action {
        case .up:
            guard index > 0 else { return }
            edited.stages.swapAt(index, index - 1)
        case .down:
            guard index + 1 < edited.stages.count else { return }
            edited.stages.swapAt(index, index + 1)
        case .toggleBypass:
            edited.stages[index].bypassed.toggle()
        case .remove:
            edited.stages.remove(at: index)
        case .setCableLength(let meters):
            guard var cable = edited.stages[index].component.cable else { return }
            let old = cable.lengthMeters
            cable.lengthMeters = max(0, meters)
            edited.stages[index].component.cable = cable
            edited.stages[index].component.name = Self.renamed(edited.stages[index].component.name,
                                                               from: old, to: cable.lengthMeters)
        }
        controller.saveChain(edited)
    }

    /// Keeps a name such as "LMR-400 coax, 10 m" in step with the length,
    /// when the name ends with the old length.
    static func renamed(_ name: String, from old: Double, to new: Double) -> String {
        let suffix = ", \(StageRow.meters(old)) m"
        guard name.hasSuffix(suffix) else { return name }
        return String(name.dropLast(suffix.count)) + ", \(StageRow.meters(new)) m"
    }
}

/// The chain drawn top to bottom: the antenna, each stage with its
/// schematic symbol, any receiver filter that is switched on, and the
/// receiver, joined by one line down the left-hand side.
struct ChainDiagram: View {
    let controller: StationController
    let chain: SignalChain
    let probeHz: Double
    let perform: (StageRow.Action, Int) -> Void

    var body: some View {
        let filters = activeReceiverFilters
        VStack(spacing: 0) {
            ChainDiagramRow(symbol: .antenna, lineAbove: false) {
                VStack(alignment: .leading) {
                    Text(controller.activeAntenna?.name ?? "Antenna")
                    Text(controller.activeAntenna == nil ? "No antenna profile on this input" : "Antenna")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if chain.stages.isEmpty {
                ChainDiagramRow(symbol: .component(.other), dimmed: true) {
                    Text("Empty. Add components from your library below.")
                        .foregroundStyle(.secondary)
                }
            }
            ForEach(Array(chain.stages.enumerated()), id: \.element.id) { index, stage in
                ChainDiagramRow(symbol: .component(stage.component.kind), dimmed: stage.bypassed) {
                    StageRow(stage: stage, probeHz: probeHz,
                             isFirst: index == 0, isLast: index == chain.stages.count - 1) { action in
                        perform(action, index)
                    }
                }
            }
            ForEach(filters) { filter in
                ChainDiagramRow(symbol: .receiverFilter) {
                    VStack(alignment: .leading) {
                        Text(filter.name)
                        Text("Built into the receiver, switched on")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            ChainDiagramRow(symbol: .receiver, lineBelow: false) {
                VStack(alignment: .leading) {
                    Text(receiverName)
                    Text(controller.displayedSettings?.inputName ?? "Receiver")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var activeReceiverFilters: [ReceiverFilter] {
        let channel = controller.displayedChannel
        return controller.switchableFilters(forChannel: channel).filter { controller.isFilterOn($0, channel: channel) }
    }

    private var receiverName: String {
        controller.receiver?.profile.name ?? "Receiver"
    }
}

struct StageRow: View {
    enum Action: Equatable { case up, down, toggleBypass, remove, setCableLength(Double) }

    let stage: ChainStage
    /// The frequency set under "At a frequency".
    let probeHz: Double
    let isFirst: Bool
    let isLast: Bool
    let perform: (Action) -> Void

    var body: some View {
        HStack {
            VStack(alignment: .leading) {
                Text(stage.component.name)
                    .strikethrough(stage.bypassed)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let cable = stage.component.cable {
                    cableLength(cable)
                }
            }
            Spacer()
            Button(stage.bypassed ? "Use" : "Bypass") { perform(.toggleBypass) }
                .help("Bypassed stages stay in the chain but are left out of the corrections.")
            Button { perform(.up) } label: { Image(systemName: "arrow.up") }
                .disabled(isFirst)
            Button { perform(.down) } label: { Image(systemName: "arrow.down") }
                .disabled(isLast)
            Button { perform(.remove) } label: { Image(systemName: "trash") }
        }
    }

    private var detail: String {
        let part = stage.component
        let tier = part.tier(atHz: probeHz) == .measured ? "measured" : "datasheet"
        if part.cable != nil {
            let at = String(format: "%g MHz", probeHz / 1e6)
            return "\(part.kind.label), \(CalibrationFormat.db(part.gainDB(atHz: probeHz))) at \(at), \(tier)"
        }
        return "\(part.kind.label), \(CalibrationFormat.db(part.datasheet.passbandGainDB)) passband, \(tier)"
    }

    /// A length field and stepper for a cable, so a longer or shorter run
    /// can be tried and its loss seen at once. Changes this chain's copy
    /// of the cable only, not the library component.
    private func cableLength(_ cable: CableSpec) -> some View {
        let length = Binding<Double>(
            get: { cable.lengthMeters },
            set: { if $0 != cable.lengthMeters { perform(.setCableLength($0)) } }
        )
        return HStack(spacing: 6) {
            Text("Length")
                .font(.caption)
            TextField("Length", value: length, format: .number.precision(.fractionLength(0...1)))
                .labelsHidden()
                .multilineTextAlignment(.trailing)
                .frame(width: 56)
            Stepper("Length", value: length, in: 0...2000, step: 1)
                .labelsHidden()
            Text("m")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .help("Try a different cable length. The loss here and under At a frequency update as you change it. Only this chain's copy of the cable changes.")
    }

    /// A length in metres without a trailing ".0".
    static func meters(_ value: Double) -> String {
        value.rounded() == value ? String(Int(value)) : String(format: "%.1f", value)
    }
}

struct ReceiverFiltersSection: View {
    let controller: StationController

    var body: some View {
        let profile = controller.activeProfile
        let settings = controller.displayedSettings
        let filters = profile?.switchableFilters ?? []
        let channel = controller.displayedChannel
        Section("Receiver filters") {
            if filters.isEmpty {
                Text("This receiver has no switchable filters in its profile.")
                    .foregroundStyle(.secondary)
            }
            ForEach(filters) { filter in
                if controller.receiver != nil, settings.map({ filter.applies(toInput: $0.inputName) }) == true {
                    Toggle(filter.name, isOn: Binding(
                        get: { controller.isFilterOn(filter, channel: channel) },
                        set: { controller.setFilter(filter, on: $0, channel: channel) }
                    ))
                    .help(filter.switchHelp)
                } else {
                    HStack {
                        Text(filter.name)
                        Spacer()
                        Text(state(of: filter, settings: settings))
                            .foregroundStyle(.secondary)
                    }
                    .help(filter.notes ?? "")
                }
            }
            if !filters.isEmpty {
                Text("Also in the sidebar's Receiver section. When on, a filter counts as the last stage of the chain and its stopbands are shaded on the spectrum.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func state(of filter: ReceiverFilter, settings: ReceiverSettings?) -> String {
        guard let settings else { return "" }
        if !filter.applies(toInput: settings.inputName) { return "Not on this input" }
        return filter.isOn(in: settings) ? "On" : "Off"
    }
}

/// Switches for the receiver's built-in filters (the RSPduo's MW/FM, DAB
/// and Hi-Z MW notches) on one channel, for the sidebar's Receiver section.
/// Only filters that work on the channel's input are shown.
struct ReceiverFilterToggles: View {
    let controller: StationController
    let channel: Int

    var body: some View {
        let filters = controller.switchableFilters(forChannel: channel)
        if !filters.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(filters) { filter in
                    Toggle(filter.name, isOn: Binding(
                        get: { controller.isFilterOn(filter, channel: channel) },
                        set: { controller.setFilter(filter, on: $0, channel: channel) }
                    ))
                    .help(filter.switchHelp)
                }
            }
        }
    }
}

/// The antenna / receiver input choice for windows that show measured
/// levels, with the input's chain and a button to the Signal Chain tab
/// (for when no chain was set up yet, or it needs changing).
struct LevelPlaneControl: View {
    @Bindable var controller: StationController
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        HStack(spacing: 8) {
            Text("Levels")
                .font(.caption)
            Picker("Levels", selection: $controller.levelPlane) {
                Text("At the antenna").tag(ReferencePlane.antennaTerminals)
                Text("At the receiver input").tag(ReferencePlane.receiverInput)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .fixedSize()
            Text(controller.activeChain.map { "Chain: \($0.name)" } ?? "No signal chain for this input")
                .font(.caption)
                .foregroundStyle(.secondary)
            Button("Edit Signal Chain…") {
                controller.calibrationTab = "chain"
                openWindow(id: CalibrationScene.windowID, value: CalibrationScene.windowValue)
            }
            .controlSize(.small)
        }
        .help("At the antenna takes the signal chain's gain or loss out at each frequency. Needs an amplitude calibration for dBm; otherwise levels are dBFS.")
    }
}

/// Where measured levels are referred: the antenna (chain taken out) or
/// the receiver input.
struct LevelPlaneSection: View {
    @Bindable var controller: StationController

    var body: some View {
        Section("Measured levels") {
            Picker("Show levels", selection: $controller.levelPlane) {
                Text("At the antenna").tag(ReferencePlane.antennaTerminals)
                Text("At the receiver input").tag(ReferencePlane.receiverInput)
            }
            .pickerStyle(.segmented)
            Text(note)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var note: String {
        let plane = controller.levelPlane == .antennaTerminals
            ? "At the antenna takes the chain's gain or loss out at each frequency, so levels are what arrived at the antenna terminals."
            : "At the receiver input shows levels as the receiver saw them, with the chain left in."
        let calibrated = controller.calibratedLevelOffset(atHz: controller.displayedSettings?.centerFrequencyHz ?? 10e6) != nil
        let needs = calibrated ? "" : " Levels are in dBFS until there is an amplitude calibration (Level Calibration…) at fixed gain."
        return plane + " Used by the background survey, scans and saved surveys; the readouts are labelled with the plane." + needs
    }
}

struct ChainSummarySection: View {
    let controller: StationController
    @Binding var probeMHz: Double

    var body: some View {
        Section("At a frequency") {
            NumberField(title: "Frequency", value: $probeMHz, unit: "MHz", markerScale: 1e6)
            if let path = controller.chainAnalysis {
                let f = probeMHz * 1e6
                LabeledContent("Gain to the receiver", value: CalibrationFormat.db(path.gainDB(atHz: f)))
                LabeledContent("Level correction", value: CalibrationFormat.db(path.levelCorrectionDB(atHz: f)))
                LabeledContent("Correction uncertainty", value: String(format: "%.1f dB (1σ)", path.levelUncertaintyDB(atHz: f)))
                let between = path.interstageMismatchDB(atHz: f)
                if abs(between) >= 0.005 {
                    LabeledContent("Mismatch between parts", value: CalibrationFormat.db(between))
                        .help("How far the gain is from the parts' gains added: signal bouncing between mismatched parts (and the receiver input, when its match is known). Worked out from the parts' measured S-parameters; already in the gain above.")
                }
                if let gin = path.computedInputReflection(atHz: f) {
                    LabeledContent("Input match (worked out)",
                                   value: String(format: "return loss %.1f dB, SWR %.2f", -gin.decibels,
                                                 (1 + gin.magnitude) / max(1 - gin.magnitude, 1e-9)))
                        .help("What the antenna sees looking into the chain, from the parts' S-parameters and the receiver's match. A measured chain input match (Antenna tab) is used instead when there is one.")
                }
                if let nf = path.systemNoiseFigureDB(atHz: f) {
                    LabeledContent("System noise figure", value: String(format: "%.1f dB", nf))
                }
            } else {
                Text("Open a receiver to see the corrections.")
                    .foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: Component library

struct ComponentLibraryView: View {
    @Bindable var controller: StationController
    /// "mine:<id>" for the user's components, "builtin:<id>" for the
    /// read-only built-in library.
    @State private var selection: String?
    @State private var filter = ""

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading) {
                TextField("Filter", text: $filter, prompt: Text("Filter by name or maker"))
                    .textFieldStyle(.roundedBorder)
                List(selection: $selection) {
                    Section("My Components") {
                        if controller.components.isEmpty {
                            Text("None yet. Copy a part from the built-in library below, or add a template.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        ForEach(matching(controller.components)) { component in
                            Text(component.name).tag(Self.mineTag(component.id) as String?)
                        }
                    }
                    ForEach(builtInGroups, id: \.kind) { group in
                        Section("Built-in: " + group.kind.pluralLabel) {
                            ForEach(group.parts) { part in
                                BuiltInComponentRow(part: part).tag(Self.builtInTag(part.id) as String?)
                            }
                        }
                    }
                }
                .frame(minWidth: 220)
                HStack {
                    Menu("Add") {
                        ForEach(ComponentLibrary.starters) { template in
                            Button(template.name) { select(controller.addComponent(from: template)) }
                        }
                        Divider()
                        Button("Blank Component") {
                            let blank = ChainComponent(id: "component", name: "New component", kind: .other)
                            select(controller.addComponent(from: blank))
                        }
                    }
                    Button("Delete") {
                        if let id = selectedMineID { controller.deleteComponent(id: id) }
                        selection = nil
                    }
                    .disabled(selectedMineID == nil)
                }
            }
            .frame(width: 280)
            if let id = selectedMineID, let component = controller.components.first(where: { $0.id == id }) {
                ComponentEditor(controller: controller, original: component)
                    .id(component.id)
            } else if let id = selectedBuiltInID, let part = BuiltInComponentLibrary.parts.first(where: { $0.id == id }) {
                BuiltInComponentDetail(part: part) { select(controller.addComponent(from: part)) }
                    .id(part.id)
            } else {
                Text("Choose a component. Parts in the built-in library carry figures from the makers' datasheets and can't be edited: copy one to My Components to change it, for example to set a cable's length. Better still, import a Touchstone .s2p or CSV sweep of the part you own.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private static func mineTag(_ id: String) -> String { "mine:" + id }
    private static func builtInTag(_ id: String) -> String { "builtin:" + id }

    private var selectedMineID: String? {
        guard let selection, selection.hasPrefix("mine:") else { return nil }
        return String(selection.dropFirst("mine:".count))
    }

    private var selectedBuiltInID: String? {
        guard let selection, selection.hasPrefix("builtin:") else { return nil }
        return String(selection.dropFirst("builtin:".count))
    }

    private func select(_ component: ChainComponent) {
        selection = Self.mineTag(component.id)
    }

    private func matching(_ parts: [ChainComponent]) -> [ChainComponent] {
        let query = filter.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return parts }
        return parts.filter { part in
            [part.name, part.manufacturer ?? "", part.model ?? ""].contains { $0.localizedCaseInsensitiveContains(query) }
        }
    }

    private struct Group {
        let kind: ChainComponent.Kind
        let parts: [ChainComponent]
    }

    private var builtInGroups: [Group] {
        let parts = matching(BuiltInComponentLibrary.parts)
        return ChainComponent.Kind.allCases.compactMap { kind in
            let ofKind = parts.filter { $0.kind == kind }
            return ofKind.isEmpty ? nil : Group(kind: kind, parts: ofKind)
        }
    }
}

extension ChainComponent.Kind {
    /// The kind as a heading over a list of parts.
    var pluralLabel: String {
        switch self {
        case .filter: return "Filters"
        case .preamp: return "Preamps (LNAs)"
        case .attenuator: return "Attenuators"
        case .cable: return "Cables"
        case .splitter: return "Splitters"
        case .biasTee: return "Bias-Ts"
        case .balun: return "Baluns and transformers"
        case .limiter: return "Limiters"
        case .switchBox: return "Antenna switches"
        case .other: return "Other"
        }
    }
}

/// A built-in part in the list, flagged when its figures need checking.
struct BuiltInComponentRow: View {
    let part: ChainComponent

    var body: some View {
        HStack {
            Text(part.name)
            Spacer()
            if part.source?.verified == false {
                Image(systemName: "questionmark.circle")
                    .foregroundStyle(.secondary)
                    .help("Not from a datasheet, or a figure is a placeholder: check before relying on it.")
            }
        }
    }
}

/// A read-only view of a built-in part, with its source and a button that
/// copies it into the user's components.
struct BuiltInComponentDetail: View {
    let part: ChainComponent
    let copy: () -> Void

    var body: some View {
        Form {
            Section("Part") {
                LabeledContent("Name", value: part.name)
                LabeledContent("Kind", value: part.kind.label)
                if let maker = part.manufacturer { LabeledContent("Manufacturer", value: maker) }
                if let model = part.model { LabeledContent("Model", value: model) }
            }
            if let cable = part.cable {
                Section("Loss per 100 m") {
                    ForEach(cable.lossDBPer100m, id: \.frequencyHz) { point in
                        LabeledContent(Self.frequency(point.frequencyHz), value: String(format: "%.2f dB", point.value))
                    }
                }
            } else {
                Section("Datasheet figures") {
                    let sheet = part.datasheet
                    LabeledContent(part.kind == .preamp ? "Gain" : "Passband gain", value: CalibrationFormat.db(sheet.passbandGainDB))
                    if let table = sheet.gainTableDB {
                        ForEach(table, id: \.frequencyHz) { point in
                            LabeledContent("  at " + Self.frequency(point.frequencyHz), value: CalibrationFormat.db(point.value))
                        }
                    }
                    if let nf = sheet.noiseFigureDB { LabeledContent("Noise figure", value: String(format: "%.2f dB", nf)) }
                    LabeledContent("Passbands", value: sheet.passbands.isEmpty ? "Every frequency" : sheet.passbands.map(Self.range).joined(separator: ", "))
                    ForEach(sheet.stopbands, id: \.self) { stop in
                        LabeledContent(stop.label ?? "Stopband", value: Self.range(stop.range) + String(format: ", %.0f dB down", stop.rejectionDB))
                    }
                    if let oob = sheet.outOfBandRejectionDB { LabeledContent("Out of band", value: String(format: "%.0f dB down", oob)) }
                    if let max = sheet.maxInputDBm { LabeledContent("Max input", value: String(format: "%+.0f dBm", max)) }
                    if let oip3 = sheet.oip3DBm { LabeledContent("Output IP3", value: String(format: "%+.1f dBm", oip3)) }
                    if let tolerance = sheet.uncertaintyDB { LabeledContent("Tolerance", value: String(format: "±%.1f dB", tolerance)) }
                }
            }
            if let source = part.source {
                ComponentSourceSection(source: source)
            }
            if let notes = part.notes {
                Section("Notes") {
                    Text(notes)
                }
            }
            HStack {
                Text("Built-in parts can't be edited.")
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Copy to My Components", action: copy)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .formStyle(.grouped)
    }

    static func frequency(_ hz: Double) -> String {
        if hz >= 1e9 { return String(format: "%g GHz", hz / 1e9) }
        if hz >= 1e6 || hz == 0 { return String(format: "%g MHz", hz / 1e6) }
        return String(format: "%g kHz", hz / 1e3)
    }

    static func range(_ range: FrequencyRange) -> String {
        frequency(range.lowerHz) + " to " + frequency(range.upperHz)
    }
}

/// Where a part's figures came from, with a link to the document.
struct ComponentSourceSection: View {
    let source: ComponentSource

    var body: some View {
        Section("Source") {
            LabeledContent(source.kind.label, value: source.title)
            if let revision = source.revision { LabeledContent("Revision", value: revision) }
            if let retrieved = source.retrieved { LabeledContent("Read on", value: retrieved) }
            LabeledContent("Status", value: source.verified ? "Read from the datasheet" : "Check these figures")
            if let note = source.note {
                Text(note)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let url = URL(string: source.url) {
                Link("Open the source document", destination: url)
            }
        }
    }
}

struct ComponentEditor: View {
    let controller: StationController
    let original: ChainComponent
    @State private var draft: ChainComponent
    @State private var importing = false
    /// A Touchstone file with more than two ports, waiting for the port choice.
    @State private var multiPort: PendingMultiPort?
    @State private var inputPort = 1
    @State private var outputPort = 2

    struct PendingMultiPort: Identifiable {
        let url: URL
        let ports: Int
        var id: String { url.absoluteString }
    }

    init(controller: StationController, original: ChainComponent) {
        self.controller = controller
        self.original = original
        _draft = State(initialValue: original)
    }

    var body: some View {
        Form {
            Section("Part") {
                TextField("Name", text: $draft.name)
                Picker("Kind", selection: $draft.kind) {
                    ForEach(ChainComponent.Kind.allCases, id: \.self) { kind in
                        Text(kind.label).tag(kind)
                    }
                }
                TextField("Manufacturer", text: text(\.manufacturer))
                TextField("Model", text: text(\.model))
            }
            Section("Datasheet") {
                NumberField(title: "Passband gain", value: $draft.datasheet.passbandGainDB, unit: "dB",
                            help: "Negative for a loss: insertion loss, a splitter's -3.5 dB.")
                NumberField(title: "Noise figure", value: CalibrationFormat.orZero($draft.datasheet.noiseFigureDB), unit: "dB",
                            help: "For passive parts leave 0: their noise figure equals their loss.")
                RangeListEditor(title: "Passbands", ranges: $draft.datasheet.passbands)
                StopbandListEditor(stopbands: $draft.datasheet.stopbands)
            }
            if draft.kind == .cable {
                Section("Cable") {
                    NumberField(title: "Length", value: cableLength, unit: "m")
                    NumberField(title: "Velocity factor", value: velocityFactor, unit: "",
                                help: "From the cable's datasheet: 0.66 for solid polyethylene (RG-58, RG-213), about 0.8 to 0.85 for foam. With the length, it lets an antenna sweep made through this cable be de-embedded. Leave 0 if unknown.")
                }
            }
            if let source = draft.source {
                ComponentSourceSection(source: source)
            }
            Section("Measured response") {
                if let measured = draft.measured {
                    Text("\(measured.fileName ?? "Measured data"): \(measured.gainDB.count) points, \(span(measured))")
                    if let ports = measured.ports, ports.count == 2 {
                        LabeledContent("Ports used", value: "\(ports[0]) (antenna side) to \(ports[1]) (receiver side)")
                    }
                    if measured.sParameters != nil {
                        Text("Full S-parameters: the chain counts the reflections between this part and its neighbours.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if measured.source == .touchstone {
                        Text("Magnitudes only (imported by an earlier version). Import the file again to use its phase in the chain's cascade.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if measured.noiseParameters != nil {
                        Text("Noise parameters from the file: the noise figure used is the one with a 50-ohm source.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(measured.warnings(for: draft.kind), id: \.self) { warning in
                        Label(warning, systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                    Button("Remove Measured Data") { draft.measured = nil }
                } else {
                    Text("None. Import a Touchstone .s2p (from a VNA or NanoVNA), two ports of an .s3p or .s4p, or a CSV of frequency, gain and noise figure.")
                        .foregroundStyle(.secondary)
                }
                Button("Import .s2p, .s3p, .s4p or CSV…") { importing = true }
            }
            HStack {
                Spacer()
                Button("Revert") { draft = original }
                Button("Save") { controller.saveComponent(draft) }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .formStyle(.grouped)
        .fileImporter(isPresented: $importing, allowedContentTypes: Self.importTypes) { result in
            guard case .success(let url) = result else { return }
            controller.saveComponent(draft)
            let scoped = url.startAccessingSecurityScopedResource()
            if let ports = controller.touchstonePortCount(of: url), ports > 2 {
                if scoped { url.stopAccessingSecurityScopedResource() }
                inputPort = 1
                outputPort = 2
                multiPort = PendingMultiPort(url: url, ports: ports)
                return
            }
            controller.importMeasuredResponse(from: url, into: draft.id)
            if scoped { url.stopAccessingSecurityScopedResource() }
            if let updated = controller.components.first(where: { $0.id == draft.id }) { draft = updated }
        }
        .sheet(item: $multiPort) { pending in
            portChoiceSheet(pending)
        }
    }

    /// Asks which two ports of an .s3p or .s4p file the part uses.
    private func portChoiceSheet(_ pending: PendingMultiPort) -> some View {
        Form {
            Text("\(pending.url.lastPathComponent) describes \(pending.ports) ports. Choose the two this part uses in the chain; the others are taken as terminated in 50 ohms, the way the analyzer measured them.")
                .font(.callout)
            Picker("Antenna side (input)", selection: $inputPort) {
                ForEach(1...pending.ports, id: \.self) { Text("Port \($0)").tag($0) }
            }
            Picker("Receiver side (output)", selection: $outputPort) {
                ForEach(1...pending.ports, id: \.self) { Text("Port \($0)").tag($0) }
            }
            HStack {
                Spacer()
                Button("Cancel") { multiPort = nil }
                    .keyboardShortcut(.cancelAction)
                Button("Import") {
                    let scoped = pending.url.startAccessingSecurityScopedResource()
                    controller.importMeasuredResponse(from: pending.url, into: draft.id, ports: (inputPort, outputPort))
                    if scoped { pending.url.stopAccessingSecurityScopedResource() }
                    if let updated = controller.components.first(where: { $0.id == draft.id }) { draft = updated }
                    multiPort = nil
                }
                .keyboardShortcut(.defaultAction)
                .disabled(inputPort == outputPort)
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 420)
    }

    static var importTypes: [UTType] {
        var types: [UTType] = [.commaSeparatedText, .plainText]
        for ext in ["s2p", "s3p", "s4p", "ts"] {
            if let type = UTType(filenameExtension: ext) { types.append(type) }
        }
        return types
    }

    private var velocityFactor: Binding<Double> {
        Binding<Double>(
            get: { draft.cable?.velocityFactor ?? 0 },
            set: { value in
                var cable = draft.cable ?? CableSpec(lengthMeters: 0, lossDBPer100m: [])
                cable.velocityFactor = value > 0 && value <= 1 ? value : nil
                draft.cable = cable
            }
        )
    }

    private var cableLength: Binding<Double> {
        Binding<Double>(
            get: { draft.cable?.lengthMeters ?? 0 },
            set: { length in
                var cable = draft.cable ?? CableSpec(lengthMeters: 0, lossDBPer100m: [])
                cable.lengthMeters = length
                draft.cable = cable
            }
        )
    }

    private func text(_ path: WritableKeyPath<ChainComponent, String?>) -> Binding<String> {
        Binding<String>(get: { draft[keyPath: path] ?? "" }, set: { draft[keyPath: path] = $0.isEmpty ? nil : $0 })
    }

    private func span(_ measured: MeasuredResponse) -> String {
        guard let span = measured.span else { return "" }
        return CalibrationFormat.mhz(span.lowerHz) + " to " + CalibrationFormat.mhz(span.upperHz)
    }
}

struct RangeListEditor: View {
    let title: String
    @Binding var ranges: [FrequencyRange]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Button("Add") { ranges.append(FrequencyRange(lowerHz: 1e6, upperHz: 30e6)) }
            }
            if ranges.isEmpty {
                Text("None: works at every frequency.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ForEach(ranges.indices, id: \.self) { index in
                HStack {
                    TextField("From", value: CalibrationFormat.megahertz($ranges[index].lowerHz), format: .number)
                    Text("to")
                    TextField("To", value: CalibrationFormat.megahertz($ranges[index].upperHz), format: .number)
                    Text("MHz")
                    MarkerRangeMenu { lower, upper in
                        if let lower { ranges[index].lowerHz = lower }
                        if let upper { ranges[index].upperHz = upper }
                    }
                    Button { ranges.remove(at: index) } label: { Image(systemName: "minus.circle") }
                }
            }
        }
    }
}

struct StopbandListEditor: View {
    @Binding var stopbands: [Stopband]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Stopbands")
                Spacer()
                Button("Add") {
                    stopbands.append(Stopband(range: FrequencyRange(lowerHz: 0.53e6, upperHz: 1.7e6), rejectionDB: 30))
                }
            }
            ForEach(stopbands.indices, id: \.self) { index in
                HStack {
                    TextField("From", value: CalibrationFormat.megahertz($stopbands[index].range.lowerHz), format: .number)
                    Text("to")
                    TextField("To", value: CalibrationFormat.megahertz($stopbands[index].range.upperHz), format: .number)
                    MarkerRangeMenu { lower, upper in
                        if let lower { stopbands[index].range.lowerHz = lower }
                        if let upper { stopbands[index].range.upperHz = upper }
                    }
                    Text("MHz, at least")
                    TextField("Rejection", value: $stopbands[index].rejectionDB, format: .number)
                        .frame(width: 50)
                    Text("dB")
                    Button { stopbands.remove(at: index) } label: { Image(systemName: "minus.circle") }
                }
            }
        }
    }
}

// MARK: Frequency reference

struct ReferenceView: View {
    let controller: StationController
    @State private var draft = FrequencyReference.internalOscillator(ppm: 0.5)
    @State private var loaded = false

    var body: some View {
        Form {
            if controller.receiver == nil {
                Text("Open a receiver to set its frequency reference.")
                    .foregroundStyle(.secondary)
            }
            ReferenceEditor(draft: $draft, receiverIDs: receiverIDs)
            Section {
                HStack {
                    Spacer()
                    Button("Save Reference") { controller.setFrequencyReference(draft) }
                        .disabled(controller.receiver == nil)
                }
            }
            ReferenceStatusSection(controller: controller)
            PPMCorrectionSection(controller: controller)
        }
        .formStyle(.grouped)
        .onAppear(perform: load)
    }

    private var receiverIDs: [String] {
        let saved = (try? controller.profileStore.receivers().map(\.id)) ?? []
        let own = controller.receiver?.profile.id
        return ([ReceiverProfile.rspduo.id] + saved).filter { $0 != own }.reduce(into: [String]()) { list, id in
            if !list.contains(id) { list.append(id) }
        }
    }

    private func load() {
        guard !loaded, let current = controller.currentFrequencyReference else { return }
        draft = current
        loaded = true
    }
}

struct ReferenceEditor: View {
    @Binding var draft: FrequencyReference
    let receiverIDs: [String]

    var body: some View {
        Section("Clock") {
            Picker("Source", selection: $draft.source) {
                ForEach(FrequencyReference.Source.allCases, id: \.self) { source in
                    Text(source.label).tag(source)
                }
            }
            TextField("Description", text: $draft.label)
            if draft.source == .shared {
                Picker("Same clock as", selection: sharedID) {
                    Text("Choose").tag("")
                    ForEach(receiverIDs, id: \.self) { id in
                        Text(id).tag(id)
                    }
                }
            } else {
                NumberField(title: "Rated accuracy", value: $draft.ratedAccuracyPPM, unit: "ppm",
                            help: "The datasheet bound, for example 0.5 ppm for the RSPduo's TCXO.")
                NumberField(title: "Rated drift", value: CalibrationFormat.orZero($draft.ratedDriftPPMPerDay), unit: "ppm/day",
                            help: "Aging or drift. A ppm correction gets less certain as it ages by this rate.")
            }
            if draft.source == .external {
                Menu("Fill In from a Known GPSDO") {
                    ForEach(GPSDODevice.library) { device in
                        Button(device.name) { fill(from: device) }
                    }
                }
                .help("Sets the ratings from the unit's datasheet. Keeps the clock frequency, so set that to what this receiver takes first.")
                NumberField(title: "Clock frequency", value: clockMHz, unit: "MHz",
                            help: "What the receiver's clock input takes. The RSPduo takes 24 MHz; most GPSDOs give 10 MHz.")
                Toggle("GPS disciplined", isOn: $draft.gpsDisciplined)
                if draft.gpsDisciplined {
                    NumberField(title: "Locked accuracy", value: CalibrationFormat.orZero($draft.lockedAccuracyPPM), unit: "ppm",
                                help: "For example 1e-5 ppm (1e-11).")
                    NumberField(title: "Holdover accuracy", value: CalibrationFormat.orZero($draft.holdoverAccuracyPPM), unit: "ppm")
                    Picker("GPS lock", selection: $draft.lockStatus) {
                        ForEach(FrequencyReference.LockStatus.allCases, id: \.self) { status in
                            Text(status.label).tag(status)
                        }
                    }
                    .help("Set this from the GPSDO's lock light or status output.")
                }
            }
        }
    }

    private func fill(from device: GPSDODevice) {
        let frequency: Double = draft.clockFrequencyHz ?? 10e6
        var reference = device.reference(frequencyHz: frequency, lockStatus: draft.lockStatus)
        reference.correction = draft.correction
        draft = reference
    }

    private var sharedID: Binding<String> {
        Binding<String>(get: { draft.sharedWithReceiverID ?? "" }, set: { draft.sharedWithReceiverID = $0.isEmpty ? nil : $0 })
    }

    private var clockMHz: Binding<Double> {
        Binding<Double>(get: { (draft.clockFrequencyHz ?? 10e6) / 1e6 }, set: { draft.clockFrequencyHz = $0 * 1e6 })
    }
}

struct ReferenceStatusSection: View {
    let controller: StationController

    var body: some View {
        Section("In use") {
            if let reference = controller.currentFrequencyReference {
                let center = controller.displayedSettings?.centerFrequencyHz ?? 10e6
                LabeledContent("Reference", value: reference.label)
                LabeledContent("Uncertainty", value: String(format: "%.4g ppm (1σ)", reference.standardUncertaintyPPM()))
                LabeledContent("At \(CalibrationFormat.mhz(center))",
                               value: String(format: "%.3g Hz (1σ)", reference.standardUncertaintyPPM() * 1e-6 * center))
                LabeledContent("Smallest real difference", value: String(format: "%.3g Hz", reference.minimumSeparationHz(atHz: center)))
                    .help("Carriers measured at different times or on different receivers that differ by less than this can't be told apart by frequency alone.")
            } else {
                Text("No receiver open.")
                    .foregroundStyle(.secondary)
            }
        }
    }
}

struct PPMCorrectionSection: View {
    let controller: StationController
    @State private var signalName = "WWV 10 MHz"
    @State private var measuredHz = 10e6
    @State private var estimatorHz = 0.5

    var body: some View {
        Section("Correct against a known signal") {
            Picker("Signal", selection: $signalName) {
                ForEach(KnownReferenceSignal.standards) { signal in
                    Text(signal.name).tag(signal.name)
                }
            }
            NumberField(title: "Measured carrier", value: $measuredHz, unit: "Hz",
                        help: "Measure with no correction applied: zoom in, put an ⌥-click marker on the carrier, drag it onto the peak, and pick it with the marker button. Then tune the receiver to another center frequency and measure again: some tuners land a few hertz off at some centers. Use the reading that comes back.",
                        markerScale: 1)
            NumberField(title: "Measurement uncertainty", value: $estimatorHz, unit: "Hz",
                        help: "Your estimate of the measurement's own error. Ionospheric Doppler (0.3 Hz) is added for sky-wave stations.")
            if let signal = selectedSignal {
                let ppm = (measuredHz - signal.frequencyHz) / signal.frequencyHz * 1e6
                LabeledContent("Offset", value: String(format: "%+.4f ppm", ppm))
            }
            HStack {
                if let correction = controller.currentFrequencyReference?.correction {
                    Text(String(format: "Current: %+.4f ppm from %@", correction.offsetPPM, correction.signal))
                        .foregroundStyle(.secondary)
                    Button("Clear") { controller.clearPPMCorrection() }
                }
                Spacer()
                Button("Apply Correction") {
                    if let signal = selectedSignal {
                        controller.applyPPMCorrection(signal: signal, measuredFrequencyHz: measuredHz, estimatorUncertaintyHz: estimatorHz)
                    }
                }
                .disabled(controller.receiver == nil || selectedSignal == nil)
            }
        }
    }

    private var selectedSignal: KnownReferenceSignal? {
        KnownReferenceSignal.standards.first { $0.name == signalName }
    }
}

// MARK: Level calibration

struct LevelCalibrationView: View {
    let controller: StationController
    @State private var tier = LevelCalibrationTier.signalGenerator

    var body: some View {
        Form {
            Section("Conditions") {
                Text(conditionsText)
                    .foregroundStyle(.secondary)
                if let active = controller.activeLevelCalibration {
                    LabeledContent("In use", value: "\(active.tier.label), ±\(String(format: "%.1f", active.uncertaintyDB)) dB (1σ)")
                } else {
                    Text("No level calibration matches these settings, so levels stay in dBFS.")
                        .foregroundStyle(.secondary)
                }
            }
            SavedCalibrationsSection(controller: controller)
            GuidedLevelCalibrationSection(controller: controller)
            PassbandSection(controller: controller)
            Section("Enter a calibration by hand") {
                Picker("Method", selection: $tier) {
                    ForEach(LevelCalibrationTier.allCases, id: \.self) { tier in
                        Text(tier.label).tag(tier)
                    }
                }
                .pickerStyle(.segmented)
            }
            switch tier {
            case .datasheet: DatasheetCalibrationSection(controller: controller)
            case .signalGenerator: GeneratorCalibrationSection(controller: controller)
            case .noiseSource: NoiseSourceCalibrationSection(controller: controller)
            }
            NoiseCheckSection(controller: controller)
        }
        .formStyle(.grouped)
    }

    private var conditionsText: String {
        guard let conditions = controller.calibrationConditions else {
            return "Open a receiver and set a fixed gain: a level calibration holds only for fixed gain."
        }
        var parts = [conditions.receiverID]
        if let input = conditions.inputName { parts.append(input) }
        if let gain = conditions.gainDB { parts.append(String(format: "gain %.0f dB", gain)) }
        parts.append("chain: " + (controller.activeChain?.name ?? "none"))
        return parts.joined(separator: ", ") + ". Change any of these and a new calibration is needed."
    }
}

struct SavedCalibrationsSection: View {
    let controller: StationController

    var body: some View {
        let mine = controller.levelCalibrations.filter { $0.conditions.receiverID == controller.receiver?.profile.id }
        Section("Saved for this receiver") {
            if mine.isEmpty {
                Text("None yet.")
                    .foregroundStyle(.secondary)
            }
            ForEach(mine) { calibration in
                HStack {
                    VStack(alignment: .leading) {
                        Text(calibration.tier.label)
                        Text(summary(calibration))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if calibration.id == controller.activeLevelCalibration?.id {
                        Text("In use")
                            .foregroundStyle(.green)
                    }
                    Button { controller.deleteLevelCalibration(id: calibration.id) } label: { Image(systemName: "trash") }
                }
            }
        }
    }

    private func summary(_ calibration: LevelCalibration) -> String {
        let gain = calibration.conditions.gainDB.map { String(format: "gain %.0f dB", $0) } ?? "gain ?"
        let input = calibration.conditions.inputName ?? "input ?"
        var parts: [String] = []
        if let unit = calibration.unitName { parts.append(unit) }
        parts.append(input)
        parts.append(gain)
        if let lna = calibration.conditions.driverOptions?[StationController.lnaStateOption] {
            parts.append(String(format: "LNA state %.0f", lna))
        }
        parts.append("\(calibration.fullScaleDBm.count) points")
        parts.append("±" + String(format: "%.1f", calibration.uncertaintyDB) + " dB")
        return parts.joined(separator: ", ")
    }
}

/// One editable row of numbers.
struct NumberRow: Identifiable {
    let id = UUID()
    var values: [Double]
}

/// A small table of numbers with column titles.
struct NumberTable: View {
    let columns: [String]
    @Binding var rows: [NumberRow]
    let defaults: [Double]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                ForEach(columns, id: \.self) { title in
                    Text(title)
                        .font(.caption)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                Spacer().frame(width: 24)
            }
            ForEach($rows) { $row in
                HStack {
                    ForEach(row.values.indices, id: \.self) { index in
                        TextField("", value: $row.values[index], format: .number)
                            .frame(maxWidth: .infinity)
                    }
                    Button { rows.removeAll { $0.id == row.id } } label: { Image(systemName: "minus.circle") }
                        .frame(width: 24)
                }
            }
            Button("Add Row") { rows.append(NumberRow(values: rows.last?.values ?? defaults)) }
        }
    }
}

struct DatasheetCalibrationSection: View {
    let controller: StationController
    @State private var rows = [NumberRow(values: [10, -150])]

    var body: some View {
        Section("Datasheet noise figure") {
            Text("Terminate the input in 50 ohms, read the noise floor in dBFS per hertz at each frequency, and the receiver's datasheet noise figure gives full scale. Rough: about 3 dB.")
                .font(.caption)
                .foregroundStyle(.secondary)
            NumberTable(columns: ["MHz", "Floor dBFS/Hz"], rows: $rows, defaults: [10, -150])
            Button("Save Calibration") { save() }
                .disabled(controller.calibrationConditions == nil)
        }
    }

    private func save() {
        guard let conditions = controller.calibrationConditions, let profile = controller.activeProfile else { return }
        let floors = rows.map { FrequencyPoint(frequencyHz: $0.values[0] * 1e6, value: $0.values[1]) }
        if let calibration = LevelCalibration.fromDatasheet(conditions: conditions, receiver: profile, floors: floors) {
            controller.saveLevelCalibration(calibration)
        } else {
            controller.errorMessage = "This receiver's profile has no noise figure table, so the datasheet method can't be used."
        }
    }
}

struct GeneratorCalibrationSection: View {
    let controller: StationController
    @State private var rows = [NumberRow(values: [10, -60, 0.5, -50, 0.6])]
    @State private var atAntenna = false

    var body: some View {
        Section("Signal generator") {
            Text("Feed a known level and read the tone's power. Generator accuracy is a standard uncertainty: a ±1 dB rating is about 0.6 dB.")
                .font(.caption)
                .foregroundStyle(.secondary)
            NumberTable(columns: ["MHz", "Generator dBm", "Cable loss dB", "Reading dBFS", "Accuracy dB"],
                        rows: $rows, defaults: [10, -60, 0.5, -50, 0.6])
            Toggle("Fed at the antenna end of the chain", isOn: $atAntenna)
                .help("On: the generator was connected where the antenna goes, so the chain is already included.")
            Button("Save Calibration") { save() }
                .disabled(controller.calibrationConditions == nil)
        }
    }

    private func save() {
        guard let conditions = controller.calibrationConditions else { return }
        let points = rows.map { row in
            SignalGeneratorPoint(frequencyHz: row.values[0] * 1e6, generatorDBm: row.values[1], cableLossDB: row.values[2],
                                 readingDBFS: row.values[3], generatorAccuracyDB: row.values[4])
        }
        let plane: ReferencePlane = atAntenna ? .antennaTerminals : .receiverInput
        if let calibration = LevelCalibration.fromSignalGenerator(conditions: conditions, points: points, referencePlane: plane) {
            controller.saveLevelCalibration(calibration)
        }
    }
}

struct NoiseSourceCalibrationSection: View {
    let controller: StationController
    @State private var rows = [NumberRow(values: [100, 15, -125, -140])]

    var body: some View {
        Section("Noise source (Y-factor)") {
            Text("Read the noise density with the source on and off. ENR comes from the source's calibration table.")
                .font(.caption)
                .foregroundStyle(.secondary)
            NumberTable(columns: ["MHz", "ENR dB", "On dBFS/Hz", "Off dBFS/Hz"], rows: $rows, defaults: [100, 15, -125, -140])
            Button("Save Calibration") { save() }
                .disabled(controller.calibrationConditions == nil)
        }
    }

    private func save() {
        guard let conditions = controller.calibrationConditions else { return }
        let points = rows.map { row in
            NoiseSourcePoint(frequencyHz: row.values[0] * 1e6, enrDB: row.values[1], onDBFSPerHz: row.values[2], offDBFSPerHz: row.values[3])
        }
        if let calibration = LevelCalibration.fromNoiseSource(conditions: conditions, points: points) {
            controller.saveLevelCalibration(calibration)
        } else {
            controller.errorMessage = "The source made no difference (on not above off), so no noise figure could be found."
        }
    }
}

struct NoiseCheckSection: View {
    let controller: StationController
    @State private var frequencyMHz = 7.0
    @State private var floor = -150.0

    var body: some View {
        Section("ITU-R P.372 sanity check") {
            Text("With the antenna connected, read the noise floor in a quiet stretch. A good calibration lands among the P.372 noise environments.")
                .font(.caption)
                .foregroundStyle(.secondary)
            NumberField(title: "Frequency", value: $frequencyMHz, unit: "MHz", markerScale: 1e6)
            NumberField(title: "Floor", value: $floor, unit: "dBFS/Hz")
            if let check = controller.radioNoiseCheck(floorDBFSPerHz: floor, atHz: frequencyMHz * 1e6) {
                LabeledContent("At the antenna", value: String(format: "%.1f dBm/Hz", check.measuredDBmPerHz))
                Text(check.explanation)
            } else {
                Text("Needs a level calibration for the current settings.")
                    .foregroundStyle(.secondary)
            }
        }
    }
}
#endif

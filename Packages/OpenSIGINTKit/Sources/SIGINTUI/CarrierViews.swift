// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(MetalKit) && canImport(SwiftUI)
import Charts
import SIGINTCore
import SIGINTDetect
import SIGINTDisplay
import SIGINTOperations
import SwiftUI

// MARK: Formatting

enum CarrierFormat {
    static func modulation(_ info: CarrierInfo?) -> String {
        guard let estimate = info?.estimate else { return "measuring…" }
        switch estimate.modulation {
        case .psk where estimate.order > 0:
            return ["", "", "BPSK", "", "QPSK", "", "", "", "8PSK"][min(estimate.order, 8)]
        case .fsk where estimate.order > 0: return "\(estimate.order)-FSK"
        default: return estimate.modulation.name
        }
    }

    static func symbolRate(_ info: CarrierInfo?) -> String {
        guard let rate = info?.estimate?.symbolRate else { return "" }
        return String(format: "%.0f Bd", rate.value)
    }

    static func user(_ info: CarrierInfo?) -> String {
        guard let user = info?.user else { return "" }
        if info?.confidence == .ambiguous, !(info?.alternatives.isEmpty ?? true) {
            return ([user] + (info?.alternatives ?? [])).joined(separator: " or ") + "?"
        }
        return user
    }

    static func status(_ carrier: TrackedCarrier, slot: CarrierSlot?) -> String {
        guard carrier.status == .returning, let slot else { return carrier.status.name }
        if let period = slot.period, let irregularity = slot.irregularity, irregularity < 0.3 {
            return "Returning, every ~\(HistoryFormat.seconds(period)) (\(slot.appearances)×)"
        }
        return "Returning (\(slot.appearances)×)"
    }

    static func color(_ status: CarrierStatus) -> Color {
        switch status {
        case .new: return .yellow
        case .returning: return .cyan
        case .changed: return .orange
        }
    }
}

/// A carrier's actions, for a context menu or a menu button.
struct CarrierActions: View {
    let controller: StationController
    let carrier: TrackedCarrier
    /// The Save Memory sheet opens in the main window, out of sight from
    /// another one.
    var isInMainWindow = true
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Listen") { controller.listen(to: carrier) }
        if isInMainWindow {
            SaveSignalAsMemoryButton(controller: controller, signal: carrier.frequency, estimate: controller.carrierInfo[carrier.id]?.estimate)
        }
        Button("Save I/Q and Waterfall Picture") { controller.saveCarrierData(carrier) }
            .disabled(controller.carrierInfo[carrier.id]?.saveRequested == true)
        Button("Analyze in Inspector") {
            if let id = controller.analyze(carrier) { openWindow(id: InspectorScene.windowID, value: id) }
        }
    }
}

// MARK: Sidebar rows

struct CarrierRow: View {
    let controller: StationController
    let carrier: TrackedCarrier

    var body: some View {
        let info = controller.carrierInfo[carrier.id]
        let isPicked = controller.selectedCarrier?.id == carrier.id
        HStack(alignment: .top, spacing: 6) {
            Button { controller.selectCarrier(isPicked ? nil : carrier) } label: { content(info) }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isPicked ? .isSelected : [])
                .accessibilityHint("Shows it in the details pane")
            Menu {
                CarrierActions(controller: controller, carrier: carrier)
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            #if os(macOS)
            .menuStyle(.borderlessButton)
            #endif
            .fixedSize()
            .accessibilityLabel("Carrier actions")
        }
        .padding(4)
        // An outline too, so the choice doesn't rest on the color.
        .background(RoundedRectangle(cornerRadius: 4).fill(Color.accentColor.opacity(isPicked ? 0.15 : 0)))
        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.accentColor.opacity(isPicked ? 1 : 0), lineWidth: 1.5))
        .contextMenu { CarrierActions(controller: controller, carrier: carrier) }
        .help(info?.estimate?.reason ?? "Measuring the modulation…")
    }

    private func content(_ info: CarrierInfo?) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Circle().fill(CarrierFormat.color(carrier.status)).frame(width: 8, height: 8).padding(.top, 4)
            VStack(alignment: .leading, spacing: 1) {
                HStack {
                    Text(FrequencyFormatting.string(hertz: carrier.centerFrequency, decimals: 3)).monospacedDigit()
                    Text(CarrierFormat.modulation(info))
                    if let user = info?.user { Text(user).foregroundStyle(.secondary) }
                }
                .font(.caption)
                // Two lines kept, so a row's height doesn't change as its
                // details update.
                Text(detail(info)).font(.caption2).foregroundStyle(.secondary)
                    .lineLimit(2, reservesSpace: true)
            }
            Spacer(minLength: 4)
        }
        .contentShape(Rectangle())
    }

    private func detail(_ info: CarrierInfo?) -> String {
        var parts = [FrequencyFormatting.string(hertz: carrier.bandwidth), String(format: "%+.0f dB", carrier.snrDB),
                     "on " + HistoryFormat.seconds(carrier.duration),
                     CarrierFormat.status(carrier, slot: controller.carrierSlots[carrier.slotID])]
        let rate = CarrierFormat.symbolRate(info)
        if !rate.isEmpty { parts.insert(rate, at: 1) }
        if info?.saved != nil { parts.append("saved") }
        if controller.interference.ownCarriers.contains(carrier.id) { parts.append("receiver's own") }
        return parts.joined(separator: ", ")
    }
}

// MARK: Settings

/// How carriers are found, remembered and saved. Opened from the gear in
/// the Carriers list.
struct InventorySettingsView: View {
    @Bindable var controller: StationController

    private static let forgetChoices: [(String, Double)] = [("10 minutes", 600), ("1 hour", 3_600), ("6 hours", 21_600),
                                                             ("1 day", 86_400), ("1 week", 604_800), ("Never", 0)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Toggle("Track carriers", isOn: $controller.historySettings.inventoryEnabled)
                    .font(.headline)
                    .help("Lists every carrier on the band, measures it and keeps the carrier log. Off: no processing time.")
                Group {
                    NumberSlider(title: "Above floor", value: floatBinding(\.thresholdDB), range: 3 ... 30, step: 1, unit: "dB",
                                 help: "How far above the local noise floor a carrier must stand. Lower finds weak signals but lists noise.")
                    NumberSlider(title: "On at least", value: $controller.historySettings.carrierSettings.minimumOnSeconds,
                                 range: 0.2 ... 30, step: 0.1, unit: "s", decimals: 1,
                                 help: "Shorter catches brief bursts; longer ignores blips and lists only steady signals.")
                    NumberSlider(title: "Gone after", value: $controller.historySettings.carrierSettings.offSeconds,
                                 range: 0.5 ... 120, step: 0.5, unit: "s", decimals: 1,
                                 help: "A carrier down for less than this is the same transmission (keying, fading). Longer joins bursts into one.")
                    NumberSlider(title: "Narrowest", value: widthKHz, range: 0 ... 50, step: 0.5, unit: "kHz", decimals: 1,
                                 help: "Ignores carriers narrower than this. 0 lists any width.")
                    Picker("Forget a slot after", selection: $controller.historySettings.carrierSettings.forgetAfterSeconds) {
                        ForEach(Self.forgetChoices, id: \.1) { choice in Text(choice.0).tag(choice.1) }
                    }
                    .help("A carrier back in a slot within this time is Returning; after it, New again.")
                    HStack {
                        Text("Slots and users are remembered between launches, per receiver.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Forget All") { controller.forgetCarrierMemory() }
                            .help("Forgets every remembered slot and user name of this receiver. The carrier log is kept.")
                    }
                }
                .disabled(!controller.historySettings.inventoryEnabled)
                AreaResetButton(controller: controller, area: .carriers, title: "Reset Tracking to Defaults")
                Divider()
                Text("Save data automatically").font(.headline)
                Text("Carriers that match a rule get their raw I/Q (narrowed to the carrier) and a waterfall picture saved. The log is always kept.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ForEach($controller.historySettings.carrierSaveRules) { $rule in
                    SaveRuleEditor(rule: $rule) {
                        controller.historySettings.carrierSaveRules.removeAll { $0.id == rule.id }
                    }
                }
                Button("Add Rule") { controller.historySettings.carrierSaveRules.append(CarrierSaveRule()) }
                #if os(macOS)
                HStack {
                    Text("Uses up to " + StationController.carrierLimitText(controller.historySettings.carrierStorageLimitMB))
                    Spacer()
                    OpenSettingsButton(controller: controller, title: "Change…", tab: .files)
                }
                .help("Past the limit, the oldest files are deleted.")
                #else
                NumberSlider(title: "Disk limit", value: $controller.historySettings.carrierStorageLimitMB, range: 100 ... 50_000,
                             step: 100, logarithmic: true, unit: "MB",
                             help: "Most disk saved carrier data may take. Past it, the oldest files are deleted.")
                #endif
                Text("\(controller.carrierSaveCount) saved this session, in Recordings/Carriers.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(14)
        }
        .frame(width: 400, height: 560)
    }

    private func floatBinding(_ path: WritableKeyPath<CarrierSettings, Float>) -> Binding<Double> {
        Binding(get: { Double(controller.historySettings.carrierSettings[keyPath: path]) },
                set: { controller.historySettings.carrierSettings[keyPath: path] = Float($0) })
    }

    private var widthKHz: Binding<Double> {
        Binding(get: { controller.historySettings.carrierSettings.minimumBandwidthHz / 1_000 },
                set: { controller.historySettings.carrierSettings.minimumBandwidthHz = $0 * 1_000 })
    }
}

/// One automatic-save rule.
struct SaveRuleEditor: View {
    @Binding var rule: CarrierSaveRule
    let remove: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Toggle("", isOn: $rule.enabled).labelsHidden()
                TextField("Name", text: $rule.name).textFieldStyle(.roundedBorder)
                Button(action: remove) { Image(systemName: "minus.circle") }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Remove rule")
            }
            CarrierCriteriaFields(criteria: $rule.criteria)
            HStack {
                Toggle("I/Q", isOn: $rule.saveIQ)
                Toggle("Waterfall picture", isOn: $rule.saveImage)
            }
            .font(.caption)
        }
        .padding(6)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.08)))
    }
}

/// A number field that may be empty (no limit).
struct OptionalNumberField: View {
    let title: String
    @Binding var value: Double?
    let scale: Double

    var body: some View {
        TextField(title, value: Binding(get: { value.map { $0 / scale } }, set: { value = $0.map { $0 * scale } }),
                  format: .number.precision(.fractionLength(0 ... 6)))
            .textFieldStyle(.roundedBorder)
            .font(.caption)
            .help("\(title); leave empty for no limit")
    }
}

// MARK: Window: carriers table

/// One row of the carrier table, with every column as a sortable value.
struct CarrierTableRow: Identifiable {
    var id: Int
    var carrier: TrackedCarrier
    var frequency: Double
    var bandwidth: Double
    var modulation: String
    var symbolRate: Double
    var user: String
    var status: String
    var snr: Double
    var duration: Double
    var period: Double

    @MainActor
    init(_ carrier: TrackedCarrier, controller: StationController) {
        let info = controller.carrierInfo[carrier.id]
        let slot = controller.carrierSlots[carrier.slotID]
        id = carrier.id
        self.carrier = carrier
        frequency = carrier.centerFrequency
        bandwidth = carrier.bandwidth
        modulation = CarrierFormat.modulation(info)
        symbolRate = info?.estimate?.symbolRate?.value ?? 0
        user = CarrierFormat.user(info)
        status = CarrierFormat.status(carrier, slot: slot)
            + (controller.interference.ownCarriers.contains(carrier.id) ? ", receiver's own" : "")
        snr = Double(carrier.snrDB)
        duration = carrier.duration
        period = slot?.period ?? 0
    }
}

struct CarrierTable: View {
    let controller: StationController
    @State private var sortOrder = [KeyPathComparator(\CarrierTableRow.frequency)]
    @State private var selection: CarrierTableRow.ID?

    var body: some View {
        let rows = controller.interference.ungrouped(controller.carriers).map { CarrierTableRow($0, controller: controller) }.sorted(using: sortOrder)
        Table(rows, selection: $selection, sortOrder: $sortOrder) {
            TableColumn("Frequency", value: \.frequency) { row in
                HStack(spacing: 4) {
                    Circle().fill(CarrierFormat.color(row.carrier.status)).frame(width: 7, height: 7)
                    Text(FrequencyFormatting.string(hertz: row.frequency, decimals: 3)).monospacedDigit()
                }
            }
            .width(min: 100, ideal: 120)
            TableColumn("Width", value: \.bandwidth) { row in
                Text(FrequencyFormatting.string(hertz: row.bandwidth)).monospacedDigit()
            }
            .width(min: 60, ideal: 80)
            TableColumn("Modulation", value: \.modulation)
                .width(min: 70, ideal: 90)
            TableColumn("Rate", value: \.symbolRate) { row in
                Text(row.symbolRate > 0 ? String(format: "%.0f Bd", row.symbolRate) : "").monospacedDigit()
            }
            .width(min: 50, ideal: 65)
            TableColumn("User", value: \.user)
                .width(min: 40, ideal: 60)
            TableColumn("Status", value: \.status)
                .width(min: 80, ideal: 170)
            TableColumn("SNR", value: \.snr) { row in
                Text(String(format: "%.0f dB", row.snr)).monospacedDigit()
            }
            .width(min: 45, ideal: 55)
            TableColumn("On for", value: \.duration) { row in
                Text(HistoryFormat.seconds(row.duration)).monospacedDigit()
            }
            .width(min: 55, ideal: 70)
        }
        .contextMenu(forSelectionType: CarrierTableRow.ID.self) { ids in
            if let id = ids.first, let carrier = controller.carriers.first(where: { $0.id == id }) {
                CarrierActions(controller: controller, carrier: carrier, isInMainWindow: false)
            }
        }
    }
}

// MARK: Window: history and counts

/// Queries over the carrier log: how many carriers of a kind were active,
/// came on or went off in each window.
struct CarrierHistoryView: View {
    let controller: StationController
    @State private var modulations: Set<ModulationClass> = []
    @State private var statuses: Set<CarrierStatus> = []
    @State private var lowerMHz: Double?
    @State private var upperMHz: Double?
    @State private var span: Double = 3_600
    @State private var window: Double = 600
    @State private var counts: [CarrierWindowCount] = []

    private static let spans: [(String, Double)] = [("Last 10 minutes", 600), ("Last hour", 3_600), ("Last 6 hours", 21_600),
                                                     ("Last day", 86_400), ("Last week", 604_800)]
    private static let windows: [(String, Double)] = [("1 minute", 60), ("10 minutes", 600), ("1 hour", 3_600),
                                                       ("1 day", 86_400)]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Menu(modulations.isEmpty ? "Any modulation" : modulations.map(\.name).sorted().joined(separator: ", ")) {
                    ForEach(ModulationClass.allCases, id: \.self) { m in
                        Toggle(m.name, isOn: Binding(get: { modulations.contains(m) },
                                                     set: { if $0 { modulations.insert(m) } else { modulations.remove(m) } }))
                    }
                }
                Menu(statuses.isEmpty ? "Any status" : statuses.map(\.name).sorted().joined(separator: ", ")) {
                    ForEach(CarrierStatus.allCases, id: \.self) { s in
                        Toggle(s.name, isOn: Binding(get: { statuses.contains(s) },
                                                     set: { if $0 { statuses.insert(s) } else { statuses.remove(s) } }))
                    }
                }
                TextField("From MHz", value: $lowerMHz, format: .number.precision(.fractionLength(0 ... 6)))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 90)
                TextField("To MHz", value: $upperMHz, format: .number.precision(.fractionLength(0 ... 6)))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 90)
                MarkerRangeMenu { lower, upper in
                    if let lower { lowerMHz = lower / 1e6 }
                    if let upper { upperMHz = upper / 1e6 }
                }
            }
            HStack {
                Picker("Span", selection: $span) {
                    ForEach(Self.spans, id: \.1) { Text($0.0).tag($0.1) }
                }
                .fixedSize()
                Picker("Per", selection: $window) {
                    ForEach(Self.windows.filter { $0.1 < span }, id: \.1) { Text($0.0).tag($0.1) }
                }
                .fixedSize()
                Button("Refresh") { refresh() }
            }
            Text(summary).font(.callout)
            Chart(counts) { count in
                BarMark(x: .value("Time", Date(timeIntervalSinceReferenceDate: count.start)), y: .value("Active", count.active))
                    .foregroundStyle(by: .value("Count", "Active"))
                LineMark(x: .value("Time", Date(timeIntervalSinceReferenceDate: count.start)), y: .value("On", count.turnedOn))
                    .foregroundStyle(by: .value("Count", "Came on"))
                LineMark(x: .value("Time", Date(timeIntervalSinceReferenceDate: count.start)), y: .value("Off", count.turnedOff))
                    .foregroundStyle(by: .value("Count", "Went off"))
            }
            .frame(minHeight: 180)
            Text("Sweeps are counted when measured with Track Sweep. The log is kept in Application Support/open-SIGINT-station/Inventory.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(10)
        .onAppear { refresh() }
        .onChange(of: span) { if window >= span { window = Self.windows.last { $0.1 < span }?.1 ?? 60 }; refresh() }
        .onChange(of: window) { refresh() }
        .onChange(of: modulations) { refresh() }
        .onChange(of: statuses) { refresh() }
    }

    private var query: CarrierQuery {
        var range: ClosedRange<Double>?
        if let lowerMHz, let upperMHz, upperMHz > lowerMHz { range = (lowerMHz * 1e6) ... (upperMHz * 1e6) }
        return CarrierQuery(frequency: range, modulations: modulations, statuses: statuses)
    }

    private var summary: String {
        let on = counts.reduce(0) { $0 + $1.turnedOn }
        let off = counts.reduce(0) { $0 + $1.turnedOff }
        let peak = counts.map(\.active).max() ?? 0
        let sweeps = counts.reduce(0) { $0 + $1.sweeps }
        return "\(on) came on, \(off) went off, at most \(peak) active in one window, \(sweeps) sweeps."
    }

    private func refresh() {
        counts = controller.carrierCounts(query: query, span: span, window: window)
    }
}
#endif

// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(MetalKit) && canImport(SwiftUI)
import SIGINTCore
import SIGINTDetect
import SIGINTDisplay
import SIGINTOperations
import SwiftUI
#if os(macOS)
import AppKit
#endif

// MARK: Menu

/// The Monitor menu's items: the switches, the window and the reports.
public struct MonitorMenuItems: View {
    let controller: StationController
    @Environment(\.openWindow) private var openWindow

    public init(controller: StationController) { self.controller = controller }

    public var body: some View {
        Toggle("Unattended Monitoring", isOn: binding(\.enabled))
            .help("Runs the schedules, fires the alert rules and writes the daily summary.")
        Toggle("Alerts", isOn: binding(\.alertsEnabled))
            .disabled(!controller.monitorSettings.enabled)
        Divider()
        Button("Monitoring Window…") { openWindow(id: MonitorWindow.windowID) }
            .keyboardShortcut("m", modifiers: [.command, .shift])
        Button("Write Summary of the Last 24 Hours") { controller.writeSummaryNow(hours: 24) }
        #if os(macOS)
        Button("Show Reports in Finder") { MonitorWindow.reveal(controller.lastSummaryURL ?? controller.reportsDirectory) }
        #endif
        Divider()
        Button("End Running Sessions") { controller.monitoring.endAllSessions() }
            .disabled(controller.monitorSessions.isEmpty)
    }

    private func binding(_ path: WritableKeyPath<MonitorSettings, Bool>) -> Binding<Bool> {
        let controller = controller
        return Binding(
            get: { controller.monitorSettings[keyPath: path] },
            set: { controller.monitorSettings[keyPath: path] = $0 }
        )
    }
}

/// Adds the Monitor menu to the menu bar.
public struct MonitorCommands: Commands {
    let controller: StationController

    public init(controller: StationController) { self.controller = controller }

    public var body: some Commands {
        CommandMenu("Monitor") {
            MonitorMenuItems(controller: controller)
        }
    }
}

// MARK: Window

/// Schedules, alert rules, the alert list and the reports.
struct MonitorWindow: View {
    static let windowID = "monitoring"

    @Bindable var controller: StationController
    @State private var tab = Tab.schedules

    enum Tab: String, CaseIterable, Identifiable {
        case schedules, rules, alerts, reports
        var id: String { rawValue }
        var name: String {
            switch self {
            case .schedules: return "Schedules"
            case .rules: return "Alert Rules"
            case .alerts: return "Alerts"
            case .reports: return "Reports and Power"
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            MonitorStatusBar(controller: controller)
                .padding(10)
            Picker("", selection: $tab) {
                ForEach(Tab.allCases) { t in Text(t.name).tag(t) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 10)
            Divider().padding(.top, 8)
            switch tab {
            case .schedules: ScheduleList(controller: controller)
            case .rules: AlertRuleList(controller: controller)
            case .alerts: AlertLogView(controller: controller)
            case .reports: MonitorReportsView(controller: controller)
            }
        }
        .navigationTitle("Monitoring")
    }

    #if os(macOS)
    static func reveal(_ url: URL) {
        try? FileManager.default.createDirectory(at: url.hasDirectoryPath ? url : url.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
    #endif
}

/// The window as a scene, for the app to add.
public struct MonitorScene: Scene {
    let controller: StationController

    public init(controller: StationController) { self.controller = controller }

    public var body: some Scene {
        WindowGroup("Monitoring", id: MonitorWindow.windowID) {
            MonitorWindow(controller: controller)
                .secondaryWindow()
                .environment(controller)
                #if os(macOS)
                .frame(minWidth: 620, minHeight: 420)
                #endif
        }
        #if os(macOS)
        .defaultSize(width: 760, height: 620)
        #endif
    }
}

/// On or off, sessions running now and the next run.
struct MonitorStatusBar: View {
    @Bindable var controller: StationController

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Toggle("Unattended monitoring", isOn: $controller.monitorSettings.enabled)
                    .toggleStyle(.switch)
                    .font(.headline)
                    .help("Off: no schedule runs and no alert fires. The carrier log is kept either way.")
                Spacer()
                Toggle("Alerts", isOn: $controller.monitorSettings.alertsEnabled)
                    .toggleStyle(.switch)
                    .disabled(!controller.monitorSettings.enabled)
                    .help("Pauses every alert rule without turning the schedules off.")
            }
            ForEach(controller.monitorSessions) { session in
                HStack {
                    Image(systemName: session.recording == nil ? "dot.radiowaves.left.and.right" : "record.circle")
                        .foregroundStyle(.red)
                    Text("\(session.name): \(session.action.name) until \(Self.time(session.occurrence.end))")
                    Spacer()
                    Button("End Now") { controller.monitoring.endSession(session, reason: "stopped by hand") }
                        .help("Ends the session now and writes its summary.")
                }
                .font(.callout)
            }
            if controller.monitorSessions.isEmpty {
                Text(nextText).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var nextText: String {
        guard controller.monitorSettings.enabled else { return "Monitoring is off." }
        guard let next = controller.monitoring.nextScheduledRun else { return "No session is scheduled." }
        return "Next: \(next.schedule.name), \(Self.dayTime(next.occurrence.start))."
    }

    static func time(_ date: Date) -> String {
        let f = DateFormatter()
        f.timeStyle = .short
        return f.string(from: date)
    }

    static func dayTime(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        f.doesRelativeDateFormatting = true
        return f.string(from: date)
    }
}

// MARK: Schedules

struct ScheduleList: View {
    @Bindable var controller: StationController

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text("Sessions run at set times while monitoring is on. Each can retune, record, survey or scan, and writes a summary when it ends.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ForEach($controller.monitorSettings.schedules) { $schedule in
                    ScheduleEditor(schedule: $schedule, controller: controller) {
                        controller.monitorSettings.schedules.removeAll { $0.id == schedule.id }
                    }
                }
                Button("Add Session") {
                    var schedule = MonitorSchedule()
                    schedule.centerFrequencyHz = controller.displayedSettings?.centerFrequencyHz
                    controller.monitorSettings.schedules.append(schedule)
                }
                .help("Adds a daily session at the current tuning; change its time and action below.")
            }
            .padding(12)
        }
    }
}

struct ScheduleEditor: View {
    @Binding var schedule: MonitorSchedule
    let controller: StationController
    let remove: () -> Void

    private static let weekdayLetters = ["S", "M", "T", "W", "T", "F", "S"]
    private static let durations: [(String, Double)] = [("5 min", 5), ("15 min", 15), ("30 min", 30), ("1 h", 60), ("2 h", 120),
                                                         ("4 h", 240), ("8 h", 480), ("12 h", 720), ("24 h", 1_440)]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                OnOffSwitch(isOn: $schedule.enabled, help: "Turns this session on or off. It runs only while unattended monitoring is on.")
                TextField("Name", text: $schedule.name).textFieldStyle(.roundedBorder)
                Picker("", selection: $schedule.action) {
                    ForEach(MonitorAction.allCases) { a in Text(a.name).tag(a) }
                }
                .labelsHidden()
                .frame(width: 100)
                .help(schedule.action.help)
                Button("Run Now") { controller.monitoring.runScheduleNow(schedule) }
                    .disabled(!controller.monitorSettings.enabled)
                    .help("Starts this session now for its usual length, to try it out. Needs monitoring on.")
                Button(action: remove) { Image(systemName: "minus.circle") }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Remove session")
            }
            Group {
            HStack(spacing: 8) {
                Toggle("Once", isOn: oneOff).help("Runs one time at a set date instead of every day.")
                if schedule.date != nil {
                    DatePicker("", selection: dateBinding, displayedComponents: [.date, .hourAndMinute]).labelsHidden()
                } else {
                    DatePicker("", selection: timeBinding, displayedComponents: .hourAndMinute).labelsHidden()
                        .help("Local start time.")
                    HStack(spacing: 2) {
                        ForEach(1 ... 7, id: \.self) { day in
                            Toggle(Self.weekdayLetters[day - 1], isOn: weekday(day))
                                .toggleStyle(.button)
                                .controlSize(.small)
                        }
                    }
                    .help("Days it runs; none selected means every day.")
                }
                Picker("for", selection: $schedule.durationMinutes) {
                    ForEach(Self.durations, id: \.1) { d in Text(d.0).tag(d.1) }
                    if !Self.durations.contains(where: { $0.1 == schedule.durationMinutes }) {
                        Text(MonitorFormat.duration(schedule.duration)).tag(schedule.durationMinutes)
                    }
                }
                .frame(width: 120)
            }
            .font(.caption)
            HStack {
                if schedule.action == .scan {
                    OptionalNumberField(title: "Scan from MHz", value: $schedule.scanLowerHz, scale: 1e6)
                    OptionalNumberField(title: "to MHz", value: $schedule.scanUpperHz, scale: 1e6)
                    MarkerRangeMenu { lower, upper in
                        if let lower { schedule.scanLowerHz = lower }
                        if let upper { schedule.scanUpperHz = upper }
                    }
                    Text("Empty: the Scan window's plan").font(.caption2).foregroundStyle(.secondary)
                } else {
                    OptionalNumberField(title: "Tune to MHz", value: $schedule.centerFrequencyHz, scale: 1e6)
                    MarkerFrequencyMenu { schedule.centerFrequencyHz = $0 }
                    Toggle("Tune back after", isOn: $schedule.returnAfter)
                        .disabled(schedule.centerFrequencyHz == nil)
                        .help("Returns to where the receiver was tuned when the session ends.")
                }
                Toggle("Summary at end", isOn: $schedule.summaryAtEnd)
                    .help("Writes a report of the session to Recordings/Reports when it ends.")
            }
            .font(.caption)
            Text(schedule.summary).font(.caption2).foregroundStyle(.secondary)
            }
            .opacity(schedule.enabled ? 1 : 0.45)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.08)))
    }

    private var oneOff: Binding<Bool> {
        Binding(get: { schedule.date != nil },
                set: { schedule.date = $0 ? Date().addingTimeInterval(3_600) : nil })
    }

    private var dateBinding: Binding<Date> {
        Binding(get: { schedule.date ?? Date() }, set: { schedule.date = $0 })
    }

    private var timeBinding: Binding<Date> {
        Binding(
            get: {
                Calendar.current.date(bySettingHour: schedule.hour, minute: schedule.minute, second: 0, of: Date()) ?? Date()
            },
            set: { date in
                let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
                schedule.hour = parts.hour ?? 0
                schedule.minute = parts.minute ?? 0
            })
    }

    private func weekday(_ day: Int) -> Binding<Bool> {
        Binding(get: { schedule.weekdays.contains(day) },
                set: { on in
                    if on { schedule.weekdays.insert(day) } else { schedule.weekdays.remove(day) }
                })
    }
}

// MARK: Alert rules

struct AlertRuleList: View {
    @Bindable var controller: StationController

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text("Every alert is logged and listed. Rules can also post a notification, play a sound and save the carrier's data.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ForEach($controller.monitorSettings.rules) { $rule in
                    AlertRuleEditor(rule: $rule) {
                        controller.monitorSettings.rules.removeAll { $0.id == rule.id }
                    }
                }
                HStack {
                    Menu("Add Rule") {
                        ForEach(AlertKind.allCases) { kind in
                            Button(kind.name) {
                                controller.monitorSettings.rules.append(AlertRule(name: kind.name, kind: kind))
                            }
                        }
                        Divider()
                        ForEach(AlertRule.examples) { example in
                            Button("Example: \(example.name)") {
                                var copy = example
                                copy.id = UUID()
                                controller.monitorSettings.rules.append(copy)
                            }
                        }
                    }
                    .fixedSize()
                    Button("Send Test Notification") { controller.sendTestNotification() }
                        .help("Posts a sample notification, so macOS asks for permission now rather than at the first alert.")
                }
                if let problem = controller.notificationPermission.problem {
                    HStack(alignment: .firstTextBaseline) {
                        Label(problem, systemImage: "bell.slash")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        #if os(macOS)
                        if controller.notificationPermission != .unavailable {
                            Button("Open Notification Settings") { openNotificationSettings() }
                                .controlSize(.small)
                        }
                        #endif
                    }
                }
            }
            .padding(12)
        }
    }
}

#if os(macOS)
/// Opens System Settings at Notifications, where the app's own entry is.
@MainActor
func openNotificationSettings() {
    let id = Bundle.main.bundleIdentifier ?? ""
    let urls = ["x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(id)",
                "x-apple.systempreferences:com.apple.preference.notifications"]
    for string in urls {
        if let url = URL(string: string), NSWorkspace.shared.open(url) { return }
    }
}
#endif

/// A labelled on/off switch for a schedule or rule card, so it reads as
/// "this is on" rather than an unlabelled checkbox.
struct OnOffSwitch: View {
    @Binding var isOn: Bool
    let help: String

    var body: some View {
        Toggle(isOn: $isOn) {
            Text(isOn ? "On" : "Off")
                .monospacedDigit()
                .frame(minWidth: 24, alignment: .trailing)
                .foregroundStyle(isOn ? .primary : .secondary)
        }
        .toggleStyle(.switch)
        .controlSize(.small)
        .fixedSize()
        .help(help)
        .accessibilityLabel(isOn ? "On" : "Off")
    }
}

struct AlertRuleEditor: View {
    @Binding var rule: AlertRule
    let remove: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                OnOffSwitch(isOn: $rule.enabled, help: "Turns this alert rule on or off.")
                TextField("Name", text: $rule.name).textFieldStyle(.roundedBorder)
                Picker("", selection: $rule.kind) {
                    ForEach(AlertKind.allCases) { k in Text(k.name).tag(k) }
                }
                .labelsHidden()
                .frame(width: 190)
                Button(action: remove) { Image(systemName: "minus.circle") }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Remove rule")
            }
            Group {
            switch rule.kind {
            case .carrierAppeared:
                CarrierCriteriaFields(criteria: $rule.criteria, showMinimums: true)
            case .slotMissed:
                HStack {
                    OptionalNumberField(title: "From MHz", value: $rule.criteria.lowerFrequencyHz, scale: 1e6)
                    OptionalNumberField(title: "To MHz", value: $rule.criteria.upperFrequencyHz, scale: 1e6)
                    MarkerRangeMenu { lower, upper in
                        if let lower { rule.criteria.lowerFrequencyHz = lower }
                        if let upper { rule.criteria.upperFrequencyHz = upper }
                    }
                }
                Text("Watches carriers that come back at a steady period (beacons). One more than half a period late counts as missed.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            case .noiseFloorRise:
                HStack {
                    OptionalNumberField(title: "From MHz", value: $rule.criteria.lowerFrequencyHz, scale: 1e6)
                        .help("The band whose floor is watched; leave empty for the whole span.")
                    OptionalNumberField(title: "To MHz", value: $rule.criteria.upperFrequencyHz, scale: 1e6)
                        .help("The band whose floor is watched; leave empty for the whole span.")
                    MarkerRangeMenu { lower, upper in
                        if let lower { rule.criteria.lowerFrequencyHz = lower }
                        if let upper { rule.criteria.upperFrequencyHz = upper }
                    }
                }
                NumberSlider(title: "Rise", value: $rule.riseDB, range: 1 ... 30, step: 0.5, unit: "dB", decimals: 1,
                             help: "How far above the baseline the floor must rise.")
                NumberSlider(title: "Lasting", value: $rule.holdSeconds, range: 5 ... 1_800, step: 5, logarithmic: true, unit: "s",
                             decimals: 0, help: "How long the rise must last, so short impulses do not alert.")
                NumberSlider(title: "Baseline over", value: $rule.baselineSeconds, range: 60 ... 7_200, step: 60, logarithmic: true,
                             unit: "s", decimals: 0, help: "How long the baseline averages. A rise that stays this long becomes the new baseline.")
            }
            HStack {
                Toggle("Notify", isOn: $rule.notify).help("Posts a macOS notification.")
                Toggle("Sound", isOn: $rule.playSound).disabled(!rule.notify)
                if rule.kind == .carrierAppeared {
                    Toggle("Save I/Q and picture", isOn: $rule.saveData)
                        .help("Also saves the carrier's raw I/Q and a waterfall picture, like a save rule.")
                }
                Toggle("Only in sessions", isOn: $rule.onlyDuringSessions)
                    .help("Fires only while a scheduled session runs.")
            }
            .font(.caption)
            NumberSlider(title: "Quiet for", value: $rule.cooldownSeconds, range: 1 ... 86_400, logarithmic: true,
                         unit: "s", decimals: 0, help: "After an alert, this rule stays quiet this long.")
            Text(rule.summary).font(.caption2).foregroundStyle(.secondary)
            }
            .opacity(rule.enabled ? 1 : 0.45)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.08)))
    }
}

/// The carrier criteria fields, shared by the save rules and alert rules.
struct CarrierCriteriaFields: View {
    @Binding var criteria: CarrierCriteria
    /// Show the minimum width and SNR (the save rules do not have them).
    var showMinimums = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Menu(modulationTitle) {
                    ForEach(ModulationClass.allCases, id: \.self) { m in
                        Toggle(m.name, isOn: modulation(m))
                    }
                }
                Menu(statusTitle) {
                    ForEach(CarrierStatus.allCases, id: \.self) { s in
                        Toggle(s.name, isOn: status(s))
                    }
                }
            }
            .font(.caption)
            HStack {
                OptionalNumberField(title: "From MHz", value: $criteria.lowerFrequencyHz, scale: 1e6)
                OptionalNumberField(title: "To MHz", value: $criteria.upperFrequencyHz, scale: 1e6)
                MarkerRangeMenu { lower, upper in
                    if let lower { criteria.lowerFrequencyHz = lower }
                    if let upper { criteria.upperFrequencyHz = upper }
                }
                OptionalNumberField(title: "Max kHz", value: $criteria.maximumBandwidthHz, scale: 1e3)
                if showMinimums {
                    OptionalNumberField(title: "Min kHz", value: $criteria.minimumBandwidthHz, scale: 1e3)
                    OptionalNumberField(title: "Min SNR dB", value: $criteria.minimumSNRdB, scale: 1)
                }
            }
        }
    }

    private var modulationTitle: String {
        criteria.modulations.isEmpty ? "Any modulation" : criteria.modulations.map(\.name).sorted().joined(separator: ", ")
    }

    private var statusTitle: String {
        criteria.statuses.isEmpty ? "Any status" : criteria.statuses.map(\.name).sorted().joined(separator: ", ")
    }

    private func modulation(_ m: ModulationClass) -> Binding<Bool> {
        Binding(get: { criteria.modulations.contains(m) },
                set: { on in
                    if on { criteria.modulations.insert(m) } else { criteria.modulations.remove(m) }
                })
    }

    private func status(_ s: CarrierStatus) -> Binding<Bool> {
        Binding(get: { criteria.statuses.contains(s) },
                set: { on in
                    if on { criteria.statuses.insert(s) } else { criteria.statuses.remove(s) }
                })
    }
}

// MARK: Alert list

struct AlertLogView: View {
    let controller: StationController

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("\(controller.monitorAlerts.count) alerts since launch; all are kept in the alert log.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Clear List") { controller.monitoring.clearAlertList() }
                    .disabled(controller.monitorAlerts.isEmpty)
                    .help("Clears this list. The alert log on disk keeps them for the summaries.")
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)
            List(Array(controller.monitorAlerts.reversed())) { alert in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(MonitorStatusBar.dayTime(Date(timeIntervalSinceReferenceDate: alert.time)))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Text(alert.ruleName).font(.caption.bold())
                    }
                    Text(alert.message).font(.callout)
                }
                .contextMenu {
                    if let frequency = alert.frequency {
                        Button("Tune Here") { controller.tune(to: frequency) }
                    }
                }
            }
        }
    }
}

// MARK: Reports and power

struct MonitorReportsView: View {
    @Bindable var controller: StationController

    var body: some View {
        Form {
            Section("Daily summary") {
                Toggle("Write a daily summary", isOn: $controller.monitorSettings.dailySummary)
                    .help("Once a day: the last 24 hours of the carrier log, noise floor, occupancy and alerts, as Markdown.")
                Picker("At", selection: $controller.monitorSettings.dailySummaryHour) {
                    ForEach(0 ..< 24, id: \.self) { h in Text(String(format: "%02d:05", h)).tag(h) }
                }
                .disabled(!controller.monitorSettings.dailySummary)
                .help("Local time. If the Mac is asleep then, the summary is written when monitoring next runs that day.")
                HStack {
                    Button("Write Summary of the Last 24 Hours") { controller.writeSummaryNow(hours: 24) }
                    Button("Last Hour") { controller.writeSummaryNow(hours: 1) }
                    #if os(macOS)
                    Button("Show in Finder") { MonitorWindow.reveal(controller.lastSummaryURL ?? controller.reportsDirectory) }
                    #endif
                }
                if let url = controller.lastSummaryURL {
                    Text("Last: \(url.lastPathComponent)").font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("Unattended runs") {
                Toggle("Open the last receiver for a session", isOn: $controller.monitorSettings.openReceiverForSessions)
                    .help("When a session starts with no receiver open, opens the one used last (and closes it again at the end).")
                Picker("Keep the Mac awake", selection: $controller.monitorSettings.wakePolicy) {
                    ForEach(MonitorWakePolicy.allCases) { p in Text(p.name).tag(p) }
                }
                .help("Stops idle sleep. It cannot stop sleep when the lid closes without an external display.")
                Toggle("Keep awake whenever streaming", isOn: $controller.keepAwakeWhileStreaming)
                    .help("The station's own setting: no idle sleep while a receiver streams, monitoring or not.")
                Text("A Mac asleep at a session's start misses it. To wake it for early sessions, schedule a wake in System Settings or with `pmset repeat wake`. After sleep, the receiver is reopened automatically.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}
#endif

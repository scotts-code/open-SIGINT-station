// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(MetalKit) && canImport(SwiftUI)
import SIGINTDisplay
import SIGINTPropagation
import SwiftUI

// MARK: Colors and formatting

enum PropagationStyle {
    /// Kp colors: green quiet, yellow active, orange G1-G2, red G3 and up.
    static func color(kp: Double) -> Color {
        let reading = KpReading(time: Date(), kp: kp, estimated: false)
        switch reading.stormLevel ?? 0 {
        case 3...: return Color.red
        case 1...: return Color.orange
        default: return reading.level >= 4 ? Color.yellow : Color.green
        }
    }

    static func color(_ level: PropagationNote.Level) -> Color {
        switch level {
        case .warning: return Color.orange
        case .notice: return Color.yellow
        case .info: return Color.secondary
        }
    }

    static let flareColor = Color(red: 1, green: 0.85, blue: 0.2)

    static let utcClock: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "MMM d HH:mm 'UTC'"
        return f
    }()

    static func age(_ date: Date?, now: Date = Date()) -> String {
        guard let date else { return "never" }
        let minutes = Int(now.timeIntervalSince(date) / 60)
        if minutes < 1 { return "just now" }
        if minutes < 120 { return "\(minutes) min ago" }
        return "\(minutes / 60) h ago"
    }
}

// MARK: Menu

/// The Propagation menu's items, shared by the menu bar and the sidebar.
public struct PropagationMenuItems: View {
    let controller: StationController
    @Environment(\.openWindow) private var openWindow

    public init(controller: StationController) { self.controller = controller }

    public var body: some View {
        let propagation = controller.propagation
        Toggle("Fetch Propagation Data", isOn: Binding(get: { propagation.settings.enabled },
                                                      set: { propagation.settings.enabled = $0 }))
        Button("Refresh Now") { propagation.refreshNow() }
            .disabled(!propagation.settings.enabled)
        Divider()
        Toggle("Show on Timeline", isOn: Binding(get: { propagation.settings.showOnTimeline },
                                                set: { propagation.settings.showOnTimeline = $0 }))
        Toggle("Log Flares and Storms", isOn: Binding(get: { propagation.settings.logAlerts },
                                                     set: { propagation.settings.logAlerts = $0 }))
        Divider()
        Button("Propagation Timeline…") { openWindow(id: PropagationWindow.windowID) }
    }
}

// MARK: Sidebar

/// Current conditions, what they mean for HF, and the controls.
struct PropagationSection: View {
    let controller: StationController
    #if !os(macOS)
    @State private var showingSettings = false
    #endif
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let propagation = controller.propagation
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Propagation").font(.headline)
                if propagation.isRefreshing { ProgressView().controlSize(.small) }
                Spacer()
                Button { propagation.refreshNow() } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless)
                    .disabled(!propagation.settings.enabled || propagation.isRefreshing)
                    .help("Fetch the latest space weather and ionosonde values now")
                Button { openWindow(id: PropagationWindow.windowID) } label: { Image(systemName: "chart.xyaxis.line") }
                    .buttonStyle(.borderless)
                    .help("Open the propagation timeline: space weather and ionosonde values next to the carrier log and surveys")
                settingsButton
            }
            if propagation.settings.enabled {
                conditions(propagation)
            } else {
                Text("Off. Turn it on to show solar flux, the K index, X-ray flares and a nearby ionosonde's foF2 and MUF next to the waterfall, to explain changes in band occupancy and noise.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Toggle("Fetch propagation data", isOn: Binding(get: { propagation.settings.enabled },
                                                               set: { propagation.settings.enabled = $0 }))
                    .help("Downloads public files from NOAA SWPC and the ionosonde feed. Nothing about you or your station is sent.")
            }
        }
    }

    private var settingsButton: some View {
        #if os(macOS)
        PropagationSettingsButton(controller: controller)
        #else
        Button { showingSettings.toggle() } label: { Image(systemName: "gearshape") }
            .buttonStyle(.borderless)
            .help("Propagation settings: sources, ionosonde, refresh and alerts")
            .popover(isPresented: $showingSettings) {
                Form { PropagationSettingsRows(propagation: controller.propagation) }.frame(minWidth: 380, minHeight: 480)
            }
        #endif
    }

    @ViewBuilder private func conditions(_ propagation: PropagationController) -> some View {
        let notes = propagation.notes(at: Date(), frequency: controller.captureCenter)
        if notes.isEmpty {
            Text(propagation.isRefreshing ? "Fetching…" : "No data yet.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        ForEach(notes) { note in
            HStack(alignment: .top, spacing: 6) {
                Circle().fill(PropagationStyle.color(note.level)).frame(width: 7, height: 7).padding(.top, 4)
                Text(note.title).font(.caption)
            }
            .help(note.detail)
        }
        if propagation.settings.ionosondes && propagation.settings.station == nil {
            Text("Pick an ionosonde in Settings for foF2 and MUF.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        if let note = propagation.silentStationNote {
            Text(note + " Pick another in Settings.")
                .font(.caption)
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
        if let error = propagation.lastError {
            Text(error).font(.caption).foregroundStyle(.orange).lineLimit(3)
        }
        Text("Updated \(PropagationStyle.age(propagation.lastRefresh))")
            .font(.caption2)
            .foregroundStyle(.secondary)
    }
}

// MARK: Settings

#if os(macOS)
/// The gear in the sidebar: opens the Settings window at Online Data.
private struct PropagationSettingsButton: View {
    let controller: StationController
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Button {
            controller.settingsTab = .online
            openSettings()
        } label: { Image(systemName: "gearshape") }
            .buttonStyle(.borderless)
            .help("Propagation settings: sources, ionosonde, refresh and alerts")
    }
}
#endif

/// Rows for a form: the Settings window's Online Data tab.
struct PropagationSettingsRows: View {
    @Bindable var propagation: PropagationController
    @State private var feedText = ""

    var body: some View {
        Section {
            Toggle(isOn: $propagation.settings.enabled) {
                Text("Download propagation data")
                Text("While this is off, none is downloaded. Data already fetched stays on the timeline.")
            }
            Group {
                Toggle("Space weather (NOAA)", isOn: $propagation.settings.spaceWeather)
                    .help("Planetary K index, 10.7 cm solar flux, GOES X-ray flux and the flare list.")
                Toggle(isOn: $propagation.settings.ionosondes) {
                    Text("Ionosonde")
                    Text("Measures the ionosphere from the ground: foF2 and MUF(3000).")
                }
                .help("The whole station list is downloaded and the choice is made here, so the feed never learns which station you follow.")
                stationPicker
                    .disabled(!propagation.settings.ionosondes)
                NumberSlider(title: "Check every", value: $propagation.settings.refreshMinutes, range: 5 ... 120, step: 5,
                             unit: "min", decimals: 0,
                             help: "How often to check for new data. Each source is also fetched no more often than it updates (X-rays every 5 minutes, solar flux every 3 hours).")
            }
            .disabled(!propagation.settings.enabled)
        } header: {
            Text("Propagation")
        } footer: {
            Text("The app downloads public files. It sends no location, station choice or identifier.")
        }
        timelineRows
        Section("Downloaded data") {
            NumberSlider(title: "Keep", value: $propagation.settings.keepDays, range: 1 ... 90, step: 1, unit: "days",
                         decimals: 0, help: "How much fetched data is kept in Application Support.")
            Button("Clear Downloaded Data") { propagation.clearData() }
                .help("Deletes the saved space weather and ionosonde values. Settings stay.")
            DisclosureGroup("Sources and terms") { sources }
                .onAppear { feedText = propagation.settings.ionosondeFeedURL }
        }
    }

    private var timelineRows: some View {
        Section("Timeline and log") {
            Toggle("Show on the timeline", isOn: $propagation.settings.showOnTimeline)
                .help("A narrow strip beside the history bar: Kp as color, flares as yellow marks.")
            Toggle("Log flares and storms", isOn: $propagation.settings.logAlerts)
                .help("Writes new flares and storm-level Kp into the event log.")
            Group {
                TextField("Flares from", text: $propagation.settings.flareAlertClass, prompt: Text("M1.0"))
                TextField("Kp from", value: $propagation.settings.kpAlertLevel, format: .number)
            }
            .disabled(!propagation.settings.logAlerts)
            .help("The smallest flare class (such as C5.0 or M1.0) and Kp value that go into the event log.")
        }
    }

    private var stationPicker: some View {
        let stations = propagation.archive.stations
        return VStack(alignment: .leading, spacing: 2) {
            let archive = propagation.archive
            let reporting = stations.filter { archive.silentSince($0.code) == nil }
            let silent = stations.filter { archive.silentSince($0.code) != nil }
            Picker("Station", selection: $propagation.settings.station) {
                Text("None").tag(String?.none)
                ForEach(reporting) { station in
                    Text("\(station.name) (\(station.code))").tag(String?.some(station.code))
                }
                if !silent.isEmpty {
                    Section("Silent: no report in the last day") {
                        ForEach(silent) { station in
                            Text("\(station.name) (\(station.code)), last \(Self.monthYear(archive.silentSince(station.code)))")
                                .tag(String?.some(station.code))
                        }
                    }
                }
            }
            .help("Pick the ionosonde nearest the middle of the paths you listen to. Values describe the ionosphere straight above it. Stations that have not reported for a day are listed last.")
            if stations.isEmpty {
                Text("The station list appears after the first refresh.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let note = propagation.silentStationNote {
                Text(note)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                if let suggestion = propagation.suggestedStation {
                    Button("Use \(suggestion.station.name)") { propagation.useSuggestedStation() }
                        .help("Follow \(suggestion.station.name) (\(suggestion.station.code)) instead")
                }
            }
        }
    }

    static func monthYear(_ date: Date?) -> String {
        guard let date else { return "unknown" }
        return monthYearFormatter.string(from: date)
    }

    static let monthYearFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "MMM yyyy"
        return f
    }()

    private var sources: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Space weather comes from NOAA's Space Weather Prediction Center (services.swpc.noaa.gov). It is US government data in the public domain.")
            Text("Ionosonde values come from the station list at the address below, by default prop.kc2g.com, which gathers GIRO and other networks. GIRO data are licensed CC BY-NC-SA 4.0 for non-commercial use, and publications should cite Reinisch and Galkin (2011).")
            Text("Every request is a plain download of a public file that is the same for everyone. No location, station choice or identifier is sent.")
            HStack {
                TextField("Ionosonde feed", text: $feedText)
                    .textFieldStyle(.roundedBorder)
                    .help("A station list in the prop.kc2g.com stations.json format. Must start with https://.")
                Button("Use") { propagation.settings.ionosondeFeedURL = feedText }
                    .disabled(!feedText.hasPrefix("https://"))
                Button("Default") {
                    feedText = PropagationSettings.defaultIonosondeFeed
                    propagation.settings.ionosondeFeedURL = feedText
                }
            }
        }
        .foregroundStyle(.secondary)
        .padding(.top, 4)
    }
}

// MARK: Strip beside the history bar

/// Space weather along the waterfall history: each row colored by the Kp
/// at that line's time, with yellow marks where a flare peaked (wider for
/// R1 and up). Hover for the conditions at that time.
struct PropagationStrip: View {
    let controller: StationController
    static let width: CGFloat = 8
    @State private var hoverText: String?

    var body: some View {
        GeometryReader { geometry in
            let split = CGFloat(controller.barGeometry(height: Double(geometry.size.height)).waterfallTop)
            Canvas { context, size in draw(context, size: size, split: split) }
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let point): hoverText = describe(y: point.y, split: split, height: geometry.size.height - split)
                    case .ended: hoverText = nil
                    }
                }
        }
        .frame(width: Self.width)
        .background(Color(white: 0.12))
        .help(hoverText ?? "Propagation along the history: color is the planetary K index (green quiet, yellow active, orange G1-G2 storm, red G3 and up), yellow marks are solar flares. Open the Propagation Timeline for details.")
    }

    /// Wall-clock time of the history line at a height, if any.
    private func time(y: CGFloat, split: CGFloat, height: CGFloat) -> Date? {
        let history = controller.displayHistory
        guard let oldest = history.oldestNumber, let newest = history.newestNumber, newest > oldest, height > 0 else { return nil }
        let f = Double(min(max((y - split) / height, 0), 1))
        let line = newest - Int(f * Double(newest - oldest))
        return controller.time(ofLine: line).map { Date(timeIntervalSinceReferenceDate: $0) }
    }

    private func describe(y: CGFloat, split: CGFloat, height: CGFloat) -> String? {
        guard y >= split, let t = time(y: y, split: split, height: height) else { return nil }
        let notes = controller.propagation.notes(at: t, frequency: nil)
        let lines: [String] = notes.map(\.title)
        return ([PropagationStyle.utcClock.string(from: t)] + lines).joined(separator: "\n")
    }

    private func draw(_ context: GraphicsContext, size: CGSize, split: CGFloat) {
        let history = controller.displayHistory
        let archive = controller.propagation.archive
        let height = size.height - split
        guard let oldest = history.oldestNumber, let newest = history.newestNumber, newest > oldest, height > 1 else { return }
        let span = Double(newest - oldest)
        let step: CGFloat = 2
        var y = split
        while y < size.height {
            let line = newest - Int(Double((y - split) / height) * span)
            if let seconds = controller.time(ofLine: line),
               let kp = archive.kp(at: Date(timeIntervalSinceReferenceDate: seconds)) {
                let rect = CGRect(x: 1, y: y, width: size.width - 2, height: step)
                context.fill(Path(rect), with: .color(PropagationStyle.color(kp: kp.kp).opacity(0.75)))
            }
            y += step
        }
        guard let first = controller.time(ofLine: oldest), let last = controller.time(ofLine: newest) else { return }
        let range = Date(timeIntervalSinceReferenceDate: first) ... Date(timeIntervalSinceReferenceDate: last)
        for flare in archive.flares(in: range) {
            let peak = (flare.peak ?? flare.begin).timeIntervalSinceReferenceDate
            guard let number = history.number(atOrBefore: peak) else { continue }
            let markY = split + CGFloat(Double(newest - number) / span) * height
            let thick: CGFloat = flare.blackoutLevel == nil ? 1 : 3
            context.fill(Path(CGRect(x: 0, y: markY - thick / 2, width: size.width, height: thick)),
                         with: .color(PropagationStyle.flareColor))
        }
    }
}

#endif

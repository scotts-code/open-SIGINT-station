// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(MetalKit) && canImport(SwiftUI) && canImport(Charts)
import Charts
import SIGINTCore
import SIGINTDetect
import SwiftUI
import UniformTypeIdentifiers

// MARK: Menu

/// The Chirp Finder submenu of the Analysis menu.
public struct ChirpMenuItems: View {
    let controller: StationController
    @Environment(\.openWindow) private var openWindow

    public init(controller: StationController) { self.controller = controller }

    public var body: some View {
        let chirps = controller.chirps
        Toggle("Listen for Chirps", isOn: Binding(get: { chirps.settings.live }, set: { chirps.settings.live = $0 }))
            .help("Looks for ionosonde sweeps crossing the capture for as long as the receiver runs.")
        #if os(macOS)
        Button("Search Recording for Chirps…") {
            if let url = DecoderPanels.open(types: [.sigmfMeta, .sigmfData], title: "Search a SigMF recording for chirps") {
                chirps.searchRecording(url: url)
                openWindow(id: ChirpWindow.windowID)
            }
        }
        .disabled(chirps.isSearchingRecording)
        #endif
        Divider()
        Button("Chirp Finder Window…") { openWindow(id: ChirpWindow.windowID) }
    }
}

/// The Chirp Finder window as a scene, for the app to add.
public struct ChirpScene: Scene {
    let controller: StationController

    public init(controller: StationController) { self.controller = controller }

    public var body: some Scene {
        WindowGroup("Chirp Finder", id: ChirpWindow.windowID) {
            ChirpWindow(controller: controller)
                .secondaryWindow()
                #if os(macOS)
                .frame(minWidth: 680, minHeight: 420)
                #endif
        }
        #if os(macOS)
        .defaultSize(width: 860, height: 560)
        #endif
    }
}

// MARK: Window

/// Sounders, the sweeps heard, and the highest frequency over time.
struct ChirpWindow: View {
    static let windowID = "chirp-finder"
    let controller: StationController
    @State private var tab = "sounders"

    var body: some View {
        let chirps = controller.chirps
        VStack(spacing: 0) {
            if let result = chirps.lastResult {
                HStack {
                    Text(result).font(.callout).lineLimit(3)
                    Spacer()
                    Button { chirps.lastResult = nil } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.borderless)
                }
                .padding(8)
                .background(.quaternary)
            }
            if chirps.isSearchingRecording {
                ProgressView("Searching recording…", value: chirps.recordingProgress).padding(8)
            }
            ChirpStatusBar(chirps: chirps).padding([.horizontal, .top], 10)
            TabView(selection: $tab) {
                ChirpSounderTable(chirps: chirps).tabItem { Text("Sounders") }.tag("sounders")
                ChirpSightingTable(chirps: chirps).tabItem { Text("Chirps") }.tag("chirps")
                ChirpFrequencyChart(chirps: chirps).tabItem { Text("Highest Frequency") }.tag("chart")
            }
            .padding(8)
        }
        .navigationTitle("Chirp Finder")
    }
}

private struct ChirpStatusBar: View {
    let chirps: ChirpController
    @State private var showingRates = false
    @State private var confirmingClear = false

    var body: some View {
        @Bindable var chirps = chirps
        HStack(spacing: 10) {
            Toggle("Listen for chirps", isOn: $chirps.settings.live)
            Text(status).font(.callout).foregroundStyle(.secondary).lineLimit(2)
            Spacer()
            if let recording = chirps.recording {
                Picker("Show", selection: $chirps.showingRecording) {
                    Text("Live log").tag(false)
                    Text(recording.name).tag(true)
                }
                .labelsHidden()
                .frame(maxWidth: 200)
            }
            Button("Sweep Rates…") { showingRates = true }
                .popover(isPresented: $showingRates) { ChirpRatesView(chirps: chirps).padding(14).frame(width: 300) }
            #if os(macOS)
            Button("Export CSV…") { DecoderPanels.save(text: chirps.csv(), name: "chirps.csv") }
                .disabled(chirps.shownSightings.isEmpty)
            #endif
            Button("Clear Log…") { confirmingClear = true }
                .disabled(chirps.log.sightings.isEmpty)
                .confirmationDialog("Clear the chirp log?", isPresented: $confirmingClear) {
                    Button("Clear Log", role: .destructive) { chirps.clearLog() }
                } message: {
                    Text("Every chirp heard live is deleted, and with it the sounders' schedules. This can't be undone.")
                }
        }
    }

    private var status: String {
        guard chirps.settings.live else { return "Off" }
        if let problem = chirps.problem { return problem }
        guard let band = chirps.band else { return "Waiting for samples" }
        return "Listening from \(ChirpFormat.megahertz(band.lowerBound)) to \(ChirpFormat.megahertz(band.upperBound)) MHz"
    }
}

/// Which sweep rates to listen for.
private struct ChirpRatesView: View {
    let chirps: ChirpController
    @State private var newRate = 100.0
    @State private var problem: String?

    var body: some View {
        @Bindable var chirps = chirps
        VStack(alignment: .leading, spacing: 8) {
            Text("Sweep rates").font(.headline)
            Text("The finder is most sensitive at the rates listed. Most sounders use 100 kHz/s.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ForEach(chirps.settings.finder.rates, id: \.self) { rate in
                HStack {
                    Text(ChirpFormat.rate(rate)).monospacedDigit()
                    Spacer()
                    Button { chirps.removeRate(rate) } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless)
                        .help("Stop listening for this rate")
                }
            }
            HStack {
                TextField("Rate", value: $newRate, format: .number).textFieldStyle(.roundedBorder).frame(width: 80)
                Text("kHz/s")
                Button("Add") { problem = chirps.addRate(kHzPerSecond: newRate) }
            }
            if let problem { Text(problem).font(.callout).foregroundStyle(.red) }
            Button("Restore Defaults") { chirps.settings.finder.rates = ChirpFinderSettings.commonRates }
            Divider()
            Toggle("Also search for other rates", isOn: $chirps.settings.finder.searchOtherRates)
            Text("Finds stronger sweeps at any rate from 25 to 600 kHz/s and measures it. Uses more of the processor.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private enum ChirpTime {
    static let clock: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "MM-dd HH:mm:ss"
        return f
    }()

    static func text(_ time: Double, real: Bool) -> String {
        real ? clock.string(from: Date(timeIntervalSince1970: time)) : String(format: "%.1f s", time)
    }
}

private struct ChirpEmptyView: View {
    var body: some View {
        ContentUnavailableView {
            Label("No chirps yet", systemImage: "waveform.path")
        } description: {
            Text("Tune anywhere from 3 to 30 MHz with a wide capture, turn on Listen for chirps and leave the tuning alone. "
                + "Sounders usually repeat every 5 to 30 minutes.")
        }
    }
}

private struct ChirpSounderTable: View {
    let chirps: ChirpController

    var body: some View {
        let sounders = chirps.shownSounders
        if sounders.isEmpty {
            ChirpEmptyView()
        } else {
            TimelineView(.periodic(from: .now, by: 5)) { context in
                table(sounders, now: context.date.timeIntervalSince1970)
            }
        }
    }

    private func table(_ sounders: [ChirpSounder], now: Double) -> some View {
        Table(sounders) {
            TableColumn("Sweep rate") { (s: ChirpSounder) in Text(ChirpFormat.rate(s.rate)).monospacedDigit() }
                .width(min: 80, ideal: 90)
            TableColumn("Repeats") { (s: ChirpSounder) in Text(ChirpFormat.repeats(s)) }
                .width(min: 90, ideal: 100)
            TableColumn("Offset") { (s: ChirpSounder) in
                Text(ChirpFormat.offset(s.offsetSeconds)).monospacedDigit()
                    .help("Minutes and seconds into the interval when the sweep would pass 0 Hz. It tells sounders apart.")
            }
            .width(min: 60, ideal: 70)
            TableColumn("Heard") { (s: ChirpSounder) in
                Text("\(s.sightings.count) of \(max(s.chances, s.sightings.count))").monospacedDigit()
                    .help("Chirps heard, of those that crossed the capture while the finder was listening.")
            }
            .width(min: 60, ideal: 70)
            TableColumn("Last highest") { (s: ChirpSounder) in
                Text(s.sightings.last.map(ChirpFormat.highest) ?? "").monospacedDigit()
                    .help("Highest frequency of the last chirp heard. ≥ means it was still audible where listening ended.")
            }
            .width(min: 90, ideal: 110)
            TableColumn("Last heard (UTC)") { (s: ChirpSounder) in
                Text(s.sightings.last.map { ChirpTime.text($0.firstHeard, real: chirps.shownHasTime) } ?? "").monospacedDigit()
            }
            .width(min: 110, ideal: 120)
            TableColumn("Next here (UTC)") { (s: ChirpSounder) in Text(next(s, now: now)).monospacedDigit() }
                .width(min: 110, ideal: 120)
        }
    }

    /// When the next sweep enters the band being listened to.
    private func next(_ sounder: ChirpSounder, now: Double) -> String {
        guard !chirps.showingRecording, let band = chirps.band, let time = sounder.next(atHz: band.lowerBound, after: now) else { return "" }
        return ChirpTime.text(time, real: true)
    }
}

private struct ChirpSightingTable: View {
    let chirps: ChirpController

    var body: some View {
        let sightings = chirps.shownSightings
        if sightings.isEmpty {
            ChirpEmptyView()
        } else {
            Table(sightings) {
                TableColumn(chirps.shownHasTime ? "First heard (UTC)" : "First heard") { (s: ChirpSighting) in
                    Text(ChirpTime.text(s.firstHeard, real: chirps.shownHasTime)).monospacedDigit()
                }
                .width(min: 110, ideal: 130)
                TableColumn("Sweep rate") { (s: ChirpSighting) in Text(ChirpFormat.rate(s.rate)).monospacedDigit() }
                    .width(min: 80, ideal: 90)
                TableColumn("Heard from and to") { (s: ChirpSighting) in
                    Text(ChirpFormat.heard(s)).monospacedDigit()
                        .help("≤ and ≥ mark an end where listening stopped, so the chirp may reach further.")
                }
                .width(min: 150, ideal: 190)
                TableColumn("SNR") { (s: ChirpSighting) in
                    Text(String(format: "%+.0f dB", s.snrDB)).monospacedDigit().help("Mean over the part heard, in 2,500 Hz.")
                }
                .width(min: 60, ideal: 70)
            }
        }
    }
}

/// The highest frequency of each chirp against time, one color per sounder.
private struct ChirpFrequencyChart: View {
    let chirps: ChirpController

    private struct Point: Identifiable {
        var id: String
        var sounder: String
        var time: Date
        var megahertz: Double
        var kind: String
    }

    private static let ended = "Faded out here"
    private static let limit = "Still audible at the edge"

    var body: some View {
        let points = makePoints()
        if points.isEmpty {
            ChirpEmptyView()
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Chart(points) { p in
                    PointMark(x: .value("Time", p.time), y: .value("Highest frequency", p.megahertz))
                        .foregroundStyle(by: .value("Sounder", p.sounder))
                        .symbol(by: .value("End", p.kind))
                }
                .chartYScale(domain: .automatic(includesZero: false))
                .chartYAxisLabel("MHz")
                Text("Where a chirp fades out inside the capture is the highest usable frequency (MUF) of its path, or the top of "
                    + "the sounder's sweep. A chirp still audible at the edge of the capture only shows that the MUF is higher.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(8)
        }
    }

    private func makePoints() -> [Point] {
        chirps.shownSounders.flatMap { sounder -> [Point] in
            let name: String = ChirpFormat.rate(sounder.rate) + ", " + ChirpFormat.offset(sounder.offsetSeconds)
            return sounder.sightings.map { s in
                Point(id: s.id, sounder: name, time: Date(timeIntervalSince1970: s.time(atHz: s.highestHz)), megahertz: s.highestHz / 1e6,
                      kind: s.highestIsLimit ? Self.limit : Self.ended)
            }
        }
    }
}
#endif

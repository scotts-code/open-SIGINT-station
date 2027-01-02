// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(MetalKit) && canImport(SwiftUI)
import SIGINTCore
import SIGINTDecode
import SIGINTFlipper
import SIGINTMesh
import SIGINTOperations
import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#endif

// MARK: Menu

/// The Decode menu's items: live decoders, one-off decodes and imports.
public struct DecoderMenuItems: View {
    let controller: StationController
    @Environment(\.openWindow) private var openWindow

    public init(controller: StationController) { self.controller = controller }

    public var body: some View {
        let decoders = controller.decoders
        Toggle("Live FT8", isOn: live(\.ft8Live))
            .help("Decodes FT8 on every standard FT8 frequency inside the capture, each 15 s slot.")
        Toggle("Live FT4", isOn: live(\.ft4Live))
            .help("Decodes FT4 on every standard FT4 frequency inside the capture, each 7.5 s slot.")
        Toggle("Live WSPR", isOn: live(\.wsprLive))
            .help("Decodes WSPR beacons on every standard WSPR frequency inside the capture, each even minute.")
        Toggle("Live Meshtastic", isOn: live(\.meshLive))
            .help("Lists Meshtastic packets on the chosen presets' channels. Bodies are read only on channels you add.")
        Toggle("Live D-STAR", isOn: Binding(get: { decoders.isDStarLive }, set: { live(\.dstarLive).wrappedValue = $0 }))
            .disabled(controller.audio.readsDStar)
            .help("Shows the callsigns, messages and data of D-STAR transmissions on the Listen frequency, live or in a recording being played. The voice is not decoded.")
        Toggle("Live P25", isOn: live(\.p25Live))
            .help("Shows the talkgroup, radio number and encryption of P25 Phase 1 calls on the Listen frequency, live or in a recording being played. The voice is not decoded.")
        Toggle("Live System Fusion", isOn: live(\.fusionLive))
            .help("Shows the call signs and repeaters of System Fusion (C4FM) transmissions on the Listen frequency, live or in a recording being played. The voice is not decoded.")
        Toggle("Live CW to Text", isOn: live(\.cwLive))
            .help("Reads Morse code on the Listen frequency as text, 5 to 60 words a minute, live or in a recording being played.")
        Toggle("Live ADS-B Aircraft", isOn: live(\.adsbLive))
            .help("Lists the aircraft heard on 1090 MHz: flight, altitude, speed and position. Tune to 1090 MHz at 5 MS/s or more.")
        Toggle("Live Weather Balloons", isOn: live(\.sondeLive))
            .help("Lists the weather balloons (radiosondes) heard on 400 to 406 MHz: position, height, temperature and humidity.")
        Toggle("Live RTTY to Text", isOn: live(\.rttyLive))
            .help("Reads radioteletype (RTTY) inside the Listen filter as text, live or in a recording being played.")
        Menu("RTTY Settings") {
            Picker("Speed", selection: binding(\.rtty.baud)) {
                Text("Automatic").tag(Double?.none)
                ForEach(RTTYChoice.bauds, id: \.self) { Text("\($0.formatted()) baud").tag(Double?.some($0)) }
            }
            Picker("Shift", selection: binding(\.rtty.shiftHz)) {
                Text("Automatic").tag(Double?.none)
                ForEach(RTTYChoice.shifts, id: \.self) { Text("\($0.formatted()) Hz").tag(Double?.some($0)) }
            }
            Picker("Tones", selection: binding(\.rtty.reversed)) {
                Text("Automatic").tag(Bool?.none)
                Text("Normal (mark is the higher tone)").tag(Bool?.some(false))
                Text("Reversed (mark is the lower tone)").tag(Bool?.some(true))
            }
        }
        .help("Leave these on Automatic unless the text is wrong. Radio amateurs use 45.45 baud, 170 Hz shift and normal tones.")
        Toggle("Live FSK Shift, Speed and Bits", isOn: live(\.fskLive))
            .help("Describes the clearest two-tone (FSK) signal inside the Listen filter: its shift, speed and raw bits, and the name of known sync patterns. It gives no text.")
        Toggle("Live PSK31 to Text", isOn: live(\.psk31Live))
            .help("Reads the strongest PSK31 signal inside the Listen filter as text, live or in a recording being played. Narrow the filter to choose one signal.")
        Toggle("Live MFSK16 to Text", isOn: live(\.mfsk16Live))
            .help("Reads the strongest MFSK16 signal inside the Listen filter as text, live or in a recording being played. The text comes about 5 s behind.")
        Toggle("Live APRS", isOn: live(\.aprsLive))
            .help("Reads amateur packet radio: positions, weather and messages. Watches 144.390 and 145.825 MHz inside the capture, and the Listen frequency.")
        Toggle("Live SSTV Pictures", isOn: live(\.sstvLive))
            .help("Shows slow-scan TV pictures as they arrive, on sideband or FM: on 14.230 MHz and the other usual SSTV frequencies inside the capture, and inside the Listen filter.")
        Toggle("Live SELCAL Aircraft Calls", isOn: live(\.selcalLive))
            .help("Lists the code of each aircraft that is called with SELCAL tones, on every channel of the HF air route bands inside the capture. To read one channel, such as a VHF one, choose the Listen frequency in Decoder Settings.")
        #if os(macOS)
        Toggle(decoders.hdRadio.menuTitle, isOn: Binding(get: { decoders.hdRadio.isOn }, set: { on in
            decoders.hdRadio.setOn(on)
            guard on else { return }
            decoders.tab = "hdradio"
            openWindow(id: DecoderWindow.windowID)
        }))
        .help("Shows and plays the HD Radio programs of the FM station at the Listen frequency, with nrsc5, a separate free program that you add.")
        #endif
        #if os(macOS)
        OpenSettingsButton(controller: controller, title: "Decoder Settings…", tab: .decoders)
            .help("Where each live decoder looks, the MARS and CAP bands, and the Meshtastic region.")
        #else
        Toggle("Include MARS and CAP Bands", isOn: binding(\.marsAndCAP))
            .help("D-STAR and System Fusion are decoded in the amateur bands. This adds 138-144 and 148-149.9 MHz, used by MARS and the Civil Air Patrol.")
        Menu("Where Decoders Look") {
            DecoderPlaceList(controller: controller)
        }
        .help("Lets each live decoder look only in the Listen filter or the analysis band, or on all its standard frequencies.")
        #endif
        Divider()
        Menu("Decode Selection") {
            // With several boxes: which one. Choosing one makes it active.
            if controller.selections.count > 1 {
                SelectionPicker(controller: controller)
                Divider()
            }
            DecodeBoxItems(controller: controller)
        }
        .disabled(controller.selections.isEmpty)
        .help("Runs a decoder on the active box, from its raw signal. The result shows beside the box.")
        Button("Send Channel to Another Program…") {
            decoders.tab = "outside"
            openWindow(id: DecoderWindow.windowID)
        }
        .help("Lets a decoder you installed read the signal at the Listen frequency.")
        #if os(macOS)
        Button("Decode Recording…") {
            if let url = DecoderPanels.open(types: [.sigmfMeta, .sigmfData], title: "Decode a SigMF recording") {
                decoders.decodeRecording(url: url)
                openWindow(id: DecoderWindow.windowID)
            }
        }
        .disabled(decoders.isDecodingRecording)
        Button("Import Flipper Marauder Scan…") {
            if let url = DecoderPanels.open(types: [.data, .plainText], title: "Import a Marauder pcap or log") {
                decoders.importFlipper(url: url)
                openWindow(id: DecoderWindow.windowID)
            }
        }
        #endif
        Divider()
        Button("Decoders Window…") { openWindow(id: DecoderWindow.windowID) }
            .keyboardShortcut("k", modifiers: [.command, .shift])
    }

    private func binding<Value>(_ path: WritableKeyPath<DecoderSettings, Value>) -> Binding<Value> {
        let decoders = controller.decoders
        return Binding(get: { decoders.settings[keyPath: path] }, set: { decoders.settings[keyPath: path] = $0 })
    }

    /// A live decoder's switch: turned on, it also opens the window that
    /// shows what the decoder is doing.
    /// Turning one on shows its text in the Decode panel.
    private func live(_ path: WritableKeyPath<DecoderSettings, Bool>) -> Binding<Bool> {
        let decoders = controller.decoders
        return Binding(get: { decoders.settings[keyPath: path] }, set: { on in
            guard let id = PanelDecoder.all.first(where: { $0.isLive == path })?.id else { return }
            decoders.setLive(id, on)
        })
    }
}

/// The Decode menu.
public struct DecoderCommands: Commands {
    let controller: StationController

    public init(controller: StationController) { self.controller = controller }

    public var body: some Commands {
        CommandMenu("Decode") {
            DecoderMenuItems(controller: controller)
        }
    }
}

/// The Decoders window as a scene, for the app to add.
public struct DecoderScene: Scene {
    let controller: StationController

    public init(controller: StationController) { self.controller = controller }

    public var body: some Scene {
        // One window on the Mac: opening it again brings it to the front.
        #if os(macOS)
        Window("Decoders", id: DecoderWindow.windowID) {
            DecoderWindow(controller: controller)
                .secondaryWindow()
                .environment(controller)
                .frame(minWidth: 640, minHeight: 420)
        }
        .defaultSize(width: 860, height: 600)
        #else
        WindowGroup("Decoders", id: DecoderWindow.windowID) {
            DecoderWindow(controller: controller)
                .secondaryWindow()
                .environment(controller)
        }
        #endif
    }
}

#if os(macOS)
enum DecoderPanels {
    @MainActor
    static func open(types: [UTType], title: String) -> URL? {
        let panel = NSOpenPanel()
        panel.title = title
        panel.allowedContentTypes = types
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        return panel.runModal() == .OK ? panel.url : nil
    }

    @MainActor
    static func save(text: String, type: UTType = .commaSeparatedText, name: String) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        panel.allowedContentTypes = [type]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? text.write(to: url, atomically: true, encoding: .utf8)
    }
}
#endif

// MARK: Window

/// Decoded messages, Meshtastic nodes and channels, and imported Wi-Fi scans.
struct DecoderWindow: View {
    static let windowID = "decoders"
    let controller: StationController

    var body: some View {
        @Bindable var decoders = controller.decoders
        VStack(spacing: 0) {
            if let result = decoders.lastResult {
                HStack {
                    Text(result).font(.callout).lineLimit(3)
                    Spacer()
                    Button { decoders.lastResult = nil } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.borderless)
                }
                .padding(8)
                .background(.quaternary)
            }
            if decoders.isDecodingRecording {
                ProgressView("Decoding recording…", value: decoders.recordingProgress)
                    .padding(8)
            }
            #if os(macOS)
            // A tab view would move all its tabs behind the toolbar's » button in a narrow window.
            Picker("Show", selection: $decoders.tab) {
                ForEach(DecoderTab.all) { Text($0.title).tag($0.id) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding([.horizontal, .top], 8)
            DecoderTabContent(controller: controller, tab: decoders.tab)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(8)
            #else
            TabView(selection: $decoders.tab) {
                ForEach(DecoderTab.all) { tab in
                    DecoderTabContent(controller: controller, tab: tab.id)
                        .tabItem { Text(tab.title) }
                        .tag(tab.id)
                }
            }
            .padding(8)
            #endif
        }
        .navigationTitle("Decoders")
    }
}

/// A part of the Decoders window; `id` is `DecoderController.tab`.
private struct DecoderTab: Identifiable {
    let id: String
    let title: String

    static let all: [DecoderTab] = {
        var tabs = [
            DecoderTab(id: "log", title: "Messages"),
            DecoderTab(id: "aircraft", title: "Aircraft"),
            DecoderTab(id: "balloons", title: "Balloons"),
            DecoderTab(id: "pictures", title: "Pictures"),
            DecoderTab(id: "mesh", title: "Meshtastic"),
            DecoderTab(id: "wifi", title: "Wi-Fi"),
        ]
        #if os(macOS)
        tabs.append(DecoderTab(id: "hdradio", title: "HD Radio"))
        #endif
        tabs.append(DecoderTab(id: "outside", title: "Outside Decoder"))
        return tabs
    }()
}

private struct DecoderTabContent: View {
    let controller: StationController
    let tab: String

    var body: some View {
        switch tab {
        case "aircraft": AircraftTab(controller: controller)
        case "balloons": BalloonsTab(controller: controller)
        case "pictures": PicturesTab(controller: controller)
        case "mesh": MeshTab(controller: controller)
        case "wifi": WiFiTab(controller: controller)
        #if os(macOS)
        case "hdradio": HDRadioTab(controller: controller, hd: controller.decoders.hdRadio)
        #endif
        case "outside": OutsideDecoderTab(link: controller.decoders.link)
        default: DecodeLogTab(controller: controller)
        }
    }
}

/// Sends the Listen channel to a decoder the user installed, with the
/// command that connects it.
private struct OutsideDecoderTab: View {
    @Bindable var link: ChannelLink
    @State private var problem: String?

    var body: some View {
        Form {
            Section {
                Toggle("Send the Listen channel to another program", isOn: Binding(get: { link.isOn }, set: { problem = link.setOn($0) }))
                Text(link.statusText).font(.callout).foregroundStyle(.secondary)
                if let problem { Text(problem).font(.callout).foregroundStyle(.orange) }
                TextField("Port", value: $link.port, format: .number.grouping(.never))
                    .disabled(link.isOn)
                    .help("The number both programs use to find each other. Change it only if another program uses it.")
            } footer: {
                Text("Only programs on this Mac can connect. This app has no such decoder in it; you install one yourself. Private bands are never sent.")
            }
            Section("Connect DSD-neo") {
                Text("1. Download the Mac version from its page and copy its folder out of the disk image.")
                Link("DSD-neo on GitHub", destination: URL(string: "https://github.com/arancormonk/dsd-neo")!)
                Picker("2. Choose the signal's type", selection: $link.mode) {
                    ForEach(OutsideMode.allCases) { Text($0.name).tag($0) }
                }
                Text("3. Turn on the switch above, open Terminal in that folder and paste this command:")
                HStack {
                    Text(link.command ?? "The command appears once a receiver is running and the switch is on.")
                        .font(.body.monospaced())
                        .textSelection(.enabled)
                    Spacer()
                    #if os(macOS)
                    Button("Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(link.command ?? "", forType: .string)
                    }
                    .disabled(link.command == nil)
                    #endif
                }
                Text("DSD-neo shows the calls in Terminal and plays the voice. Its documentation says it keeps encrypted calls muted. Moving the Listen frequency moves the signal it gets; for TETRA, copy the command again after moving.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

/// Live bands and the message log.
private struct DecodeLogTab: View {
    let controller: StationController
    @State private var selection: DecodeLogEntry.ID?
    @State private var list = HeldList<DecodeLogEntry>()

    var body: some View {
        @Bindable var decoders = controller.decoders
        let newest = decoders.filteredEntries
        let waiting = list.waiting(newest)
        ScrollViewReader { proxy in
            VStack(alignment: .leading, spacing: 6) {
                LiveStatusView(controller: controller)
                HStack {
                    TextField("Search messages", text: $decoders.filter)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 260)
                    Toggle("Show undecoded LoRa", isOn: $decoders.settings.showUndecodedLoRa)
                    Spacer()
                    if waiting > 0 {
                        ShowNewestButton(waiting: waiting) {
                            list.release()
                            // Once the new rows are in the table.
                            if let first = newest.first { Task { proxy.scrollTo(first.id, anchor: .top) } }
                        }
                    }
                    Text("\(decoders.entries.count) messages").foregroundStyle(.secondary)
                    #if os(macOS)
                    Button("Export CSV…") { DecoderPanels.save(text: decoders.csv(), name: "decoded-messages.csv") }
                        .disabled(decoders.entries.isEmpty)
                        .help("Saves the log as a CSV file. Messages are kept in memory only until you export them.")
                    #endif
                    Button("Clear") { decoders.clearLog() }
                        .disabled(decoders.entries.isEmpty)
                }
                table(list.shown(newest), proxy: proxy)
            }
        }
    }

    private func table(_ rows: [DecodeLogEntry], proxy: ScrollViewProxy) -> some View {
        let decoders = controller.decoders
        return Table(rows, selection: $selection) {
            TableColumn("UTC") { (entry: DecodeLogEntry) in
                Text(DecodeClock.shared.utcText(entry.time)).monospacedDigit().help(DecodeClock.shared.full(entry.time))
            }
            .width(min: 70, ideal: 110)
            TableColumn("Local time") { (entry: DecodeLogEntry) in
                Text(DecodeClock.shared.localText(entry.time)).monospacedDigit().help(DecodeClock.shared.full(entry.time))
            }
            .width(min: 70, ideal: 110)
            TableColumn("Source") { (entry: DecodeLogEntry) in Text(entry.shownSource) }
                .width(min: 90, ideal: 140)
            TableColumn("Frequency") { (entry: DecodeLogEntry) in
                Text(FrequencyLabel.column(entry.frequencyHz)).monospacedDigit()
            }
            .width(min: 90, ideal: 120)
            TableColumn("SNR") { (entry: DecodeLogEntry) in
                Text(entry.snrDB.map { String(format: "%+.0f dB", $0) } ?? "–").monospacedDigit()
            }
            .width(min: 50, ideal: 60)
            TableColumn("Message") { (entry: DecodeLogEntry) in
                // Wraps, and the row grows with it.
                DecodedText(entry)
                    .lineLimit(nil)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .help(entry.text)
            }
            .width(min: 200, ideal: 380)
        }
        #if os(macOS)
        .background(TableTopReader { isAtTop in list.moved(toTop: isAtTop, shown: decoders.filteredEntries) })
        #endif
        .onChange(of: decoders.filter) { list.renew(decoders.filteredEntries) }
        .onChange(of: decoders.entries.isEmpty) { list.release() }
        // From a decoder's mark on the display: its newest line.
        .onAppear { showEntry(in: proxy) }
        .onChange(of: decoders.openRequests) { showEntry(in: proxy) }
    }

    private func showEntry(in proxy: ScrollViewProxy) {
        guard let id = controller.decoders.shownEntryID else { return }
        controller.decoders.shownEntryID = nil
        list.renew(controller.decoders.filteredEntries)
        selection = id
        // Once its row is in the table.
        Task { proxy.scrollTo(id) }
    }
}

/// Where every live decoder looks, one picker each: submenus in a menu,
/// pop-up buttons in a form.
struct DecoderPlaceList: View {
    let controller: StationController

    var body: some View {
        ForEach(PlacedDecoder.all) { decoder in DecoderPlacePicker(decoders: controller.decoders, decoder: decoder) }
    }
}

/// Where one live decoder looks: a submenu in the Decode menu, a pop-up
/// button in the Decoders window.
private struct DecoderPlacePicker: View {
    let decoders: DecoderController
    let decoder: PlacedDecoder

    var body: some View {
        Picker(decoder.name, selection: Binding(get: { decoders.settings.place(of: decoder) }, set: { decoders.setPlace($0, of: decoder) })) {
            ForEach(decoder.places, id: \.self) { Text(decoder.title(of: $0)).tag($0) }
        }
    }
}

/// What the live decoders are doing.
struct LiveStatusView: View {
    let controller: StationController
    /// Shows only this decoder's lines, by the start of its label ("ADS-B"); nil shows all.
    var only: String?
    /// Closed until the user opens it, and kept as they left it.
    @AppStorage("decoders.liveListOpen") private var isOpen = false

    var body: some View {
        let decoders = controller.decoders
        let rows: [LiveDecoderRow] = decoders.liveRows(only: only)
        let notes: [String] = DecoderController.notes(decoders.planNotes, about: only)
        VStack(alignment: .leading, spacing: 2) {
            if !decoders.settings.anyLive {
                Text("Live decoding is off. Turn on FT8, FT4, WSPR, Meshtastic, D-STAR, P25, System Fusion, CW, RTTY, FSK, PSK31, MFSK16, APRS, SSTV, SELCAL, ADS-B or weather balloons in the Decode menu, or decode a selection or a recording.")
                    .foregroundStyle(.secondary)
            } else if controller.sourceName == nil {
                Text("Live decoding waits for a receiver or a recording.")
                    .foregroundStyle(.secondary)
            } else if controller.receiver == nil {
                if !controller.isPlayingFile {
                    Text("The recording is paused. Press play to decode it.").foregroundStyle(.orange)
                }
                if only == nil, decoders.settings.ft8Live || decoders.settings.ft4Live || decoders.settings.wsprLive {
                    Text("FT8, FT4 and WSPR go by the clock: for a recording use Decode > Decode Recording.")
                        .foregroundStyle(.secondary)
                }
            }
            if !rows.isEmpty {
                DisclosureGroup(isExpanded: $isOpen) {
                    VStack(alignment: .leading, spacing: 4) {
                        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 4) {
                            GridRow {
                                Text("Decoder")
                                Text("Looks in")
                                Text("Now reading")
                                Text("Status")
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            ForEach(rows) { row in LiveDecoderGridRow(decoders: decoders, row: row) }
                        }
                        .font(.callout)
                        ForEach(notes, id: \.self) { note in
                            Text(note).font(.callout).foregroundStyle(.orange)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } label: {
                    HStack(spacing: 6) {
                        Text("Live decoders").bold()
                        Text(LiveDecoderRow.summary(rows)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                        if !isOpen, !notes.isEmpty || rows.contains(where: \.needsAttention) {
                            Text("Open for a note").foregroundStyle(.orange)
                        }
                    }
                    .font(.callout)
                }
                .help("Where each live decoder looks, its exact frequencies and what it is doing.")
            } else {
                // A decoder with one frequency, such as ADS-B, tuned away from it.
                ForEach(notes, id: \.self) { note in
                    Text(note).font(.callout).foregroundStyle(.orange)
                }
            }
        }
    }
}

/// One live decoder: its name, where it looks, and its bands.
private struct LiveDecoderGridRow: View {
    let decoders: DecoderController
    let row: LiveDecoderRow

    var body: some View {
        GridRow {
            Text(row.name).bold()
            placeButton
            VStack(alignment: .leading, spacing: 2) {
                if row.jobs.isEmpty { Text("Nothing now").foregroundStyle(.secondary) }
                ForEach(row.jobs) { job in Text(LiveDecoderRow.band(of: job)).monospacedDigit() }
            }
            VStack(alignment: .leading, spacing: 2) {
                if row.jobs.isEmpty { Text("Waiting").foregroundStyle(.secondary) }
                ForEach(row.jobs) { job in
                    Text(row.status(of: job) { DecodeClock.shared.both($0) })
                        .foregroundStyle(job.problem == nil ? Color.secondary : Color.orange)
                }
            }
        }
    }

    @ViewBuilder
    private var placeButton: some View {
        if row.place != nil, let decoder = PlacedDecoder.all.first(where: { $0.id == row.id }) {
            DecoderPlacePicker(decoders: decoders, decoder: decoder)
                .pickerStyle(.menu)
                .labelsHidden()
                .fixedSize()
                .help("Where \(decoder.name) looks for its signal. The Listen filter and the analysis band limit it to that part of the spectrum.")
                .accessibilityLabel("\(decoder.name) looks in")
        } else {
            Text(row.id == "dstar" ? "Listen frequency" : "Its own frequency").foregroundStyle(.secondary)
        }
    }
}

/// Meshtastic settings, channels and the node list.
private struct MeshTab: View {
    let controller: StationController
    @State private var name = ""
    @State private var key = ""
    @State private var problem: String?

    var body: some View {
        @Bindable var decoders = controller.decoders
        HStack(alignment: .top, spacing: 12) {
            Form {
                Section("Mesh") {
                    Picker("Region", selection: $decoders.settings.meshRegion) {
                        Text("US 902-928 MHz").tag(MeshtasticRegion.us.name)
                        Text("EU 868 MHz").tag(MeshtasticRegion.eu868.name)
                    }
                    ForEach(MeshtasticPreset.allCases, id: \.self) { preset in
                        Toggle(preset.displayName, isOn: presetBinding(preset))
                    }
                    TextField("Primary channel name", text: $decoders.settings.meshPrimaryChannelName, prompt: Text("preset name"))
                        .help("Sets the default frequency slot, as on the radios. Leave empty for the preset's own name.")
                    Stepper("Frequency slot \(slotText)", value: $decoders.settings.meshFrequencySlot, in: 0 ... 104)
                        .help("Meshtastic's frequency slot; 0 picks it from the channel name.")
                }
                Section("Channels you are a member of") {
                    if decoders.meshChannels.isEmpty {
                        Text("None. Packets are listed by sender, but nothing is read until you add a channel you belong to.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(decoders.meshChannels) { channel in
                        HStack {
                            Text(channel.name)
                            Spacer()
                            Button("Remove") { decoders.removeMeshChannel(channel) }
                        }
                    }
                    TextField("Name", text: $name)
                    SecureField("Key (base64)", text: $key)
                    Button("Add Channel") {
                        problem = decoders.addMeshChannel(name: name, psk: key)
                        if problem == nil {
                            name = ""
                            key = ""
                        }
                    }
                    .disabled(name.isEmpty || key.isEmpty)
                    Button("Add Default \(defaultPreset.displayName) Channel") { decoders.addDefaultMeshChannel(defaultPreset) }
                        .help("The public channel every new radio is on: the preset's name with key AQ==.")
                    if let problem { Text(problem).font(.caption).foregroundStyle(.orange) }
                    Text("Keys are kept in mesh-channels.json in Application Support, readable only by you. Direct messages are never read.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .frame(width: 330)
            Table(decoders.meshNodes) {
                TableColumn("Node") { (node: MeshNodeSummary) in Text(node.id).monospaced() }
                    .width(min: 90, ideal: 100)
                TableColumn("Name") { (node: MeshNodeSummary) in Text(nodeName(node)) }
                TableColumn("Packets") { (node: MeshNodeSummary) in Text("\(node.packets)").monospacedDigit() }
                    .width(min: 50, ideal: 60)
                TableColumn("Hops") { (node: MeshNodeSummary) in Text(node.hops.map(String.init) ?? "") }
                    .width(min: 40, ideal: 45)
                TableColumn("Direct level") { (node: MeshNodeSummary) in Text(level(node)).monospacedDigit() }
                    .width(min: 90, ideal: 120)
                TableColumn("Last heard (UTC)") { (node: MeshNodeSummary) in
                    Text(DecodeClock.shared.utcText(node.lastHeard)).monospacedDigit().help(DecodeClock.shared.full(node.lastHeard))
                }
                .width(min: 70, ideal: 110)
                TableColumn("Last heard (local)") { (node: MeshNodeSummary) in
                    Text(DecodeClock.shared.localText(node.lastHeard)).monospacedDigit().help(DecodeClock.shared.full(node.lastHeard))
                }
                .width(min: 70, ideal: 110)
            }
        }
    }

    private var defaultPreset: MeshtasticPreset { controller.decoders.settings.meshPresets.first ?? .longFast }

    private var slotText: String {
        let slot = controller.decoders.settings.meshFrequencySlot
        return slot == 0 ? "(from name)" : "\(slot)"
    }

    private func presetBinding(_ preset: MeshtasticPreset) -> Binding<Bool> {
        let decoders = controller.decoders
        return Binding(
            get: { decoders.settings.meshPresets.contains(preset) },
            set: { on in
                var list = decoders.settings.meshPresets.filter { $0 != preset }
                if on { list.append(preset) }
                decoders.settings.meshPresets = MeshtasticPreset.allCases.filter { list.contains($0) }
            }
        )
    }

    private func nodeName(_ node: MeshNodeSummary) -> String {
        switch (node.longName, node.shortName) {
        case let (long?, short?): return "\(long) (\(short))"
        case let (long?, nil): return long
        default: return ""
        }
    }

    private func level(_ node: MeshNodeSummary) -> String {
        guard let power = node.directPowerDBFS else { return "" }
        let snr = node.directSNRDB.map { String(format: ", SNR %.0f dB", $0) } ?? ""
        return String(format: "%.0f dBFS", power) + snr
    }
}

/// An imported Marauder scan.
private struct WiFiTab: View {
    let controller: StationController

    var body: some View {
        let decoders = controller.decoders
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                #if os(macOS)
                Button("Import Flipper Marauder Scan…") {
                    if let url = DecoderPanels.open(types: [.data, .plainText], title: "Import a Marauder pcap or log") {
                        decoders.importFlipper(url: url)
                    }
                }
                #endif
                if let wifi = decoders.wifi {
                    Text("\(wifi.fileName): \(wifi.survey.accessPoints.count) access points").foregroundStyle(.secondary)
                    Spacer()
                    Button("Clear") { decoders.clearWiFi() }
                }
            }
            if let wifi = decoders.wifi {
                Table(sorted(wifi.survey.accessPoints)) {
                    TableColumn("Network") { (ap: IdentifiedAccessPoint) in Text(ap.value.ssid ?? "hidden") }
                    TableColumn("BSSID") { (ap: IdentifiedAccessPoint) in Text(ap.value.bssid?.description ?? "").monospaced() }
                        .width(min: 130, ideal: 140)
                    TableColumn("Channel") { (ap: IdentifiedAccessPoint) in Text(ap.value.channel.map(String.init) ?? "") }
                        .width(min: 50, ideal: 60)
                    TableColumn("Security") { (ap: IdentifiedAccessPoint) in Text(ap.value.security.rawValue.uppercased()) }
                        .width(min: 60, ideal: 80)
                    TableColumn("Strongest") { (ap: IdentifiedAccessPoint) in
                        Text(ap.value.strongestRSSIDBm.map { "\($0) dBm" } ?? "").monospacedDigit()
                    }
                    .width(min: 70, ideal: 80)
                }
                Text(clientsNote(wifi)).font(.caption).foregroundStyle(.secondary)
            } else {
                Text("Import a pcap or log saved by the Flipper Zero's ESP32 Marauder app (scanap, sniffbeacon or sniffpmkid). Access points are listed with their channel, security and signal level.")
                    .foregroundStyle(.secondary)
                Spacer()
            }
        }
    }

    private func sorted(_ list: [WiFiAccessPoint]) -> [IdentifiedAccessPoint] {
        let ordered = list.sorted { ($0.strongestRSSIDBm ?? Int.min) > ($1.strongestRSSIDBm ?? Int.min) }
        return ordered.enumerated().map { IdentifiedAccessPoint(id: $0.offset, value: $0.element) }
    }

    private func clientsNote(_ wifi: WiFiImport) -> String {
        var text = "\(wifi.survey.clients.count) probing devices were seen; their addresses are not listed, because they identify people's phones."
        if wifi.truncated { text += " The file ends early." }
        return text
    }
}

struct IdentifiedAccessPoint: Identifiable {
    let id: Int
    let value: WiFiAccessPoint
}
#endif

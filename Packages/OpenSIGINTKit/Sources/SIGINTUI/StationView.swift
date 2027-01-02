// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(MetalKit) && canImport(SwiftUI)
import SIGINTAnalysis
import SIGINTAudio
import SIGINTCore
import SIGINTDisplay
import SIGINTHackRF
import SIGINTMeasure
import SIGINTProfiles
import SIGINTSDRplay
import SIGINTSources
import SIGINTStation
import SwiftUI
import UniformTypeIdentifiers

/// The Phase 1 main screen: a receiver or a recording on a live Metal
/// waterfall, with tuning, gain, antenna, analysis band and recording
/// controls.
public struct StationView: View {
    @State private var controller: StationController
    @Environment(\.openWindow) private var openWindow

    /// A station screen with its own controller.
    public init() {
        _controller = State(initialValue: StationController())
    }

    /// A station screen for a controller the app shares with other windows
    /// (the inspectors).
    public init(controller: StationController) {
        _controller = State(initialValue: controller)
    }

    public var body: some View {
        HStack(spacing: 0) {
            Sidebar(controller: controller)
                .frame(width: Self.sidebarWidth)
                // Nothing in the sidebar draws over the spectrum next to it.
                .clipped()
            Divider()
            VStack(spacing: 0) {
                if let offer = controller.continueAnalysisOffer {
                    ContinueAnalysisBar(controller: controller, offer: offer)
                    Divider()
                }
                StatusBar(controller: controller)
                Divider()
                if let notice = controller.memories.notice {
                    MemoryNoticeBar(controller: controller, notice: notice)
                    Divider()
                }
                if !controller.messages.isEmpty {
                    MessageBar(controller: controller)
                    Divider()
                }
                if controller.sourceName == nil {
                    emptyState
                } else {
                    WaterfallView(controller: controller)
                    if controller.audio.enabled && !controller.listenZoom.poppedOut {
                        ListenZoomStrip(controller: controller)
                    }
                }
                if controller.decoders.panel.isShown, controller.sourceName != nil || controller.decoders.anyOn {
                    DecodePanel(controller: controller)
                }
                if controller.fileSource != nil {
                    Divider()
                    FileTransport(controller: controller)
                }
            }
        }
        .environment(controller)
        // From the Decode panel, a box's result or the mark of a signal sent to another program.
        .onChange(of: controller.decoders.openRequests) { openWindow(id: DecoderWindow.windowID) }
        .onAppear {
            let controller = controller
            controller.scanReceiversInBackground { controller.reopenLastReceiver() }
            #if os(macOS)
            controller.saveFolder.asksAtFirstSave = true
            #endif
        }
        #if os(macOS)
        // Back from Finder, a saved file may be gone.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            controller.checkSavedSignals()
        }
        // Release the receiver on quit, so the SDRplay service does not keep
        // it reserved for a process that is gone.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            controller.selfTest.stop(reason: "the app quit.", closing: true)
            controller.saveQuitSnapshot()
            controller.saveSession()
            controller.close()
            controller.finishRecordingsBeforeQuitting()
        }
        // Release the receiver before the Mac sleeps and reopen it on wake:
        // a stream left running across sleep wedges the SDRplay service.
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)) { _ in
            controller.systemWillSleep()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)) { _ in
            controller.systemDidWake()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.screensDidSleepNotification)) { _ in
            controller.screensDidSleep()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.screensDidWakeNotification)) { _ in
            controller.screensDidWake()
        }
        #endif
        #if os(macOS)
        .sheet(isPresented: $controller.showingSaveFolder, onDismiss: { controller.decideSaveFolderLater() }) {
            SaveFolderSheet(controller: controller)
        }
        #endif
        .sheet(isPresented: $controller.showingSaveAnalysis, onDismiss: { controller.askWaitingSaveFolderQuestion() }) {
            SaveAnalysisPanel(controller: controller, mode: .menu) { _ in controller.showingSaveAnalysis = false }
        }
        .sheet(isPresented: $controller.showingOpenAnalysis) {
            OpenAnalysisPanel(controller: controller) { controller.showingOpenAnalysis = false }
        }
        .memorySheets(controller)
        .sheet(item: $controller.pendingRawImport) { draft in
            RawImportSheet(controller: controller, draft: draft)
        }
        .fileImporter(isPresented: $controller.showingImporter, allowedContentTypes: UTType.recordingTypes) { result in
            if case .success(let url) = result { controller.openRecording(url: url) }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first else { return false }
            controller.openRecording(url: url)
            return true
        }
    }

    static let sidebarWidth: CGFloat = 300

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "dot.radiowaves.left.and.right")
                .font(.system(size: 48))
                .foregroundStyle(.secondary)
            Text("Choose a receiver or open a recording")
                .font(.title2)
            Text("Pick one from the Source menu on the left. The simulated receiver works without hardware.")
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }
}

// MARK: Status

/// Errors and refusals in full, on their own line under the status bar: it
/// is often too full to show them, and the sidebar section they concern may
/// be folded or scrolled away.
private struct MessageBar: View {
    let controller: StationController

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 4) {
                ForEach(controller.messages, id: \.self) { message in
                    Text(message)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            Button {
                controller.dismissMessages()
            } label: {
                Image(systemName: "xmark.circle.fill")
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .accessibilityLabel("Dismiss")
            .help("Dismiss")
        }
        .font(.callout)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.orange.opacity(0.15))
    }
}

private struct StatusBar: View {
    let controller: StationController

    /// What the bar shows, from everything down to the essentials. In a
    /// narrow window the least important items go first and whole, so
    /// warnings and the receiver's name are never squeezed.
    private enum Detail: Int {
        case essentials, listening, clock, timers, all
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            bar(.all)
            bar(.timers)
            bar(.clock)
            bar(.listening)
            bar(.essentials)
        }
        .font(.callout)
        // One line, always the same height: the display below never jumps as
        // numbers change.
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 22)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }

    private func bar(_ detail: Detail) -> some View {
        HStack(spacing: 16) {
            Text(controller.sourceName ?? "No source").font(.headline).lineLimit(1)
            if let center = controller.captureCenter {
                Text(FrequencyFormatting.string(hertz: center)).monospacedDigit().fixedSize()
            }
            if controller.captureRate > 0, detail != .essentials {
                Text(FrequencyFormatting.sampleRate(controller.captureRate)).monospacedDigit().foregroundStyle(.secondary).fixedSize()
            }
            if controller.overloaded || controller.receiver != nil {
                // Its place is kept while there is no overload, so the other
                // items don't come and go with it.
                Label("Overload", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .fixedSize()
                    .opacity(controller.overloaded ? 1 : 0)
                    .accessibilityHidden(!controller.overloaded)
            }
            if controller.droppedSamples > 0 {
                Text("\(controller.droppedSamples) samples dropped").monospacedDigit().foregroundStyle(.orange).fixedSize()
                    .help("Samples the receiver delivered that the app could not take in time, counted since the stream started or was last reconfigured. They show as gaps in recordings.")
            }
            // The word alone: the time and size are beside the Stop button.
            if let recording = RecordingLabel.indicator(iq: controller.isRecording, audio: controller.isRecordingAudio) {
                Label(recording.text, systemImage: "record.circle.fill")
                    .foregroundStyle(.red)
                    .fixedSize()
                    .help(recording.help)
            }
            #if os(macOS)
            if let saved = controller.savedRecording, !controller.isRecording {
                HStack(spacing: 4) {
                    Label("Saved \(saved.lastPathComponent)", systemImage: "checkmark.circle")
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: 220, alignment: .leading)
                        .help(saved.path)
                    Button("Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([StationController.recordingFiles(saved)[0]])
                    }
                    .buttonStyle(.link)
                    Button {
                        controller.savedRecording = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .help("Dismiss")
                }
            }
            #endif
            if let stall = controller.stallMessage {
                Label(stall, systemImage: "exclamationmark.arrow.triangle.2.circlepath").foregroundStyle(.orange).help(stall)
                if controller.needsManualRestart {
                    Button("Restart") { controller.restartAfterStall() }
                }
            }
            Spacer(minLength: 0)
            if controller.audio.enabled {
                if let block = controller.listeningBlock {
                    // In place of the summary, and a warning, so it stays in
                    // a narrow window.
                    Label("Private band: no audio", systemImage: "hand.raised")
                        .foregroundStyle(.orange)
                        .fixedSize()
                        .help(block.localizedDescription)
                } else if detail != .essentials {
                    Label(listeningSummary, systemImage: controller.audio.output == .speakers && !controller.audio.muted ? "speaker.wave.2" : "speaker.slash")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
            }
            TimerStrip(controller: controller, showsTimers: detail.rawValue >= Detail.timers.rawValue,
                       showsClock: detail.rawValue >= Detail.clock.rawValue)
            if controller.sourceName != nil, detail == .all {
                Text(controller.pointerSet == .navigate ? "Hold ⇧ analyze · ⌥ measure · ⌘ view" : controller.pointerSet.legend)
                    .font(.caption)
                    .foregroundStyle(controller.pointerSet == .navigate ? .secondary : .primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    // The same ideal width for every text, so holding a key
                    // doesn't change which items fit.
                    .frame(minWidth: 0, idealWidth: 220, alignment: .leading)
                    .help("Mouse and trackpad: plain clicks and drags navigate and listen, ⇧ analyzes, ⌥ measures, ⌘ works the view. "
                          + "Hold a key to see its commands here. Without a key: " + PointerSet.navigate.legend + ".")
            }
        }
    }
}

/// The chosen timers, updated every second by their own timeline, plus a
/// menu to choose them and open the event log.
private struct TimerStrip: View {
    let controller: StationController
    var showsTimers = true
    var showsClock = true
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        HStack(spacing: 10) {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                HStack(spacing: 10) {
                    ForEach(StationTimer.allCases.filter { showsTimers && controller.visibleTimers.contains($0) }) { timer in
                        if let seconds = controller.elapsed(timer, at: context.date) {
                            Text(timer.name + " " + StationTimer.format(seconds))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                                .fixedSize()
                                .help(timer.help)
                        }
                    }
                    // The wall clock, so a screenshot of a frozen screen shows when it froze.
                    if showsClock {
                        Text(context.date, format: .dateTime.hour().minute().second())
                            .monospacedDigit()
                            .foregroundStyle(.tertiary)
                            .fixedSize()
                            .help("Time of the last screen update. If it stops moving, the screen has frozen.")
                    }
                }
            }
            Menu {
                #if os(macOS)
                OpenSettingsButton(controller: controller, title: "Choose Timers…", tab: .general)
                #else
                ForEach(StationTimer.allCases) { timer in
                    Toggle(timer.name, isOn: Binding(get: { controller.visibleTimers.contains(timer) },
                                                     set: { controller.setTimer(timer, shown: $0) }))
                }
                #endif
                Divider()
                Button("Show System Log") { openWindow(id: EventLogWindow.windowID) }
            } label: {
                Image(systemName: "timer")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Choose which timers show here, or open the event log. All timers are tracked all the time.")
        }
    }
}

extension StatusBar {
    var listeningSummary: String {
        let demod = controller.audio.demod
        let vfo: String = FrequencyFormatting.string(hertz: demod.vfoFrequency, decimals: 3)
        let width: String = FrequencyFormatting.string(hertz: demod.bandwidth, decimals: 1)
        return "\(controller.audio.mode.name) \(vfo) · \(width)"
    }
}

/// Plays, pauses and moves the open recording, as a video player does: while
/// the slider is dragged the waterfall and spectrum show the place it is at,
/// drawn from the file, and the recording moves there once it is let go.
/// The whole recording in small, above the playback slider, with a line at
/// the place shown.
private struct OverviewStrip: View {
    let overview: RecordingOverview
    let colors: WaterfallColors
    let place: Double
    let move: @MainActor (Double) -> Void
    let end: @MainActor () -> Void
    @State private var picture: CGImage?

    var body: some View {
        GeometryReader { geometry in
            let width: CGFloat = max(geometry.size.width, 1)
            ZStack(alignment: .leading) {
                if let picture {
                    Image(decorative: picture, scale: 1).resizable().interpolation(.medium)
                } else {
                    Color.black
                }
                Rectangle()
                    .fill(.white)
                    .frame(width: 2)
                    .shadow(color: .black, radius: 1)
                    .offset(x: width * CGFloat(place) - 1)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in move(min(max(Double(value.location.x / width), 0), 1)) }
                .onEnded { _ in end() })
        }
        .frame(height: 32)
        .clipShape(RoundedRectangle(cornerRadius: 3))
        .help(overview.help)
        // The slider says and does the same.
        .accessibilityHidden(true)
        .onAppear { draw() }
        .onChange(of: overview) { draw() }
        .onChange(of: colors) { draw() }
    }

    private func draw() {
        let levels = overview.levels
        let scale = DisplayScale(floorDB: Float(levels.lowerBound), ceilingDB: Float(levels.upperBound))
        picture = WaterfallImage.make(lines: overview.rows, columns: 2_048, scale: scale, colors: colors)
    }
}

private struct FileTransport: View {
    let controller: StationController
    /// Where the slider is held, 0 to 1.
    @State private var held: Double?

    var body: some View {
        HStack(spacing: 12) {
            Button {
                controller.toggleFilePlayback()
            } label: {
                Image(systemName: controller.isPlayingFile ? "pause.fill" : "play.fill").frame(width: 20)
            }
            .keyboardShortcut(.space, modifiers: [])
            .help(controller.isPlayingFile ? "Pause (Space)" : "Play (Space)")
            .accessibilityLabel(controller.isPlayingFile ? "Pause" : "Play")
            VStack(spacing: 2) {
                if let overview = controller.overview {
                    OverviewStrip(overview: overview, colors: controller.waterfall.colors, place: held ?? controller.fileProgress,
                                  move: drag(to:), end: endDrag)
                        // The slider's knob stops half its width from the ends.
                        .padding(.horizontal, 10)
                }
                slider
            }
            VStack(alignment: .trailing, spacing: 6) {
                if let overview = controller.overview {
                    Text(overview.title)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize()
                        .help(overview.help)
                }
                readout
            }
        }
        .padding(10)
    }

    private var slider: some View {
        Slider(value: place, in: 0 ... 1) { Text("Place in the recording") } onEditingChanged: { editing in
            if editing {
                controller.beginBrowsing()
                held = controller.fileProgress
            } else {
                endDrag()
            }
        }
        .labelsHidden()
        .help("Place in the recording\nDrag to see another moment: left is earlier, right is later. Let go to carry on from there.")
    }

    /// A click or drag on the overview does what the slider does.
    private func drag(to fraction: Double) {
        if held == nil { controller.beginBrowsing() }
        held = fraction
        controller.browse(toFraction: fraction)
    }

    private func endDrag() {
        held = nil
        controller.endBrowsing()
    }

    private var place: Binding<Double> {
        Binding(get: { held ?? controller.fileProgress }, set: { value in
            // Moved without a drag (the keyboard, VoiceOver): at once.
            guard held != nil else { return controller.movePlayback(toFraction: value) }
            held = value
            controller.browse(toFraction: value)
        })
    }

    @ViewBuilder private var readout: some View {
        if let clock = controller.playbackClock {
            let text: String = held.map { clock.moveText(from: controller.fileProgress, to: $0) } ?? clock.text(at: controller.fileProgress)
            // As wide as its longest text, so the slider keeps its length.
            Text(clock.widestText)
                .hidden()
                .overlay(alignment: .trailing) { Text(text).foregroundStyle(held == nil ? .secondary : .primary) }
                .font(.caption.monospacedDigit())
                .lineLimit(1)
                .fixedSize()
                .help(clock.help)
        }
    }
}

// MARK: Controls

/// The sidebar: the controls that stay in view, the tabs, and the chosen
/// tab's sections (`SidebarTab.sections`), which scroll.
private struct Sidebar: View {
    @Bindable var controller: StationController

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                if controller.sourceName != nil { PinnedControls(controller: controller) }
                Picker("Sidebar tab", selection: $controller.sidebarTab) {
                    ForEach(SidebarTab.allCases) { tab in Text(tab.title).tag(tab) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .help(SidebarTab.allCases.map(\.help).joined(separator: "\n") + "\n⌘1, ⌘2 and ⌘3 switch.")
            }
            .frame(width: StationView.sidebarWidth - 24, alignment: .leading)
            .padding(12)
            Divider()
            ScrollView {
                // A fixed width, leading-aligned: content a little too wide
                // for the column then runs off the right edge instead of
                // being centered and clipped on the left.
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(controller.sidebarTab.sections.filter { isShown($0) }, id: \.self) { section in
                        Collapsible(controller: controller, section: section) { content(of: section) }
                    }
                }
                .frame(width: StationView.sidebarWidth - 24, alignment: .leading)
                .padding(12)
            }
            // Each tab starts at its top.
            .id(controller.sidebarTab)
        }
    }

    private func isShown(_ section: SidebarSection) -> Bool {
        switch section {
        case .receiver: return controller.receiver != nil
        case .audio: return controller.sourceName != nil
        default: return true
        }
    }

    @ViewBuilder
    private func content(of section: SidebarSection) -> some View {
        switch section {
        case .source: SourceSection(controller: controller)
        case .receiver: TuningSection(controller: controller)
        case .audio: ListenSection(controller: controller)
        case .memories: MemoriesSection(controller: controller)
        case .lists: ListsSection(controller: controller)
        case .display: DisplaySection(controller: controller)
        case .waterfall: WaterfallSection(controller: controller)
        case .analysisBand: AnalysisBandSection(controller: controller)
        case .events:
            // Small controls, so the list picker, buttons and sort menu fit the column.
            EventsSection(controller: controller).controlSize(.small)
        case .recording: RecordingSection(controller: controller)
        case .propagation: PropagationSection(controller: controller)
        }
    }
}

/// Zoom, Listen and the memory steps, above the tabs: all are used while
/// tuning, whichever tab is open.
private struct PinnedControls: View {
    let controller: StationController

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Zoom")
                Button { controller.zoom(by: 2) } label: { Image(systemName: "plus.magnifyingglass") }
                    .help("Zoom in (⌘=), centered on the listening frequency or the analysis band if one is on screen, else the middle. Pinch, or scroll with ⌘ held, to zoom at the pointer.")
                Button { controller.zoom(by: 0.5) } label: { Image(systemName: "minus.magnifyingglass") }
                    .help("Zoom out (⌘-).")
                Button { controller.zoomBack() } label: { Image(systemName: "arrow.uturn.backward") }
                    .disabled(!controller.canZoomBack)
                    .help("Back to the previous zoom (⌘[).")
                Button("Full span") { controller.zoomToFullSpan() }
                    .disabled(!controller.isZoomed)
                    .help("Show the whole capture (⌘0, or Esc while zoomed).")
            }
            HStack {
                Toggle("Listen", isOn: Binding(get: { controller.audio.enabled }, set: { controller.setAudioEnabled($0) }))
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .fixedSize()
                    .help("Listen to the signal under the VFO (⌘L). Its other controls are in the Radio tab.")
                Text(controller.summary(for: .audio) ?? "")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                // Always there, so nothing moves when Listen goes on.
                Button {
                    controller.audio.muted.toggle()
                } label: {
                    Image(systemName: controller.audio.muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .frame(width: 18)
                }
                .disabled(!controller.audio.enabled)
                .accessibilityLabel(controller.audio.muted ? "Unmute" : "Mute")
                .help("Mute the speakers (⌥⌘M).")
            }
            if !controller.memories.book.memories.isEmpty { MemoryStepRow(controller: controller) }
        }
    }
}

/// A sidebar section with a disclosure arrow. Folded, it is one line: the
/// title and the section's key values (such as the analysis band limits).
private struct Collapsible<Content: View>: View {
    @Bindable var controller: StationController
    let section: SidebarSection
    @ViewBuilder let content: () -> Content

    var body: some View {
        if controller.isCollapsed(section) {
            Button(action: toggle) {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.caption.bold())
                        .frame(width: 12)
                    Text(section.title).font(.headline).lineLimit(1).fixedSize()
                    if let summary = controller.summary(for: section) {
                        Text(summary)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .minimumScaleFactor(0.8)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Show the " + section.title + " controls.")
        } else {
            HStack(alignment: .top, spacing: 6) {
                Button(action: toggle) {
                    Image(systemName: "chevron.down")
                        .font(.caption.bold())
                        .frame(width: 12, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Fold this section to one line. Its key values stay visible.")
                content()
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func toggle() {
        withAnimation(.easeInOut(duration: 0.15)) { controller.toggleCollapsed(section) }
    }
}

private struct SectionTitle: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(.headline) }
}

private struct SourceSection: View {
    let controller: StationController

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionTitle("Source")
            HStack {
                Menu {
                    Section("Receivers") {
                        ForEach(devices) { device in
                            Button {
                                controller.open(device)
                            } label: {
                                if controller.receiver != nil && controller.sourceName == device.name {
                                    Label(device.name, systemImage: "checkmark")
                                } else {
                                    Text(device.name)
                                }
                            }
                        }
                        ForEach(problems, id: \.self) { problem in
                            Text(problem)
                        }
                    }
                    Divider()
                    Button("Open Recording… (⌘O)") { controller.showingImporter = true }
                    Divider()
                    Button("Look for Receivers (⌘R)") { controller.scanReceiversInBackground() }
                } label: {
                    Text(controller.sourceName ?? "Choose a source").lineLimit(1)
                }
                .help("Choose a receiver or open a SigMF recording. Look for Receivers looks again for radios plugged in after the app started (⌘R).")
                if controller.sourceName != nil {
                    Button("Stop", role: .destructive) { controller.stop() }
                        .help("Stop and release the receiver. It will not reopen at the next launch until you choose it again.")
                }
            }
            Text("Plugged a receiver in after starting? Use Look for Receivers.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .opacity(controller.sourceName == nil ? 1 : 0)
                .frame(height: controller.sourceName == nil ? nil : 0)
        }
    }

    private var devices: [ReceiverDeviceInfo] {
        controller.catalog.flatMap(\.devices)
    }

    private var problems: [String] {
        controller.catalog.compactMap { entry in entry.problem.map { "\(entry.driverName): \($0)" } }
    }
}

private struct TuningSection: View {
    @Bindable var controller: StationController
    @State private var frequencyText = ""

    private var channel: Int { min(controller.displayedChannel, max(controller.channelSettings.count - 1, 0)) }
    private var isDual: Bool { controller.channelSettings.count > 1 }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Same title folded or open, and as the Receiver menu.
            SectionTitle("Receiver")
            if hasDualMode {
                Toggle("Dual tuner", isOn: Binding(get: { isDual }, set: { controller.setDualTuner($0) }))
                    .help("Run both RSPduo tuners at once, 2 MS/s each. Single tuner allows wider sample rates.")
                if isDual {
                    Text("Turn off to keep only the shown tuner.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            // The tuner list only when there is more than one to pick from;
            // with one, the controls below are all there is.
            if controller.sourceRows.count > 1 {
                SourcesList(controller: controller)
                Divider()
            }
            // The selected tuner's settings (the list's inspector).
            if isDual {
                Text(controller.sourceTitle(channel) + " settings")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            if controller.settings(forChannel: channel) != nil {
                BandControls(controller: controller)
                frequencyRow
                if let hit = controller.notchAtReceiverCenter {
                    NotchWarning(controller: controller, hit: hit, what: "This frequency")
                }
                InputSelector(controller: controller, channel: channel, isDual: isDual, isHackRF: isHackRF)
                AntennaRows(controller: controller)
                if !isDual { sampleRatePicker }
                gainControls
                AreaResetButton(controller: controller, area: .receiver, title: "Reset Gain and Filters")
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
        guard let profile = controller.receiver?.profile, let settings = controller.settings(forChannel: channel) else { return [] }
        return profile.issues(with: settings).map(\.description)
    }

    private func syncFrequencyText() {
        guard let settings = controller.settings(forChannel: channel) else { return }
        frequencyText = String(format: "%.6f", settings.centerFrequencyHz / 1e6)
    }

    @ViewBuilder
    private var frequencyRow: some View {
        HStack {
            Text("MHz")
            // The stepper belongs to the field, so it sits right against it.
            // Each control has its own help: one on the row covers theirs.
            HStack(spacing: 2) {
                TextField("Frequency", text: $frequencyText)
                    .textFieldStyle(.roundedBorder)
                    .monospacedDigit()
                    .help("The receiver's center frequency in MHz. Type a value and press Return.")
                    .onSubmit {
                        if let mhz = Double(frequencyText) { controller.tune(to: mhz * 1e6) }
                        syncFrequencyText()
                    }
                Stepper("Tune", onIncrement: { tune(by: step) }, onDecrement: { tune(by: -step) })
                    .labelsHidden()
                    .help("Tunes the receiver up or down by \(FrequencyFormatting.string(hertz: step)), onto round frequencies. The step is about a tenth of the sample rate.")
            }
            MarkerFrequencyMenu { controller.tune(to: $0) }
        }
        TuningHistoryControls(history: controller.receiverHistory, what: "receiver",
                              step: { controller.stepReceiverHistory($0) },
                              go: { controller.goToReceiverHistory($0) })
    }

    private func tune(by hertz: Double) {
        guard let current = controller.settings(forChannel: channel)?.centerFrequencyHz, hertz != 0 else { return }
        controller.tune(to: TuningStep.stepped(current, by: hertz))
        syncFrequencyText()
    }

    /// Tuning step: about a tenth of the sample rate, rounded to 1, 2 or 5
    /// times a power of ten (200 kHz at 2 MS/s).
    private var step: Double { TuningStep.size(sampleRate: controller.settings(forChannel: channel)?.sampleRate ?? 0) }

    private var sampleRatePicker: some View {
        Picker("Sample rate", selection: Binding(
            get: { controller.settings(forChannel: 0)?.sampleRate ?? 0 },
            set: { rate in
                controller.updateSettings(forChannel: 0, restart: true) { $0.sampleRate = rate }
            }
        )) {
            ForEach(sampleRates, id: \.self) { rate in
                Text(FrequencyFormatting.sampleRate(rate)).tag(rate)
            }
        }
        .help("Samples per second. More shows more spectrum at once (about 80% of the rate is clean) but costs CPU and lowers ADC resolution at the highest rates. Changing it restarts the stream.")
    }

    private var sampleRates: [Double] {
        guard let settings = controller.settings(forChannel: 0),
              let mode = controller.receiver?.profile.mode(named: settings.modeName) else { return [] }
        switch mode.sampleRates {
        case .discrete(let rates): return rates
        case .range(let low, let high):
            let candidates: [Double] = [2e6, 3e6, 4e6, 5e6, 6e6, 8e6, 10e6, 12.5e6, 16e6, 20e6]
            return candidates.filter { $0 >= low && $0 <= high }
        }
    }

    /// One "Gain" block, its controls top to bottom in the order the
    /// signal meets them, built from what the receiver has: switchable
    /// filters (notches) at the input, the front end (LNA state, RF amp),
    /// the IF gain, then the overload status. The app applies no gain of
    /// its own before the display; Listen's AGC and volume stay in Listen.
    ///
    /// The stages that are the receiver's own sit in a light outlined box
    /// titled with its model, so they read apart from anything the app does;
    /// software stages would go below the box (there are none yet).
    private var gainControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Gain")
                .help("The receiver's gain stages, top to bottom in the order the signal meets them.")
            VStack(alignment: .leading, spacing: 4) {
                Text("In the \(receiverModel)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ReceiverFilterToggles(controller: controller, channel: channel)
                if isHackRF {
                    hackRFControls
                } else {
                    sdrplayGainControls
                }
                overloadNote
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.secondary.opacity(0.3)))
        }
    }

    private var receiverModel: String {
        guard let profile = controller.receiver?.profile else { return "receiver" }
        return profile.model ?? profile.name
    }

    /// Whether the tuner shown here is overloaded, now or in the last few
    /// seconds (the warning stays on so a flash isn't missed).
    private var tunerOverloaded: Bool {
        controller.overloadChannels.contains(channel)
    }

    /// The converter's level, last in the box as it is in the receiver:
    /// "No ADC overload" in grey, or "ADC overload: <what to try first>" in
    /// red (SDRplay's overload event and the HackRF's clipping check both
    /// watch the ADC), one line either way so nothing
    /// moves when it changes. Only for receivers that report overload.
    @ViewBuilder
    private var overloadNote: some View {
        if controller.receiver is any OverloadReporting {
            let on = tunerOverloaded
            HStack(spacing: 6) {
                Image(systemName: on ? "exclamationmark.triangle.fill" : "checkmark.circle")
                    .foregroundStyle(on ? Color.red : Color.secondary)
                Text(on ? "ADC overload: \(overloadAdvice)" : "No ADC overload")
                    .font(.caption)
                    .foregroundStyle(on ? Color.primary : Color.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .help(on
                  ? "ADC overload: more signal reaches the receiver's analog-to-digital converter, the last stage in this box, than it can take. That makes false signals and raises the noise. \(overloadDetail) The status bar shows it too. " + Self.frontEndNote
                  : "No ADC overload: the receiver's analog-to-digital converter, the last stage in this box, is not overloaded. If it is, this turns red and says what to change. " + Self.frontEndNote)
        }
    }

    /// What the overload line cannot see.
    static let frontEndNote = "An overload earlier, in the front end (the LNA), is not detected. Signs of one: signals where there shouldn't be any, and signals that drop by much more than the gain change when LNA state goes up one step."

    /// Fits one line of the sidebar: the first thing to try, in "turn
    /// down" words only (no "raise the reduction").
    private var overloadAdvice: String {
        if isHackRF { return "turn down Gain" }
        if isSDRplay {
            if controller.settings(forChannel: channel)?.gain.isFixed == true { return "turn down IF gain" }
            return nextLNAState.map { "turn down the LNA (state \($0))" } ?? "turn down the LNA"
        }
        return "turn the gain down"
    }

    /// The fuller advice, for the tooltip: first the stage just before the
    /// converter, then earlier ones if it doesn't clear.
    private var overloadDetail: String {
        if isHackRF { return "Turn down Gain first; if it stays, turn the RF amp off." }
        if isSDRplay {
            let lna = nextLNAState.map { "turn down the LNA too (state \($0))" } ?? "the LNA is already at its lowest gain"
            let first = controller.settings(forChannel: channel)?.gain.isFixed == true
                ? "Turn down IF gain first; if it stays, \(lna)"
                : "Receiver AGC is on, so \(lna)"
            return first + ", or switch on the notch for the strong band (top of this box)."
        }
        return "Turn the gain down."
    }

    /// The LNA state one step less gain than now, if there is one here.
    private var nextLNAState: Int? {
        let count = controller.lnaSteps(forChannel: channel).count
        return lnaState + 1 < count ? lnaState + 1 : nil
    }

    private var isSDRplay: Bool {
        controller.receiver is SDRplayReceiver || controller.receiver?.profile.id == ReceiverProfile.rspduo.id
    }

    private var isHackRF: Bool {
        controller.receiver is HackRFReceiver || controller.receiver?.profile.id == ReceiverProfile.hackrfOne.id
    }

    /// HackRF One: total IF plus baseband gain (no AGC), the RF amp and
    /// antenna power, with the input-limit warning always in view.
    private var hackRFControls: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle("RF amp (+11 dB)", isOn: hackRFOption(HackRFConfiguration.Option.amp))
                .help("Turns on the front-end amplifier. With it on, more than -5 dBm at the antenna port can destroy the HackRF.")
            NumberSlider(title: "Gain", value: Binding(
                get: {
                    if case .fixed(let dB)? = controller.settings(forChannel: channel)?.gain { return dB }
                    return 32
                },
                set: { value in
                    controller.updateSettings(forChannel: channel) { $0.gain = .fixed(dB: value.rounded()) }
                }
            ), range: 0 ... 102, step: 2, unit: "dB",
            help: "IF (0 to 40 dB in 8 dB steps) plus baseband (0 to 62 dB in 2 dB steps) gain. Start near 32 dB; lower it if Overload appears.")
            Label(HackRFConfiguration.inputLimitWarning(ampEnabled: hackRFFlag(HackRFConfiguration.Option.amp)),
                  systemImage: "exclamationmark.triangle")
                .font(.caption)
                .foregroundStyle(hackRFFlag(HackRFConfiguration.Option.amp) ? Color.orange : Color.secondary)
            if let warning = (controller.receiver as? HackRFReceiver)?.referenceWarning {
                Label(warning, systemImage: "clock.badge.exclamationmark")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
    }

    private func hackRFFlag(_ name: String) -> Bool {
        (controller.settings(forChannel: channel)?.driverOptions?[name] ?? 0) != 0
    }

    private func hackRFOption(_ name: String) -> Binding<Bool> {
        Binding<Bool>(
            get: { hackRFFlag(name) },
            set: { on in
                controller.updateSettings(forChannel: channel) { settings in
                    var options = settings.driverOptions ?? [:]
                    options[name] = on ? 1 : 0
                    settings.driverOptions = options
                }
            }
        )
    }

    private var sdrplayGainControls: some View {
        VStack(alignment: .leading, spacing: 4) {
            // The LNA (front end) comes before the IF gain in the signal path.
            if controller.receiver is SDRplayReceiver || controller.receiver?.profile.id == ReceiverProfile.rspduo.id {
                lnaPicker
            }
            Toggle("Receiver AGC", isOn: Binding(
                get: { !(controller.settings(forChannel: channel)?.gain.isFixed ?? true) },
                set: { on in controller.setReceiverAGC(on, forChannel: channel) }
            ))
            .help("Let the receiver set its own IF gain. Off gives a steady level, which measurements need; "
                  + "turning it off keeps the gain AGC was using.")
            if controller.settings(forChannel: channel)?.gain.isFixed == false {
                agcGainReading
            }
            if controller.settings(forChannel: channel)?.gain.isFixed == true {
                NumberSlider(title: "IF gain", value: Binding(
                    get: {
                        if case .fixed(let dB)? = controller.settings(forChannel: channel)?.gain { return dB }
                        return 0
                    },
                    set: { value in
                        controller.updateSettings(forChannel: channel) { $0.gain = .fixed(dB: value.rounded()) }
                    }
                ), range: gainRange, step: 1, unit: "dB less",
                help: "IF gain\nSlide right for more gain. The number is how much less than full IF gain: 48 means 48 dB less gain. "
                    + "SDRplay's own software calls this gain reduction, with the same number. "
                    + "Turn it up until weak signals show; turn it down if ADC overload appears or the noise floor jumps.",
                reversed: true, fieldWidth: 44)
                if (controller.receiver?.channelSettings.count ?? 1) > 1 {
                    gainApplyingNote
                }
            }
        }
    }

    /// With both tuners on, each gain change takes the receiver about 1.4 s;
    /// the line is kept when idle, so nothing moves when it appears.
    private var gainApplyingNote: some View {
        Text("Applying gain… (about 1.5 s with both tuners on)")
            .font(.caption)
            .foregroundStyle(.secondary)
            .oneLine()
            .opacity(controller.gainApplying ? 1 : 0)
            .help("With both tuners on, the SDRplay driver takes about 1.5 s for each gain change. "
                  + "The new gain is sent once the slider rests, and the picture changes when the receiver has it.")
    }

    /// What Receiver AGC is doing: the IF gain slider follows it, greyed out,
    /// with "Set by Receiver AGC" under it. One line is kept for it before
    /// the first report, so nothing moves when it arrives.
    private var agcGainReading: some View {
        let reading = controller.agcGainReductionDB[channel]
        return VStack(alignment: .leading, spacing: 1) {
            NumberSlider(title: "IF gain", value: .constant(reading ?? StationController.defaultIFGainReductionDB),
                         range: gainRange, step: 1, unit: "dB less",
                         help: "IF gain, set by Receiver AGC\nWhat the receiver's AGC is using now, as it reports it (updated twice a second). "
                             + "Turn AGC off to set it yourself: it starts from this value.",
                         reversed: true, fieldWidth: 44)
                .disabled(true)
                .opacity(reading == nil ? 0 : 1)
            Text(reading.map { String(format: "AGC: %.0f dB less", $0) } ?? "AGC: waiting for the receiver's first report")
                .font(.caption)
                .foregroundStyle(.secondary)
                .oneLine()
        }
    }

    /// The LNA state as a pop-up button listing the states that exist at
    /// this frequency and input, each with its gain reduction (measured
    /// where a guided level calibration covers it, else "≈" nominal).
    private var lnaPicker: some View {
        let steps = controller.lnaSteps(forChannel: channel)
        return Picker("LNA state", selection: Binding(
            get: { min(lnaState, max(steps.count - 1, 0)) },
            set: { value in
                controller.updateSettings(forChannel: channel) { settings in
                    var options = settings.driverOptions ?? [:]
                    options[SDRplayConfiguration.Option.lnaState] = Double(value)
                    settings.driverOptions = options
                }
            }
        )) {
            ForEach(steps) { step in Text(step.title).tag(step.state) }
        }
        .help("LNA state\nRF front-end attenuation: how much gain each state takes away at this frequency and input. 0 is full gain; pick a state with less gain near strong stations to avoid overload. "
              + Self.lnaSource(steps))
    }

    /// Where the LNA figures come from, for the tooltip.
    static func lnaSource(_ steps: [LNAStep]) -> String {
        let measured = steps.filter(\.measured).map(\.state)
        if measured.isEmpty {
            return "The figures are SDRplay's nominal values, so approximate; a guided level calibration (Levels tab) measures your unit's."
        }
        if measured.count == steps.count { return "The figures were measured on your unit by a guided level calibration." }
        return "Measured on your unit for states \(measured.map(String.init).joined(separator: ", ")); the rest are SDRplay's nominal values."
    }

    private var gainRange: ClosedRange<Double> {
        let range = controller.receiver?.profile.gainControl.manualGainRangeDB
        return (range?.minimum ?? 0) ... (range?.maximum ?? 60)
    }

    private var lnaState: Int {
        Int(controller.settings(forChannel: channel)?.driverOptions?[SDRplayConfiguration.Option.lnaState] ?? 0)
    }
}

/// The receiver's antenna inputs as a row of buttons, one per input, so every
/// input is in view; the chosen input's own settings sit in the box below
/// (coverage, bias-T or antenna power, signal chain; the notches are under Gain). Inputs
/// that can't receive the current frequency are greyed out with their limit.
private struct InputSelector: View {
    @Bindable var controller: StationController
    let channel: Int
    let isDual: Bool
    let isHackRF: Bool

    var body: some View {
        let choices = self.choices
        if !choices.isEmpty {
            let selected = controller.settings(forChannel: channel)?.inputName ?? choices[0].name
            VStack(alignment: .leading, spacing: 6) {
                Text("Antenna input")
                HStack(spacing: 4) {
                    ForEach(choices) { choice in
                        InputButton(choice: choice, isSelected: choice.name == selected) {
                            controller.updateSettings(forChannel: channel) { $0.inputName = choice.name }
                        }
                    }
                }
                if let current = choices.first(where: { $0.name == selected }) {
                    inputSettings(current)
                }
            }
        }
    }

    private var choices: [InputChoice] {
        guard let profile = controller.receiver?.profile else { return [] }
        return InputChoices.make(profile: profile, channel: channel, isDual: isDual,
                                 frequencyHz: controller.settings(forChannel: channel)?.centerFrequencyHz)
    }

    private func inputSettings(_ choice: InputChoice) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(choice.summary)
                .font(.caption)
                .foregroundStyle(.secondary)
                .help(choice.notes ?? "The input's frequency coverage and impedance.")
            if isSDRplay && choice.name == SDRplayConfiguration.tuner2Input {
                Toggle("Bias-T (4.7 V)", isOn: flag(SDRplayConfiguration.Option.biasT))
                    .help("Sends DC up the coax on this input to power an LNA or active antenna. "
                          + "Leave off for passive antennas, and never with anything on the line that shorts DC.")
            }
            if isHackRF {
                Toggle("Antenna power (3.3 V)", isOn: flag(HackRFConfiguration.Option.antennaPower))
                    .help("Powers an active antenna or LNA through the antenna port, up to 50 mA. Leave off for passive antennas.")
            }
            Text(controller.activeChain.map { "Signal chain: \($0.name)" } ?? "No signal chain for this input")
                .font(.caption)
                .foregroundStyle(.secondary)
                .help("The antennas, cables, filters and amplifiers on this input, set up in Calibration > Signal Chain.")
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.secondary.opacity(0.3)))
    }

    private var isSDRplay: Bool {
        controller.receiver is SDRplayReceiver || controller.receiver?.profile.id == ReceiverProfile.rspduo.id
    }

    private func flag(_ name: String) -> Binding<Bool> {
        Binding<Bool>(
            get: { (controller.settings(forChannel: channel)?.driverOptions?[name] ?? 0) != 0 },
            set: { on in
                controller.updateSettings(forChannel: channel) { settings in
                    var options = settings.driverOptions ?? [:]
                    options[name] = on ? 1 : 0
                    settings.driverOptions = options
                }
            }
        )
    }
}

/// One input in the input row: tuner, connector and, when greyed out, the
/// frequency limit that rules it out.
private struct InputButton: View {
    let choice: InputChoice
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        // The chosen input stays clickable even out of range, so it never
        // looks switched off; the issue line under the controls says why.
        let enabled = choice.isAvailable || isSelected
        Button(action: action) {
            VStack(spacing: 1) {
                if let tuner = choice.tuner {
                    Text(tuner).font(.caption2)
                }
                Text(choice.title)
                    .font(.callout)
                    .fontWeight(isSelected ? .semibold : .regular)
                if let limit = choice.limit {
                    Text(limit).font(.caption2)
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .frame(maxWidth: .infinity, minHeight: 30)
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(isSelected ? Color.white : Color.primary)
        .background(RoundedRectangle(cornerRadius: 6)
            .fill(isSelected ? Color.accentColor : Color.secondary.opacity(0.15)))
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.45)
        .help(helpText)
        .accessibilityLabel(choice.name)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var helpText: String {
        var text = "\(choice.name): \(choice.summary)."
        if let notes = choice.notes { text += " " + notes }
        if let limit = choice.limit { text += " Greyed out because it works only \(limit): tune into its range first." }
        return text
    }
}

/// The Band menu and the band-step buttons (layout C).
private struct BandControls: View {
    let controller: StationController
    @State private var naming = false
    @State private var newName = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Band")
                Menu {
                    BandMenuItems(controller: controller) { controller.tune(toBand: $0) }
                    Divider()
                    Section {
                        Button("Save Current as Band…") {
                            newName = ""
                            naming = true
                        }
                        if !controller.userBands.isEmpty {
                            Menu("Remove") {
                                ForEach(controller.userBands) { band in
                                    Button(band.name) { controller.removeUserBand(band) }
                                }
                            }
                        }
                    }
                } label: {
                    Text(controller.currentBand?.name ?? "Choose a band").lineLimit(1)
                }
                .help("Jump to a common band, grouped by service, or one of your own; your last few picks are at the top. Each shows its centre frequency, and bands this receiver can't tune are greyed out. When listening, the band's usual mode is picked too.")
            }
            HStack {
                Button {
                    controller.stepBand(-1)
                } label: {
                    Label("Down " + stepText, systemImage: "chevron.left").labelStyle(.titleAndIcon)
                }
                Button {
                    controller.stepBand(1)
                } label: {
                    Label("Up " + stepText, systemImage: "chevron.right").labelStyle(.titleAndIcon)
                }
            }
            .help("Step the receiver by its usable bandwidth, so steps tile the spectrum without gaps (⌘← and ⌘→). You can also drag on the display, or scroll sideways (Shift with a mouse wheel); while zoomed in, that moves the view first and the receiver only past the edge.")
        }
        .alert("Save Current as Band", isPresented: $naming) {
            TextField("Name", text: $newName)
            Button("Save") { controller.saveCurrentAsBand(named: newName) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Saves the span now on screen, and the audio mode if listening.")
        }
    }

    private var stepText: String {
        FrequencyFormatting.string(hertz: controller.usableWidth, decimals: 2)
    }
}

/// The sidebar's Listen section: the Listen controls, or, while the Listen
/// window is open, a note saying they are there.
private struct ListenSection: View {
    @Bindable var controller: StationController
    #if os(macOS)
    @Environment(\.dismissWindow) private var dismissWindow
    #endif

    var body: some View {
        if controller.listenZoom.poppedOut {
            VStack(alignment: .leading, spacing: 6) {
                SectionTitle("Listen")
                Text("The Listen controls and zoom are in the Listen window.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                #if os(macOS)
                Button("Bring Back Here") { dismissWindow(id: ListenScene.windowID) }
                    .help("Close the Listen window and put its controls and zoom back in this window.")
                #endif
            }
        } else {
            ListenControls(controller: controller)
        }
    }
}

/// Listening (layout A): demodulating the signal under the VFO to audio.
/// VFO, mode, filter, volume, squelch, AGC, output and WAV recording. Shown
/// in the sidebar, or in the Listen window when that is open.
/// A note that a frequency sits inside a receiver notch that is switched
/// on, with a button to switch it off.
struct NotchWarning: View {
    let controller: StationController
    let hit: NotchHit
    /// "This frequency" or "The listening frequency".
    let what: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
            Text("\(what) is inside the \(hit.filter.name), which is on and cuts it by \(Int(hit.stopband.rejectionDB)) dB or more.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button("Turn Off") { controller.turnOffNotch(hit) }
                .controlSize(.small)
                .help("Switch the \(hit.filter.name) off for this tuner. Turn it back on (under Gain) when you go back to frequencies it protects.")
        }
    }
}

/// A pop-up button with the standard access tones, or Off.
struct ToneSquelchPicker: View {
    let title: String
    @Binding var tone: Double?

    var body: some View {
        Picker(title, selection: $tone) {
            Text("Off").tag(Double?.none)
            // A tone from a file that isn't a standard one.
            if let tone, !CTCSSReader.standardTones.contains(tone) { Text(Self.text(tone)).tag(Double?.some(tone)) }
            ForEach(CTCSSReader.standardTones, id: \.self) { Text(Self.text($0)).tag(Double?.some($0)) }
        }
        .fixedSize()
        .help("Tone squelch\nListen stays silent in NFM until this access tone (CTCSS) is under the sound, which takes about half a second. "
              + "Not every repeater sends one: if Access tone shows none while you hear it, leave this off.")
    }

    private static func text(_ tone: Double) -> String { String(format: "%.1f Hz", tone) }
}

struct ListenControls: View {
    /// The CTCSS access tone heard on narrowband FM, read by itself. The
    /// line is always there in NFM, so nothing moves when a tone is found.
    private var accessToneRow: some View {
        let tone = controller.listenTone
        return HStack(spacing: 4) {
            Text("Access tone (CTCSS)").foregroundStyle(.secondary)
            Text(tone.map { String(format: "%.1f Hz", $0) } ?? "none heard")
                .monospacedDigit()
                .foregroundStyle(tone == nil ? .secondary : .primary)
        }
        .font(.caption)
        .oneLine()
        .help("Access tone (CTCSS)\nThe steady low tone (67 to 254.1 Hz) many repeaters and radios send under the voice to open squelch, "
              + "often called PL. Read from what you hear, shown only when one standard tone is clearly there; it can take a second or two.")
    }

    @Bindable var controller: StationController
    @State private var vfoText = ""
    /// A frequency entered outside the receiver's span, waiting on Move
    /// Receiver There or Cancel.
    @State private var outsideEntry: Double?

    private var demod: DemodSettings { controller.audio.demod }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                SectionTitle("Listen")
                Spacer()
                if controller.audio.enabled { AreaResetButton(controller: controller, area: .listen) }
                Toggle("On", isOn: Binding(get: { controller.audio.enabled }, set: { controller.setAudioEnabled($0) }))
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .help("Listen to the signal under the VFO: demodulate it and play it on the speakers (⌘L). Same as Listen Here on the display's menu.")
            }
            if controller.audio.enabled {
                vfoRow
                if let block = controller.listeningBlock {
                    Label(block.localizedDescription, systemImage: "hand.raised")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if controller.listeningOnReceiverCenter {
                    receiverCenterNote
                }
                // The Receiver section already warns when the center is
                // inside the same notch.
                if let hit = controller.notchAtVFO, hit != controller.notchAtReceiverCenter {
                    NotchWarning(controller: controller, hit: hit, what: "The listening frequency")
                }
                Picker("Mode", selection: Binding(get: { controller.audio.mode }, set: { controller.pickListenMode($0) })) {
                    ForEach(DemodMode.allCases) { Text($0.name).tag(ListenMode.analog($0)) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .help("Demodulator. AM: broadcast and aircraft. USB/LSB: voice on HF (LSB below 10 MHz by convention). CW: Morse, heard as a 700 Hz tone. NFM: VHF/UHF voice. WFM: FM broadcast (mono).")
                digitalModeRow
                if let note = controller.listenModeNote {
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2, reservesSpace: false)
                        .help("Why Listen picked this mode. Pick another and it stays.")
                }
                if controller.audio.digital == .dstar {
                    DStarListenRow(decoders: controller.decoders)
                    LevelMeter(levelDB: controller.audioLevelDB, thresholdDB: nil, open: true)
                        .frame(height: 6)
                } else if controller.audio.digital == .freedv {
                    freeDVControls
                } else {
                    soundControls
                }
                Text("Click the display to move the VFO; drag the cyan passband to move it, or its edge to change the width. The Listen Zoom under the waterfall shows the signal close up (drag the bar above it to resize; the white bracket on the spectrum marks what it covers).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .onAppear(perform: syncVFO)
        .onChange(of: controller.audio.demod.vfoFrequency) { syncVFO() }
        .onChange(of: controller.listenRange) {
            if let wanted = outsideEntry, controller.canListen(at: wanted) { outsideEntry = nil }
        }
    }

    /// The digital modes, on a row of their own: the sidebar has no room for
    /// more segments. Picking one ends the analog mode, and the other way round.
    private var digitalModeRow: some View {
        HStack(spacing: 6) {
            Text("Digital").font(.callout).foregroundStyle(.secondary)
            ForEach(DigitalMode.allCases) { mode in
                Toggle(mode.name, isOn: Binding(get: { controller.audio.digital == mode },
                                                set: { if $0 { controller.pickListenMode(.digital(mode)) } }))
                    .toggleStyle(.button)
                    .controlSize(.small)
                    .help(mode.help)
            }
            Spacer(minLength: 0)
        }
    }

    /// FreeDV has a fixed filter and no squelch, so only the volume, output and
    /// recording stay.
    @ViewBuilder
    private var freeDVControls: some View {
        FreeDVListenRow(controller: controller, freeDV: controller.decoders.freeDV)
        LevelMeter(levelDB: controller.audioLevelDB, thresholdDB: nil, open: true)
            .frame(height: 6)
        volumeRow
        outputPicker
        recordRow
    }

    /// The controls for sound, which a digital mode without sound leaves out.
    @ViewBuilder private var soundControls: some View {
        #if os(macOS)
        let hd = controller.decoders.hdRadio
        if hd.isOn || HDRadio.isOffered(controller.audio) { HDRadioListenRow(controller: controller, hd: hd) }
        let playsHD = hd.isPlaying
        #else
        let playsHD = false
        #endif
        filterRow.disabled(playsHD)
        if playsHD {
            Text("Mode, filter, squelch, noise blanker and notches act on the FM signal, not on HD sound.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        if demod.mode == .nfm {
            accessToneRow
            ToneSquelchPicker(title: "Tone squelch", tone: $controller.audio.demod.toneSquelchHz)
            if let tone = demod.toneSquelchHz, !controller.squelchOpen {
                Text(String(format: "Silent until tone %.1f Hz is heard", tone)).font(.caption).foregroundStyle(.orange).oneLine()
            }
        }
        volumeRow
        squelchRow.disabled(playsHD)
        ListenCleanupRows(controller: controller, valueColumn: Self.listenValueColumn, accessoryWidth: Self.listenAccessoryWidth)
            .disabled(playsHD)
        if demod.mode != .nfm && demod.mode != .wfm {
            Picker("AGC", selection: $controller.audio.demod.agc) {
                ForEach(AudioAGC.allCases) { Text($0.name).tag($0) }
            }
            .pickerStyle(.segmented)
            .help("Audio level control. Fast follows fading and CW quickly; Slow keeps SSB voice steady; Off uses a fixed gain, so loudness follows signal strength.")
        }
        outputPicker
        recordRow
    }

    private var outputPicker: some View {
        Picker("Output", selection: $controller.audio.output) {
            ForEach(AudioOutput.allCases) { Text($0.name).tag($0) }
        }
        .help("Speakers plays through the Mac's current output device. File only stays silent; use Record Audio to save a WAV.")
    }

    private func syncVFO() {
        vfoText = String(format: "%.6f", demod.vfoFrequency / 1e6)
    }

    /// Shown while the listening filter sits on the receiver's own center
    /// spike, which comes through as a tone or hum.
    private var receiverCenterNote: some View {
        // The button goes under the note: beside it, its title was cut off
        // in the sidebar's width.
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                Text("Listening on the receiver center, where the receiver makes its own spike.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button("Move Receiver Away") { controller.moveReceiverAwayFromVFO() }
                .controlSize(.small)
                .help("Retune the receiver so its center sits below the listening frequency, off the signal. The VFO stays where it is.")
        }
    }

    private var vfoRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("VFO MHz")
                TextField("VFO", text: $vfoText)
                    .textFieldStyle(.roundedBorder)
                    .monospacedDigit()
                    .help(vfoHelp)
                    .onSubmit {
                        if let mhz = Double(vfoText) { listen(at: mhz * 1e6) }
                        syncVFO()
                    }
                MarkerFrequencyMenu { listen(at: $0) }
            }
            TuningHistoryControls(history: controller.listenHistory, what: "listening",
                                  step: { controller.stepListenHistory($0) },
                                  go: { controller.goToListenHistory($0) })
            if let range = controller.listenRange {
                Text("Receiver hears \(StationController.rangeText(range))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .help("The clean part of the span the receiver is tuned to: its center frequency (under Receiver) sets it, and the filtered edges of the capture are left out. Listen picks a frequency inside it.")
            }
            Toggle("Receiver follows Listen", isOn: Binding(
                get: { controller.listenZoom.receiverFollowsListen },
                set: { controller.receiverFollowsListen = $0 }
            ))
            .controlSize(.small)
            .disabled(controller.fileSource != nil)
            .help("Receiver follows Listen\nTune Listen anywhere and the receiver comes along, parked to one side so its center spike stays off the signal. "
                  + "Small moves inside the clean span leave the receiver where it is, since each retune briefly interrupts the sound and the waterfall. "
                  + "Retuning the receiver carries Listen along. Not for recordings.")
            if let wanted = outsideEntry {
                outsideNote(wanted: wanted, typed: true)
            } else if controller.listeningOutsideReceiver {
                outsideNote(wanted: demod.vfoFrequency, typed: false)
            }
        }
    }

    private var vfoHelp: String {
        "The frequency being listened to. It moves within the span the receiver is tuned to without retuning the receiver; click the waterfall to set it. A frequency outside that span asks before moving the receiver."
    }

    /// Listens at `frequency` if the receiver's span holds it; otherwise
    /// leaves the VFO where it is and asks what to do.
    private func listen(at frequency: Double) {
        if controller.canListen(at: frequency) || (controller.followsListenNow && controller.receiverCanReach(frequency)) {
            outsideEntry = nil
            controller.listen(at: frequency)
        } else {
            outsideEntry = frequency
        }
    }

    /// Says a frequency is outside what the receiver hears, and offers to
    /// move the receiver there. `typed` is an entry that was not taken; the
    /// other case is a VFO left behind by a retune.
    private func outsideNote(wanted: Double, typed: Bool) -> some View {
        let reachable = controller.receiverCanReach(wanted)
        let mhz = String(format: "%.6f MHz", wanted / 1e6)
        let message: String
        if typed {
            message = reachable
                ? "\(mhz) is outside what the receiver is tuned to. The VFO stayed where it was."
                : "\(mhz) is outside what this receiver can tune to. The VFO stayed where it was."
        } else {
            message = "The VFO is outside what the receiver is tuned to, so nothing is heard."
        }
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 6) {
                Spacer(minLength: 0)
                if reachable {
                    Button("Move Receiver There") {
                        outsideEntry = nil
                        controller.moveReceiver(toListenAt: wanted)
                    }
                    .help("Retune the receiver so \(mhz) is inside its span, then listen there. On a receiver with a center spike the center goes a little below, off the signal.")
                }
                if typed {
                    Button("Cancel") { outsideEntry = nil }
                        .help("Keep listening where you were.")
                } else {
                    Button("Bring VFO Back") { controller.bringVFOIntoReceiverSpan() }
                        .help("Move the VFO into the middle of the span the receiver is tuned to.")
                }
            }
            .controlSize(.small)
        }
    }

    private var filterRow: some View {
        HStack(spacing: 4) {
            NumberSlider(title: "Filter", value: Binding(get: { demod.bandwidth }, set: { controller.setFilterWidth($0) }),
                         range: demod.mode.bandwidthRange, logarithmic: true,
                         display: { FrequencyFormatting.string(hertz: $0, decimals: 1) },
                         help: "Width of the channel filter. Narrower cuts noise and neighbors; too narrow muffles the signal. Typical: AM 6–10 kHz, SSB 2.4–3 kHz, CW 200–500 Hz, NFM 12.5 kHz, WFM 180 kHz. Type 2.7k for 2.7 kHz.",
                         fieldWidth: 90, valueColumn: Self.listenValueColumn)
            FilterResetButton(controller: controller)
                .frame(width: Self.listenAccessoryWidth)
        }
    }

    /// Two significant figures, so the slider lands on tidy widths.
    static func rounded(_ hertz: Double) -> Double {
        let magnitude = pow(10, floor(log10(max(hertz, 1))) - 1)
        return (hertz / magnitude).rounded() * magnitude
    }

    /// The Listen rows' value column (field and unit) and the button
    /// after it, the same in every row so the sliders line up.
    static let listenValueColumn: CGFloat = 90
    static let listenAccessoryWidth: CGFloat = 22

    private var volumeRow: some View {
        HStack(spacing: 4) {
            NumberSlider(title: "Volume", value: Binding(
                get: { Double(controller.audio.volume) * 100 },
                set: { controller.audio.volume = Float($0 / 100) }
            ), range: 0 ... 100, step: 1, unit: "%", help: "Speaker volume. Does not change what goes into a WAV file.",
                         fieldWidth: 40, valueColumn: Self.listenValueColumn)
            Button {
                controller.audio.muted.toggle()
            } label: {
                Image(systemName: controller.audio.muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
            }
            .buttonStyle(.borderless)
            .frame(width: Self.listenAccessoryWidth)
            .accessibilityLabel(controller.audio.muted ? "Unmute" : "Mute")
            .help("Mute the speakers.")
        }
    }

    private var squelchRow: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Toggle("Squelch", isOn: Binding(
                    get: { demod.squelchDB != nil },
                    set: { on in controller.audio.demod.squelchDB = on ? (controller.audioLevelDB + 6).rounded() : nil }
                ))
                .help("Mute the audio while the channel is quieter than the threshold. Turning it on sets the threshold 6 dB above the current level.")
                Spacer()
            }
            if let threshold = demod.squelchDB {
                NumberSlider(title: "Level", value: Binding(get: { threshold }, set: { controller.audio.demod.squelchDB = $0.rounded() }),
                             range: -140 ... 0, step: 1, unit: "dB",
                             help: "Squelch threshold: channel power in dBFS at which audio opens (it closes 3 dB lower). The bar below shows the current level.",
                             fieldWidth: 48, valueColumn: Self.listenValueColumn)
                    .padding(.trailing, Self.listenAccessoryWidth + 4)
            }
            LevelMeter(levelDB: controller.audioLevelDB, thresholdDB: demod.squelchDB, open: controller.squelchOpen)
                .frame(height: 6)
        }
    }

    private var recordRow: some View {
        VStack(alignment: .leading, spacing: 2) {
            if controller.isRecordingAudio {
                HStack {
                    Button("Stop Audio Recording") { controller.stopAudioRecording() }
                    RecordingProgress(seconds: controller.audioRecordingSeconds, bytesPerSecond: RecordingLabel.audioBytesPerSecond)
                }
            } else {
                Button("Record Audio (WAV)") { controller.startAudioRecording() }
                    .help("Save the demodulated audio as a 48 kHz, 16-bit mono WAV file in Recordings/Audio.")
            }
            Text(controller.audio.digital == nil ? "Saves only what you hear: the signal inside the filter." : "Saves only what you hear.")
                .font(.caption)
                .foregroundStyle(.secondary)
            if let url = controller.lastAudioRecording {
                Text(RecordingLabel.text(fileName: url.lastPathComponent, isRecording: controller.isRecordingAudio))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    .help("Recordings/Audio/" + url.lastPathComponent + ". Each recording gets its own file.")
            }
        }
    }
}

/// Noise blanker and automatic notch, under Squelch.
private struct ListenCleanupRows: View {
    @Bindable var controller: StationController
    let valueColumn: CGFloat
    let accessoryWidth: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Toggle("Noise blanker", isOn: blankerOn).help(Self.blankerHelp)
            if let level = controller.audio.blankerDB { blankerLevel(level) }
            notchToggle
            if controller.audio.automaticNotch { notchNote }
            MyNotchesRows(controller: controller)
        }
    }

    private var blankerOn: Binding<Bool> {
        Binding(get: { controller.audio.blankerDB != nil },
                set: { (on: Bool) in controller.audio.blankerDB = on ? NoiseBlanker.defaultThreshold : nil })
    }

    private static let blankerHelp: String = """
        Noise blanker
        Silences short, strong clicks, such as ignition, electric fences and switching noise, before the filter can stretch them. \
        It changes only what you hear and Record Audio; raw recordings, the display and the decoders are not touched.
        """

    private static let notchHelp: String = """
        Automatic notch
        Takes up to five steady whistles out of the sound, about half a second after they start, and keeps them out when they fade and return. For AM, USB, LSB and NFM voice; \
        not for CW, where the tone is the signal, or music, whose held notes it would remove. It changes only what you hear and Record Audio.
        """

    private func blankerLevel(_ level: Double) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            blankerNote("For short clicks and crackles, not steady hiss.")
            NumberSlider(title: "Silencing", value: Binding(get: { level }, set: { (new: Double) in controller.audio.blankerDB = new.rounded() }),
                         range: NoiseBlanker.thresholdRange, step: 1, unit: "dB",
                         help: "How far above the average signal a click must rise to be silenced. Further right silences weaker clicks too, and at some point the signal itself.",
                         reversed: true, fieldWidth: 48, valueColumn: valueColumn)
                .padding(.trailing, accessoryWidth + 4)
            sliderEnds
            blankerNote(String(format: "Clicks %.0f dB or more above the average signal go silent.", level))
            blankerNote(blankedText)
                .help("The share of the time that is silenced. Above about 5% the blanker takes signal too: move the slider left.")
        }
    }

    /// What each end of the blanker's slider does, under the slider itself.
    private var sliderEnds: some View {
        HStack(spacing: 0) {
            Text("Less")
            Spacer(minLength: 4)
            Text("More")
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
        .padding(.leading, 62)
        .padding(.trailing, valueColumn + accessoryWidth + 10)
    }

    private func blankerNote(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .monospacedDigit()
            .fixedSize(horizontal: false, vertical: true)
    }

    private var blankedText: String {
        controller.blankedPercent.map { (share: Double) -> String in String(format: "Now silent %.1f%% of the time", share) } ?? "No clicks silenced yet"
    }

    private var notchToggle: some View {
        Toggle("Automatic notch", isOn: $controller.audio.automaticNotch)
            .disabled(!AutomaticNotch.isUseful(in: controller.audio.demod.mode))
            .help(Self.notchHelp)
    }

    private var notchNote: some View {
        Text(notchText).font(.caption).foregroundStyle(.secondary).monospacedDigit()
    }

    private var notchText: String {
        guard AutomaticNotch.isUseful(in: controller.audio.demod.mode) else { return "Not used in \(controller.audio.demod.mode.name)" }
        let tones = controller.notchedTones.map { (tone: Double) -> String in String(format: "%.0f", tone) }
        return tones.isEmpty ? "No steady whistle heard" : "Removing " + tones.joined(separator: ", ") + " Hz"
    }
}

/// Channel power from -140 to 0 dBFS, with the squelch threshold marked.
private struct LevelMeter: View {
    let levelDB: Double
    let thresholdDB: Double?
    let open: Bool

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(Color.secondary.opacity(0.25))
                Capsule()
                    .fill(open ? Color.green : Color.gray)
                    .frame(width: width * Self.fraction(levelDB))
                if let thresholdDB {
                    Rectangle()
                        .fill(Color.primary)
                        .frame(width: 2)
                        .offset(x: width * Self.fraction(thresholdDB) - 1)
                }
            }
        }
        .accessibilityLabel("Signal level \(Int(levelDB)) dB")
    }

    static func fraction(_ db: Double) -> CGFloat {
        CGFloat(min(max((db + 140) / 140, 0), 1))
    }
}

/// The antenna profile on the chosen input, in the Receiver section.
private struct AntennaRows: View {
    let controller: StationController
    @State private var showingEditor = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if controller.antennas.isEmpty {
                Text("No antenna profiles yet.").font(.caption).foregroundStyle(.secondary)
            } else {
                Picker("Antenna profile", selection: Binding(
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
                .help("Describe an antenna (type, usable range) so the app can warn when the analysis band is outside it.")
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
            HStack {
                TextField("Highest MHz", value: $upperMHz, format: .number)
                MarkerRangeMenu { lower, upper in
                    if let lower { lowerMHz = lower / 1e6 }
                    if let upper { upperMHz = upper / 1e6 }
                }
            }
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
            HStack {
                SectionTitle(SidebarSection.display.title)
                Spacer()
                AreaResetButton(controller: controller, area: .display)
            }
            SidebarGroupTitle("Changes what your tools read")
            Picker("FFT size", selection: $controller.waterfall.fftSize) {
                ForEach(SpectrumAnalyzer.supportedSizes, id: \.self) { Text("\($0)").tag($0) }
            }
            .help(fftHelp)
            Toggle("Finer detail when zoomed", isOn: $controller.waterfall.zoomDetail)
                .help("On: zooming in analyzes the part on screen with finer bins by itself, as a larger FFT size would, and zooming out goes back. New lines get the detail; lines already drawn keep what they had. FFT size stays as set for the full span, detections and scans. Off: zooming only enlarges.")
            Picker("Window", selection: $controller.waterfall.window) {
                ForEach(SpectrumWindow.allCases) { Text($0.name).tag($0) }
            }
            .help("FFT window. Blackman-Harris: low leakage, good for weak signals beside strong ones. Hann: a little sharper, more leakage. Flat top: accurate levels, broad peaks. Rectangular: sharpest, but strong signals smear across the display.")
            NumberSlider(title: "Average", value: averaging, range: 0 ... 0.98, step: 0.01, decimals: 2,
                         help: "Smooths the spectrum and waterfall over successive FFTs. Higher hides noise and shows weak steady carriers, but blurs short bursts. 0 is off.")
            Text(resolution).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            SidebarGroupTitle("Changes only the picture")
            Toggle("Peak hold", isOn: $controller.waterfall.showPeakHold)
                .help("Keep the highest level seen in each bin, in orange, to catch intermittent signals.")
            Toggle("Decoder marks", isOn: $controller.waterfall.showDecoderMarks)
                .help("Violet marks with each running decoder's name, where it reads on the spectrum and waterfall. Decoding goes on without them.")
            BandPlanBarsMenu(controller: controller)
        }
    }

    private var fftHelp: String {
        var text = "Points per FFT. Larger gives finer frequency resolution and a lower noise floor per bin (about 3 dB per doubling, so the waterfall looks darker with a fixed range), but each line covers more time, so short bursts blur."
        if controller.captureRate > 0 {
            let size = Double(controller.waterfall.fftSize)
            let bin: String = FrequencyFormatting.string(hertz: controller.captureRate / size, decimals: 1)
            let time = size / controller.captureRate * 1_000
            text += " Now: bin " + bin + ", " + String(format: "%.2f ms", time) + " per FFT."
        }
        return text
    }

    /// Slider position 0 is no averaging; higher is smoother.
    private var averaging: Binding<Double> {
        Binding(
            get: { Double(1 - controller.waterfall.averaging) },
            set: { controller.waterfall.averaging = max(1 - Float($0), 0.02) }
        )
    }

    private var resolution: String {
        guard controller.captureRate > 0 else { return "" }
        let size = controller.waterfall.fftSize
        let binWidth = controller.shownBinWidth
        let rbw = binWidth * controller.waterfall.window.enbwBins(size: size)
        let bin: String = FrequencyFormatting.string(hertz: binWidth, decimals: 1)
        let rbwText: String = FrequencyFormatting.string(hertz: rbw, decimals: 1)
        return "Bin " + bin + " · RBW " + rbwText + (controller.spectrumDetail == nil ? "" : " (zoomed)")
    }
}

/// A small heading inside a section.
private struct SidebarGroupTitle: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 2)
    }
}

/// The band plan bars above the waterfall, each switched on or off in one
/// menu. Reads `displayChoices`, not `waterfall`, which Auto range changes
/// many times a second: an open menu could then not be clicked.
private struct BandPlanBarsMenu: View {
    @Bindable var controller: StationController

    var body: some View {
        HStack {
            Text("Band plan bars")
            Menu {
                Toggle("Band Names", isOn: choice(\.showBandNames))
                Toggle("Expected Modes", isOn: choice(\.showExpectedModes))
                Toggle("Channels", isOn: choice(\.showChannels))
                Toggle("My Entries", isOn: choice(\.showMine))
                Toggle("Memories", isOn: choice(\.showMemories))
                Divider()
                BandPlanColorsPicker(title: "Colors", controller: controller)
                Toggle("Color Key", isOn: $controller.showBandColorKey)
            } label: {
                Text(shownText)
            }
            .help("Narrow bars above the waterfall, from the band plans: the name of each band, the modes to expect there, and calling frequencies and channels such as CB, FRS and marine. They say what is usual, not what was detected. My Entries is what you added or imported in the Band Plan window. Memories are the ones you saved. Channels, My Entries and Memories show only when the receiver's span has some.")
        }
    }

    private var shownText: String {
        let choices = controller.displayChoices
        let shown = [choices.showBandNames, choices.showExpectedModes, choices.showChannels, choices.showMine, choices.showMemories].filter { $0 }.count
        return shown == 0 ? "None shown" : "\(shown) of 5 shown"
    }

    private func choice(_ path: WritableKeyPath<WaterfallSettings, Bool>) -> Binding<Bool> {
        let controller = controller
        return Binding(get: { controller.displayChoices[keyPath: path] }, set: { controller.waterfall[keyPath: path] = $0 })
    }
}

private struct AnalysisBandSection: View {
    @Bindable var controller: StationController

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionTitle(SidebarSection.analysisBand.title)
            SidebarGroupTitle("Analysis band")
            Toggle("Auto (whole capture)", isOn: Binding(
                get: { controller.analysisBand.mode == .auto },
                set: { auto in
                    if auto {
                        controller.removeAnalysisBand()
                    } else {
                        let band = controller.startingBand
                        controller.setAnalysisBand(band.lowerBound, band.upperBound)
                    }
                }
            ))
            .help("The band the live inspector, the intensity trace and radar analysis use. Detections do not follow it: they watch the whole span. Auto: no band is set, and they use the active box or what is on screen. Turn it off, type a number below, or ⇧-drag across the spectrum, to choose a band.")
            AnalysisBandFields(controller: controller)
            if controller.manualBand != nil {
                Button("Zoom to band") { controller.zoomToChosenBand() }
            } else {
                Text("Type an edge, a center or a width, or ⇧-drag across the spectrum, to choose a band.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(controller.analysisBandNotes, id: \.self) { note in
                Text(note).font(.caption).foregroundStyle(.orange)
            }
            InspectBandButton(controller: controller)
            SidebarGroupTitle("Background zones")
            BackgroundZoneRows(controller: controller)
        }
    }
}

/// The analysis band in numbers: its two edges, or its center and width.
/// All four always agree, and are empty while no band is set.
private struct AnalysisBandFields: View {
    let controller: StationController

    var body: some View {
        let band = controller.manualBand
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                MegahertzField(title: "From", value: band?.lowerBound,
                               help: "The band's lower edge in MHz. Type a value and press Return. The upper edge stays where it is; type a value above it and the whole band moves there, as wide as before.") {
                    controller.setAnalysisBand(.lower, to: $0)
                }
                Text("to")
                MegahertzField(title: "To", value: band?.upperBound,
                               help: "The band's upper edge in MHz. Type a value and press Return. The lower edge stays where it is; type a value below it and the whole band moves there, as wide as before.") {
                    controller.setAnalysisBand(.upper, to: $0)
                }
                Text("MHz").foregroundStyle(.secondary)
                MarkerRangeMenu(apply: setEdges)
            }
            HStack(spacing: 6) {
                Text("Center").frame(minWidth: 56, alignment: .leading)
                MegahertzField(title: "Center", value: band.map { ($0.lowerBound + $0.upperBound) / 2 },
                               help: "The middle of the band in MHz. Type a value and press Return. The width stays the same.") {
                    controller.setAnalysisBand(.center, to: $0)
                }
                Text("MHz").foregroundStyle(.secondary)
                MarkerFrequencyMenu { controller.setAnalysisBand(.center, to: $0) }
            }
            NumberSlider(title: "Width", value: Binding(
                get: {
                    let shown = controller.manualBand ?? controller.startingBand
                    return shown.upperBound - shown.lowerBound
                },
                set: { controller.setAnalysisBand(.width, to: $0) }
            ), range: StationController.narrowestAnalysisBand ... controller.widestAnalysisBand, logarithmic: true,
                         display: { controller.manualBand == nil ? "" : FrequencyFormatting.compact(hertz: $0) },
                         help: "How wide the band is. The center stays where it is. Type 25k for 25 kHz or 1.2M for 1.2 MHz; a number alone is in Hz.",
                         fieldWidth: 90, valueColumn: 90, isAutomatic: band == nil)
        }
    }

    /// Sets one or both edges from markers; turns Auto off.
    private func setEdges(_ lower: Double?, _ upper: Double?) {
        if let lower, let upper {
            controller.setAnalysisBand(lower, upper)
        } else if let lower {
            controller.setAnalysisBand(.lower, to: lower)
        } else if let upper {
            controller.setAnalysisBand(.upper, to: upper)
        }
    }
}

/// A frequency field in MHz that also takes a unit ("7100k"). Return, or
/// leaving the field, sets what was typed. Empty while `value` is nil.
private struct MegahertzField: View {
    let title: String
    let value: Double?
    let help: String
    let apply: (Double) -> Void

    @State private var entry = NumberEntry()
    @FocusState private var editing: Bool

    var body: some View {
        TextField(title, text: $entry.text)
            .textFieldStyle(.roundedBorder)
            .monospacedDigit()
            .focused($editing)
            .onSubmit(commit)
            .accessibilityLabel(title)
            .help(help)
            .onAppear(perform: sync)
            .onChange(of: shownText) { if !editing || entry.isUntouched { sync() } }
            .onChange(of: editing) { if !editing { commit() } }
    }

    private var shownText: String { value.map { String(format: "%.6f", $0 / 1e6) } ?? "" }

    private func sync() { entry.show(shownText) }

    private func commit() {
        if let hertz = entry.typed(plainUnit: 1e6) { apply(hertz) }
        sync()
    }
}

/// How long a recording has run and its size, beside its Stop button. Its
/// digits are all as wide, so it stays still while it counts.
private struct RecordingProgress: View {
    let seconds: Double
    let bytesPerSecond: Double

    var body: some View {
        Text(RecordingLabel.progress(seconds: seconds, bytesPerSecond: bytesPerSecond))
            .font(.callout.monospacedDigit())
            .foregroundStyle(.red)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .help("Time and size of this recording so far. A recording from memory starts with the seconds it saved.")
    }
}

private struct RecordingNote: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle")
            .font(.caption)
            .foregroundStyle(.orange)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct RecordingSection: View {
    @Bindable var controller: StationController

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                SectionTitle(SidebarSection.recording.title)
                if let made = controller.sessionRecordings.summary {
                    Text(made)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .help("I/Q recordings made since the app opened, and their size on disk. Automatic saves of detections and carriers aren't counted.")
                }
            }
            // A recording being played back has no receiver to record.
            if controller.receiver != nil {
                if controller.isRecording {
                    HStack {
                        Button("Stop I/Q Recording") { controller.stopRecording() }
                        RecordingProgress(seconds: controller.recordingSeconds,
                                          bytesPerSecond: StorageCheck.streamRate(sampleRate: controller.displayedSettings?.sampleRate ?? 0))
                    }
                } else {
                    Button("Record I/Q") { controller.startRecording() }
                        .help("Record the raw I/Q of the displayed channel as SigMF, with the receiver and antenna profiles.")
                    Button("Save Last \(HistoryFormat.seconds(controller.rollingBufferSeconds)) of I/Q") {
                        controller.recordFromBuffer(seconds: controller.rollingBufferSeconds)
                    }
                    .help("Start an I/Q recording with what is already in memory. It keeps recording until you stop it.")
                }
            }
            if controller.receiver != nil, let span = controller.recordedSpan {
                Text("Saves everything the receiver captures, \(span), not only what you hear.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let problem = controller.recordingProblem {
                Label(problem.message, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let room = controller.recordingRoomText {
                Text(room)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .help("What a recording writes at this sample rate, and how long the save folder's drive has room for. Recording stops by itself before the drive is full.")
            }
            if controller.isRecording, controller.recordingSkippedSeconds > 0 {
                RecordingNote(String(format: "%.1f s missing: the drive can't keep up.", controller.recordingSkippedSeconds))
            } else if let warning = controller.recordingDriveWarning {
                RecordingNote(warning)
            }
            RawBufferRows(controller: controller)
            if let url = controller.lastRecording {
                Text(RecordingLabel.text(fileName: url.lastPathComponent, isRecording: controller.isRecording))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    .help("Recordings/" + url.lastPathComponent + " (.sigmf-meta and .sigmf-data). Each recording gets its own file pair.")
                #if os(macOS)
                if !controller.isRecording {
                    Button("Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([StationController.fileToReveal(url)])
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                    .help(url.deletingLastPathComponent().path)
                }
                #endif
            }
        }
    }
}
#endif

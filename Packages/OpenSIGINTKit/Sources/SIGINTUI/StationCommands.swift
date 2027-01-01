// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if os(macOS) && canImport(SwiftUI)
import SIGINTAudio
import SIGINTSources
import SwiftUI

/// The menu bar. It follows the Mac's layout (File, Edit, View, Window,
/// Help) and adds five menus: Receiver, Listen, Analysis, Decode and Tools.
/// A command that can't be used now is gray, not gone, so each keeps its
/// place.
public struct StationCommands: Commands {
    @Bindable var controller: StationController
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openURL) private var openURL

    public init(controller: StationController) {
        self.controller = controller
    }

    public var body: some Commands {
        aboutItem
        fileMenu
        viewMenu
        receiverMenu
        listenMenu
        analysisMenu
        decodeMenu
        toolsMenu
        helpMenu
    }

    // MARK: About

    /// The standard About window, with the build number and commit, so a
    /// screenshot says exactly which build is running.
    private var aboutItem: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About open-SIGINT-station") {
                let version = AppVersion.current
                var credits = "Receive-only spectrum monitoring and signal analysis. Free for noncommercial use (PolyForm Noncommercial 1.0.0)."
                if let commit = version.commit { credits += "\nCommit " + commit }
                NSApp.orderFrontStandardAboutPanel(options: [
                    .applicationVersion: version.buildText,
                    .credits: NSAttributedString(string: credits, attributes: [.font: NSFont.systemFont(ofSize: 11)]),
                ])
            }
        }
    }

    // MARK: File

    private var fileMenu: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Open Recording…") { controller.showingImporter = true }
                .keyboardShortcut("o", modifiers: .command)
            Divider()
            Button("Save Analysis…") { controller.showingSaveAnalysis = true }
                .keyboardShortcut("s", modifiers: .command)
            Button("Open Analysis…") { controller.showingOpenAnalysis = true }
                .keyboardShortcut("o", modifiers: [.command, .shift])
            Button(restoreLastTitle) {
                for id in controller.restoreLastAnalysis() { openWindow(id: InspectorScene.windowID, value: id) }
            }
            .disabled(controller.analysisToContinue == nil)
            Divider()
            if controller.isRecording {
                Button("Stop I/Q Recording") { controller.stopRecording() }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
            } else {
                Button("Record I/Q") { controller.startRecording() }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
                    .disabled(controller.receiver == nil)
            }
            Button("Save Last \(HistoryFormat.seconds(controller.rollingBufferSeconds)) of I/Q") {
                controller.recordFromBuffer(seconds: controller.rollingBufferSeconds)
            }
            .disabled(controller.receiver == nil)
            if controller.isRecordingAudio {
                Button("Stop Audio Recording") { controller.stopAudioRecording() }
            } else {
                Button("Record Audio (WAV)") { controller.startAudioRecording() }
                    .disabled(!controller.audio.enabled)
            }
            Divider()
            Button("Export Wi-Fi Capture for Wireshark…") { WiFiExport.run() }
            Divider()
            Button("Show Recordings in Finder") {
                controller.checkSaveFolder()
                MonitorWindow.reveal(controller.recordingsDirectory)
            }
            OpenSettingsButton(controller: controller, title: "Save Folder Settings…", tab: .files)
        }
    }

    private var restoreLastTitle: String {
        guard let last = controller.analysisToContinue else { return "Restore Last Analysis" }
        return last.automatic ? "Restore Last Session" : "Restore Last Analysis (\(last.name))"
    }

    // MARK: View

    private var viewMenu: some Commands {
        CommandGroup(before: .toolbar) {
            Button(controller.layout.showsSidebar ? "Hide Sidebar" : "Show Sidebar") { controller.layout.showsSidebar.toggle() }
                .keyboardShortcut("s", modifiers: [.command, .control])
            Button(controller.layout.showsDetails ? "Hide Details" : "Show Details") { controller.layout.showsDetails.toggle() }
                .keyboardShortcut("i", modifiers: [.command, .option])
            Divider()
            Button("Zoom In") { controller.zoom(by: 2) }
                .keyboardShortcut("=", modifiers: .command)
            Button("Zoom Out") { controller.zoom(by: 0.5) }
                .keyboardShortcut("-", modifiers: .command)
            Button("Zoom Back") { controller.zoomBack() }
                .keyboardShortcut("[", modifiers: .command)
                .disabled(!controller.canZoomBack)
            Button("Full Span") { controller.zoomToFullSpan() }
                .keyboardShortcut("0", modifiers: .command)
                .disabled(!controller.isZoomed)
            Divider()
            Button("More Time on Screen") { controller.changeTimeScale(by: 1) }
                .keyboardShortcut("[", modifiers: [.command, .option])
                .disabled(!controller.canShowMoreTime)
            Button("Less Time on Screen") { controller.changeTimeScale(by: -1) }
                .keyboardShortcut("]", modifiers: [.command, .option])
                .disabled(!controller.canShowLessTime)
            Divider()
            Toggle("Peak Hold", isOn: displayChoice(\.showPeakHold))
                .keyboardShortcut("p", modifiers: [.command, .option])
            Toggle("Auto Range", isOn: displayChoice(\.autoScale))
            Toggle("Decoder Marks", isOn: displayChoice(\.showDecoderMarks))
            Toggle("Decode Panel", isOn: Binding(get: { controller.decoders.panel.isShown }, set: { controller.decoders.panel.isShown = $0 }))
            Menu("Band Plan Bars") {
                Toggle("Band Names", isOn: displayChoice(\.showBandNames))
                Toggle("Expected Modes", isOn: displayChoice(\.showExpectedModes))
                Toggle("Channels", isOn: displayChoice(\.showChannels))
                Toggle("My Band Plan Entries", isOn: displayChoice(\.showMine))
                Toggle("Memories", isOn: displayChoice(\.showMemories))
                Divider()
                BandPlanColorsPicker(title: "Band Plan Colors", controller: controller)
                Toggle("Band Plan Color Key", isOn: $controller.showBandColorKey)
            }
            BandPlanMenuItem()
            Divider()
            ForEach(Array(SidebarTab.allCases.enumerated()), id: \.element) { index, tab in
                Toggle("Sidebar: " + tab.title, isOn: Binding(get: { controller.layout.showsSidebar && controller.sidebarTab == tab },
                                                              set: { if $0 { controller.showSidebar(tab) } }))
                    .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
            }
            Button("Fold All Sidebar Sections") { controller.setAllCollapsed(true) }
            Button("Open All Sidebar Sections") { controller.setAllCollapsed(false) }
            Divider()
        }
    }

    /// Reads `displayChoices`, not `waterfall`: see there.
    private func displayChoice(_ path: WritableKeyPath<WaterfallSettings, Bool>) -> Binding<Bool> {
        let controller = controller
        return Binding(get: { controller.displayChoices[keyPath: path] }, set: { controller.waterfall[keyPath: path] = $0 })
    }

    // MARK: Receiver

    private var receiverMenu: some Commands {
        CommandMenu("Receiver") {
            ForEach(controller.catalog.flatMap(\.devices)) { device in
                Toggle(device.name, isOn: Binding(
                    get: { controller.receiver != nil && controller.sourceName == device.name },
                    set: { on in if on { controller.open(device) } }
                ))
            }
            Button("Look for Receivers") { controller.scanReceiversInBackground() }
                .keyboardShortcut("r", modifiers: .command)
            if controller.sourceName != nil {
                Button("Stop") { controller.stop() }
                    .keyboardShortcut(".", modifiers: .command)
            } else {
                Button("Start") { controller.startLastReceiver() }
                    .disabled(controller.startableReceiver == nil)
            }
            Button("Restart Receiver") { controller.restartAfterStall() }
                .disabled(!controller.needsManualRestart)
            Divider()
            Menu("Band") {
                BandMenuItems(controller: controller) { controller.tune(toBand: $0) }
            }
            .disabled(controller.receiver == nil)
            Button("Step Down One Bandwidth") { controller.stepBand(-1) }
                .keyboardShortcut(.leftArrow, modifiers: .command)
                .disabled(controller.receiver == nil)
            Button("Step Up One Bandwidth") { controller.stepBand(1) }
                .keyboardShortcut(.rightArrow, modifiers: .command)
                .disabled(controller.receiver == nil)
            Divider()
            Menu("Scan") { ScanMenuItems(controller: controller) }
            // Signal chain, component library, frequency reference and level
            // calibration, each a tab of the Calibration window.
            Menu("Calibration") { CalibrationMenuItems(controller: controller) }
        }
    }

    // MARK: Listen

    /// The Listen menu: demodulating the signal under the VFO to audio
    /// (the sidebar's Listen section and Listen Here), not the Mac's sound
    /// settings.
    private var listenMenu: some Commands {
        CommandMenu("Listen") {
            Toggle("Listening", isOn: Binding(get: { controller.audio.enabled }, set: { controller.setAudioEnabled($0) }))
                .keyboardShortcut("l", modifiers: .command)
                .disabled(controller.sourceName == nil)
            Toggle("Mute", isOn: $controller.audio.muted)
                .keyboardShortcut("m", modifiers: [.command, .option])
            Divider()
            Menu("Mode") {
                ForEach(Array(ListenMode.allCases.enumerated()), id: \.element) { index, mode in
                    Toggle(mode.name, isOn: Binding(
                        get: { controller.audio.mode == mode },
                        set: { on in if on { controller.pickListenMode(mode) } }
                    ))
                    .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: [.command, .option])
                }
            }
            Divider()
            Group {
                Button("Tune Down One Step") { controller.stepVFO(by: -1) }
                    .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
                Button("Tune Up One Step") { controller.stepVFO(by: 1) }
                    .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
                Button("Narrower Filter") { controller.stepFilter(by: -1) }
                    .keyboardShortcut(.downArrow, modifiers: [.command, .option])
                Button("Wider Filter") { controller.stepFilter(by: 1) }
                    .keyboardShortcut(.upArrow, modifiers: [.command, .option])
                Button("Reset Filter to \(controller.defaultFilterText)") { controller.resetFilterWidth() }
                    .keyboardShortcut("0", modifiers: [.command, .option])
                    .disabled(controller.isFilterAtDefault)
                Button("Tune to Carrier Center") { controller.snapVFOToSignal() }
                    .keyboardShortcut("j", modifiers: [.command, .option])
            }
            .disabled(!controller.audio.enabled)
            Divider()
            SaveMemoryMenuItem(controller: controller)
            Menu("Memories") { MemoryMenuItems(controller: controller) }
            Divider()
            Button(controller.isZoomedOnVFO ? "Zoom Back Out from Listening Frequency" : "Zoom to Listening Frequency") {
                controller.toggleZoomToVFO()
            }
            .keyboardShortcut("z", modifiers: [.command, .option])
            .disabled(!controller.audio.enabled)
            Toggle("Show Listen Zoom", isOn: Binding(
                get: { !controller.listenZoom.folded },
                set: { controller.listenZoom.folded = !$0 }
            ))
            .disabled(controller.listenZoom.poppedOut)
            Button("Open Listen Window") { openWindow(id: ListenScene.windowID) }
                .disabled(controller.sourceName == nil)
        }
    }

    // MARK: Analysis

    private var analysisMenu: some Commands {
        CommandMenu("Analysis") {
            Toggle("Analyze Whole Capture", isOn: Binding(
                get: { controller.analysisBand.mode == .auto },
                set: { auto in if auto { controller.removeAnalysisBand() } }
            ))
            Button(controller.manualBand == nil && controller.selection != nil ? "Zoom to Selection" : "Zoom to Analysis Band") {
                controller.zoomToChosenBand()
            }
            .keyboardShortcut("b", modifiers: [.command, .option])
            .disabled(controller.manualBand == nil && controller.selection == nil)
            Button("Remove Analysis Band") { controller.removeAnalysisBand() }
                .disabled(controller.manualBand == nil)
            Divider()
            SelectionCommand(controller: controller, title: "Inspect Selection",
                             shortcut: KeyboardShortcut("i", modifiers: .command)) { id in
                if let region = controller.selection(id: id)?.region {
                    openWindow(id: InspectorScene.windowID, value: controller.openInspector(for: region))
                }
            }
            SelectionCommand(controller: controller, title: "Identify Selection") { id in
                if let region = controller.selection(id: id)?.region {
                    openWindow(id: InspectorScene.windowID, value: controller.openIdentified(for: region))
                }
            }
            SelectionCommand(controller: controller, title: "Open Selection as Bits") { id in
                if let region = controller.selection(id: id)?.region {
                    openWindow(id: InspectorScene.windowID, value: controller.openBits(for: region))
                }
            }
            Button("Inspect Live Signal") {
                openWindow(id: InspectorScene.windowID, value: controller.openLiveInspector())
            }
            .keyboardShortcut("i", modifiers: [.command, .shift])
            .disabled(controller.sourceName == nil)
            AnalyzeSelectionAsRadarButton(controller: controller)
            Button("Hide Selection") { if let id = controller.activeSelectionID { controller.hideSelection(id: id) } }
                .disabled(controller.selection == nil)
            SelectionsMenu(controller: controller)
            Divider()
            Button("Marker List…") { controller.showingMarkerList = true }
                .disabled(controller.markers.isEmpty)
            Menu("Peak Search") { PeakSearchMenuItems(controller: controller, shortcuts: true) }
                .disabled(controller.sourceName == nil)
            Menu("Measurement Bar") { MeasurementBarMenuItems(controller: controller) }
                .disabled(controller.markers.count < 2)
            Menu("Use Markers") { MarkerPairActions(controller: controller) }
                .disabled(controller.markerRange == nil)
            Menu("Clear Markers") { ClearMarkerItems(controller: controller) }
                .disabled(controller.markers.isEmpty && !controller.canRestoreMarkers)
            Divider()
            Menu("Detection") { DetectionMenuItems(controller: controller) }
            // The Radar Analysis window and what to analyze in it.
            Menu("Radar") { RadarMenuItems(controller: controller) }
        }
    }

    // MARK: Decode

    private var decodeMenu: some Commands {
        CommandMenu("Decode") {
            DecoderMenuItems(controller: controller)
        }
    }

    // MARK: Tools

    /// What runs beside watching and listening, most of it in a window of
    /// its own.
    private var toolsMenu: some Commands {
        CommandMenu("Tools") {
            Menu("Monitoring") { MonitorMenuItems(controller: controller) }
            Divider()
            Menu("Propagation") { PropagationMenuItems(controller: controller) }
            Menu("Ionosphere & GPS") { IonosphereMenuItems(ionosphere: controller.ionosphere) }
            Menu("Chirp Finder") { ChirpMenuItems(controller: controller) }
            Divider()
            Menu("Interference") { InterferenceMenuItems(controller: controller) }
            Divider()
            Button("Self-Test…") { openWindow(id: SelfTestWindow.windowID) }
            Button("Show System Log") { openWindow(id: EventLogWindow.windowID) }
                .keyboardShortcut("l", modifiers: [.command, .option])
        }
    }

    // MARK: Help

    private var helpMenu: some Commands {
        CommandGroup(replacing: .help) {
            Button("Signal Catalog") { openWindow(id: SignalCatalogWindow.windowID) }
            Button("Mouse and Keyboard Controls") { openWindow(id: ControlsHelpWindow.windowID) }
            Button("Third-Party Notices") { openWindow(id: ThirdPartyNoticesWindow.windowID) }
            Button("open-SIGINT-station on GitHub") {
                if let url = URL(string: "https://github.com/scotts-code/open-SIGINT-station") { openURL(url) }
            }
        }
    }
}
#endif

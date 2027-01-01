// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if os(macOS) && canImport(MetalKit) && canImport(SwiftUI)
import AppKit
import SIGINTCore
import SIGINTFrames
import SIGINTMesh
import SwiftUI

/// The Settings window. Add it to the app's scenes; macOS then puts
/// Settings… (⌘,) in the app menu by itself.
public struct StationSettingsScene: Scene {
    let controller: StationController

    public init(controller: StationController) { self.controller = controller }

    public var body: some Scene {
        Settings { StationSettingsView(controller: controller) }
    }
}

/// Opens the Settings window at one tab.
struct OpenSettingsButton: View {
    let controller: StationController
    let title: String
    let tab: SettingsTab
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Button(title) {
            controller.settingsTab = tab
            openSettings()
        }
    }
}

struct StationSettingsView: View {
    @Bindable var controller: StationController

    var body: some View {
        TabView(selection: $controller.settingsTab) {
            ForEach(SettingsTab.allCases) { tab in
                Form { pane(tab) }
                    .formStyle(.grouped)
                    .tabItem { Label(tab.title, systemImage: tab.symbol) }
                    .tag(tab)
            }
        }
        .frame(width: 640, height: 560)
    }

    @ViewBuilder private func pane(_ tab: SettingsTab) -> some View {
        switch tab {
        case .general: GeneralSettings(controller: controller)
        case .files: FileSettings(controller: controller)
        case .display: DisplaySettings(controller: controller)
        case .decoders: DecoderSettingsPane(controller: controller)
        case .online: PropagationSettingsRows(propagation: controller.propagation)
        }
    }
}

// MARK: General

private struct GeneralSettings: View {
    @Bindable var controller: StationController
    @State private var resetting = false

    var body: some View {
        Section("This Mac") {
            Toggle("Keep this Mac awake while a receiver streams", isOn: $controller.keepAwakeWhileStreaming)
                .help("Stops idle sleep. It cannot stop sleep when the lid closes without an external display.")
            Toggle("Ask to save the analysis when quitting", isOn: $controller.askToSaveAnalysisOnQuit)
        }
        Section("Timers in the status bar") {
            ForEach(StationTimer.allCases) { timer in
                Toggle(timer.name, isOn: Binding(get: { controller.visibleTimers.contains(timer) },
                                                 set: { controller.setTimer(timer, shown: $0) }))
                    .help(timer.help)
            }
        }
        Section("Defaults") {
            LabeledContent {
                Button("Reset Settings…") { resetting = true }
            } label: {
                Text("Put changed settings back")
                Text("Lists each changed setting, now and default, before anything changes.")
            }
            .sheet(isPresented: $resetting) { ResetSettingsSheet(controller: controller) }
        }
        PrivateBandList(controller: controller)
    }
}

/// The blocked bands, to read only.
private struct PrivateBandList: View {
    let controller: StationController
    @State private var isOpen = false

    var body: some View {
        let bands: [BlockedBand] = controller.privacyPolicy.blockedBands
        Section {
            DisclosureGroup("\(bands.count) private bands", isExpanded: $isOpen) {
                ForEach(bands, id: \.name) { band in
                    LabeledContent(band.name, value: StationController.rangeText(band))
                }
            }
        } header: {
            Text("Private bands")
        } footer: {
            Text(controller.privateBandsText + " This list is built in and cannot be changed here.")
        }
    }
}

// MARK: Files

private struct FileSettings: View {
    @Bindable var controller: StationController
    @State private var choosing = false
    @State private var confirmingBits = false

    var body: some View {
        folder
        space
        Section("Decoded data") {
            Toggle(isOn: Binding(get: { controller.historySettings.saveDecodedBits }, set: setSaveBits)) {
                Text("Allow saving decoded bits")
                Text("Turning it on shows a warning first.")
            }
            .alert("Save decoded bits?", isPresented: $confirmingBits) {
                Button("Turn On") { controller.historySettings.saveDecodedBits = true }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(BitsSaving.warning)
            }
        }
    }

    private func setSaveBits(_ on: Bool) {
        if on { confirmingBits = true } else { controller.historySettings.saveDecodedBits = false }
    }

    private var folderText: String {
        guard let chosen = controller.saveFolder.chosen else { return "The app's folder in Library" }
        return (chosen.path as NSString).abbreviatingWithTildeInPath
    }

    private var folder: some View {
        Section {
            LabeledContent {
                Button("Show in Finder") { MonitorWindow.reveal(controller.recordingsDirectory) }
                Button("Change…") { choosing = true }
            } label: {
                Text(folderText).lineLimit(1).truncationMode(.middle)
                if let drive = controller.saveFolderDriveText { Text(drive) }
                if let room = controller.saveFolderRoomText { Text(room) }
            }
            .onAppear {
                controller.checkSaveFolder()
                controller.checkDriveSpace()
            }
            .sheet(isPresented: $choosing, onDismiss: {
                controller.decideSaveFolderLater()
                // The new folder can be on another drive.
                controller.checkDriveSpace()
            }) {
                SaveFolderSheet(controller: controller)
            }
            if let problem = controller.saveFolder.problemMessage {
                Label(problem + " Files go to Library until that changes.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
        } header: {
            Text("Save folder")
        } footer: {
            Text("The app makes two folders in it: Recordings (also audio, reports, carrier data and radar results) and Analyses. Changing the save folder does not move older files.")
        }
    }

    private var space: some View {
        Section("Storage limits") {
            Picker(selection: $controller.historySettings.pausedLimitGB) {
                ForEach(HistorySettings.pausedChoices, id: \.self) { value in
                    Text(value > 0 ? "Up to " + HistorySettings.pausedLimitText(value) : "Off").tag(value)
                }
            } label: {
                Text("Raw signal kept while paused")
                Text("A temporary file on the internal drive, not in the save folder. Going back to live frees it.")
            }
            Picker(selection: $controller.historySettings.carrierStorageLimitMB) {
                ForEach(controller.carrierLimitChoices, id: \.self) { value in
                    Text("Up to " + StationController.carrierLimitText(value)).tag(value)
                }
            } label: {
                Text("Carrier data saved automatically")
                Text("Past the limit, the oldest files are deleted.")
            }
        }
    }
}

// MARK: Display

private struct DisplaySettings: View {
    @Bindable var controller: StationController

    var body: some View {
        Section("Clicks") {
            Toggle("Snap Listen clicks to signals", isOn: Binding(get: { controller.listenZoom.snapClicks },
                                                                  set: { controller.listenZoom.snapClicks = $0 }))
            Toggle("Snap markers to peaks", isOn: Binding(get: { controller.displayChoices.snapMarkersToPeaks },
                                                          set: { controller.setSnapMarkersToPeaks($0) }))
        }
        Section("Waterfall") {
            // Reads `displayChoices`, not `waterfall`: see there.
            Toggle("Older lines stay under their own frequency after retuning",
                   isOn: Binding(get: { controller.displayChoices.historyFollowsTuning },
                                 set: { controller.waterfall.historyFollowsTuning = $0 }))
            Toggle(isOn: $controller.historySettings.tintOverlays) {
                Text("Tint bands and boxes")
                Text("Off: outlines only, so the waterfall colors stay true.")
            }
            Toggle("Shade frequencies a filter blocks", isOn: $controller.shadeStopbands)
                .help("The stopbands of the filters in the signal chain.")
        }
    }
}

// MARK: Decoders

private struct DecoderSettingsPane: View {
    let controller: StationController

    var body: some View {
        @Bindable var decoders = controller.decoders
        Section {
            DecoderPlaceList(controller: controller)
        } header: {
            Text("Where each live decoder looks")
        } footer: {
            Text("The Decoders window shows the exact frequencies each one is reading.")
        }
        Section("Options") {
            Toggle(isOn: $decoders.settings.marsAndCAP) {
                Text("Include MARS and CAP bands")
                Text("D-STAR only: adds 138 to 144 and 148 to 149.9 MHz.")
            }
            Picker("Meshtastic region", selection: $decoders.settings.meshRegion) {
                Text("US, 902 to 928 MHz").tag(MeshtasticRegion.us.name)
                Text("EU, 868 MHz").tag(MeshtasticRegion.eu868.name)
            }
            HDRadioProgramRow(controller: controller)
        }
    }
}

private struct HDRadioProgramRow: View {
    let controller: StationController

    var body: some View {
        let hd = controller.decoders.hdRadio
        LabeledContent {
            if controller.decoders.settings.nrsc5Path != nil {
                Button("Use the Usual Folders") { hd.chooseDecoder(nil) }
            }
            Button("Choose…") { hd.pickDecoder() }
        } label: {
            Text("HD Radio add-in (nrsc5)")
            Text(hd.decoder?.path ?? "Not set up. HD Radio does not work without this separate free program. The HD Radio tab of the Decoders window shows how to add it.")
        }
        .onAppear { hd.findDecoder() }
    }
}
#endif

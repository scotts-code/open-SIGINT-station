// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import SIGINTUI
import SwiftUI

/// One app for macOS, iPadOS and iOS. The Mac interface comes first; the iPad
/// and iPhone builds share it for now and get their own layouts after v1.
@main
struct OpenSIGINTStationApp: App {
    /// Shared by the station window and the inspector windows.
    @State private var controller = StationController()
    #if os(macOS)
    /// Asks whether to save the analysis when quitting.
    @NSApplicationDelegateAdaptor(StationAppDelegate.self) private var appDelegate
    #endif

    var body: some Scene {
        WindowGroup {
            StationView(controller: controller)
                #if os(macOS)
                .frame(minWidth: 1_100, minHeight: 650)
                .onAppear { appDelegate.controller = controller }
                #endif
        }
        #if os(macOS)
        // Its name is in the menu bar and the Window menu: the toolbar needs the room.
        .windowToolbarStyle(.unified(showsTitle: false))
        .commands {
            StationCommands(controller: controller)
            MonitorCommands(controller: controller)
            IonosphereCommands(controller: controller)
        }
        #endif

        InspectorScene(controller: controller)
        CalibrationScene(controller: controller)
        MonitorScene(controller: controller)
        DecoderScene(controller: controller)
        ChirpScene(controller: controller)
        InterferenceScene(controller: controller)
        IonosphereScene(controller: controller)
        ListenScene(controller: controller)
        // One group: a scene body takes ten scenes at most.
        Group {
            BandPlanScene(controller: controller)
            #if os(macOS)
            StationSettingsScene(controller: controller)
            #endif
        }
    }
}

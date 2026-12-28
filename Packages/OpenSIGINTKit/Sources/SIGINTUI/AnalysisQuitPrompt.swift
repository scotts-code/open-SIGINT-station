// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

#if os(macOS) && canImport(SwiftUI)
import AppKit
import SwiftUI

/// The app delegate: asks whether to save the analysis when quitting.
/// The app sets `controller` when its window appears.
@MainActor
public final class StationAppDelegate: NSObject, NSApplicationDelegate {
    public var controller: StationController?
    private var panel: NSPanel?

    public override init() {
        super.init()
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        // Before any notification is posted, so ones sent while the app is
        // in front still show (macOS hides them otherwise).
        ForegroundNotificationPresenter.install()
    }

    public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // An analysis saved now must hold the user's tuning, not the test's.
        controller?.selfTest.stop(reason: "the app was quitting.")
        guard let controller, controller.askToSaveAnalysisOnQuit, controller.hasAnalysisWorthSaving else { return .terminateNow }
        if panel != nil { return .terminateLater }
        controller.refreshAnalyses()
        // A save made while quitting has no time for the folder question.
        controller.saveFolder.asksAtFirstSave = false
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 480, height: 420),
                            styleMask: [.titled], backing: .buffered, defer: false)
        panel.title = "Save Analysis"
        panel.isReleasedWhenClosed = false
        panel.contentView = NSHostingView(rootView: SaveAnalysisPanel(controller: controller, mode: .quit) { [weak self] outcome in
            self?.finish(outcome)
        }
        .environment(controller))
        panel.setContentSize(panel.contentView?.fittingSize ?? panel.frame.size)
        panel.center()
        self.panel = panel
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
        return .terminateLater
    }

    private func finish(_ outcome: SaveAnalysisPanel.Outcome) {
        panel?.orderOut(nil)
        panel = nil
        if outcome == .cancelled { controller?.saveFolder.asksAtFirstSave = true }
        NSApp.reply(toApplicationShouldTerminate: outcome != .cancelled)
    }
}
#endif

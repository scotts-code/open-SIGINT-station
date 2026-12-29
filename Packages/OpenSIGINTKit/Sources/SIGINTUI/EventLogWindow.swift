// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(MetalKit) && canImport(SwiftUI)
import SwiftUI

/// The event log: stalls, restarts, setting changes, with timestamps (UTC).
/// It opens in its own window (Analysis > Show System Log, ⌥⌘L, or the timer
/// menu), so it can sit in a corner while the station window stays in use.
struct EventLogWindow: View {
    static let windowID = "event-log"
    let controller: StationController

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let url = controller.events.fileURL {
                Text("Also written as it happens to " + url.lastPathComponent + " in the app's Logs folder.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    Text(controller.events.text())
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .id(controller.eventCount)
                    Color.clear.frame(height: 1).id(Self.bottomID)
                }
                .onAppear { proxy.scrollTo(Self.bottomID, anchor: .bottom) }
                .onChange(of: controller.eventCount) { proxy.scrollTo(Self.bottomID, anchor: .bottom) }
            }
            HStack {
                Button("Copy All") { copy(controller.events.text()) }
                #if os(macOS)
                if let url = controller.events.fileURL {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                }
                #endif
                Spacer()
            }
        }
        .padding()
        .navigationTitle("System Log")
    }

    private static let bottomID = "event-log-bottom"

    private func copy(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
    }
}
#endif

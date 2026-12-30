// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(SwiftUI)
import SwiftUI
#if os(macOS)
import AppKit
#endif

extension View {
    /// Marks this window's content as a secondary window: it opens when the
    /// user asks for it, and macOS does not bring it back at the next launch.
    /// Put it on the content of every window except the main one.
    func secondaryWindow() -> some View {
        #if os(macOS)
        background(SecondaryWindowMarker())
        #else
        self
        #endif
    }
}

#if os(macOS)
/// Turns off macOS window restoration for the window it sits in. SwiftUI's
/// own `restorationBehavior` needs macOS 15, and the app runs on macOS 14.
private struct SecondaryWindowMarker: NSViewRepresentable {
    final class Marker: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.isRestorable = false
        }
    }

    func makeNSView(context: Context) -> Marker { Marker() }
    func updateNSView(_ view: Marker, context: Context) {}
}
#endif
#endif

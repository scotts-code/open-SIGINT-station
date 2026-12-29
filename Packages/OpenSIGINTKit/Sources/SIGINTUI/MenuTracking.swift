// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
#if os(macOS)
import AppKit
#endif

/// Knows whether a menu is open, for updates that would close it.
@MainActor
final class MenuTracking {
    static let shared = MenuTracking()

    /// After this long, updates go on even with a menu open, seconds.
    static let patience = 120.0
    /// When the menu now open was opened. Only one menu, with its submenus,
    /// is open at a time, so any end of tracking clears it: SwiftUI may have
    /// put another menu object in place meanwhile.
    private var opened: Date?

    var isOpen: Bool { opened.map { Date().timeIntervalSince($0) < Self.patience } ?? false }

    private init() {
        #if os(macOS)
        let center = NotificationCenter.default
        center.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { MenuTracking.shared.opened = Date() }
        }
        center.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { MenuTracking.shared.opened = nil }
        }
        #endif
    }
}

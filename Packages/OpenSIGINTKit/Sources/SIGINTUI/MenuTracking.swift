// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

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
    private var opened: [ObjectIdentifier: Date] = [:]

    var isOpen: Bool { opened.values.contains { Date().timeIntervalSince($0) < Self.patience } }

    private init() {
        #if os(macOS)
        let center = NotificationCenter.default
        center.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { note in
            guard let id = (note.object as AnyObject?).map(ObjectIdentifier.init) else { return }
            MainActor.assumeIsolated { MenuTracking.shared.opened[id] = Date() }
        }
        center.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main) { note in
            guard let id = (note.object as AnyObject?).map(ObjectIdentifier.init) else { return }
            MainActor.assumeIsolated { MenuTracking.shared.opened[id] = nil }
        }
        #endif
    }
}

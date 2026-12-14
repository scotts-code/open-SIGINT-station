// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
#if canImport(UserNotifications)
import UserNotifications
#endif

/// Posts alerts as system notifications (Notification Center on the Mac).
/// The first alert asks for permission; if it is refused, alerts are still
/// logged and listed in the Monitoring window.
@MainActor
final class MonitorNotifier {
    private var asked = false
    private(set) var allowed: Bool?

    /// Whether notifications can work here: an app bundle is needed (a test
    /// runner or command-line tool has none, and the center would trap).
    var available: Bool {
        #if canImport(UserNotifications)
        return Bundle.main.bundleIdentifier != nil && Bundle.main.bundleURL.pathExtension == "app"
        #else
        return false
        #endif
    }

    func post(title: String, body: String, sound: Bool, id: String) {
        #if canImport(UserNotifications)
        guard available else { return }
        if asked {
            if allowed != false { Self.deliver(title: title, body: body, sound: sound, id: id) }
            return
        }
        asked = true
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { [weak self] granted, _ in
            if granted { MonitorNotifier.deliver(title: title, body: body, sound: sound, id: id) }
            Task { @MainActor [weak self] in self?.allowed = granted }
        }
        #endif
    }

    #if canImport(UserNotifications)
    nonisolated static func deliver(title: String, body: String, sound: Bool, id: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        if sound { content.sound = .default }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil),
                                               withCompletionHandler: nil)
    }
    #endif
}

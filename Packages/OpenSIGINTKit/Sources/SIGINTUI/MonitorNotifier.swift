// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
#if canImport(UserNotifications)
import UserNotifications
#endif

/// What macOS lets the app do with notifications, as last checked.
public enum NotificationPermission: Equatable, Sendable {
    /// Not asked yet: the first notification asks.
    case notAsked
    /// Allowed, with banners or alerts.
    case allowed
    /// Allowed, but the alert style is None, so nothing pops up (they
    /// only go to Notification Center).
    case allowedWithoutBanners
    /// Refused, or turned off in System Settings.
    case denied
    /// No app bundle (tests, command-line runs).
    case unavailable

    /// A short line for the Monitoring window, or nil when all is well.
    public var problem: String? {
        switch self {
        case .notAsked, .allowed: nil
        case .allowedWithoutBanners:
            "Notifications are allowed but their alert style is None, so nothing pops up. Set it to Banners in System Settings."
        case .denied:
            "Notifications are turned off for this app. Turn them on in System Settings."
        case .unavailable:
            "Notifications need the app itself (not a test or command-line run)."
        }
    }
}

/// Posts alerts as system notifications (Notification Center on the Mac).
/// The first alert asks for permission; if it is refused, alerts are still
/// logged and listed in the Monitoring window. Permission is checked on
/// every post, so turning notifications on later in System Settings works
/// without restarting the app.
@MainActor
final class MonitorNotifier {
    /// Called on the main actor after each post with what macOS allows.
    var onPermission: (@MainActor @Sendable (NotificationPermission) -> Void)?

    init() {
        if available { ForegroundNotificationPresenter.install() }
    }

    /// Whether notifications can work here: an app bundle is needed (a test
    /// runner or command-line tool has none, and the center would trap).
    var available: Bool { ForegroundNotificationPresenter.bundleCanNotify }

    func post(title: String, body: String, sound: Bool, id: String) {
        #if canImport(UserNotifications)
        guard available else { onPermission?(.unavailable); return }
        let report = onPermission
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            let status = settings.authorizationStatus
            let alertsOff = settings.alertStyle == .none
            switch status {
            case .notDetermined:
                UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in
                    if granted { MonitorNotifier.deliver(title: title, body: body, sound: sound, id: id) }
                    Task { @MainActor in report?(granted ? .allowed : .denied) }
                }
            case .denied:
                Task { @MainActor in report?(.denied) }
            default:
                MonitorNotifier.deliver(title: title, body: body, sound: sound, id: id)
                Task { @MainActor in report?(alertsOff ? .allowedWithoutBanners : .allowed) }
            }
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

/// macOS hides a notification from the app that is in front unless the
/// notification center's delegate says to show it. This delegate shows
/// every one as a banner with its sound, so a test notification (sent while
/// the Monitoring window has focus) and alerts while you watch both appear.
public final class ForegroundNotificationPresenter: NSObject, @unchecked Sendable {
    nonisolated(unsafe) private static var shared: ForegroundNotificationPresenter?

    /// Whether notifications can work here: an app bundle is needed.
    public static var bundleCanNotify: Bool {
        #if canImport(UserNotifications)
        return Bundle.main.bundleIdentifier != nil && Bundle.main.bundleURL.pathExtension == "app"
        #else
        return false
        #endif
    }

    /// Sets the delegate. Call early (app launch); calling again is harmless.
    @MainActor
    public static func install() {
        #if canImport(UserNotifications)
        guard bundleCanNotify, shared == nil else { return }
        let presenter = ForegroundNotificationPresenter()
        shared = presenter    // the center holds its delegate weakly
        UNUserNotificationCenter.current().delegate = presenter
        #endif
    }
}

#if canImport(UserNotifications)
extension ForegroundNotificationPresenter: UNUserNotificationCenterDelegate {
    public func userNotificationCenter(_ center: UNUserNotificationCenter,
                                       willPresent notification: UNNotification,
                                       withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }
}
#endif

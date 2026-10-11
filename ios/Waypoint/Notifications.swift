import Foundation
import UIKit
import UserNotifications

/// Real iPhone notifications: everything that lands in the Waypoint bell also arrives as a banner
/// (the server sends it through Apple push, lib/apns.js). Flight ones have a "View flight" button and
/// are grouped by kind; tapping one opens the right screen.
final class Notifications: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifications()

    func setUp() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let view = UNNotificationAction(identifier: "VIEW", title: "View flight", options: [.foreground])
        let open = UNNotificationAction(identifier: "OPEN", title: "Open Waypoint", options: [.foreground])
        center.setNotificationCategories([
            UNNotificationCategory(identifier: "WP_FLIGHT", actions: [view], intentIdentifiers: [], options: []),
            UNNotificationCategory(identifier: "WP_GENERAL", actions: [open], intentIdentifiers: [], options: []),
        ])
    }

    /// Asks once (iPhone remembers the answer), then gets this phone's push token.
    func askAndRegister() async {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        var allowed = settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional
        if settings.authorizationStatus == .notDetermined {
            allowed = (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        }
        if allowed {
            await MainActor.run { UIApplication.shared.registerForRemoteNotifications() }
        }
    }

    func registered(_ token: Data) {
        let hex = token.map { String(format: "%02x", $0) }.joined()
        Task {
            let _: Empty? = try? await API.shared.send("api/apns/register", body: ["token": hex, "env": Config.pushEnvironment])
        }
    }

    // Show banners even while Waypoint is open.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let link = response.notification.request.content.userInfo["url"] as? String ?? "/"
        Task { @MainActor in AppState.shared.open(link) }
        completionHandler()
    }
}

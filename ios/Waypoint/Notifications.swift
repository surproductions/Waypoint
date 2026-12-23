import Foundation
import SwiftUI
import UIKit
import UserNotifications

/// Real iPhone notifications: everything that lands in the Waypoint bell also arrives as a banner
/// (the server sends it through Apple push, lib/apns.js). Flight ones have a "View flight" button and
/// are grouped by kind; tapping one opens the right screen. People can turn them off for this iPhone
/// (the server forgets the phone) and send themselves a test.
final class Notifications: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifications()

    private let tokenKey = "wp.pushToken"
    private let onKey = "wp.notify"      // this iPhone wants Waypoint notifications (default on)
    static let askedKey = "wp.notifyAsked" // the first-launch prompt was shown
    private let pushKey = "wp.pushReady" // Waypoint's server can reach this iPhone with Apple push

    /// Apple push reaches this copy of the app: the server sends the reminders to check loads. Otherwise the iPhone sets
    /// them itself (LookAgain).
    private(set) var pushed: Bool {
        get { UserDefaults.standard.bool(forKey: pushKey) && UserDefaults.standard.string(forKey: tokenKey) != nil }
        set {
            guard newValue != UserDefaults.standard.bool(forKey: pushKey) else { return }
            UserDefaults.standard.set(newValue, forKey: pushKey)
            Task { await LookAgain.again() }
        }
    }

    var wanted: Bool {
        get { UserDefaults.standard.object(forKey: onKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: onKey) }
    }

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

    func status() async -> UNAuthorizationStatus {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    /// Already allowed: make sure the server knows this phone (on every sign-in and app open).
    func registerIfAllowed() async {
        let s = await status()
        if wanted && (s == .authorized || s == .provisional) {
            await MainActor.run { UIApplication.shared.registerForRemoteNotifications() }
        }
    }

    /// Asks iPhone for permission (only once ever; after that iPhone Settings decides), then registers.
    @discardableResult
    func askAndRegister() async -> Bool {
        UserDefaults.standard.set(true, forKey: Self.askedKey)
        let center = UNUserNotificationCenter.current()
        var allowed = false
        switch await status() {
        case .authorized, .provisional, .ephemeral: allowed = true
        case .notDetermined: allowed = (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        default: allowed = false
        }
        if allowed {
            wanted = true
            Usage.track("alerts:on")
            await LookAgain.again()
            await MainActor.run { UIApplication.shared.registerForRemoteNotifications() }
        }
        return allowed
    }

    /// Turn Waypoint notifications on or off for this iPhone.
    func setWanted(_ on: Bool) async -> Bool {
        if on { return await askAndRegister() }
        wanted = false
        await LookAgain.again()
        if let t = UserDefaults.standard.string(forKey: tokenKey) {
            let _: Empty? = try? await API.shared.send("api/apns/register/\(t)", method: "DELETE")
        }
        return false
    }

    /// Signing out: this iPhone stops getting this person's notifications (their choice to have them stays for next time).
    func forgetPhone() async {
        guard let t = UserDefaults.standard.string(forKey: tokenKey) else { return }
        let _: Empty? = try? await API.shared.send("api/apns/register/\(t)", method: "DELETE")
    }

    func registered(_ token: Data) {
        let hex = token.map { String(format: "%02x", $0) }.joined()
        UserDefaults.standard.set(hex, forKey: tokenKey)
        guard wanted else { return }
        Task {
            struct Reply: Decodable { let ready: Bool? }
            if let r: Reply = try? await API.shared.send("api/apns/register", body: ["token": hex, "env": Config.pushEnvironment]) {
                pushed = r.ready == true
            }
        }
    }

    /// This copy of the app has no Apple push (it isn't signed with the Apple Developer account).
    func notRegistered() { pushed = false }

    /// "Send a test notification": through the server (Apple push) when that's set up, otherwise a test
    /// made on this iPhone so you can still see what a Waypoint notification looks like.
    func sendTest() async -> String {
        let s = await status()
        guard s == .authorized || s == .provisional else {
            return "Notifications are off for Waypoint. Turn them on first."
        }
        struct Reply: Decodable { let ready: Bool; let devices: Int; let sent: Int }
        if wanted, let r: Reply = try? await API.shared.send("api/apns/test"), r.ready, r.sent > 0 {
            return "Sent from Waypoint's server. It should arrive in a few seconds."
        }
        let content = UNMutableNotificationContent()
        content.title = "Waypoint test"
        content.body = "This is what a Waypoint notification looks like."
        content.sound = .default
        content.categoryIdentifier = "WP_GENERAL"
        content.userInfo = ["url": "/"]
        let request = UNNotificationRequest(identifier: "wp-test-\(Date().timeIntervalSince1970)", content: content,
                                            trigger: UNTimeIntervalNotificationTrigger(timeInterval: 3, repeats: false))
        try? await UNUserNotificationCenter.current().add(request)
        return "Test sent from this iPhone; it shows in about 3 seconds. Alerts from Waypoint's server (flight changes, answers to requests) start once Apple push is set up with the Apple Developer account."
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

/// Shown once, the first time the app opens after signing in: what notifications are for, then iPhone's
/// own permission question.
struct NotificationPrompt: View {
    @Environment(\.dismiss) private var dismiss
    @State private var busy = false
    @State private var height: CGFloat = 500

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                Image(systemName: "bell.fill")
                    .font(.system(size: 44)).foregroundStyle(Color.accentColor)
                    .padding(.top, 20)
                Text("Turn on notifications?").font(.title2.weight(.bold))
                VStack(alignment: .leading, spacing: 12) {
                    row("airplane", "Delays, gate changes and cancellations for flights on Home")
                    row("arrow.up.right", "When to check the loads again: the day before, 3 hours before and just before boarding")
                    row("bubble.left.and.bubble.right", "Answers when someone shares loads for your request")
                    row("clock.badge.exclamationmark", "Tight connections, so you can plan a backup")
                }
                .padding(.horizontal, 6)
                Button {
                    Task { busy = true; await Notifications.shared.askAndRegister(); busy = false; dismiss() }
                } label: { Text("Turn on notifications").font(.headline).frame(maxWidth: .infinity).frame(height: 32) }
                    .buttonStyle(.wpProminent).disabled(busy)
                    .padding(.top, 6)
                Button("Not now") {
                    UserDefaults.standard.set(true, forKey: Notifications.askedKey)
                    dismiss()
                }
                .font(.subheadline)
                Text("You can change this any time: profile picture → Notifications.").font(.footnote).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(24)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        // As tall as its words; it scrolls on a small iPhone or with large text (half a screen cut it off there).
        .presentationDetents([.height(height + 6)])
        .presentationBackground(Theme.card)
        .presentationDragIndicator(.visible)
    }

    private func row(_ icon: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon).foregroundStyle(Color.accentColor).frame(width: 24)
            Text(text).font(.subheadline)
        }
    }
}

/// The red number on the app icon = notifications in the bell not yet read (Dec 2026, little touches phase 2). On
/// unless turned off (Notifications → Number on the app icon). Saved on the account as prefs badge, so the server's
/// Apple pushes carry the same number (and 0 when it's off) and the website's Home Screen icon follows it too.
enum AppBadge {
    static let key = "wp.badge"
    static var on: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }
    /// The bell's latest count (badge: the account's setting, when the reply had one).
    static func show(_ unread: Int, badge: Bool? = nil) {
        if let badge, badge != on { UserDefaults.standard.set(badge, forKey: key) }
        UNUserNotificationCenter.current().setBadgeCount(on ? max(0, unread) : 0) { _ in }
    }
    static func clear() { UNUserNotificationCenter.current().setBadgeCount(0) { _ in } }
    /// After the switch changes: the number now, from the bell.
    static func refresh() async {
        if !on { clear(); return }
        if let r: InboxReply = try? await API.shared.get("api/inbox") { show(r.unread ?? 0) }
    }
}

/// Profile picture → Notifications: on/off for this iPhone, a test, and where to fix it if iPhone blocks them.
struct NotificationSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var system: UNAuthorizationStatus = .notDetermined
    @State private var on = Notifications.shared.wanted
    @State private var message: String?
    @State private var busy = false
    /// Reminders to check loads: the day before, 3 hours and about 45 minutes before (saved on the account, on unless off).
    @State private var lastCall = LookAgain.on
    /// The red number of unread notifications on the app icon (saved on the account, on unless off).
    @State private var badge = AppBadge.on
    private struct Prefs: Decodable { let lastCall: Bool?; let badge: Bool? }

    private var blocked: Bool { system == .denied }
    private var allowed: Bool { system == .authorized || system == .provisional || system == .ephemeral }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Notifications on this iPhone", isOn: Binding(get: { on && allowed }, set: { v in
                        Task {
                            busy = true
                            let result = await Notifications.shared.setWanted(v)
                            on = v && result
                            await refresh()
                            message = v ? (result ? "Notifications are on." : "iPhone didn't allow notifications. Turn them on in iPhone Settings.") : "Notifications are off for this iPhone."
                            busy = false
                        }
                    }))
                    .disabled(busy || blocked)
                    if blocked {
                        Text("iPhone is blocking Waypoint's notifications.").foregroundStyle(Theme.warn)
                        Button("Open iPhone Settings") {
                            if let url = URL(string: UIApplication.openNotificationSettingsURLString) { UIApplication.shared.open(url) }
                        }
                    }
                } footer: {
                    Text("Delays, gate changes and cancellations for flights on Home, answers to your load requests, and tight connections. If your first choice is cancelled, late or its connection will be missed, you also hear which backup to try.")
                }
                Section {
                    Toggle("Reminders to check loads", isOn: Binding(get: { lastCall }, set: { v in
                        lastCall = v
                        UserDefaults.standard.set(v, forKey: LookAgain.onKey)
                        Task {
                            let r: Prefs? = try? await API.shared.send("api/prefs", method: "PUT", body: ["lastCall": v])
                            if r == nil {
                                lastCall = !v
                                UserDefaults.standard.set(!v, forKey: LookAgain.onKey)
                                message = "Couldn't save that. Try again."
                            }
                            await LookAgain.again()
                        }
                    }))
                } footer: {
                    Text("The day before, 3 hours before and about 45 minutes before your first choice leaves. Not when you've just looked. Tapping one opens your employee travel site with the flight number copied.")
                }
                Section {
                    Toggle("Number on the app icon", isOn: Binding(get: { badge }, set: { v in
                        badge = v
                        UserDefaults.standard.set(v, forKey: AppBadge.key)
                        Task {
                            await AppBadge.refresh()
                            let r: Prefs? = try? await API.shared.send("api/prefs", method: "PUT", body: ["badge": v])
                            if r == nil {
                                badge = !v
                                UserDefaults.standard.set(!v, forKey: AppBadge.key)
                                await AppBadge.refresh()
                                message = "Couldn't save that. Try again."
                            }
                        }
                    }))
                } footer: {
                    Text("A red number on Waypoint's icon on your Home Screen: how many notifications you haven't read yet.")
                }
                Section {
                    Button {
                        Task { busy = true; message = await Notifications.shared.sendTest(); busy = false }
                    } label: { Label("Send a test notification", systemImage: "paperplane") }
                    .disabled(busy || !allowed)
                } footer: {
                    if let message { Text(message) }
                }
                Section {
                    Text("Which load requests notify you (answers only, or every new request too) is set in the Requests tab under Notify me.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Notifications")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }.sharedBackgroundVisibility(.hidden) }
            .task { await refresh() }
            .onChange(of: scenePhase) { _, p in if p == .active { Task { await refresh() } } }
        }
    }

    private func refresh() async {
        system = await Notifications.shared.status()
        on = Notifications.shared.wanted
        if let p: Prefs = try? await API.shared.get("api/prefs") {
            let l = p.lastCall ?? true
            if l != lastCall { lastCall = l }
            if l != LookAgain.on { UserDefaults.standard.set(l, forKey: LookAgain.onKey); await LookAgain.again() }
            let b = p.badge ?? true
            if b != badge { badge = b }
            if b != AppBadge.on { UserDefaults.standard.set(b, forKey: AppBadge.key); await AppBadge.refresh() }
        }
    }
}

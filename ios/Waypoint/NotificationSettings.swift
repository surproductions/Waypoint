import ActivityKit
import SwiftUI
import UIKit
import UserNotifications

/// Profile picture → Notifications (Dec 2026, calmer alerts): on or off for this iPhone, a switch for each kind, quiet
/// hours, the number on the app icon and a test. The website's Settings → Notifications (NoticeSettings in app.jsx) has
/// the same list, order and words: keep the two in step. What's switched here is saved on the account (prefs alerts,
/// lastCall, badge), so it counts on the website and on every iPhone; only "on this iPhone" is about this one.
struct NotificationSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("wp.autoAlerts") private var autoAlerts = true
    @AppStorage(LiveActivities.autoKey) private var autoLock = true
    @State private var system: UNAuthorizationStatus = .notDetermined
    @State private var on = Notifications.shared.wanted
    @State private var message: String?
    @State private var tested: String?
    @State private var busy = false
    /// Which kinds are off, and quiet hours: as shown, and as the account has them.
    @State private var calm = Calm.mine
    @State private var saved = Calm.mine
    @State private var saving: Task<Void, Never>?
    @State private var failed: String?
    /// Reminders to check loads: the day before, 3 hours and about 45 minutes before (on unless off).
    @State private var lastCall = LookAgain.on
    /// The red number of unread notifications on the app icon (on unless off).
    @State private var badge = AppBadge.on
    /// Load requests: off, answers or all (Requests → Notify me). nil until it's read.
    @State private var requests: String?

    private struct Prefs: Decodable { let lastCall: Bool?; let badge: Bool?; let alerts: Calm.Saved? }

    private var blocked: Bool { system == .denied }
    private var allowed: Bool { system == .authorized || system == .provisional || system == .ephemeral }

    /// What the Lock Screen switch does, and what this copy of the app can do.
    private var lockDetail: String {
        if !ActivityAuthorizationInfo().areActivitiesEnabled {
            return "Live Activities are off for Waypoint: iPhone Settings → Waypoint → Live Activities."
        }
        let base = "Your next flight shows there from 3 hours before it leaves until it lands."
        return Notifications.shared.pushed ? base : base + " It updates each time you open Waypoint, and now and then in between."
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    phone
                    kinds
                    arrival
                    if let failed { Text(failed).font(.footnote).foregroundStyle(Theme.bad).padding(.horizontal, 4) }
                    Button {
                        Task { busy = true; tested = await Notifications.shared.sendTest(); busy = false }
                    } label: { Label("Send a test notification", systemImage: "paperplane").frame(maxWidth: .infinity) }
                        .buttonStyle(.wp).disabled(busy || !allowed)
                    Text(tested ?? "What you switch off still goes in the bell.")
                        .font(.footnote).foregroundStyle(Theme.ink2).padding(.horizontal, 4)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(16)
            }
            .screen()
            .navigationTitle("Notifications")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }.sharedBackgroundVisibility(.hidden) }
            .task { await refresh() }
            .onChange(of: scenePhase) { _, p in if p == .active { Task { await refresh() } } }
        }
        .presentationBackground(Theme.background)
    }

    // MARK: this iPhone

    private var phone: some View {
        Panel {
            ToggleRow(icon: "bell", title: "Notifications on this iPhone",
                      isOn: Binding(get: { on && allowed }, set: { v in Task { await turn(v) } }))
                .disabled(busy || blocked)
            if blocked {
                Text("iPhone is blocking Waypoint's notifications.").font(.footnote).foregroundStyle(Theme.warn)
                Button {
                    if let url = URL(string: UIApplication.openNotificationSettingsURLString) { UIApplication.shared.open(url) }
                } label: { Text("Open iPhone Settings").frame(maxWidth: .infinity) }
                    .buttonStyle(.wp)
            } else if let message {
                Text(message).font(.footnote).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true)
            }
            RowDivider()
            ToggleRow(icon: "airplane", title: "Alerts for every flight on Home",
                      detail: "For another flight, open it and tap Alert me.", isOn: $autoAlerts)
            RowDivider()
            ToggleRow(icon: "iphone", title: "On the Lock Screen by itself", detail: lockDetail, isOn: $autoLock)
                .onChange(of: autoLock) { _, on in
                    // Off: a card planned for later goes too (one already showing stays until you swipe it away).
                    if !on { Task { await LiveActivities.shared.keep(nil, leg: nil) } }
                }
        }
    }

    private func turn(_ v: Bool) async {
        busy = true
        let result = await Notifications.shared.setWanted(v)
        on = v && result
        await refresh()
        message = v ? (result ? "Notifications are on." : "iPhone didn't allow notifications. Turn them on in iPhone Settings.")
            : "Notifications are off for this iPhone."
        busy = false
    }

    // MARK: what you hear about

    private struct Kind: Identifiable {
        /// nil = the reminders to check loads, which have a switch of their own.
        let kind: Calm.Kind?
        let icon: String
        let title: String
        var detail: String?
        var id: String { kind?.rawValue ?? "look" }
    }
    private static let list = [
        Kind(kind: .flight, icon: "clock.badge.exclamationmark", title: "Delays, gates and cancellations",
             detail: "And when the airline puts a smaller or bigger plane on it."),
        Kind(kind: .backup, icon: "arrow.triangle.branch", title: "When to switch to a backup",
             detail: "Your first choice is cancelled or too late, or a connection gets tight."),
        Kind(kind: .moves, icon: "airplane.departure", title: "Took off and landed", detail: "These always come without a sound."),
        Kind(kind: nil, icon: "arrow.up.right", title: "Reminders to check loads",
             detail: "The day before, 3 hours before and about 45 minutes before your first choice leaves. Not when you just looked."),
        Kind(kind: .trip, icon: "person.2", title: "Travel companions", detail: "Someone shares a trip with you, or tells you they got on."),
        Kind(kind: .fare, icon: "ticket", title: "Ticket price drops", detail: "For the prices you watch."),
        Kind(kind: .news, icon: "megaphone", title: "News from Waypoint"),
    ]
    private static let choices = [("off", "Off"), ("answers", "Answers to mine"), ("all", "Every request")]

    private var kinds: some View {
        Panel(title: "What you hear about") {
            ForEach(Self.list) { k in
                ToggleRow(icon: k.icon, title: k.title, detail: k.detail, isOn: Binding(
                    get: { k.kind.map { calm.isOn($0) } ?? lastCall },
                    set: { v in if let kind = k.kind { set(kind, v) } else { remind(v) } }))
                RowDivider()
            }
            WPMenu("Load requests", actions: {
                Self.choices.map { v, name in WPAction(name, checked: v == requests) { ask(v) } }
            }) {
                HStack(spacing: 14) {
                    RowIcon(symbol: "bubble.left.and.bubble.right")
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Load requests").font(.system(size: 16.5)).foregroundStyle(.primary)
                        Text(Self.choices.first { $0.0 == requests }?.1 ?? " ").font(.footnote).foregroundStyle(Theme.ink2)
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.up.chevron.down").font(.footnote.weight(.semibold)).foregroundStyle(Theme.ink2)
                }
                .frame(minHeight: 44).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(requests == nil)
            .accessibilityLabel("Load requests")
            .accessibilityValue(Self.choices.first { $0.0 == requests }?.1 ?? "")
        }
    }

    private func set(_ kind: Calm.Kind, _ v: Bool) {
        var next = calm
        next.off = Calm.Kind.allCases.filter { $0 == kind ? !v : calm.off.contains($0) }
        save(next)
    }

    /// On this iPhone at once, then on the account; taken back when that didn't work.
    private func save(_ next: Calm) {
        calm = next
        Calm.mine = next
        failed = nil
        saving?.cancel()
        saving = Task {
            await LookAgain.again()
            // The time wheels turn through many times: only where they stop is saved.
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            do {
                let _: Empty = try await API.shared.send("api/prefs", method: "PUT", body: ["alerts": next.body])
                saved = next
            } catch {
                guard !Task.isCancelled else { return }
                withAnimation(.wpSpring) { calm = saved }
                Calm.mine = saved
                failed = "That wasn't saved. \(error.localizedDescription)"
                await LookAgain.again()
            }
        }
    }

    private func remind(_ v: Bool) {
        lastCall = v
        failed = nil
        UserDefaults.standard.set(v, forKey: LookAgain.onKey)
        Task {
            do { let _: Empty = try await API.shared.send("api/prefs", method: "PUT", body: ["lastCall": v]) }
            catch {
                lastCall = !v
                UserDefaults.standard.set(!v, forKey: LookAgain.onKey)
                failed = "That wasn't saved. \(error.localizedDescription)"
            }
            await LookAgain.again()
        }
    }

    private func ask(_ mode: String) {
        let before = requests
        requests = mode
        failed = nil
        Task {
            do { let _: Empty = try await API.shared.send("api/requests/push", body: ["mode": mode, "app": true]) }
            catch { requests = before; failed = "That wasn't saved. \(error.localizedDescription)" }
        }
    }

    // MARK: how they arrive

    private var arrival: some View {
        Panel(title: "How they arrive") {
            ToggleRow(icon: "moon", title: "Quiet hours", detail: calm.quiet.map {
                "No sound from \(Clock.show($0.from)) to \(Clock.show($0.to)). A cancelled flight and news about a flight that leaves within 4 hours still ring."
            } ?? "Hours when notifications arrive without a sound.", isOn: Binding(get: { calm.quiet != nil }, set: { v in
                var next = calm
                next.quiet = v ? Calm.Quiet() : nil
                withAnimation(.wpSpring) { save(next) }
            }))
            if calm.quiet != nil {
                VStack(spacing: 8) {
                    DatePicker("From", selection: time(\.from), displayedComponents: .hourAndMinute)
                    DatePicker("To", selection: time(\.to), displayedComponents: .hourAndMinute)
                }
                .font(.system(size: 16.5))
                .padding(.leading, RowIcon.textInset)
            }
            RowDivider()
            ToggleRow(icon: "app.badge", title: "Number on the app icon", detail: "How many notifications you haven't read.",
                      isOn: Binding(get: { badge }, set: number))
        }
    }

    private func time(_ side: WritableKeyPath<Calm.Quiet, String>) -> Binding<Date> {
        Binding(get: {
            let m = Calm.minutes((calm.quiet ?? .init())[keyPath: side]) ?? 0
            return Calendar.current.date(bySettingHour: m / 60, minute: m % 60, second: 0, of: Date()) ?? Date()
        }, set: { d in
            guard var q = calm.quiet else { return }
            let c = Calendar.current.dateComponents([.hour, .minute], from: d)
            q[keyPath: side] = String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
            guard q.from != q.to else { failed = "Quiet hours need two different times."; return }
            var next = calm
            next.quiet = q
            save(next)
        })
    }

    private func number(_ v: Bool) {
        badge = v
        failed = nil
        UserDefaults.standard.set(v, forKey: AppBadge.key)
        Task {
            await AppBadge.refresh()
            do { let _: Empty = try await API.shared.send("api/prefs", method: "PUT", body: ["badge": v]) }
            catch {
                badge = !v
                UserDefaults.standard.set(!v, forKey: AppBadge.key)
                await AppBadge.refresh()
                failed = "That wasn't saved. \(error.localizedDescription)"
            }
        }
    }

    // MARK: what the account says now

    private func refresh() async {
        system = await Notifications.shared.status()
        on = Notifications.shared.wanted
        if let p: Prefs = try? await API.shared.get("api/prefs") {
            await AccountPrefs.take(lastCall: p.lastCall, badge: p.badge, alerts: p.alerts)
            if lastCall != LookAgain.on { lastCall = LookAgain.on }
            if badge != AppBadge.on { badge = AppBadge.on }
            // Not over a change that is still on its way.
            if calm == saved, calm != Calm.mine { withAnimation(.wpSpring) { calm = Calm.mine } }
            if calm == Calm.mine { saved = calm }
        }
        if let f: RqFeed = try? await API.shared.get("api/requests") { requests = f.notifyNow }
    }
}

/// The notification choices saved on the account, taken over by this iPhone: at sign-in and each time the page above
/// opens (they may have been changed on the website or another iPhone).
enum AccountPrefs {
    @MainActor static func take(lastCall: Bool?, badge: Bool?, alerts: Calm.Saved?) async {
        let d = UserDefaults.standard
        if (badge ?? true) != AppBadge.on { d.set(badge ?? true, forKey: AppBadge.key); await AppBadge.refresh() }
        var plan = false
        if (lastCall ?? true) != LookAgain.on { d.set(lastCall ?? true, forKey: LookAgain.onKey); plan = true }
        let c = Calm(alerts)
        if c != Calm.mine { Calm.mine = c; plan = true }
        // Quiet hours go by this iPhone's clock: the server hears when that has moved to another time zone.
        if c.quiet != nil, alerts?.tz != TimeZone.current.identifier {
            let _: Empty? = try? await API.shared.send("api/prefs", method: "PUT", body: ["alerts": ["tz": TimeZone.current.identifier]])
        }
        if plan { await LookAgain.again() }
    }
}

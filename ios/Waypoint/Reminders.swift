import Foundation
import UserNotifications

/// Reminders to check loads, set on this iPhone itself (Dec 2026): the day before (in the daytime at its airport), about
/// 3 hours and about 45 minutes before a first choice leaves. The server sends the same ones as Apple pushes
/// (lib/alerts.js LOOKS and lastCall), but those only reach a copy of Waypoint signed with the Apple Developer account.
/// Any other copy plans them here from Home's trips, so they come even with the app closed. Same moments, words and
/// rules as the server's (keep them in step): once per flight, none when you looked just before, none for a cancelled
/// flight or one marked Got on / Didn't get on, all off with "Reminders to check loads" (prefs lastCall). No flight
/// lookups: Home hands over what it already knows.
@MainActor
enum LookAgain {
    struct Backup {
        let flight: String
        /// "HH:mm" at its airport, live when known.
        let time: String?
        let depAbs: Double
    }

    /// The first flight of a first choice, still to leave.
    struct Flight {
        let flight: String
        let date: String
        let dep: String
        let arr: String
        let time: String?
        let depAbs: Double
        /// The departure airport's minutes east of UTC.
        let offset: Int?
        let gate: String?
        /// When you last saw its seats (ms since 1970).
        let lookedAt: Double?
        let backups: [Backup]
    }

    private struct Moment {
        let id: String
        /// Minutes before departure: when it goes out, and the latest it still makes sense.
        let from: Double
        let to: Double
        /// It waits until your last look is this many minutes old.
        let fresh: Double
        /// Its time had come before Waypoint knew the flight (a trip only just added): this many minutes from now
        /// instead, or not at all.
        let settled: Double?
    }
    private static let moments = [
        Moment(id: "day", from: 28 * 60, to: 15 * 60, fresh: 12 * 60, settled: 120),
        Moment(id: "3h", from: 180, to: 140, fresh: 60, settled: 30),
        Moment(id: "last", from: 45, to: 30, fresh: 20, settled: nil),
    ]

    private struct Planned { let id: String; let at: Double; let content: UNMutableNotificationContent }

    static let onKey = "wp.lastCall"
    /// "Reminders to check loads" (saved on the account; on unless turned off).
    static var on: Bool { UserDefaults.standard.object(forKey: onKey) as? Bool ?? true }

    private static let prefix = "look|"
    /// When each reminder goes out, or went out: a delay moves a flight's time on, and it isn't sent twice for that.
    private static let toldKey = "wp.lookTold"
    /// Home's list as last handed over; nil until Home has loaded.
    private static var latest: [Flight]?
    private static var done = ""
    private static var turn = 0

    /// After a setting changed (the switch, notifications on or off): the same flights again.
    static func again() async {
        if let latest { await plan(latest) }
    }

    /// Sets, moves and takes back the reminders so they fit Home's first choices as they are now.
    static func plan(_ list: [Flight]) async {
        latest = list
        turn += 1
        let mine = turn
        let center = UNUserNotificationCenter.current()
        let status = await center.notificationSettings().authorizationStatus
        guard mine == turn else { return }
        let allowed = status == .authorized || status == .provisional || status == .ephemeral
        let wanted = allowed && on && TripAlerts.on && Notifications.shared.wanted && !Notifications.shared.pushed

        let now = Date().timeIntervalSince1970 * 1000
        var told = (UserDefaults.standard.dictionary(forKey: toldKey) as? [String: Double]) ?? [:]
        told = told.filter { $0.value > now - 4 * 86400e3 }
        var out: [Planned] = []
        if wanted {
            for f in list.sorted(by: { $0.depAbs < $1.depAbs }).prefix(12) {
                for m in moments {
                    let id = "\(prefix)\(f.flight)|\(f.date)|\(m.id)"
                    let before = told[id]
                    if let before, before <= now { continue }
                    guard let at = when(m, f, planned: before, now: now) else { continue }
                    out.append(Planned(id: id, at: at, content: content(m, f, at: at)))
                }
            }
        }
        let ids = Set(out.map(\.id))
        told = told.filter { $0.value <= now || ids.contains($0.key) }
        for p in out { told[p.id] = p.at }
        UserDefaults.standard.set(told, forKey: toldKey)

        // Nothing changed since the last time: nothing to hand to iPhone again.
        let plans = out.map { "\($0.id)@\(Int($0.at / 60000)) \($0.content.title) \($0.content.body) \($0.content.interruptionLevel.rawValue)" }
        let flights = list.map { "\($0.flight)|\($0.date)|\(Int($0.lookedAt ?? 0))" }
        let sig = (plans + flights).joined(separator: "\n")
        if sig == done { return }

        let waiting = await center.pendingNotificationRequests().map(\.identifier)
        let shown = await center.deliveredNotifications().map(\.request.identifier)
        guard mine == turn else { return }
        center.removePendingNotificationRequests(withIdentifiers: waiting.filter { $0.hasPrefix(prefix) && !ids.contains($0) })
        // Reminders on the Lock Screen that are over: the flight has left, or you've looked since.
        let open = Set(list.flatMap { f in moments.map { "\(prefix)\(f.flight)|\(f.date)|\($0.id)" }.filter { (f.lookedAt ?? 0) < (told[$0] ?? 0) } })
        center.removeDeliveredNotifications(withIdentifiers: shown.filter { $0.hasPrefix(prefix) && !open.contains($0) })
        for p in out {
            let wait = max(1, (p.at - Date().timeIntervalSince1970 * 1000) / 1000)
            let request = UNNotificationRequest(identifier: p.id, content: p.content,
                                                trigger: UNTimeIntervalNotificationTrigger(timeInterval: wait, repeats: false))
            try? await center.add(request)
            guard mine == turn else { return }
        }
        done = sig
    }

    /// Signing out: none of this person's reminders stay on the iPhone.
    static func clear() {
        turn += 1
        latest = nil
        done = ""
        UserDefaults.standard.removeObject(forKey: toldKey)
        Task {
            let center = UNUserNotificationCenter.current()
            let waiting = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix(prefix) }
            let shown = await center.deliveredNotifications().map(\.request.identifier).filter { $0.hasPrefix(prefix) }
            center.removePendingNotificationRequests(withIdentifiers: waiting)
            center.removeDeliveredNotifications(withIdentifiers: shown)
        }
    }

    // MARK: when and what

    private static func when(_ m: Moment, _ f: Flight, planned: Double?, now: Double) -> Double? {
        var at = f.depAbs - m.from * 60000
        if let looked = f.lookedAt { at = max(at, looked + m.fresh * 60000) }
        if at <= now {
            guard let settled = m.settled else { return nil }
            at = planned ?? now + settled * 60000
        }
        if m.id == "day" { at = daytime(at, offset: f.offset ?? -300) }
        return at <= f.depAbs - m.to * 60000 ? at : nil
    }

    /// Between 9 AM and 9 PM on the airport's clock: an earlier or later moment waits for 9 AM.
    private static func daytime(_ at: Double, offset: Int) -> Double {
        let day = 1440.0
        let local = at / 60000 + Double(offset)
        let midnight = (local / day).rounded(.down) * day
        let minute = local - midnight
        if minute < 9 * 60 { return (midnight + 9 * 60 - Double(offset)) * 60000 }
        if minute >= 21 * 60 { return (midnight + day + 9 * 60 - Double(offset)) * 60000 }
        return at
    }

    private static func content(_ m: Moment, _ f: Flight, at: Double) -> UNMutableNotificationContent {
        let c = UNMutableNotificationContent()
        let time = f.time.map { Clock.show($0) }
        let way = "\(f.flight) \(f.dep)→\(f.arr)"
        switch m.id {
        case "day":
            let leaves = time.map { " at \($0)" } ?? ""
            c.title = "Tomorrow: check loads for \(f.flight)"
            c.body = "\(way) leaves\(leaves). From today the numbers are worth a look. Open your employee travel site, then tell Waypoint what you saw."
        case "3h":
            let leaves = time.map { ", at \($0)" } ?? ""
            let last = f.lookedAt.map { "You last looked \(Clock.span((at - $0) / 60000)) ago." } ?? "You have no numbers for it yet."
            c.title = "Look again: loads for \(f.flight)"
            c.body = "\(way) leaves in about 3 hours\(leaves). \(last) Loads change a lot from now on."
        default:
            let leaves = (time.map { " at \($0)" } ?? "") + (f.gate.map { " from gate \($0)" } ?? "")
            var backup = ""
            if let b = f.backups.first(where: { $0.depAbs > at + 30 * 60000 }) {
                backup = ". Your backup: \(b.flight)" + (b.time.map { " at \(Clock.show($0))" } ?? "")
            }
            c.title = "Last call: check loads for \(f.flight)"
            c.body = "\(way) leaves\(leaves). Take a last look at the loads on your employee travel site\(backup)."
        }
        // In quiet hours only the last call rings; that one shows through a Focus too, where iPhone allows it.
        let loud = Calm.mine.level(.init(leaves: f.depAbs, reminder: m.id), at: at)
        c.sound = loud == .silent ? nil : .default
        c.interruptionLevel = loud == .urgent ? .timeSensitive : loud == .silent ? .passive : .active
        c.categoryIdentifier = "WP_FLIGHT"
        c.threadIdentifier = "\(f.flight)|\(f.date)"
        // Tapping it opens the flight and the employee travel site, with the flight number copied (AppState.open).
        c.userInfo = ["url": "/?flight=\(f.flight)&date=\(f.date)&loads=1"]
        return c
    }
}

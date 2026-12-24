import Foundation

/// How loudly a notification arrives (Dec 2026): what you switched off, your quiet hours, and what can't wait. The server
/// decides for what it sends (lib/calm.js); this is for the reminders the iPhone sets itself (LookAgain). The same rules,
/// step for step, so keep the two in step. Foundation only: it compiles on Linux too, where both are run on the same
/// made-up notifications and compared.
///   urgent  shows even through a Focus: a flight that leaves within the hour, a cancelled one that was leaving within 4
///   normal  a banner and a sound
///   silent  no sound, it waits in Notification Center: took off, landed, and most things in quiet hours
///   off     that kind is switched off: only in the bell
struct Calm: Equatable {
    /// What can be switched off (Profile picture → Notifications). Reminders to check loads have their own switch (prefs
    /// lastCall) and load requests are set in Requests → Notify me. Answers from support always arrive.
    enum Kind: String, CaseIterable { case flight, moves, backup, trip, fare, news }
    enum Level: Int { case off, silent, normal, urgent }
    /// "22:00" to "07:00", on this iPhone's clock.
    struct Quiet: Codable, Equatable {
        var from = "22:00"
        var to = "07:00"
    }

    var off: [Kind] = []
    var quiet: Quiet?

    /// What a notification is about.
    struct Note {
        var kind: Kind?
        /// When its flight leaves now (ms since 1970).
        var leaves: Double?
        var cancelled = false
        /// A reminder to check loads: "day", "3h" or "last".
        var reminder = ""
    }

    func isOn(_ kind: Kind?) -> Bool { kind.map { !off.contains($0) } ?? true }

    func isQuiet(at now: Double, zone: TimeZone = .current) -> Bool {
        guard let q = quiet, let from = Self.minutes(q.from), let to = Self.minutes(q.to), from != to else { return false }
        var c = Calendar(identifier: .gregorian)
        c.timeZone = zone
        let t = c.dateComponents([.hour, .minute], from: Date(timeIntervalSince1970: now / 1000))
        let at = (t.hour ?? 0) * 60 + (t.minute ?? 0)
        return from < to ? at >= from && at < to : at >= from || at < to
    }

    func level(_ n: Note, at now: Double, zone: TimeZone = .current) -> Level {
        guard isOn(n.kind) else { return .off }
        let hour = 3_600_000.0
        let wait = n.leaves.flatMap { $0.isFinite && $0 > 0 ? $0 - now : nil }
        func within(_ h: Double) -> Bool { wait.map { $0 > -0.5 * hour && $0 <= h * hour } ?? false }
        let flying = n.kind == .flight || n.kind == .backup
        var out = Level.normal
        if n.kind == .moves { out = .silent }
        else if !n.reminder.isEmpty { out = n.reminder == "last" ? .urgent : .normal }
        else if flying, within(n.cancelled ? 4 : 1) { out = .urgent }
        if out == .normal, isQuiet(at: now, zone: zone), !(n.reminder.isEmpty && (n.cancelled || (flying && within(4)))) { out = .silent }
        return out
    }

    /// "22:00" → 1320; nil when it isn't a time.
    static func minutes(_ t: String) -> Int? {
        let p = t.split(separator: ":", omittingEmptySubsequences: false)
        guard p.count == 2, p[0].count == 2, p[1].count == 2, p.allSatisfy({ $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }),
              let h = Int(p[0]), let m = Int(p[1]), h < 24, m < 60 else { return nil }
        return h * 60 + m
    }

    // MARK: kept on the account (prefs alerts), with a copy on this iPhone

    /// As the account keeps it. tz = whose clock the quiet hours go by.
    struct Saved: Codable {
        var off: [String]?
        var quiet: Quiet?
        var tz: String?
    }

    init(off: [Kind] = [], quiet: Quiet? = nil) { self.off = off; self.quiet = quiet }
    init(_ s: Saved?) {
        off = Kind.allCases.filter { s?.off?.contains($0.rawValue) == true }
        if let q = s?.quiet, let a = Self.minutes(q.from), let b = Self.minutes(q.to), a != b { quiet = q }
    }

    static let key = "wp.alerts"
    static var mine: Calm {
        get { Calm(UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(Saved.self, from: $0) }) }
        set {
            let s = Saved(off: newValue.off.map(\.rawValue), quiet: newValue.quiet, tz: nil)
            if let d = try? JSONEncoder().encode(s) { UserDefaults.standard.set(d, forKey: key) }
        }
    }

    /// For PUT /api/prefs { alerts }.
    var body: [String: Any] {
        ["off": off.map(\.rawValue), "quiet": quiet.map { ["from": $0.from, "to": $0.to] as Any } ?? NSNull(), "tz": TimeZone.current.identifier]
    }
}

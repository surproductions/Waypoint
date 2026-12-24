import ActivityKit
import Foundation

/// Flights on the Lock Screen and in the Dynamic Island. The app updates them whenever it's open;
/// with push set up (Apple Developer account + APNS_* keys on the server) the server's 10-minute
/// check updates them too, even when the app is closed.
@MainActor
final class LiveActivities: ObservableObject {
    static let shared = LiveActivities()
    private var tokens: [String: String] = [:] // activity id → push token

    private func mine(_ a: Activity<FlightAttributes>, _ ref: FlightRef) -> Bool {
        a.attributes.flight == ref.flight && a.attributes.date == ref.date
    }

    /// On the Lock Screen now (a scheduled one that hasn't started yet doesn't count).
    func isTracking(_ ref: FlightRef) -> Bool {
        Activity<FlightAttributes>.activities.contains { mine($0, ref) && ($0.activityState == .active || $0.activityState == .stale) }
    }

    /// When a card scheduled by itself will show up, if one is.
    func plannedStart(_ ref: FlightRef) -> Date? {
        guard let p = Planned.read(), p.key == Self.key(ref), p.start > Date(),
              Activity<FlightAttributes>.activities.contains(where: { mine($0, ref) && $0.activityState == .pending }) else { return nil }
        return p.start
    }

    func start(_ leg: Leg, ref: FlightRef, auto: Bool = false) throws {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            throw APIError(message: "Live Activities are turned off. Turn them on in iPhone Settings → Waypoint → Live Activities.")
        }
        if isTracking(ref) { return }
        // A card planned for later gives way to this one.
        for a in Activity<FlightAttributes>.activities where mine(a, ref) && a.activityState == .pending {
            Task { await a.end(nil, dismissalPolicy: .immediate) }
        }
        Started.note(Self.key(ref), auto: auto)
        let attrs = FlightAttributes(flight: ref.flight, airline: leg.airline, dep: leg.dep, arr: leg.arr, date: ref.date)
        let content = ActivityContent(state: leg.activityState, staleDate: Date().addingTimeInterval(45 * 60))
        let activity: Activity<FlightAttributes>
        do {
            activity = try Activity.request(attributes: attrs, content: content, pushType: .token)
        } catch {
            // Builds without push still get a Live Activity; it updates while the app is open.
            activity = try Activity.request(attributes: attrs, content: content, pushType: nil)
        }
        Usage.track(auto ? "activity:auto" : "activity:start")
        // Add the latest shared loads a moment later (they come from the Requests feed).
        Task { await self.update(leg, ref: ref) }
        listen(activity, ref: ref, dep: leg.dep, arr: leg.arr, depAbs: leg.depAbs ?? 0)
    }

    /// Hands the card's push token to the server, so its 10-minute check can update it too (with Apple push set up).
    private func listen(_ activity: Activity<FlightAttributes>, ref: FlightRef, dep: String, arr: String, depAbs: Double) {
        Task {
            for await data in activity.pushTokenUpdates {
                let hex = data.map { String(format: "%02x", $0) }.joined()
                self.tokens[activity.id] = hex
                let _: Empty? = try? await API.shared.send("api/apns/activity", body: [
                    "token": hex, "flight": ref.flight, "date": ref.date, "dep": dep, "arr": arr,
                    "depAbs": depAbs, "env": Config.pushEnvironment,
                ])
            }
        }
    }

    func stop(_ ref: FlightRef) async {
        for a in Activity<FlightAttributes>.activities where a.attributes.flight == ref.flight && a.attributes.date == ref.date {
            await end(a)
        }
    }

    func endAll() async {
        for a in Activity<FlightAttributes>.activities { await end(a) }
        for k in [Started.key, Planned.key] { UserDefaults.standard.removeObject(forKey: k) }
    }

    private func end(_ a: Activity<FlightAttributes>) async {
        if let t = tokens[a.id] {
            let _: Empty? = try? await API.shared.send("api/apns/activity/\(t)", method: "DELETE")
            tokens[a.id] = nil
        }
        await a.end(nil, dismissalPolicy: .immediate)
    }

    func update(_ leg: Leg, ref: FlightRef) async {
        for a in Activity<FlightAttributes>.activities where a.attributes.flight == ref.flight && a.attributes.date == ref.date {
            var state = leg.activityState
            state.loads = await LiveActivities.loadsLine(ref)
            // Before take-off, the seat line: what you saw, else what someone shared (the feed was just read).
            if state.waiting {
                let f = leg.seat(ref)
                state.seats = Seen.shared.numbers(f)
                state.got = Marks.get(f) == "on" ? true : nil
            }
            if state.phase == "landed" || state.phase == "cancelled" {
                await a.end(ActivityContent(state: state, staleDate: nil), dismissalPolicy: .after(Date().addingTimeInterval(2 * 3600)))
            } else {
                await a.update(ActivityContent(state: state, staleDate: Date().addingTimeInterval(45 * 60)))
            }
        }
    }

    /// New numbers, or Got on / Didn't get on: the Lock Screen shows it straight away, without a flight lookup.
    func showSeats(_ f: SeatFlight) async {
        for a in Activity<FlightAttributes>.activities
        where a.attributes.flight == f.flight && a.attributes.date == f.date && a.attributes.dep == f.dep {
            var state = a.content.state
            guard state.waiting else { continue }
            state.seats = Seen.shared.numbers(f)
            state.got = Marks.get(f) == "on" ? true : nil
            await a.update(ActivityContent(state: state, staleDate: a.content.staleDate))
        }
    }

    /// The latest loads someone shared for this flight (the Requests feed), in a few words.
    static func loadsLine(_ ref: FlightRef) async -> String? {
        guard let r = await LoadsFeed.shared.request(flight: ref.flight, date: ref.date, dep: ref.dep),
              let a = r.answers.last else { return nil }
        let seats = [a.first, a.comfort, a.main].compactMap { $0 }
        guard !seats.isEmpty else { return nil }
        let open = seats.reduce(0, +)
        return "\(open) open" + (a.standby.map { " · \($0) on standby" } ?? "")
    }

    /// When the app comes to the front: fresh status for every tracked flight (5-minute cache). soft: asked in the
    /// background, so the server may answer from a report it already has.
    func refreshAll(soft: Bool = false) async {
        for a in Activity<FlightAttributes>.activities where a.activityState == .active || a.activityState == .stale {
            let ref = FlightRef(flight: a.attributes.flight, date: a.attributes.date, dep: a.attributes.dep)
            if let leg = try? await FlightCache.shared.leg(ref, soft: soft) { await update(leg, ref: ref) }
        }
    }

    /// A new report came in (Home looked a flight up): the flights on the Lock Screen show what's newest, no lookup.
    func followCache() async {
        for a in Activity<FlightAttributes>.activities where a.activityState == .active || a.activityState == .stale {
            let ref = FlightRef(flight: a.attributes.flight, date: a.attributes.date, dep: a.attributes.dep)
            if let leg = await FlightCache.shared.peek(ref) { await update(leg, ref: ref) }
        }
    }

    // MARK: - On the Lock Screen by itself (Dec 2026)

    /// Your next flight shows on the Lock Screen from 3 hours before it leaves until it lands, without a tap. Settings →
    /// Notifications switches it off. With Waypoint open in that time it starts at once; earlier (up to 2 days ahead)
    /// it's scheduled with iPhone, which shows it at that moment even with Waypoint closed (iOS 26). Once per flight: if
    /// you swipe it away or stop it, it doesn't come back.
    static let autoKey = "wp.autoLock"
    static var autoOn: Bool { UserDefaults.standard.object(forKey: autoKey) as? Bool ?? true }
    static let lead: TimeInterval = 3 * 3600

    static func key(_ ref: FlightRef) -> String { "\(ref.flight)|\(ref.date)" }

    /// Flights started on this iPhone ("FLIGHT|DATE" → when), and which of them started by themselves.
    enum Started {
        static let key = "wp.lockStarted"
        static func all() -> [String: Double] { (UserDefaults.standard.dictionary(forKey: key) as? [String: Double]) ?? [:] }
        static func note(_ k: String, auto: Bool) {
            let now = Date().timeIntervalSince1970
            var m = all().filter { now - abs($0.value) < 3 * 86400 }
            // Negative = started by itself.
            m[k] = auto ? -now : now
            UserDefaults.standard.set(m, forKey: key)
        }
        /// Within iPhone's 8 hours for one Live Activity: it ran already, so it isn't started again.
        static func recently(_ k: String) -> Bool { all()[k].map { Date().timeIntervalSince1970 - abs($0) < 7.5 * 3600 } ?? false }
        static func byItself(_ k: String) -> Bool { (all()[k] ?? 0) < 0 }
    }

    /// The one card scheduled ahead: which flight, when it starts, and what it was made from.
    struct Planned: Codable {
        static let key = "wp.lockPlanned"
        let key: String
        let start: Date
        let sig: String
        static func read() -> Planned? { UserDefaults.standard.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(Planned.self, from: $0) } }
        static func write(_ p: Planned?) {
            if let p, let d = try? JSONEncoder().encode(p) { UserDefaults.standard.set(d, forKey: Self.key) }
            else { UserDefaults.standard.removeObject(forKey: Self.key) }
        }
    }

    /// Home calls this (while it's in front) with the flight its board follows now and that flight's last report.
    func keep(_ s: Segment?, leg: Leg?) async {
        let all = Activity<FlightAttributes>.activities
        let k = s.map { Self.key($0.ref) }
        // Cards for other flights: a planned one goes; one that started by itself steps aside for the flight that counts
        // now, unless it already landed or was cancelled (those stay their 2 hours).
        for a in all where k != "\(a.attributes.flight)|\(a.attributes.date)" {
            if a.activityState == .pending { await a.end(nil, dismissalPolicy: .immediate) }
            else if a.activityState == .active || a.activityState == .stale,
                    Started.byItself("\(a.attributes.flight)|\(a.attributes.date)"), !a.content.state.done {
                await end(a)
            }
        }
        guard Self.autoOn, ActivityAuthorizationInfo().areActivitiesEnabled, let s, let k else {
            await dropPlanned(); return
        }
        let phase = leg?.phase ?? ""
        guard phase != "landed", phase != "cancelled", let depMs = leg?.depAbs ?? s.depAbs else { await dropPlanned(); return }
        let dep = Date(timeIntervalSince1970: depMs / 1000)
        let ends = Date(timeIntervalSince1970: (leg?.arrAbs ?? s.arrAbs ?? depMs + 3 * 3600e3) / 1000)
        if ends < Date() || isTracking(s.ref) || Started.recently(k) { return }
        var start = dep.addingTimeInterval(-Self.lead)
        if start <= Date() {
            // In the 3 hours (or already flying): now, once Waypoint has a live report for it. A card still scheduled for
            // later (moved out of quiet hours) goes first, or the flight showed up twice when that one started too.
            guard let leg else { return }
            await dropPlanned()
            try? self.start(leg, ref: s.ref, auto: true)
            return
        }
        guard start.timeIntervalSinceNow < 48 * 3600 else { await dropPlanned(); return }
        // Not in the middle of the night: at the end of your quiet hours instead, at the latest 90 minutes before.
        start = Self.awake(start, latest: dep.addingTimeInterval(-90 * 60))
        let state = leg?.activityState ?? Self.ahead(s)
        let sig = "\(k)|\(Int(depMs / 60000))|\(state.depGate ?? "")|\(state.depTime)|\(Int(start.timeIntervalSince1970 / 60))"
        if let p = Planned.read(), p.sig == sig, all.contains(where: { mine($0, s.ref) && $0.activityState == .pending }) { return }
        await dropPlanned()
        do {
            let attrs = FlightAttributes(flight: s.flight, airline: s.airlineCode, dep: s.dep, arr: s.arr, date: s.date)
            // Out of date 45 minutes after it starts, unless Waypoint (or the server) updates it before then.
            let content = ActivityContent(state: state, staleDate: start.addingTimeInterval(45 * 60))
            // A silent sound: it arrives without a buzz or a chime.
            let alert = AlertConfiguration(title: "\(s.flight) to \(s.arr)", body: "Your flight is on the Lock Screen.", sound: .named("quiet.wav"))
            let a = try Activity.request(attributes: attrs, content: content, pushType: nil, style: .standard,
                                         alertConfiguration: alert, start: start)
            Planned.write(Planned(key: k, start: start, sig: sig))
            _ = a
        } catch {
            // Scheduling isn't available: it starts when Waypoint is open within the 3 hours instead.
            Planned.write(nil)
        }
    }

    private func dropPlanned() async {
        for a in Activity<FlightAttributes>.activities where a.activityState == .pending { await a.end(nil, dismissalPolicy: .immediate) }
        Planned.write(nil)
    }

    /// The start moved out of your quiet hours (Notifications), but never later than `latest`.
    static func awake(_ start: Date, latest: Date) -> Date {
        let calm = Calm.mine
        var t = start
        // Quarter-hour steps until it's outside the quiet hours.
        while calm.isQuiet(at: t.timeIntervalSince1970 * 1000), t < latest { t = t.addingTimeInterval(15 * 60) }
        return min(t, max(start, latest))
    }

    /// The card made ahead of time from the timetable, before there's a live report: it says these are planned times.
    static func ahead(_ s: Segment) -> FlightAttributes.ContentState {
        let dep = s.depAbs ?? 0
        var st = FlightAttributes.ContentState(phase: "scheduled", statusText: "Scheduled", delayMin: 0,
                                               depTime: Clock.show(s.time ?? ""), arrTime: Clock.show(s.arrTime ?? ""),
                                               depGate: nil, depAbs: dep, arrAbs: s.arrAbs ?? 0)
        let lead = boardingLead(s.aircraft)
        if dep > 0 { st.boardAbs = dep - Double(lead) * 60000 }
        if let m = Calm.minutes(String((s.time ?? "").prefix(5))) {
            let b = ((m - lead) % 1440 + 1440) % 1440
            st.boardTime = Clock.show(String(format: "%02d:%02d", b / 60, b % 60))
        }
        if let o = Odds.estimate(date: s.date, time: s.time, aircraft: s.aircraft) { st.standby = o.level.rawValue }
        st.ahead = true
        return st
    }
}

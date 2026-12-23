import ActivityKit
import Foundation

/// Flights on the Lock Screen and in the Dynamic Island. The app updates them whenever it's open;
/// with push set up (Apple Developer account + APNS_* keys on the server) the server's 10-minute
/// check updates them too, even when the app is closed.
@MainActor
final class LiveActivities: ObservableObject {
    static let shared = LiveActivities()
    private var tokens: [String: String] = [:] // activity id → push token

    func isTracking(_ ref: FlightRef) -> Bool {
        Activity<FlightAttributes>.activities.contains { $0.attributes.flight == ref.flight && $0.attributes.date == ref.date }
    }

    func start(_ leg: Leg, ref: FlightRef) throws {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            throw APIError(message: "Live Activities are turned off. Turn them on in iPhone Settings → Waypoint → Live Activities.")
        }
        if isTracking(ref) { return }
        let attrs = FlightAttributes(flight: ref.flight, airline: leg.airline, dep: leg.dep, arr: leg.arr, date: ref.date)
        let content = ActivityContent(state: leg.activityState, staleDate: Date().addingTimeInterval(45 * 60))
        let activity: Activity<FlightAttributes>
        do {
            activity = try Activity.request(attributes: attrs, content: content, pushType: .token)
        } catch {
            // Builds without push still get a Live Activity; it updates while the app is open.
            activity = try Activity.request(attributes: attrs, content: content, pushType: nil)
        }
        let depAbs = leg.depAbs ?? 0
        Usage.track("activity:start")
        // Add the latest shared loads a moment later (they come from the Requests feed).
        Task { await self.update(leg, ref: ref) }
        Task {
            for await data in activity.pushTokenUpdates {
                let hex = data.map { String(format: "%02x", $0) }.joined()
                self.tokens[activity.id] = hex
                let _: Empty? = try? await API.shared.send("api/apns/activity", body: [
                    "token": hex, "flight": ref.flight, "date": ref.date, "dep": leg.dep, "arr": leg.arr,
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

    /// When the app comes to the front: fresh status for every tracked flight (5-minute cache).
    func refreshAll() async {
        for a in Activity<FlightAttributes>.activities {
            let ref = FlightRef(flight: a.attributes.flight, date: a.attributes.date, dep: a.attributes.dep)
            if let leg = try? await FlightCache.shared.leg(ref) { await update(leg, ref: ref) }
        }
    }
}

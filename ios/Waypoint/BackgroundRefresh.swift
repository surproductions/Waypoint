import ActivityKit
import BackgroundTasks
import Foundation

/// Now and then, while Waypoint is in the background, the flights on the Lock Screen get fresh status (Dec 2026). Best
/// effort: iPhone decides when (and whether) it runs, more often for apps people open a lot. Without Apple push (this
/// copy isn't signed with an Apple Developer account) it's what keeps a card from going stale between openings. Asks
/// the server softly (bg=1): a report it got in the last 10 minutes is answer enough, so nobody's lookups are used up.
enum BackgroundRefresh {
    static let id = "app.waypoint.standby.refresh"

    /// Only when Info.plist lists the task (else iPhone would stop the app for registering an unknown one).
    private static var allowed: Bool {
        (Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String])?.contains(id) == true
    }

    /// At launch, before it finishes.
    static func register() {
        guard allowed else { return }
        _ = BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: nil) { task in
            guard let task = task as? BGAppRefreshTask else { task.setTaskCompleted(success: false); return }
            let work = Task { @MainActor in
                await LiveActivities.shared.refreshAll(soft: true)
                schedule()
                task.setTaskCompleted(success: true)
            }
            task.expirationHandler = { work.cancel(); task.setTaskCompleted(success: false) }
        }
    }

    /// When Waypoint goes to the background: only while a flight is on the Lock Screen or planned for it.
    @MainActor static func schedule() {
        guard allowed else { return }
        let live = Activity<FlightAttributes>.activities.filter { $0.activityState == .active || $0.activityState == .stale || $0.activityState == .pending }
        guard !live.isEmpty else { BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: id); return }
        let r = BGAppRefreshTaskRequest(identifier: id)
        var at = Date().addingTimeInterval(15 * 60)
        if let p = LiveActivities.Planned.read(), p.start > Date(), !live.contains(where: { $0.activityState != .pending }) {
            at = max(at, p.start.addingTimeInterval(-10 * 60))
        }
        r.earliestBeginDate = at
        try? BGTaskScheduler.shared.submit(r)
    }
}

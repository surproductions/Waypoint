import AppIntents
import Foundation

// Buttons for Control Center, the Action button and Shortcuts that open Waypoint (Dec 2026). In Shared because the
// widget extension offers them as controls (WaypointWidgets.swift) while they run in the app itself. A control can't
// open an app address of its own (app.waypoint.standby://) without universal links, so the intent opens the app and
// leaves what to show in IntentInbox, which the app reads as soon as it's in front.

enum IntentInbox {
    static let key = "wp.intentOpen"
    static let note = Notification.Name("wpIntentOpen")
    /// "next", "loads" or "track"
    static func leave(_ what: String) {
        UserDefaults.standard.set("\(what)|\(Int(Date().timeIntervalSince1970))", forKey: key)
        NotificationCenter.default.post(name: note, object: what)
    }
    /// What was asked for in the last 10 minutes: one asked while signed out doesn't open at a sign-in days later.
    static func take() -> String? {
        guard let v = UserDefaults.standard.string(forKey: key) else { return nil }
        UserDefaults.standard.removeObject(forKey: key)
        let parts = v.split(separator: "|")
        if parts.count == 2, let at = Double(parts[1]), Date().timeIntervalSince1970 - at > 600 { return nil }
        return parts.first.map(String.init)
    }
}

struct OpenNextFlightIntent: AppIntent {
    static let title: LocalizedStringResource = "Open my next flight"
    static let description = IntentDescription("Opens Waypoint on your next flight: the gate, the time and the seats.")
    static let openAppWhenRun = true
    func perform() async throws -> some IntentResult {
        await MainActor.run { IntentInbox.leave("next") }
        return .result()
    }
}

struct CheckLoadsIntent: AppIntent {
    static let title: LocalizedStringResource = "Check loads for my next flight"
    static let description = IntentDescription("Opens your next flight and your employee travel site, with the flight number copied.")
    static let openAppWhenRun = true
    func perform() async throws -> some IntentResult {
        await MainActor.run { IntentInbox.leave("loads") }
        return .result()
    }
}

struct TrackNextFlightIntent: AppIntent {
    static let title: LocalizedStringResource = "Put my next flight on the Lock Screen"
    static let description = IntentDescription("Opens Waypoint and shows your next flight on the Lock Screen and in the Dynamic Island.")
    static let openAppWhenRun = true
    func perform() async throws -> some IntentResult {
        await MainActor.run { IntentInbox.leave("track") }
        return .result()
    }
}

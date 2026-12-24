import AppIntents
import CoreSpotlight
import Foundation
import UIKit

// "Siri, will I get on?" (Dec 2026, phase 3 of the design plan): Siri, Shortcuts, Spotlight and the Action button. The
// answers come from what Home last saved for the next-flight widget (NextFlights.mine): no lookups, and they work with
// Waypoint closed. iPhone needs the app's name in what you say ("Will I get on with Waypoint"); a shortcut of your own
// named "Will I get on" runs the same thing with just those words.

/// The words Siri says, from the saved next flights (the website's board words, shorter).
enum SiriWords {
    static func flight(_ f: NextFlight) -> String {
        let city = f.arrCity.flatMap { $0.isEmpty ? nil : $0 } ?? f.arr
        return "\(f.flight) to \(city)"
    }

    static func when(_ f: NextFlight) -> String {
        let t = f.depTime.map { Clock.show($0) } ?? ""
        let day = Day.on(f.date)
        return [day, t.isEmpty ? "" : "at \(t)"].filter { !$0.isEmpty }.joined(separator: " ")
    }

    static func next(_ list: [NextFlight], now: Date = Date()) -> NextFlight? {
        list.filter { $0.lands > now }.min { $0.depAbs < $1.depAbs }
    }

    static func willIGetOn(_ list: [NextFlight]) -> String {
        guard let f = next(list) else { return "You have no flights coming up in Waypoint. Add one on Home." }
        if f.got == true {
            // The landing time where it lands (Home saves it in that airport's time); the phone's own clock only without it.
            if f.departs < Date() { return "You're on \(flight(f)). It lands at \(Clock.show(f.arrTime ?? hm(f.lands)))." }
            return "You're on \(flight(f)). It leaves \(when(f))."
        }
        if f.departs < Date() { return "\(flight(f)) has left. Open Waypoint to say whether you got on." }
        let gate = f.gate.map { " from gate \($0)" } ?? ""
        if let n = f.seats {
            let c = n.chance
            let who = n.mine ? "you saw" : "shared"
            let seen = Clock.show(hm(Date(timeIntervalSince1970: n.at / 1000)))
            return "\(c.word): \(c.text) on \(flight(f)), leaving \(when(f))\(gate). From the numbers \(who) at \(seen)."
        }
        let guess = f.est.map { "Waypoint's guess is \($0)" } ?? "Waypoint has no numbers yet"
        return "\(guess) for \(flight(f)), leaving \(when(f))\(gate). Check loads on your employee travel site for real numbers."
    }

    static func nextFlight(_ list: [NextFlight]) -> String {
        guard let f = next(list) else { return "You have no flights coming up in Waypoint." }
        let from = f.depCity.flatMap { $0.isEmpty ? nil : $0 } ?? f.dep
        var s = "Your next flight is \(f.flight) from \(from) to \(f.arrCity ?? f.arr), \(when(f))"
        if let g = f.gate { s += ", gate \(g)" }
        if f.boards > Date() { s += ". It boards about \(Clock.show(boardTime(f) ?? hm(f.boards)))" }
        return s + "."
    }

    /// Boarding in the departure airport's time (its departure time less the usual lead), like the Lock Screen card.
    static func boardTime(_ f: NextFlight) -> String? {
        guard let m = Calm.minutes(String((f.depTime ?? "").prefix(5))) else { return nil }
        let b = ((m - (f.boardLead ?? 40)) % 1440 + 1440) % 1440
        return String(format: "%02d:%02d", b / 60, b % 60)
    }

    static func hm(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm"
        return f.string(from: d)
    }
}

struct WillIGetOnIntent: AppIntent {
    static let title: LocalizedStringResource = "Will I get on?"
    static let description = IntentDescription("Your chances on your next flight: the seats you saw, else Waypoint's guess.")
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let words = await MainActor.run { SiriWords.willIGetOn(NextFlights.mine()) }
        return .result(dialog: IntentDialog(stringLiteral: words))
    }
}

struct NextFlightIntent: AppIntent {
    static let title: LocalizedStringResource = "My next flight"
    static let description = IntentDescription("When and where your next flight leaves.")
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let words = await MainActor.run { SiriWords.nextFlight(NextFlights.mine()) }
        return .result(dialog: IntentDialog(stringLiteral: words))
    }
}

struct WaypointShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: WillIGetOnIntent(), phrases: [
            "Will I get on with \(.applicationName)",
            "Ask \(.applicationName) will I get on",
            "\(.applicationName) will I get on",
        ], shortTitle: "Will I get on?", systemImageName: "person.crop.circle.badge.questionmark")
        AppShortcut(intent: NextFlightIntent(), phrases: [
            "My next flight in \(.applicationName)",
            "\(.applicationName) next flight",
        ], shortTitle: "Next flight", systemImageName: "airplane.departure")
        AppShortcut(intent: CheckLoadsIntent(), phrases: [
            "Check loads in \(.applicationName)",
            "\(.applicationName) check loads",
        ], shortTitle: "Check loads", systemImageName: "arrow.up.right")
        AppShortcut(intent: TrackNextFlightIntent(), phrases: [
            "Track my flight with \(.applicationName)",
            "Put my flight on the Lock Screen with \(.applicationName)",
        ], shortTitle: "Lock Screen", systemImageName: "iphone")
    }
}

/// Your coming flights in iPhone's search (Spotlight): "DL1234 Atlanta to Los Angeles". Tapping one opens it. Only
/// on this iPhone; removed when you sign out.
enum FlightSearch {
    private static let domain = "app.waypoint.standby.flights"

    static func update(_ list: [NextFlight]) {
        let items = list.map { f -> CSSearchableItem in
            let a = CSSearchableItemAttributeSet(contentType: .content)
            a.title = "\(f.flight) \(f.depCity ?? f.dep) to \(f.arrCity ?? f.arr)"
            a.contentDescription = [SiriWords.when(f), f.gate.map { "Gate \($0)" }].compactMap { $0 }.joined(separator: " · ")
            a.keywords = [f.flight, f.dep, f.arr, f.depCity, f.arrCity, "flight", "standby"].compactMap { $0 }
            let item = CSSearchableItem(uniqueIdentifier: "/?flight=\(f.flight)&date=\(f.date)", domainIdentifier: domain, attributeSet: a)
            item.expirationDate = f.lands.addingTimeInterval(2 * 3600)
            return item
        }
        let index = CSSearchableIndex.default()
        index.deleteSearchableItems(withDomainIdentifiers: [domain]) { _ in
            if !items.isEmpty { index.indexSearchableItems(items) { _ in } }
        }
    }

    static func clear() { CSSearchableIndex.default().deleteSearchableItems(withDomainIdentifiers: [domain]) { _ in } }
}

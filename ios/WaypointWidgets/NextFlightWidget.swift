import SwiftUI
import WidgetKit

/// The next-flight widget for the Home Screen and Lock Screen (Dec 2026). It shows Home's next first choice in the
/// black departures-board style: when it leaves, the gate, boarding, then "Lands in" once it's in the air, and moves
/// on to the next flight by itself. The app hands the flights over (NextFlights in Shared/NextFlight.swift); the
/// timeline has an entry at each boarding, departure and landing, so the face changes at the right moments and the
/// countdowns tick on their own. Nothing is fetched here.
struct NextFlightWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: NextFlights.kind, provider: NextFlightProvider()) { entry in
            NextFlightWidgetView(entry: entry)
        }
        .configurationDisplayName("Next flight")
        .description("Your next first-choice flight from Home: when it leaves, the gate and when it lands.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular, .accessoryInline, .accessoryCircular])
        .contentMarginsDisabled()
    }
}

struct NextFlightEntry: TimelineEntry {
    let date: Date
    let state: NextFlights.State
    let is24: Bool
}

struct NextFlightProvider: TimelineProvider {
    func placeholder(in context: Context) -> NextFlightEntry {
        NextFlightEntry(date: .now, state: .flights([.sample]), is24: false)
    }

    func getSnapshot(in context: Context, completion: @escaping (NextFlightEntry) -> Void) {
        if context.isPreview { completion(placeholder(in: context)); return }
        let saved = NextFlights.load()
        completion(NextFlightEntry(date: .now, state: saved.state, is24: saved.is24))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<NextFlightEntry>) -> Void) {
        let now = Date()
        let saved = NextFlights.load()
        var moments: Set<Date> = [now]
        if case .flights(let list) = saved.state, !list.isEmpty {
            // The face changes when boarding starts, at take-off, after landing and at midnight ("Tomorrow" becomes
            // "Next departure"); the countdowns tick by themselves in between.
            if let midnight = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: now)) {
                moments.insert(midnight)
            }
            for f in list {
                var changes = [f.boards, f.departs, f.lands.addingTimeInterval(60)]
                // The row of seats turns paler as its numbers get old (SeatNumbers.age).
                if let at = f.seats?.at {
                    let seen = Date(timeIntervalSince1970: at / 1000)
                    changes += [15, 30, 90, 180, 360, 720].map { seen.addingTimeInterval($0 * 60 + 1) }.filter { $0 < f.departs }
                }
                for d in changes where d > now && d < now.addingTimeInterval(2 * 86400) { moments.insert(d) }
            }
        }
        let entries = moments.sorted().prefix(30).map { NextFlightEntry(date: $0, state: saved.state, is24: saved.is24) }
        // The app reloads the widget whenever Home's flights change; otherwise look again after the last moment here,
        // within 6 hours at most (and not sooner than 15 minutes, iOS limits how often a widget reloads).
        let last = entries.count > 1 ? entries[entries.count - 1].date.addingTimeInterval(60) : now.addingTimeInterval(6 * 3600)
        let next = min(last, now.addingTimeInterval(6 * 3600))
        completion(Timeline(entries: Array(entries), policy: .after(max(next, now.addingTimeInterval(15 * 60)))))
    }
}

struct NextFlightWidgetView: View {
    let entry: NextFlightEntry
    @Environment(\.widgetFamily) private var family

    /// A tap opens the shown flight in Waypoint (the app's own link scheme), or Waypoint's Home when there's none.
    private var link: URL? {
        if case .flights(let list) = entry.state, let f = list.first(where: { $0.lands > entry.date }) {
            var c = URLComponents()
            c.scheme = "app.waypoint.standby"; c.host = "open"
            c.queryItems = [URLQueryItem(name: "flight", value: f.flight), URLQueryItem(name: "date", value: f.date)]
            return c.url
        }
        return URL(string: "app.waypoint.standby://open")
    }

    var body: some View {
        face.widgetURL(link)
    }

    @ViewBuilder private var face: some View {
        switch family {
        case .systemMedium:
            NextFlightFace(size: .medium, now: entry.date, state: entry.state, is24: entry.is24)
                .containerBackground(NextFlightFace.board, for: .widget)
        case .accessoryRectangular:
            NextFlightFace(size: .rectangular, now: entry.date, state: entry.state, is24: entry.is24)
                .containerBackground(.clear, for: .widget)
        case .accessoryInline:
            NextFlightFace(size: .inline, now: entry.date, state: entry.state, is24: entry.is24)
                .containerBackground(.clear, for: .widget)
        case .accessoryCircular:
            NextFlightFace(size: .circular, now: entry.date, state: entry.state, is24: entry.is24)
                .containerBackground(for: .widget) { AccessoryWidgetBackground() }
        default:
            NextFlightFace(size: .small, now: entry.date, state: entry.state, is24: entry.is24)
                .containerBackground(NextFlightFace.board, for: .widget)
        }
    }
}

import SwiftUI

/// Waypoint on Apple Watch: the trips on Home with live times, gates and status. It signs in through
/// the iPhone app (no typing on the watch) and reads the same server as the phone and the website.
@main
struct WaypointWatchApp: App {
    @StateObject private var store = WatchStore.shared

    var body: some Scene {
        WindowGroup {
            WatchRoot().environmentObject(store)
        }
    }
}

struct WatchRoot: View {
    @EnvironmentObject private var store: WatchStore
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            if store.token.isEmpty {
                SignedOutView()
            } else {
                TripListView()
            }
        }
        .task { await store.refresh() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await store.refresh() } }
        }
    }
}

private struct SignedOutView: View {
    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                Image(systemName: "airplane.circle.fill").font(.system(size: 40)).foregroundStyle(.tint)
                Text("Waypoint").font(.headline)
                Text("Open Waypoint on your iPhone and sign in. Your trips then show up here.")
                    .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            .padding()
        }
    }
}

// MARK: - Trips

private struct TripListView: View {
    @EnvironmentObject private var store: WatchStore

    var body: some View {
        NavigationStack {
            List {
                if store.trips.isEmpty {
                    Text(store.loading ? "Loading your trips…" : "No trips on Home yet. Add a flight in Waypoint on your iPhone.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                ForEach(store.trips) { trip in
                    Section(trip.title) {
                        ForEach(Array(trip.options.enumerated()), id: \.element.id) { index, option in
                            ForEach(option.flights) { f in
                                NavigationLink(value: f) {
                                    FlightRow(flight: f, live: store.live[f.key], plan: index, seats: store.seats(f))
                                }
                            }
                        }
                    }
                }
                if let e = store.error {
                    Text(e).font(.footnote).foregroundStyle(.secondary)
                }
                Section {
                    Button {
                        Task { await store.refresh(fresh: true) }
                    } label: {
                        Label(store.loading ? "Updating…" : "Refresh", systemImage: "arrow.clockwise")
                    }
                    .disabled(store.loading)
                } footer: {
                    if let u = store.updated {
                        Text("Updated at \(Clock.at(u.timeIntervalSince1970 * 1000))")
                    }
                }
            }
            .navigationTitle("Waypoint")
            .navigationDestination(for: WFlight.self) { f in
                FlightDetailView(flight: f)
            }
        }
    }
}

private struct StatusPill: View {
    let status: WStatus
    /// Beside a flight number, where the whole status can be too long.
    var short = false
    var body: some View {
        Text(short ? status.short ?? status.label : status.label)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 8).padding(.vertical, 2)
            .background(status.color.opacity(0.22), in: Capsule())
            .foregroundStyle(status.color)
            .lineLimit(1)
            .fixedSize()
            .accessibilityLabel(status.label)
    }
}

/// Red when a live time is later than scheduled, green when on time or early, plain with no live time (as on the phone).
private func timeColor(_ best: String?, _ delay: Double?) -> Color {
    guard best != nil else { return .primary }
    return (delay ?? 0) > 0 ? SeatInk.board.bad : SeatInk.board.ok
}

/// One flight of a trip: its option's letter as on the phone, the live time and gate, and the seats.
private struct FlightRow: View {
    let flight: WFlight
    let live: WLive?
    let plan: Int
    let seats: SeatNumbers?

    var body: some View {
        let status = WStatus.of(flight, live)
        let depAbs = live?.depAbs ?? flight.depAbs
        let left = depAbs.map { $0 <= Date().timeIntervalSince1970 * 1000 } ?? false
        VStack(alignment: .leading, spacing: 4) {
            // The status beside the flight number, or under it when it needs the room ("Delayed 1h 5m").
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) { name; Spacer(minLength: 4); StatusPill(status: status, short: true) }
                VStack(alignment: .leading, spacing: 3) { name; StatusPill(status: status, short: true) }
            }
            HStack(spacing: 6) {
                Text(flight.dep)
                Image(systemName: "airplane").font(.footnote).foregroundStyle(.secondary)
                Text(flight.arr)
            }
            .font(.title3.weight(.bold))
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { when; Spacer(minLength: 2); day }
                VStack(alignment: .leading, spacing: 1) { HStack(spacing: 8) { when }; day }
            }
            .font(.footnote.weight(.medium)).monospacedDigit()
            if !left, status.label != "Cancelled" { FlightSeats(seats: seats, guess: flight.guess(live), depAbs: depAbs) }
        }
        .padding(.vertical, 2)
    }

    private var name: some View {
        HStack(spacing: 6) {
            Text(String(UnicodeScalar(UInt8(65 + min(plan, 25)))))
                .font(.caption2.weight(.semibold))
                .foregroundStyle(plan == 0 ? Color.black : Color.white)
                .frame(width: 18, height: 18)
                .background(plan == 0 ? Color.white : Color.white.opacity(0.18), in: .rect(cornerRadius: 5))
                .accessibilityLabel(plan == 0 ? "First choice" : "Backup \(plan)")
            Text(flight.flight).font(.footnote.weight(.semibold)).foregroundStyle(.secondary).fixedSize()
        }
    }

    @ViewBuilder private var when: some View {
        Text(Clock.show(live?.depBest ?? live?.depSched ?? flight.time ?? "")).foregroundStyle(timeColor(live?.depBest, live?.depDelay))
        if let g = live?.depGate { Text("Gate \(g)") }
    }

    private var day: some View { Text(wDay(flight.date)).foregroundStyle(.secondary) }
}

/// The seats on one line: a small row and "6 to spare", or Waypoint's guess in stripes and its word.
private struct FlightSeats: View {
    let seats: SeatNumbers?
    let guess: SeatGuess
    let depAbs: Double?

    var body: some View {
        let ink = SeatInk.board
        HStack(spacing: 7) {
            if let n = seats {
                let c = n.chance, old = n.age(depAbs: depAbs)
                SeatRow(seats: n, ink: ink, mini: true, most: 7).opacity(old == 2 ? 0.42 : old == 1 ? 0.72 : 1)
                Text(c.short).foregroundStyle(ink.tone(c.tone)).opacity(old == 2 ? 0.72 : 1).fixedSize()
            } else {
                EstBars(guess: guess, ink: ink, size: CGSize(width: 16, height: 8))
                Text(guess.rawValue).foregroundStyle(ink.tone(guess.tone)).fixedSize()
            }
        }
        .font(.footnote.weight(.semibold)).monospacedDigit()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(SeatLine.spoken(seats, guess: guess, got: false))
    }
}

// MARK: - One flight

private struct FlightDetailView: View {
    @EnvironmentObject private var store: WatchStore
    let flight: WFlight
    @State private var busy = false

    private var live: WLive? { store.live[flight.key] }
    // A live report's times already include its delay (as on the phone); the delay is added only to the saved
    // timetable times. Adding it to both counted a 40-minute delay as 80 in "Leaves in".
    private var depDate: Date? {
        if let d = live?.depAbs { return Date(timeIntervalSince1970: d / 1000) }
        return flight.depAbs.map { Date(timeIntervalSince1970: $0 / 1000 + (live?.depDelay ?? 0) * 60) }
    }
    private var arrDate: Date? {
        if let a = live?.arrAbs { return Date(timeIntervalSince1970: a / 1000) }
        return flight.arrAbs.map { Date(timeIntervalSince1970: $0 / 1000 + (live?.arrDelay ?? live?.depDelay ?? 0) * 60) }
    }
    private var flying: Bool {
        let s = (live?.status ?? "").lowercased()
        if s == "active" || s == "en-route" || s == "started" { return (arrDate.map { Date() < $0.addingTimeInterval(45 * 60) }) ?? true }
        if s == "landed" || s.hasPrefix("cancel") { return false }
        guard let d = depDate, let a = arrDate else { return false }
        return Date() > d && Date() < a
    }
    private var progress: Double {
        if (live?.status ?? "").lowercased() == "landed" { return 1 }
        if let p = live?.percent { return min(1, max(0, p / 100)) }
        guard let d = depDate, let a = arrDate, a > d else { return 0 }
        return min(1, max(0, Date().timeIntervalSince(d) / a.timeIntervalSince(d)))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                StatusPill(status: WStatus.of(flight, live))
                HStack {
                    Text(flight.dep)
                    Spacer()
                    Image(systemName: "airplane").font(.body).foregroundStyle(.tint)
                    Spacer()
                    Text(flight.arr)
                }
                .font(.title2.weight(.bold))
                ProgressView(value: progress).tint(WStatus.of(flight, live).color)
                HStack(alignment: .top) {
                    TimeColumn(title: "Leaves", best: live?.depBest, sched: live?.depSched ?? flight.time, delay: live?.depDelay)
                    Spacer()
                    TimeColumn(title: "Arrives", best: live?.arrBest, sched: live?.arrSched ?? flight.arrTime,
                               delay: live?.arrDelay, trailing: true)
                }
                countdown
                if standby {
                    let seats = store.seats(flight)
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Standby").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                        SeatLine(seats: seats, guess: flight.guess(live), ink: .board, depAbs: depDate.map { $0.timeIntervalSince1970 * 1000 }, most: 9)
                        // The watch can't take the numbers itself.
                        Text(seats == nil ? "Check loads in Waypoint on your iPhone and type what you see. It shows up here."
                             : seats?.mine == true ? "Seen by you. Only you can see it." : "Shared by \(seats?.by == "you" ? "you" : seats?.by ?? "someone").")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 4)
                }
                VStack(spacing: 6) {
                    if flying {
                        fact("Height", live?.altFt.map { "\(Int($0).formatted()) ft" })
                        fact("Speed", live?.speedKt.map { "\(Int(($0 * 1.15078).rounded())) mph" })
                    }
                    fact("Terminal", live?.depTerminal)
                    fact("Gate", live?.depGate)
                    fact("Arrives terminal", live?.arrTerminal)
                    fact("Arrives gate", live?.arrGate)
                    fact("Bags", live?.baggage.map { "Belt \($0)" })
                    fact("Plane", live?.aircraft)
                    fact("Tail", live?.tail)
                    fact("Date", wDay(flight.date))
                }
                if live == nil {
                    Text(store.wanted(flight) ? "Getting live status…" : "Live times and gates show from 6 hours before departure until 2 hours after landing.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Button {
                    Task { busy = true; await store.loadLive(flight, fresh: true); busy = false }
                } label: {
                    Label(busy ? "Updating…" : "Refresh", systemImage: "arrow.clockwise")
                }
                .disabled(busy)
                if let l = live {
                    Text("Updated at \(Clock.at(l.at.timeIntervalSince1970 * 1000))")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 4)
        }
        .navigationTitle(flight.flight)
        .task { if store.wanted(flight) { await store.loadLive(flight) } }
    }

    /// Still to leave, and not cancelled: standby hasn't been decided yet.
    private var standby: Bool {
        guard !(live?.status ?? "").lowercased().hasPrefix("cancel"), let d = depDate else { return false }
        return d > Date() && !flying
    }

    @ViewBuilder private var countdown: some View {
        let s = (live?.status ?? "").lowercased()
        if s == "landed" || s.hasPrefix("cancel") {
            EmptyView()
        } else if flying, let a = arrDate, a > Date() {
            Text("Lands in \(Ticking.left(a))").font(.footnote.weight(.semibold)).monospacedDigit()
        } else if let d = depDate, d > Date() {
            Text("Leaves in \(Ticking.left(d))").font(.footnote.weight(.semibold)).monospacedDigit()
        }
    }

    @ViewBuilder private func fact(_ label: String, _ value: String?) -> some View {
        if let value {
            HStack {
                Text(label).foregroundStyle(.secondary)
                Spacer(minLength: 6)
                Text(value).fontWeight(.semibold)
                    .multilineTextAlignment(.trailing)
            }
            .font(.footnote)
        }
    }
}

private struct TimeColumn: View {
    let title: String
    let best: String?
    let sched: String?
    let delay: Double?
    var trailing = false

    var body: some View {
        VStack(alignment: trailing ? .trailing : .leading, spacing: 1) {
            Text(title).font(.caption2).foregroundStyle(.secondary)
            Text(Clock.show(best ?? sched ?? "--:--")).font(.headline).foregroundStyle(timeColor(best, delay))
            if let best, let sched, best != sched {
                Text(Clock.show(sched)).font(.caption2).strikethrough().foregroundStyle(.secondary)
            }
        }
    }
}

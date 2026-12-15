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
                                    FlightRow(flight: f, live: store.live[f.key], backup: index)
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
                        Text("Updated \(u.formatted(date: .omitted, time: .shortened))")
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
    var body: some View {
        Text(status.label)
            .font(.caption2.weight(.bold))
            .padding(.horizontal, 8).padding(.vertical, 2)
            .background(status.color.opacity(0.25), in: Capsule())
            .foregroundStyle(status.color)
            .lineLimit(1)
    }
}

/// Orange when a live time is later than scheduled, green when on time or early, plain with no live time.
/// "13:05" → "1:05 PM" unless the person chose 24-hour (the iPhone passes the choice along).
private func clockText(_ t: String) -> String {
    if UserDefaults.standard.string(forKey: "wp.clock") == "24" { return t }
    let p = t.split(separator: ":")
    guard p.count == 2, p[1].count == 2, let h = Int(p[0]), Int(p[1]) != nil, (0..<24).contains(h) else { return t }
    let h12 = h % 12 == 0 ? 12 : h % 12
    return "\(h12):\(String(p[1]))\u{202F}\(h < 12 ? "AM" : "PM")"
}

private func timeColor(_ best: String?, _ delay: Double?) -> Color {
    guard best != nil else { return .primary }
    return (delay ?? 0) > 0 ? .orange : .green
}

private struct FlightRow: View {
    let flight: WFlight
    let live: WLive?
    let backup: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(flight.flight).font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                Spacer(minLength: 4)
                StatusPill(status: WStatus.of(flight, live))
            }
            HStack(spacing: 6) {
                Text(flight.dep)
                Image(systemName: "airplane").font(.footnote).foregroundStyle(.tint)
                Text(flight.arr)
            }
            .font(.title3.weight(.bold))
            HStack(spacing: 6) {
                Text(clockText(live?.depBest ?? live?.depSched ?? flight.time ?? ""))
                    .foregroundStyle(timeColor(live?.depBest, live?.depDelay))
                if let g = live?.depGate { Text("Gate \(g)").foregroundStyle(.yellow) }
                Spacer(minLength: 2)
                Text(wDay(flight.date)).foregroundStyle(.secondary)
            }
            .font(.footnote.weight(.medium))
            .lineLimit(1)
            if backup > 0 {
                Text("Backup \(backup)").font(.caption2).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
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
                VStack(spacing: 6) {
                    if flying {
                        fact("Height", live?.altFt.map { "\(Int($0).formatted()) ft" })
                        fact("Speed", live?.speedKt.map { "\(Int(($0 * 1.15078).rounded())) mph" })
                    }
                    fact("Terminal", live?.depTerminal)
                    fact("Gate", live?.depGate, strong: true)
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
                    Text("Updated \(l.at.formatted(date: .omitted, time: .shortened))")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 4)
        }
        .navigationTitle(flight.flight)
        .task { if store.wanted(flight) { await store.loadLive(flight) } }
    }

    @ViewBuilder private var countdown: some View {
        let s = (live?.status ?? "").lowercased()
        if s == "landed" || s.hasPrefix("cancel") {
            EmptyView()
        } else if flying, let a = arrDate, a > Date() {
            Text("Lands in \(a, style: .relative)").font(.footnote.weight(.semibold)).monospacedDigit()
        } else if let d = depDate, d > Date() {
            Text("Leaves in \(d, style: .relative)").font(.footnote.weight(.semibold)).monospacedDigit()
        }
    }

    @ViewBuilder private func fact(_ label: String, _ value: String?, strong: Bool = false) -> some View {
        if let value {
            HStack {
                Text(label).foregroundStyle(.secondary)
                Spacer(minLength: 6)
                Text(value).fontWeight(.semibold).foregroundStyle(strong ? Color.yellow : Color.primary)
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
            Text(clockText(best ?? sched ?? "--:--")).font(.headline).foregroundStyle(timeColor(best, delay))
            if let best, let sched, best != sched {
                Text(clockText(sched)).font(.caption2).strikethrough().foregroundStyle(.secondary)
            }
        }
    }
}

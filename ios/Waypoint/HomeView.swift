import SwiftUI

/// The native tab bar (Liquid Glass on iOS 26+). Home and Flights are native; Routes, Map and
/// Requests show the website's pages inside the app (WebTab) until they're rebuilt natively.
struct MainView: View {
    @EnvironmentObject private var app: AppState

    var body: some View {
        TabView(selection: $app.tab) {
            Tab("Home", systemImage: "house.fill", value: AppTab.home) { HomeView() }
            Tab("Flights", systemImage: "airplane", value: AppTab.flights) { FlightsView() }
            Tab("Routes", systemImage: "point.topleft.down.to.point.bottomright.curvepath.fill", value: AppTab.routes) {
                WebTab(page: "routes", title: "Routes")
            }
            Tab("Map", systemImage: "map.fill", value: AppTab.map) { WebTab(page: "map", title: "Map") }
            Tab("Requests", systemImage: "bubble.left.and.bubble.right.fill", value: AppTab.requests) {
                WebTab(page: "requests", title: "Requests")
            }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
    }
}

struct HomeView: View {
    @EnvironmentObject private var app: AppState
    @State private var plans: [Plan] = []
    @State private var loaded = false
    @State private var error: String?
    @State private var showSettings = false

    private var upcoming: [Plan] {
        let cutoff = Day.iso.string(from: Date().addingTimeInterval(-86400))
        return plans.filter { $0.lastDate >= cutoff }.sorted { $0.firstDate < $1.firstDate }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: 16) {
                    if let error { Text(error).foregroundStyle(Theme.bad).frame(maxWidth: .infinity, alignment: .leading) }
                    if !loaded {
                        ProgressView().padding(.top, 80)
                    } else if upcoming.isEmpty {
                        EmptyHome()
                    }
                    ForEach(upcoming) { TripCard(plan: $0) }
                }
                .padding(16)
            }
            .background(Theme.background)
            .navigationTitle("Trips")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        if let u = app.user { Text(u.name ?? u.email ?? "Signed in") }
                        Button { showSettings = true } label: { Label("All settings", systemImage: "gearshape") }
                        Button(role: .destructive) { Task { await app.signOut() } } label: {
                            Label("Sign out", systemImage: "rectangle.portrait.and.arrow.right")
                        }
                    } label: {
                        Image(systemName: "person.crop.circle.fill")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { app.tab = .flights } label: { Image(systemName: "plus") }
                }
            }
            .refreshable { await load() }
            .task { await load() }
            .navigationDestination(for: FlightRef.self) { FlightDetailView(ref: $0) }
            .sheet(isPresented: $showSettings) {
                NavigationStack {
                    WebTab(page: "settings", title: "Settings")
                        .toolbar { Button("Done") { showSettings = false } }
                }
            }
        }
    }

    private func load() async {
        do {
            let r: SyncReply = try await API.shared.get("api/sync", ["have": ""])
            plans = r.plans
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
        loaded = true
    }
}

private struct EmptyHome: View {
    @EnvironmentObject private var app: AppState
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("No trips yet").font(.title2.weight(.bold))
            Text("Find a flight and add it here. Your trips show your first choice and backups for each travel day, with live times and gates.")
                .foregroundStyle(.secondary)
            Button { app.tab = .routes } label: { Text("Find routes").frame(maxWidth: .infinity) }
                .buttonStyle(.glassProminent).controlSize(.large)
            Button { app.tab = .flights } label: { Text("Look up a flight").frame(maxWidth: .infinity) }
                .buttonStyle(.glass).controlSize(.large)
        }
        .padding(20)
        .background(Theme.card, in: .rect(cornerRadius: 24))
    }
}

private struct TripCard: View {
    let plan: Plan

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(heading).font(.title3.weight(.bold))
                Text(Day.pretty(plan.firstDate)).font(.subheadline).foregroundStyle(.secondary)
            }
            ForEach(Array(plan.options.enumerated()), id: \.offset) { i, option in
                VStack(alignment: .leading, spacing: 8) {
                    if plan.options.count > 1 {
                        Text("PLAN \(String(UnicodeScalar(UInt8(65 + min(i, 25)))))")
                            .font(.caption.weight(.bold)).foregroundStyle(i == 0 ? Color.accentColor : .secondary)
                    }
                    ForEach(option.segments, id: \.self) { seg in
                        NavigationLink(value: seg.ref) { SegmentRow(seg: seg) }.buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: .rect(cornerRadius: 24))
    }

    private var heading: String {
        guard let segs = plan.options.first?.segments, let a = segs.first, let b = segs.last else { return plan.title ?? "Trip" }
        return "\(a.dep) → \(b.arr)"
    }
}

/// One flight on a trip card; live status is fetched only near the flight (saves flight-data quota).
struct SegmentRow: View {
    let seg: Segment
    @State private var leg: Leg?

    var body: some View {
        HStack(spacing: 12) {
            AirlineLogo(code: seg.airlineCode)
            VStack(alignment: .leading, spacing: 2) {
                Text(seg.flight).font(.headline)
                Text("\(seg.dep) \(leg?.depShown ?? seg.time ?? "") → \(seg.arr) \(leg?.arrShown ?? seg.arrTime ?? "")")
                    .font(.subheadline).foregroundStyle(.secondary)
                if let gate = leg?.gates?.depGate {
                    Text("Departs \(seg.dep) · Gate \(gate)").font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if let leg { StatusPill(phase: leg.phase, text: leg.statusText) }
            Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(.tertiary)
        }
        .contentShape(Rectangle())
        .task(id: seg) {
            guard seg.inLiveWindow else { return }
            leg = try? await FlightCache.shared.leg(seg.ref)
        }
    }
}

struct StatusPill: View {
    let phase: String
    let text: String
    var body: some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 10).padding(.vertical, 5)
            .foregroundStyle(Theme.color(for: phase))
            .background(Theme.color(for: phase).opacity(0.15), in: .capsule)
    }
}

struct AirlineLogo: View {
    let code: String
    var size: CGFloat = 36
    var body: some View {
        AsyncImage(url: API.shared.url("api/logo/\(code)", ["v": "2"])) { phase in
            if let img = phase.image {
                img.resizable().scaledToFit()
            } else {
                Text(code).font(.caption.weight(.bold)).foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .background(Color.white, in: .rect(cornerRadius: size * 0.25))
        .clipShape(.rect(cornerRadius: size * 0.25))
    }
}

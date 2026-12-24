import SwiftUI

// What Flights and Routes show before you've asked for anything (Dec 2026): your own flights and what leaves home next,
// and the routes you're likely to look for (RouteRules.swift). All of it is on this iPhone already: opening these pages
// never looks a flight up.

// MARK: - What's kept on this iPhone

/// The trips on Home and the flights in My flights, as this iPhone last got them (HomeCache).
enum KeptLists {
    struct Lists {
        var plans: [Plan] = []
        var flown: [(from: String, to: String)] = []
    }
    private struct Reply: Decodable {
        struct Flight: Decodable { let dep, arr: String? }
        struct Stored: Decodable { let v: [Lossy<Flight>]? }
        struct Lists: Decodable { let flown: Stored? }
        let lists: Lists?
    }

    /// Read away from the main thread: a long logbook takes a moment.
    static func read(_ uid: String?) async -> Lists {
        guard let uid, let data = HomeCache.load(for: uid) else { return Lists() }
        let d = JSONDecoder()
        var out = Lists()
        out.plans = (try? d.decode(SyncReply.self, from: data))?.plans ?? []
        out.flown = ((try? d.decode(Reply.self, from: data))?.lists?.flown?.v ?? []).compactMap(\.value).compactMap { f in
            guard let a = f.dep, let b = f.arr, !a.isEmpty, !b.isEmpty else { return nil }
            return (a, b)
        }
        return out
    }
}

/// Today's departures from your home airport as this iPhone last saw them (Departures: all day, your usual airline), so
/// Flights can say what leaves next. Only that board is kept, and only for the day.
actor HomeBoard {
    static let shared = HomeBoard()
    struct Copy { let at: Date; let reply: BoardReply }

    private var kept: (key: String, copy: Copy)?
    private static let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appending(path: "home-board", directoryHint: .isDirectory)

    /// The usual airline, or Delta when there's none, like the Departures page itself.
    static func airline(_ usual: String) -> String { usual.isEmpty ? "DL" : usual.uppercased() }
    static func key(_ airport: String, _ usual: String) -> String { "\(airport.uppercased())-\(airline(usual))-\(Day.today)" }

    func save(_ data: Data, _ reply: BoardReply, key: String) {
        guard !reply.flights.isEmpty else { return }
        kept = (key, Copy(at: Date(), reply: reply))
        let files = FileManager.default
        try? files.removeItem(at: Self.folder)
        try? files.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        try? data.write(to: Self.folder.appending(path: key), options: .atomic)
    }

    func load(_ key: String) -> Copy? {
        if let kept, kept.key == key { return kept.copy }
        let file = Self.folder.appending(path: key)
        guard let data = try? Data(contentsOf: file), let r = try? JSONDecoder().decode(BoardReply.self, from: data),
              let at = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else { return nil }
        let copy = Copy(at: at, reply: r)
        kept = (key, copy)
        return copy
    }

    func forget() {
        kept = nil
        try? FileManager.default.removeItem(at: Self.folder)
    }
}

// MARK: - Flights

/// Your next flights, and what leaves home next when this iPhone has seen today's board. Departures and Arrivals open
/// that board at once.
struct FlightsStart: View {
    let open: (FlightRef) -> Void
    /// "dep" or "arr".
    let onBoard: (String) -> Void
    @EnvironmentObject private var app: AppState
    @AppStorage("wp.homeAirport") private var homeCode = ""
    @AppStorage("wp.homeAirline") private var homeAirline = ""
    @State private var flights: [Segment] = []
    @State private var legs: [String: Leg] = [:]
    @State private var board: HomeBoard.Copy?
    @State private var cities: [String: String] = [:]

    private var home: String { homeCode.uppercased() }
    private func city(_ code: String) -> String { cities[code] ?? code }

    private struct Mine: Identifiable {
        let s: Segment
        let leg: Leg?
        let dep, lands: Double
        var id: String { s.ref.id }
    }

    /// Your flights still to land, soonest first, five at most. Live times as far as this iPhone knows them.
    private func mine(_ now: Double) -> [Mine] {
        let all = flights.map { s -> Mine in
            let leg = legs[s.ref.id]
            let x = DayFlight(s, leg)
            let dep = x.dep ?? (DayRules.midnight(s.date) ?? 0) + 86_340_000
            return Mine(s: s, leg: leg, dep: dep, lands: (x.landsKnown ? x.arr : nil) ?? dep + 86_400_000)
        }
        return Array(all.filter { $0.lands > now }.sorted { $0.dep < $1.dep }.prefix(5))
    }

    /// The next departures on the saved board.
    private func next(_ now: Double) -> [BoardFlight] {
        func at(_ f: BoardFlight) -> Double { (f.depAbs ?? 0) + (f.live?.delayed ?? 0) * 60000 }
        return Array((board?.reply.flights ?? [])
            .filter { at($0) > now && !($0.live?.status ?? "").lowercased().contains("cancel") }
            .sorted { at($0) < at($1) }.prefix(4))
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { ctx in
            let now = ctx.date.timeIntervalSince1970 * 1000
            let yours = mine(now)
            VStack(alignment: .leading, spacing: 18) {
                if !yours.isEmpty {
                    ListTitle("Your flights")
                    ListCard {
                        ForEach(Array(yours.enumerated()), id: \.element.id) { i, m in
                            if i > 0 { Rectangle().fill(Theme.line).frame(height: 1).padding(.leading, 62) }
                            row(m)
                        }
                    }
                }
                if home.count == 3 { atHome(next(now), ctx.date) }
            }
            // Nothing to show: no empty gap under the search box either.
            .padding(.top, yours.isEmpty && home.count != 3 ? -18 : 0)
        }
        // Runs again each time the page shows (back from a flight, or from another tab).
        .task(id: "\(homeCode)|\(homeAirline)") { await read() }
        .onReceive(NotificationCenter.default.publisher(for: .wpFlightCached)) { n in
            guard let k = n.object as? String, flights.contains(where: { "\($0.flight)|\($0.date)" == k }) else { return }
            Task { await readLegs() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .wpRestored)) { n in
            if n.object as? String == "plans" { Task { await read() } }
        }
    }

    private func row(_ m: Mine) -> some View {
        let status = m.leg?.status2 ?? FlightStatus.of(status: nil, depAbs: m.s.depAbs, arrAbs: m.s.arrAbs, depDelay: nil, arrDelay: nil, live: false)
        let quiet = status.label == "Scheduled" || status.label == "On time"
        return Button { open(m.s.ref) } label: {
            HStack(spacing: 12) {
                AirlineLogo(code: m.s.airlineCode, size: 30)
                    .frame(width: 36, height: 36).background(Theme.sunken, in: .rect(cornerRadius: 9))
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(m.s.flight), \(city(m.s.dep)) to \(city(m.s.arr))").font(.system(size: 16.5, weight: .semibold))
                    Text([Day.label(m.s.date), (m.leg?.depBest ?? m.s.time).map { Clock.show($0) },
                          m.leg?.gates?.depGate.map { "gate\u{00A0}\($0)" }].compactMap { $0 }.joined(separator: ", "))
                        .font(.subheadline).monospacedDigit().foregroundStyle(Theme.ink2)
                    if !quiet { StatusWords(status: status) }
                }
                .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(.vertical, 13).padding(.horizontal, 14)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private func atHome(_ next: [BoardFlight], _ now: Date) -> some View {
        ListTitle(next.isEmpty ? "At \(city(home))" : "Leaving \(city(home)) next")
        if !next.isEmpty, let board {
            ListCard {
                ForEach(Array(next.enumerated()), id: \.offset) { i, f in
                    if i > 0 { Rectangle().fill(Theme.line).frame(height: 1).padding(.leading, 14) }
                    Button { open(FlightRef(flight: f.flight.filter { !$0.isWhitespace }, date: f.depDate ?? Day.today, dep: home)) } label: {
                        HStack(spacing: 12) {
                            // As wide as "10:15 AM", so the cities line up.
                            Text(Clock.show("10:15")).hidden().overlay(alignment: .leading) {
                                Text(Clock.show(f.live?.actual ?? f.live?.estimated ?? f.depTime)).fixedSize()
                            }
                            .font(.callout.weight(.semibold)).monospacedDigit()
                            VStack(alignment: .leading, spacing: 3) {
                                Text(city(f.arr)).font(.system(size: 16.5, weight: .semibold))
                                Text([f.flight, f.live?.gate.map { "gate\u{00A0}\($0)" }].compactMap { $0 }.joined(separator: ", "))
                                    .font(.subheadline).foregroundStyle(Theme.ink2)
                            }
                            .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary).accessibilityHidden(true)
                        }
                        .padding(.vertical, 13).padding(.horizontal, 14)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
            Text("As this iPhone saw it \(Clock.ago(board.at.timeIntervalSince1970 * 1000, now: now)).")
                .font(.footnote).foregroundStyle(Theme.ink2).padding(.top, -8)
        }
        HStack(spacing: 10) {
            Button { onBoard("dep") } label: { Text(next.isEmpty ? "Departures" : "All departures").frame(maxWidth: .infinity) }
            Button { onBoard("arr") } label: { Text("Arrivals").frame(maxWidth: .infinity) }
        }
        .buttonStyle(.wp)
    }

    private func read() async {
        let kept = await KeptLists.read(app.user?.id)
        var seen = Set<String>()
        let next = kept.plans.flatMap(\.options).flatMap(\.segments).filter { seen.insert($0.ref.id).inserted }
        if next != flights { flights = next }
        await readLegs()
        let copy = home.count == 3 ? await HomeBoard.shared.load(HomeBoard.key(home, homeAirline)) : nil
        if copy?.at != board?.at { board = copy }
        let now = Date().timeIntervalSince1970 * 1000
        var codes = Set((copy?.reply.flights ?? []).map(\.arr))
        codes.insert(home)
        for m in mine(now) { codes.insert(m.s.dep); codes.insert(m.s.arr) }
        var names = cities
        for c in codes where !c.isEmpty && names[c] == nil {
            if let a = await Airports.shared.get(c), !a.city.isEmpty { names[c] = a.city }
        }
        if names != cities { cities = names }
    }

    private func readLegs() async {
        var out: [String: Leg] = [:]
        for s in flights { if let l = await FlightCache.shared.known(s.ref) { out[s.ref.id] = l } }
        if out != legs { legs = out }
    }
}

// MARK: - Shared by both pages

/// "Your flights", "Looked up today", "Your routes".
struct ListTitle: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.system(size: 22, weight: .semibold)).padding(.top, 6)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }
}

/// Rows in one white card.
struct ListCard<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View {
        VStack(spacing: 0) { content() }
            .background(Theme.card, in: .rect(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Theme.cardLine))
            .shadow(color: Theme.shadow, radius: 8, y: 3)
    }
}

/// A dot and the words ("Delayed 25 min"), in the status colour.
struct StatusWords: View {
    let status: FlightStatus
    var body: some View {
        HStack(spacing: 6) {
            Circle().frame(width: 7, height: 7)
            Text(status.label).font(.subheadline.weight(.medium))
        }
        .foregroundStyle(status.color)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(FlightStatus.spoken(status.label))
    }
}

/// "Your routes": the routes you're likely to look for. A tap searches one.
struct UsualRoutesList: View {
    let list: [UsualRoutes.Route]
    let cities: [String: String]
    let pick: (UsualRoutes.Route) -> Void

    var body: some View {
        ListTitle("Your routes")
        ListCard {
            ForEach(Array(list.enumerated()), id: \.element.id) { i, r in
                if i > 0 { Rectangle().fill(Theme.line).frame(height: 1).padding(.leading, 16) }
                Button { pick(r) } label: {
                    HStack(spacing: 14) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("\(cities[r.from] ?? r.from) to \(cities[r.to] ?? r.to)").font(.system(size: 16.5, weight: .semibold))
                            Text([r.words, Day.label(r.date), r.stops == 0 ? "nonstop" : "up to \(r.stops == 3 ? "3+" : String(r.stops)) stop\(r.stops == 1 ? "" : "s")"].joined(separator: ", "))
                                .font(.subheadline).foregroundStyle(Theme.ink2)
                        }
                        .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary).accessibilityHidden(true)
                    }
                    .padding(.horizontal, 16).padding(.vertical, 13)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
    }
}

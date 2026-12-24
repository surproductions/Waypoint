import SwiftUI
import UIKit

// Home's board (Dec 2026, phase 2 of the design plan): the black card that follows your standby day, and under it every
// chance left today on a line. What it says and when is in DayRules.swift, the same words as the website's; this file
// draws it, looks up the day's other nonstops, and does what its buttons say. (Website: HomeHero, DayLine and
// useDayFlights in app.jsx; .nd-day and .day-line in styles.css.)

// MARK: - The day's nonstops

/// The nonstops from the airport you're at, that day and the next, on the trip's airline. The same call Routes makes, so
/// everyone going that way shares the server's answer; kept here for hours, also when the app is opened again.
@MainActor
final class DayFlights {
    static let shared = DayFlights()

    struct Ask: Hashable {
        let from, to, date, airline: String
    }

    private var kept: [String: (at: Date, legs: [ItinLeg])] = [:]
    private static let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appending(path: "day-flights", directoryHint: .isDirectory)

    /// reached: false when the server couldn't be asked (worth another try soon).
    func list(_ q: Ask) async -> (day: DayList, reached: Bool) {
        // The day itself against the airline's dated schedule, like Routes (unless that's turned off there).
        async let today = nonstops(q, date: q.date, verify: SearchPrefs.params["verify"] ?? "0", keep: 3 * 3600)
        async let after = nonstops(q, date: DayRules.add(1, to: q.date), verify: "0", keep: 12 * 3600)
        let (list, next) = await (today, after)
        // No nonstops at all (a route that always needs a connection): only the trip's own plans count, like a failed look.
        let day = DayList(list: list ?? [], next: next ?? [], failed: (list ?? []).isEmpty && (next ?? []).isEmpty)
        return (day, list != nil && next != nil)
    }

    private func nonstops(_ q: Ask, date: String, verify: String, keep: TimeInterval) async -> [ItinLeg]? {
        // Exactly the website's question, nothing more: the server keeps its answers by the whole question.
        let ask = ["from": q.from, "to": q.to, "date": date, "airline": q.airline, "maxStops": "0",
                   "maxAgeDays": SearchPrefs.params["maxAgeDays"] ?? "60", "verify": verify]
        let key = "\(q.from)-\(q.to)-\(date)-\(q.airline)-\(verify)"
        let old = kept[key] ?? stored(key)
        if let old, Date().timeIntervalSince(old.at) < keep { kept[key] = old; return old.legs }
        guard let data = try? await API.shared.getData("api/search", ask),
              let r = try? JSONDecoder().decode(SearchReply.self, from: data) else { return old?.legs }
        let legs = r.itineraries.filter { $0.legs.count == 1 }.compactMap(\.legs.first)
        // An answer a daily or monthly limit cut short isn't worth keeping.
        if r.quotaNotice == nil, !legs.isEmpty {
            kept[key] = (Date(), legs)
            try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
            try? data.write(to: Self.folder.appending(path: key), options: .atomic)
        }
        return legs
    }

    /// From an earlier opening of the app; files older than two days go.
    private func stored(_ key: String) -> (at: Date, legs: [ItinLeg])? {
        let files = (try? FileManager.default.contentsOfDirectory(at: Self.folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        var out: (at: Date, legs: [ItinLeg])?
        for f in files {
            guard let at = try? f.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else { continue }
            if Date().timeIntervalSince(at) > 2 * 86400 { try? FileManager.default.removeItem(at: f); continue }
            guard f.lastPathComponent == key, let data = try? Data(contentsOf: f),
                  let r = try? JSONDecoder().decode(SearchReply.self, from: data) else { continue }
            out = (at, r.itineraries.filter { $0.legs.count == 1 }.compactMap(\.legs.first))
        }
        return out
    }

    func forget() {
        kept = [:]
        try? FileManager.default.removeItem(at: Self.folder)
    }
}

// MARK: - The board

/// The trip you're on (or the next one), as it stands at this moment. Redrawn every 15 seconds. Live reports come from
/// the 5-minute FlightCache it shares with Home's rows (`status`); the day's other nonstops are looked up once.
struct DayBoard: View {
    let plans: [Plan]
    /// The last live report of each flight on Home (FlightRef.id).
    let status: [String: Leg]
    let loaded: Bool
    /// The forecast where a flight lands, at its landing.
    let weather: (Segment) -> TripWx?
    let onOpen: (FlightRef) -> Void
    /// A plan was added: Home reads its trips again.
    let changed: () async -> Void
    /// Set: the board is the At the airport screen (AirportView.swift), and this closes it.
    var onClose: (() -> Void)? = nil

    @EnvironmentObject private var app: AppState
    @AppStorage(DayBoard.leadKey) private var lead = 0
    @State private var airports: [String: Airport] = [:]
    @State private var zones: [String: TimeZone] = [:]
    @State private var day: DayList?
    @State private var dayOf: DayFlights.Ask?
    @State private var adding = false
    @State private var error: String?
    @State private var airport = false
    /// At the airport: the reports it read itself, over the ones Home handed it when it opened.
    @State private var own: [String: Leg] = [:]

    /// How long before departure you like to be at the airport, in minutes; 0 = 2 hours, 3 when going abroad.
    static let leadKey = "wp.airportLead"

    private struct DriveKey: Hashable { let trip: LeaveBy.Trip?; let ready: Bool; let tries: Int }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 15)) { ctx in
            content(ctx.date.timeIntervalSince1970 * 1000)
        }
        .task { if onClose != nil { await readOwn() } }
        .onReceive(NotificationCenter.default.publisher(for: .wpFlightCached)) { _ in
            if onClose != nil { Task { await readOwn() } }
        }
        #if DEBUG
        .onReceive(NotificationCenter.default.publisher(for: Demo.openAirport)) { _ in if onClose == nil { airport = true } }
        #endif
        .fullScreenCover(isPresented: $airport) {
            DayBoard(plans: plans, status: status, loaded: loaded, weather: weather,
                     onOpen: { ref in airport = false; onOpen(ref) }, changed: changed, onClose: { airport = false })
                .seenHost(1)
        }
    }

    /// The reports Home handed over, with newer ones from the cache laid over them.
    private var known: [String: Leg] { own.isEmpty ? status : status.merging(own) { _, b in b } }

    private func readOwn() async {
        var out: [String: Leg] = [:]
        for s in plans.flatMap({ $0.options.flatMap(\.segments) }) {
            if let l = await FlightCache.shared.peek(s.ref) { out[s.ref.id] = l }
        }
        if out != own { own = out }
    }

    @ViewBuilder private func content(_ now: Double) -> some View {
        // Marks and Seen are observed: Got on / Didn't get on and new numbers redraw it at once.
        let marks = Marks.all()
        let status = known
        if let r = DayRules.followed(plans, status, marks, now) {
            let x = r.x
            let ask = question(r, x, now)
            let day: DayList? = ask == nil ? nil : dayOf == ask ? self.day : DayList(loading: true)
            let chances = DayRules.chances(r, day, marks, now)
            let off = TimeZoneNote.offset(date: x.s.date, time: x.s.time, abs: DayRules.known(x.s.depAbs))
            let seat = x.s.seat(status[x.s.ref.id])
            let c = context(r, x, now: now, day: day, chances: chances, seats: Seen.shared.numbers(seat), level: seat.guess.rawValue)
            let b = DayRules.card(r, c)
            // The flight there's still a drive to, for "Leave by" (LeaveBy.swift).
            let trip = off.flatMap { o in
                DayRules.driveAhead(r, lead: c.lead, now: now).map {
                    LeaveBy.Trip(flight: x.s.flight, date: x.s.date, airport: x.s.dep, there: $0, dep: x.dep ?? 0, leaves: DayRules.show(x.time), offset: o)
                }
            }
            Group {
            if let onClose {
                // Another day, or nothing to wait for: the screen closes itself.
                if b.kind == .early || b.kind == .before { Color.clear.onAppear(perform: onClose) }
                else { airportScreen(b, r, x, seat: seat, clock: clock(b, x, off), now: now, onClose: onClose) }
            } else {
            VStack(alignment: .leading, spacing: 12) {
                DayCardView(card: b, words: "\(b.kind.rawValue)|\(DayRules.key(x.s))|\(b.big.prefix { !$0.isNumber })", spoken: spoken(b, r, seat),
                            clock: clock(b, x, off), seat: seat, got: r.on, from: x.s.dep, to: x.s.arr, adding: adding, error: error,
                            onOpen: { onOpen(b.seg.ref) }, onGot: { got(x.s) }, onNot: { notOn(x.s) },
                            onAdd: { a in Task { await add(a, to: r.plan) } }, onFind: find,
                            leave: b.kind == .go && trip != nil && c.drive == nil ? LeaveBy.shared : nil,
                            onAirport: [.go, .late, .next, .gate].contains(b.kind) && (x.dep ?? .infinity) - now < 3 * 3600e3
                                ? { Usage.track("home:airport"); airport = true } : nil)
                // Every chance left today: while you wait for one (not once you're on, or already on your way).
                if let day, let off, DayRules.date(now, off) == x.s.date, b.kind != .air, !r.on, !r.ask, r.k == 0,
                   chances.filter({ $0.gone == nil }).count > (day.failed ? 1 : 0) {
                    DayLine(chances: chances, day: day, now: now, offset: off, airline: airline(x.s), onOpen: { onOpen($0.ref) })
                        .id("\(r.from)\(r.end)\(x.s.date)")
                        .transition(.opacity.combined(with: .offset(y: 10)))
                }
            }
            }
            }
            .animation(.wpSpring, value: day?.loading)
            .task(id: ask) { await look(ask) }
            .task(id: DriveKey(trip: trip, ready: LeaveBy.shared.ready, tries: LeaveBy.shared.tries)) { await LeaveBy.shared.follow(trip) }
            .task(id: r.segs.map(\.s)) {
                let flights = r.segs.map(\.s)
                await lookUp(flights.flatMap { [$0.dep, $0.arr] })
                await follow(flights)
            }
        } else if let onClose {
            Color.clear.onAppear(perform: onClose)
        } else {
            DayBoardEmpty(plans: plans, loaded: loaded) { onOpen($0.ref) }
        }
    }

    /// The board as the At the airport screen: the same card, drawn large.
    private func airportScreen(_ b: DayCard, _ r: DayTrip, _ x: DayFlight, seat: SeatFlight, clock: BoardClock?, now: Double,
                               onClose: @escaping () -> Void) -> some View {
        let flying = b.kind == .air || (b.kind == .ask && (x.dep ?? .infinity) <= now)
        let names = cities
        let city = names[x.s.arr].flatMap { $0.isEmpty ? nil : $0 } ?? x.s.arr
        let side = flying ? "arr" : "dep"
        let gate = flying ? x.live?.arrGate : x.live?.gate
        let terminal = flying ? x.live?.arrTerminal : x.live?.terminal
        let label = gate != nil || terminal == nil ? (flying ? "Arrives at gate" : "Gate") : (flying ? "Arrives at terminal" : "Terminal")
        let was = gate.flatMap { GateMemory.was($0, flight: x.s.flight, date: x.s.date, airport: flying ? x.s.arr : x.s.dep, side: side) }
        let backup = DayRules.fallback(r, now).map { f in
            AirportBackup(letter: f.letter,
                          line: [f.flight, DayRules.show(f.x.time), f.x.live?.gate.map { "gate \($0)" } ?? ""].filter { !$0.isEmpty }.joined(separator: ", "),
                          ref: f.x.s.ref)
        }
        return AirportScreen(card: b, words: "\(b.kind.rawValue)|\(DayRules.key(x.s))|\(b.big.prefix { !$0.isNumber })", spoken: spoken(b, r, seat),
                             title: "\(x.s.flight) to \(city)", clock: clock, seat: seat, got: r.on, flying: flying,
                             gateLabel: b.kind == .over ? nil : label, gate: gate ?? terminal, gateWas: gate == nil ? nil : was,
                             backup: r.on ? nil : backup, adding: adding, error: error,
                             onClose: onClose, onOpen: { onOpen(b.seg.ref) }, onGot: { got(x.s) }, onNot: { notOn(x.s) },
                             onAdd: { a in Task { await add(a, to: r.plan) } }, onFind: { f in onClose(); find(f) },
                             onBackup: { if let backup { onOpen(backup.ref) } })
    }

    /// The day's other flights: on the day itself while you're still waiting for one, or when nothing is left.
    private func question(_ r: DayTrip, _ x: DayFlight, _ now: Double) -> DayFlights.Ask? {
        let today = TimeZoneNote.offset(date: x.s.date, time: x.s.time, abs: DayRules.known(x.s.depAbs)).map { DayRules.date(now, $0) == x.s.date } ?? false
        guard r.over || (today && !r.on && r.k == 0 && (x.dep ?? 0) > now) else { return nil }
        return .init(from: r.from, to: r.end, date: x.s.date, airline: x.s.airlineCode)
    }

    /// Looked up once, then again each hour (mostly answered from what's kept); in 5 minutes when there was no signal.
    private func look(_ ask: DayFlights.Ask?) async {
        guard let ask else { return }
        while !Task.isCancelled {
            let (d, reached) = await DayFlights.shared.list(ask)
            guard !Task.isCancelled else { return }
            // Home comes back often: the same list again isn't written, so nothing is redrawn for it.
            func ids(_ l: DayList?) -> [String] { ((l?.list ?? []) + (l?.next ?? [])).map { "\(DayRules.key($0))\($0.depTime)" } }
            if dayOf != ask || day?.failed != d.failed || ids(day) != ids(d) { day = d; dayOf = ask }
            try? await Task.sleep(for: .seconds(reached ? 3600 : 300))
        }
    }

    /// Fresh reports for the flights the board follows, every 5 minutes in their live window until they've landed. The
    /// trip's own row asks for the same ones; they share one lookup. Home hands the reports back as `status`.
    private func follow(_ flights: [Segment]) async {
        var first = true
        while !Task.isCancelled {
            for s in flights where s.inLiveWindow {
                if await FlightCache.shared.peek(s.ref)?.phase != "landed" { _ = try? await FlightCache.shared.leg(s.ref, soft: !first) }
            }
            first = false
            try? await Task.sleep(for: .seconds(300))
        }
    }

    /// City names, countries and time zones of the trip's airports: only changes are written.
    private func lookUp(_ codes: [String]) async {
        var a = airports, z = zones
        for c in Set(codes) {
            if a[c] == nil, let x = await Airports.shared.get(c) { a[c] = x }
            if z[c] == nil, let x = await Airports.shared.timeZone(c) { z[c] = x }
        }
        if a != airports { airports = a }
        if z != zones { zones = z }
    }

    /// "" until it's known.
    private var cities: [String: String] { airports.mapValues { $0.city.isEmpty ? $0.name : $0.city } }

    /// "Delta", for "no more Delta nonstops".
    private func airline(_ s: Segment) -> String {
        (AirlineNames.name(s.airlineCode) ?? "").replacing(#/ (Air Lines|Airlines|Airways|Air)$/#, with: "")
    }

    private func context(_ r: DayTrip, _ x: DayFlight, now: Double, day: DayList?, chances: [DayChance], seats: SeatNumbers?, level: String) -> DayContext {
        let a = airports[x.s.dep]?.country ?? "", b = airports[x.s.arr]?.country ?? ""
        let wx = r.segs.last.flatMap { weather($0.s) }, names = cities
        return DayContext(now: now, lead: DayRules.lead(lead, abroad: !a.isEmpty && !b.isEmpty && a != b),
                          drive: LeaveBy.shared.minutes(to: x.s.dep), seats: seats, level: level,
                          city: { names[$0] ?? "" },
                          weather: wx.map { DayRules.weather($0.condition, storm: $0.storm, tempF: $0.tempF) } ?? "",
                          day: day, chances: chances, airline: airline(x.s))
    }

    /// The time at the airport you're at, or where you land once it's in the air.
    private func clock(_ b: DayCard, _ x: DayFlight, _ off: Int?) -> BoardClock? {
        let code = b.kind == .air ? x.s.arr : x.s.dep
        let offset = b.kind == .air ? x.s.arrivalOffset : off
        guard zones[code] != nil || offset != nil else { return nil }
        return BoardClock(code: code, zone: zones[code], offset: offset)
    }

    /// The board as one sentence for VoiceOver (the website's words): "Delta Air Lines 789, Atlanta to Los Angeles. 6:45
    /// PM. Be there by 4:45 PM. That's 2 hours before it leaves. Gate B10. Boards 6:05 PM. …"
    private func spoken(_ b: DayCard, _ r: DayTrip, _ seat: SeatFlight) -> String {
        let s = b.seg, code = s.airlineCode, names = cities
        let number = s.flight.hasPrefix(code) ? String(s.flight.dropFirst(code.count)) : s.flight
        func town(_ c: String) -> String { names[c].flatMap { $0.isEmpty ? nil : $0 } ?? c }
        var parts = ["\(AirlineNames.name(code).map { "\($0) \(number)" } ?? s.flight), \(town(s.dep)) to \(town(s.arr))",
                     FlightStatus.spoken(b.status.text),
                     b.tail.isEmpty ? b.big : "\(b.big) \(FlightStatus.spoken(b.tail))", b.text]
        parts += b.cells.filter { !$0.value.isEmpty && $0.value != "—" }.map { "\($0.label) \(FlightStatus.spoken($0.value))" }
        if b.line != .none { parts.append(SeatLine.spoken(Seen.shared.numbers(seat), guess: seat.guess, got: r.on)) }
        return parts.filter { !$0.isEmpty }.map { $0.hasSuffix(".") || $0.hasSuffix("?") ? String($0.dropLast()) : $0 }.joined(separator: ". ") + "."
    }

    // MARK: what its buttons do

    /// The boarding pass flips to CLEARED, and the board turns to being on it.
    private func got(_ s: Segment) {
        Marks.set(s, "on")
        HomeMoments.shared.cleared = s
    }

    /// The board itself turns to the next plan (or to the next flight that isn't in the trip).
    private func notOn(_ s: Segment) {
        Haptic.select()
        withAnimation(.wpSpring) { Marks.set(s, "off") }
    }

    /// The flight joins the trip as its next plan, also when it leaves the next day.
    private func add(_ a: DayCard.Add, to plan: Plan) async {
        guard !adding else { return }
        adding = true
        defer { adding = false }
        let known = (day?.list ?? []) + (day?.next ?? [])
        let segs = a.chance.segs.map { s in known.first { DayRules.key($0) == DayRules.key(s) }?.homeSegment ?? s.homeSegment }
        do {
            try await SyncEdit.trip(plan.key) { p in
                var options = (p["options"] as? [[String: Any]]) ?? []
                let new: [String: Any] = ["segments": segs]
                if !options.contains(where: { OptionSig.of(raw: $0) == OptionSig.of(raw: new) }) { options.append(new) }
                p["options"] = options
                return true
            }
            Usage.track("home:backup")
            Haptic.success()
            error = nil
            await changed()
        } catch { self.error = "Couldn't add \(a.chance.flight): \(error.localizedDescription)" }
    }

    /// Other ways there, searched at once in Routes.
    private func find(_ f: DayCard.Find) {
        app.openRoute = ["from": f.from, "to": f.to, "date": max(f.date, Day.today), "stops": "1"]
        app.tab = .routes
    }
}

/// The card itself: everything it shows is handed to it.
struct DayCardView: View {
    let card: DayCard
    /// The big words fade up when the moment or the flight changes, not when a minute passes.
    let words: String
    let spoken: String
    let clock: BoardClock?
    let seat: SeatFlight
    let got: Bool
    /// The flight in the air, for the line that shows how far along it is.
    let from: String
    let to: String
    let adding: Bool
    let error: String?
    let onOpen: () -> Void
    let onGot: () -> Void
    let onNot: () -> Void
    let onAdd: (DayCard.Add) -> Void
    let onFind: (DayCard.Find) -> Void
    /// "When should I leave?", offered on the day until the drive is known.
    let leave: LeaveBy?
    /// "At the airport? Keep this on screen", within 3 hours of leaving.
    var onAirport: (() -> Void)? = nil

    @State private var pressed = false
    @State private var narrow = false
    @Environment(\.accessibilityReduceMotion) private var still
    @ScaledMetric(relativeTo: .title) private var bigSize: CGFloat = 28
    @ScaledMetric(relativeTo: .body) private var textSize: CGFloat = 16
    @ScaledMetric(relativeTo: .subheadline) private var topSize: CGFloat = 14
    @ScaledMetric(relativeTo: .footnote) private var labelSize: CGFloat = 13
    @ScaledMetric(relativeTo: .subheadline) private var valueSize: CGFloat = 16.5

    /// The quiet grey of the board's sentences: lighter than its labels, so they read well.
    static let soft = SeatInk.rgb(0xB9BCC5)

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: onOpen) { main }
                .buttonStyle(CardPress(pressed: $pressed))
                .accessibilityLabel(spoken)
                .accessibilityHint("Opens the flight")
            if card.ask {
                buttons {
                    BoardButton("Got on", main: true, action: onGot)
                    BoardButton("Didn't get on", action: onNot)
                }
            } else if let a = card.add {
                buttons {
                    BoardButton(adding ? "Adding…" : "Add as Plan \(a.letter)", main: true) { onAdd(a) }.disabled(adding)
                    if let f = card.find { BoardButton("Other flights") { onFind(f) } }
                }
            } else if let f = card.find {
                buttons { BoardButton("Find other flights", main: true) { onFind(f) } }
            } else if let leave {
                if let b = leave.button { buttons { BoardButton(b.title) { leave.turnOn() }.disabled(b.busy) } }
                if let note = leave.note {
                    Text(note).font(.footnote).foregroundStyle(Self.soft).fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 18).padding(.bottom, 14)
                }
            }
            if let error, card.add != nil {
                Text(error).font(.footnote).foregroundStyle(SeatInk.board.bad).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 18).padding(.bottom, 14)
            }
            if let onAirport {
                Button(action: onAirport) {
                    Label("At the airport? Keep this on screen", systemImage: "viewfinder")
                        .font(.system(size: 15, weight: .medium)).foregroundStyle(Self.soft)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .background(Color.white.opacity(0.06), in: .rect(cornerRadius: 12))
                        .contentShape(.rect)
                }
                .buttonStyle(PressStyle(scale: 0.97))
                .padding(.horizontal, 12).padding(.bottom, 12)
            }
        }
        .foregroundStyle(Theme.boardInk)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.board, in: .rect(cornerRadius: 18))
        .shadow(color: .black.opacity(0.14), radius: 13, y: 8)
        .scaleEffect(pressed ? 0.985 : 1)
        .animation(.spring(duration: 0.25, bounce: 0.4), value: pressed)
        .animation(still ? nil : .easeOut(duration: 0.42), value: words)
        .onGeometryChange(for: Bool.self) { $0.size.width < 335 } action: { narrow = $0 }
    }

    private var main: some View {
        VStack(alignment: .leading, spacing: 0) {
            top
            say.padding(.top, 12)
            if let t = card.track { AirTrack(from: from, to: to, at: t).padding(.top, 18) }
            if card.line != .none {
                SeatAnswer(flight: seat, got: got, board: true, plain: card.line == .plain)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 16)
            }
            if !card.cells.isEmpty {
                Rectangle().fill(Theme.boardLine).frame(height: 1).padding(.top, 18)
                cells.padding(.top, 14)
            }
        }
        .padding(.top, 16).padding(.horizontal, 18).padding(.bottom, 18)
        .contentShape(.rect)
    }

    // MARK: the line at the top

    /// The flight, the clock at its airport, and how it's doing. The clock gives way first; then the status goes under
    /// the flight. Nothing is cut off.
    private var top: some View {
        Group {
            if let clock {
                ViewThatFits(in: .horizontal) { oneLine(clock); oneLine(nil); twoLines }
            } else {
                ViewThatFits(in: .horizontal) { oneLine(nil); twoLines }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func oneLine(_ clock: BoardClock?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            label.lineLimit(1)
            Spacer(minLength: 0)
            if let clock { clock }
            status.lineLimit(1)
        }
    }

    private var twoLines: some View { VStack(alignment: .leading, spacing: 2) { label; status } }

    private var label: some View {
        Text(card.label).font(.system(size: topSize, weight: .medium)).monospacedDigit().foregroundStyle(Theme.boardDim)
    }

    private var status: some View {
        let quiet = card.status.tone == .plain || card.status.tone == .muted
        return HStack(spacing: 6) {
            if !quiet { Circle().fill(toneColor).frame(width: 7, height: 7) }
            Text(card.status.text).font(.system(size: topSize, weight: quiet ? .medium : .semibold)).monospacedDigit()
                .foregroundStyle(quiet ? Self.soft : toneColor)
        }
    }

    private var toneColor: Color {
        switch card.status.tone {
        case .ok: return SeatInk.board.ok
        case .warn: return SeatInk.board.mid
        case .bad: return SeatInk.board.bad
        case .info: return NextFlightFace.sky
        case .muted, .plain: return Self.soft
        }
    }

    // MARK: what matters now

    private var say: some View {
        VStack(alignment: .leading, spacing: 6) {
            big
            if !card.text.isEmpty {
                Text(card.text).font(.system(size: narrow ? textSize - 1 : textSize)).monospacedDigit().lineSpacing(3.5)
                    .foregroundStyle(Self.soft).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .id(words)
        .transition(rises)
    }

    private var rises: AnyTransition {
        still ? .identity : .asymmetric(insertion: .opacity.combined(with: .offset(y: 8)), removal: .identity)
    }

    private var big: some View {
        let size = narrow ? bigSize - 3 : bigSize
        let line = card.tail.isEmpty ? card.big : "\(card.big) \(card.tail)"
        // "+1" when it lands the next day, small and raised.
        let next = card.plus > 0
            ? Text(verbatim: "\u{202F}+\(card.plus)").font(.system(size: size / 2, weight: .semibold)).foregroundStyle(Self.soft).baselineOffset(size * 0.36)
            : Text(verbatim: "")
        return Text("\(Text(verbatim: line))\(next)")
            .font(.system(size: size, weight: .bold)).tracking(-size * 0.02).monospacedDigit()
            .contentTransition(still ? .identity : .numericText(countsDown: true))
            .animation(still ? nil : .wpSpring, value: card.tail)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: three facts

    private var cells: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 0) {
                ForEach(card.cells) { c in
                    if c.id != card.cells.first?.id { Spacer(minLength: narrow ? 10 : 14) }
                    cell(c)
                }
            }
            // Very large text: one under the other.
            VStack(alignment: .leading, spacing: 10) { ForEach(card.cells) { cell($0) } }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func cell(_ c: DayCard.Cell) -> some View {
        let v = VStack(alignment: .leading, spacing: 4) {
            Text(c.label).font(.system(size: labelSize, weight: .medium)).foregroundStyle(Theme.boardDim)
            FlapText(c.value).font(.system(size: narrow ? valueSize - 1.5 : valueSize, weight: .semibold))
            GateWas(was: c.was, dim: Theme.boardDim)
        }
        .fixedSize()
        // Tap the gate to copy it; the flaps tick when it changes.
        if c.label == "Gate", c.value != "—" { v.copyOnTap(c.value).gateTick(c.value) } else { v }
    }

    // MARK: its buttons

    private func buttons<B: View>(@ViewBuilder _ content: @escaping () -> B) -> some View {
        BoardButtons(content: content).padding(.horizontal, 12).padding(.bottom, 12)
    }
}

/// Tells the card it's being pressed, so all of it moves, not only the part that opens the flight.
private struct CardPress: ButtonStyle {
    @Binding var pressed: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.onChange(of: configuration.isPressed) { _, v in pressed = v }
    }
}

/// Two buttons side by side at the same width; one above the other when their words don't fit (very large text).
private struct BoardButtons<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        ViewThatFits(in: .horizontal) {
            FillRow(spacing: 8) { content() }
            VStack(spacing: 8) { content() }
        }
    }
}

struct BoardButton: View {
    let title: String
    var main = false
    var height: CGFloat = 48
    let action: () -> Void
    @ScaledMetric(relativeTo: .body) private var size: CGFloat

    init(_ title: String, main: Bool = false, height: CGFloat = 48, size: CGFloat = 16, action: @escaping () -> Void) {
        self.title = title; self.main = main; self.height = height; self.action = action
        _size = ScaledMetric(wrappedValue: size, relativeTo: .body)
    }

    var body: some View {
        Button(action: action) {
            Text(title).font(.system(size: size, weight: .semibold)).lineLimit(1)
                .foregroundStyle(main ? SeatInk.rgb(0x14161B) : Theme.boardInk)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .frame(maxWidth: .infinity, minHeight: height)
                .background(main ? Theme.boardInk : SeatInk.rgb(0x2A2D35), in: .rect(cornerRadius: 12))
                .contentShape(.rect)
        }
        .buttonStyle(PressStyle(scale: 0.97))
    }
}

/// In the air: how far along, the plane on the line between the two airports.
private struct AirTrack: View {
    let from: String
    let to: String
    let at: Double
    @ScaledMetric(relativeTo: .subheadline) private var size: CGFloat = 15
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        HStack(spacing: 10) {
            Text(from)
            GeometryReader { g in
                let w = g.size.width, x = max(11, min(w - 11, w * at)), y = g.size.height / 2
                ZStack(alignment: .topLeading) {
                    Capsule().fill(Theme.boardLine).frame(width: w, height: 3).position(x: w / 2, y: y)
                    Capsule().fill(SeatInk.board.you).frame(width: x, height: 3).position(x: x / 2, y: y)
                    Image(systemName: "airplane").font(.system(size: 17, weight: .semibold))
                        .frame(width: 28, height: 22).background(Theme.board).position(x: x, y: y)
                }
                .animation(still ? nil : .easeInOut(duration: 1.2), value: at)
            }
            .frame(height: 22)
            Text(to)
        }
        .font(.system(size: size, weight: .bold))
        .accessibilityHidden(true)
    }
}

/// No trip to follow: trips without saved times still show the next one by its date; else what comes here.
private struct DayBoardEmpty: View {
    let plans: [Plan]
    let loaded: Bool
    let onOpen: (Segment) -> Void
    @ScaledMetric(relativeTo: .title) private var bigSize: CGFloat = 28
    @ScaledMetric(relativeTo: .body) private var textSize: CGFloat = 16
    @ScaledMetric(relativeTo: .subheadline) private var topSize: CGFloat = 14

    var body: some View {
        let next = plans.compactMap { $0.options.first?.segments.first }.filter { DayRules.known($0.depAbs) == nil && $0.date >= Day.today }
            .min { $0.date < $1.date }
        if let next {
            Button { onOpen(next) } label: {
                card {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) { label(next); Spacer(minLength: 0); when(next) }
                        VStack(alignment: .leading, spacing: 2) { label(next); when(next) }
                    }
                    .padding(.bottom, 12)
                    words(next.time.map { "Leaves \(Clock.show($0))" } ?? "Your next flight", "Tap for its times and gate.")
                }
            }
            .buttonStyle(PressStyle(scale: 0.985))
        } else {
            card {
                if !loaded { words("Loading your trips", "") }
                else if plans.isEmpty { words("No trips yet", "Add a flight and it shows up here.") }
                else { words("Nothing else today", "Your next flight shows up here.") }
            }
            .accessibilityElement(children: .combine)
        }
    }

    private func label(_ s: Segment) -> some View {
        Text("\(s.flight), \(s.dep) to \(s.arr)").font(.system(size: topSize, weight: .medium)).foregroundStyle(Theme.boardDim)
    }

    private func when(_ s: Segment) -> some View {
        Text(Day.label(s.date)).font(.system(size: topSize, weight: .medium)).foregroundStyle(DayCardView.soft)
    }

    @ViewBuilder private func words(_ big: String, _ text: String) -> some View {
        Text(big).font(.system(size: bigSize, weight: .bold)).tracking(-bigSize * 0.02).fixedSize(horizontal: false, vertical: true)
        if !text.isEmpty {
            Text(text).font(.system(size: textSize)).foregroundStyle(DayCardView.soft).fixedSize(horizontal: false, vertical: true).padding(.top, 6)
        }
    }

    private func card<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 0) { content() }
            .foregroundStyle(Theme.boardInk)
            .padding(.top, 20).padding(.horizontal, 18).padding(.bottom, 22)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.board, in: .rect(cornerRadius: 18))
            .shadow(color: .black.opacity(0.14), radius: 13, y: 8)
            .contentShape(.rect)
    }
}

/// The local time at an airport in the corner of Home's board (Dec 2026, little touches phase 2), like the clock on
/// an airport's departures board: "ATL 9:41 PM". The minute turns over like the board's letters, once a minute, and
/// only while the board is on screen (TimelineView). The airport's time zone when known, else its offset at the flight.
struct BoardClock: View {
    let code: String
    let zone: TimeZone?
    let offset: Int?
    @ScaledMetric(relativeTo: .footnote) private var codeSize: CGFloat = 13
    @ScaledMetric(relativeTo: .subheadline) private var timeSize: CGFloat = 14

    init(code: String, zone: TimeZone?, offset: Int?) { self.code = code; self.zone = zone; self.offset = offset }

    var body: some View {
        TimelineView(.everyMinute) { ctx in
            let t = Self.time(ctx.date, zone: zone, offset: offset)
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(code).font(.system(size: codeSize, weight: .medium)).foregroundStyle(Theme.boardDim)
                FlapText(t).font(.system(size: timeSize, weight: .semibold)).foregroundStyle(Theme.boardInk)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Local time at \(code): \(t)")
        }
    }

    static func time(_ d: Date, zone: TimeZone?, offset: Int?) -> String {
        let off = zone.map { $0.secondsFromGMT(for: d) / 60 } ?? offset ?? 0
        return Clock.show(DayRules.clock(d.timeIntervalSince1970 * 1000, off))
    }
}

// MARK: - Every chance left today

/// The day's flights on a line, the ones in your trip with their letter. The handle is when you're at the gate: now,
/// until you drag it. Behind it the flights are gone; what's ahead is what's left.
private struct DayLine: View {
    let chances: [DayChance]
    let day: DayList
    let now: Double
    let offset: Int?
    let airline: String
    let onOpen: (Segment) -> Void

    /// The time picked by dragging (ms), nil = now.
    @State private var pick: Double?
    @State private var width: CGFloat = 0
    @State private var held = false
    /// Counted once per opening: whether people find the handle.
    @State private var counted = false
    @ScaledMetric(relativeTo: .title3) private var titleSize: CGFloat = 19
    @ScaledMetric(relativeTo: .subheadline) private var textSize: CGFloat = 15.5
    @Environment(\.accessibilityReduceMotion) private var still

    /// The drawing's own measures (points): the dots' line, the track, the handle's band.
    private static let height: CGFloat = 98, dots: CGFloat = 47, track: CGFloat = 76, r = CGFloat(DayLineLayout.r)

    var body: some View {
        let t = pick.map { max($0, now) } ?? now
        let layout = DayLineLayout(chances, now: now, width: Double(max(width, 120)))
        let say = DayLineLayout.say(layout.items, day: day, at: t, off: offset, airline: airline)
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .topLeading) {
                if width > 0 {
                    line(layout, t)
                    ForEach(Array(layout.items.enumerated()), id: \.element.id) { i, c in
                        dot(c, at: layout.spots[i], gone: DayLineLayout.gone(c, at: t))
                        if layout.words.contains(c.id) { word(c, at: layout.spots[i], gone: DayLineLayout.gone(c, at: t)) }
                    }
                    handle(layout, t, say)
                }
            }
            .frame(height: Self.height).frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            VStack(alignment: .leading, spacing: 2) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 12) { title(say.title); Spacer(minLength: 0); back(t) }
                    VStack(alignment: .leading, spacing: 4) { title(say.title); back(t) }
                }
                Text(say.text).font(.system(size: textSize)).monospacedDigit().lineSpacing(2.5).foregroundStyle(Theme.ink2)
                    // Room for two lines, so the cards under it don't move while you drag.
                    .lineLimit(2, reservesSpace: true).minimumScaleFactor(0.85)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.top, 16).padding(.horizontal, 16).padding(.bottom, 15)
        .background(Theme.card, in: .rect(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Theme.cardLine))
        .shadow(color: Theme.shadow, radius: 8, y: 3)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Chances left today")
        // One more or one fewer left: a tick under the finger.
        .onChange(of: say.left) { if pick != nil { Haptic.select() } }
    }

    private func title(_ s: String) -> some View {
        Text(s).font(.system(size: titleSize, weight: .semibold)).tracking(-0.2).monospacedDigit()
            .contentTransition(still ? .identity : .numericText()).animation(still ? nil : .wpSpring, value: s)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private func back(_ t: Double) -> some View {
        if pick != nil, t > now {
            Button("Back to now") { withAnimation(.wpSpring) { pick = nil } }
                .font(.system(size: textSize - 0.5, weight: .semibold)).foregroundStyle(Color.accentColor)
                .buttonStyle(.plain)
        }
    }

    // MARK: the drawing

    private func line(_ layout: DayLineLayout, _ t: Double) -> some View {
        let x = CGFloat(layout.x(t))
        return ZStack(alignment: .leading) {
            Rectangle().fill(Color.accentColor)
            Rectangle().fill(Theme.sunken).frame(width: max(0, x))
        }
        .frame(width: width, height: 6)
        .clipShape(.capsule)
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
        .position(x: width / 2, y: Self.track)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @ViewBuilder private func dot(_ c: DayChance, at x: Double, gone: Bool) -> some View {
        let size: CGFloat = c.letter == nil ? 9 : 20
        Circle().fill(gone ? Theme.card : Color.accentColor)
            .overlay { if gone { Circle().strokeBorder(Theme.ink2.opacity(0.7), lineWidth: 1.6) } }
            .overlay {
                if let l = c.letter { Text(l).font(.system(size: 11, weight: .bold)).foregroundStyle(gone ? Theme.ink2 : Color.white) }
            }
            .frame(width: size, height: size)
            .position(x: CGFloat(x), y: Self.dots)
            .zIndex(c.letter == nil ? 0 : 1)
            .animation(.easeOut(duration: 0.2), value: gone)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    /// When it leaves and which flight, over its dot; tapping it opens the flight.
    private func word(_ c: DayChance, at x: Double, gone: Bool) -> some View {
        Button { if let s = c.segs.first { onOpen(s) } } label: {
            VStack(spacing: 1) {
                Text(DayRules.show(c.time)).font(.system(size: 14, weight: .semibold)).foregroundStyle(gone ? Theme.ink2 : Color.primary)
                Text(c.segs.first?.flight ?? c.flight).font(.system(size: 13)).foregroundStyle(Theme.ink2)
            }
            .strikethrough(gone).monospacedDigit().lineLimit(1).fixedSize()
            .frame(minWidth: 60, minHeight: 44, alignment: .top)
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle(scale: 0.95))
        .position(x: min(width - 30, max(30, CGFloat(x))), y: 22)
        .accessibilityLabel("\(c.letter.map { "Plan \($0), " } ?? "")\(c.flight) at \(DayRules.show(c.time))\(c.gone == .cancelled ? ", cancelled" : gone ? ", gone by then" : "")")
        .accessibilityHint("Opens the flight")
    }

    private func move(to x: CGFloat, _ layout: DayLineLayout) {
        if !counted { counted = true; Usage.track("home:dayline") }
        let to = layout.moment(at: Double(x), now: now)
        if to != pick { pick = to }
    }

    private func handle(_ layout: DayLineLayout, _ t: Double, _ say: DayLineLayout.Say) -> some View {
        let x = CGFloat(layout.x(t))
        return ZStack(alignment: .topLeading) {
            ZStack {
                Circle().fill(Theme.card).frame(width: 31, height: 31).overlay(Circle().strokeBorder(Color.primary, lineWidth: 1.6))
                Circle().fill(Color.primary).frame(width: 21.4, height: 21.4)
            }
            .frame(width: 44, height: 44)
            .scaleEffect(held ? 1.12 : 1)
            .animation(.wpSpring, value: held)
            .position(x: x, y: 22)
        }
        .frame(width: width, height: 44)
        .contentShape(.rect)
        .onTapGesture(coordinateSpace: .local) { p in withAnimation(.wpSpring) { move(to: p.x, layout) } }
        // Sideways only, so the page still scrolls when a finger starts here.
        .gesture(HandleDrag(moved: { held = true; move(to: $0, layout) }, ended: { held = false }))
        .position(x: width / 2, y: Self.track)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("When you're at the gate")
        .accessibilityValue("\(offset.map { Clock.show(DayRules.clock(t, $0)) } ?? ""). \(say.title)")
        .accessibilityAdjustableAction { way in
            let step = 15 * 60_000.0
            let to = way == .increment ? t + step : t - step
            pick = to <= now ? nil : min(to, layout.last)
        }
    }
}

/// A drag along the line that starts only when the finger moves sideways, so a finger that starts here can still scroll
/// the page (like SidewaysPan), and says where on the line the finger is.
private struct HandleDrag: UIGestureRecognizerRepresentable {
    let moved: (CGFloat) -> Void
    let ended: () -> Void

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            guard let pan = g as? UIPanGestureRecognizer else { return true }
            let v = pan.velocity(in: pan.view)
            return abs(v.x) > abs(v.y) * 1.3
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let g = UIPanGestureRecognizer()
        g.maximumNumberOfTouches = 1
        g.delegate = context.coordinator
        return g
    }

    func handleUIGestureRecognizerAction(_ g: UIPanGestureRecognizer, context: Context) {
        switch g.state {
        case .began, .changed: moved(context.converter.localLocation.x)
        case .ended, .cancelled, .failed: ended()
        default: break
        }
    }
}

// MARK: - Saving a flight as a plan

extension ItinLeg {
    /// The flight as one of Home's synced segments (the same fields the website saves).
    var homeSegment: [String: Any] {
        var s: [String: Any] = ["flight": flight, "airline": airline ?? String(flight.prefix(2)), "dep": dep, "arr": arr,
                                "date": depDate, "time": depTime, "arrTime": arrTime]
        if let v = depAbs { s["depAbs"] = v }
        if let v = arrAbs { s["arrAbs"] = v }
        if let d = arrDate { s["arrDate"] = d }
        if let a = aircraft { s["aircraft"] = a }
        return s
    }
}

extension Segment {
    /// The same from a flight Home already has.
    var homeSegment: [String: Any] {
        var s: [String: Any] = ["flight": flight, "airline": airlineCode, "dep": dep, "arr": arr, "date": date,
                                "arrDate": DayRules.add(plusDays, to: date)]
        if let v = time { s["time"] = v }
        if let v = arrTime { s["arrTime"] = v }
        if let v = depAbs { s["depAbs"] = v }
        if let v = arrAbs { s["arrAbs"] = v }
        if let v = aircraft { s["aircraft"] = v }
        return s
    }
}

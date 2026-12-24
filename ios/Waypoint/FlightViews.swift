import SwiftUI
import MapKit
import UIKit

/// Flights tab: look up a flight by number and date (same /api/flight as the website).
struct FlightsView: View {
    @EnvironmentObject private var app: AppState
    @State private var path: [FlightRef] = []
    @State private var query = ""
    @State private var recentTick = 0
    @State private var date = Date()
    @AppStorage("wp.recentFlights") private var recentRaw = ""
    @State private var mode = "flight"
    /// Departures / Arrivals on the first page: that board comes up by itself, for home and today.
    @State private var boardNow = false
    @State private var queryWidth: CGFloat = 0

    /// The longest hint that fits the box (the date chip leaves it narrow, and "Flight number, like DL1234" was cut
    /// off mid-word); the website's search box picks the same way.
    private var queryHint: String {
        let hints = ["Flight number, like DL1234", "Flight, like DL1234", "Like DL1234"]
        guard queryWidth > 0 else { return hints[0] }
        let font = UIFont.systemFont(ofSize: 17, weight: .medium)
        return hints.first { ($0 as NSString).size(withAttributes: [.font: font]).width <= queryWidth - 4 } ?? hints[hints.count - 1]
    }

    private var recent: [String] { recentRaw.split(separator: ",").map(String.init) }

    var body: some View {
        NavigationStack(path: $path) {
            HeroScreen {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Flights").font(.wp(30, weight: .semibold))
                        Text("Flights, departures and arrivals").font(.subheadline).foregroundStyle(Theme.ink2)
                    }
                    Spacer()
                    AskButton()
                }
                .padding(.top, 8)
            } content: {
                VStack(alignment: .leading, spacing: 18) {
                    // Same switch as the website; every view opens right here, under it.
                    ModeSwitch(items: [("flight", "Flight"), ("dep", "Departures"), ("arr", "Arrivals"), ("log", "My flights")],
                               selected: mode) { m in boardNow = false; mode = m }
                    VStack(alignment: .leading, spacing: 18) {
                        switch mode {
                        case "dep": BoardView(arriving: false, start: boardNow) { path.append($0) }
                        case "arr": BoardView(arriving: true, start: boardNow) { path.append($0) }
                        case "log": MyFlightsView { path.append($0) }
                        default: lookupPanel
                        }
                    }
                    .swapIn()
                    .id(mode)
                }
            }
            .keyboardDone(mode == "flight" ? "Find flight" : nil) { lookUp() }
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: FlightRef.self) { FlightDetailView(ref: $0) }
            .onChange(of: path) { _, _ in recentTick += 1 }
            .onChange(of: app.openFlight) { _, ref in
                if let ref { mode = "flight"; path = [ref]; app.openFlight = nil }
            }
            .onAppear {
                if let ref = app.openFlight { path = [ref]; app.openFlight = nil }
                if let m = app.flightMode { mode = m; app.flightMode = nil }
            }
            .onChange(of: app.flightMode) { _, m in
                if let m { mode = m; path = []; app.flightMode = nil }
            }
        }
    }

    /// One search box (Dec 2026, the website's look): "DL1234", or just "1234" for your usual airline, with the day
    /// as a small chip; then "Looked up today".
    @ViewBuilder private var lookupPanel: some View {
                    HStack(spacing: 10) {
                        Image(systemName: "magnifyingglass").font(.wp(17, weight: .medium)).foregroundStyle(.tertiary)
                        TextField(queryHint, text: $query)
                            .textInputAutocapitalization(.characters).autocorrectionDisabled()
                            .font(.wp(17, weight: .medium))
                            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { queryWidth = $0 }
                            .submitLabel(.search)
                            .onSubmit(lookUp)
                        WPDateBox(title: "Date", date: $date, style: .chip)
                        Button(action: lookUp) {
                            Image(systemName: "arrow.right").font(.wp(16, weight: .bold)).foregroundStyle(.white)
                                .frame(width: 40, height: 40).background(Color.accentColor, in: .rect(cornerRadius: 10))
                        }
                        .disabled(cleaned.count < 3)
                        .opacity(cleaned.count < 3 ? 0.45 : 1)
                        .accessibilityLabel("Find flight")
                    }
                    .padding(.leading, 14).padding(.trailing, 6).frame(height: 54)
                    .background(Theme.card, in: .rect(cornerRadius: 14))
                    .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.line))
                    .shadow(color: Theme.shadow, radius: 6, y: 2)

                    FlightsStart(open: { path.append($0) }, onBoard: { boardNow = true; mode = $0 })

                    let items = recentTick >= 0 ? RecentFlights.load() : []
                    if !items.isEmpty {
                        ListTitle("Looked up today")
                        ListCard {
                            ForEach(Array(items.enumerated()), id: \.element.key) { i, r in
                                if i > 0 { Rectangle().fill(Theme.line).frame(height: 1).padding(.leading, 62) }
                                Button {
                                    query = r.flight
                                    if let d = Day.iso.date(from: r.date) { date = d }
                                    lookUp()
                                } label: {
                                    HStack(spacing: 12) {
                                        AirlineLogo(code: String(r.flight.prefix(2)), size: 30)
                                            .frame(width: 36, height: 36).background(Theme.sunken, in: .rect(cornerRadius: 9))
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text([r.flight, r.dep.map { "\($0) → \(r.arr ?? "")" }].compactMap { $0 }.joined(separator: " · "))
                                                .font(.wp(16.5, weight: .semibold))
                                            Text([r.date != Day.today ? Day.label(r.date) : nil, r.time.map { Clock.show($0) }, r.gate.map { "Gate \($0)" }].compactMap { $0 }.joined(separator: " · "))
                                                .font(.subheadline).foregroundStyle(Theme.ink2)
                                        }
                                        .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                                        Spacer(minLength: 6)
                                        if let label = r.label {
                                            HStack(spacing: 6) {
                                                Circle().frame(width: 7, height: 7)
                                                Text(label).font(.subheadline.weight(.medium)).lineLimit(1)
                                            }
                                            .foregroundStyle(RecentFlights.color(r.tone))
                                        }
                                    }
                                    .padding(.vertical, 13).padding(.horizontal, 14)
                                    .contentShape(.rect)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
    }

    /// "DL1234" as typed, or the usual airline + "1234" when only digits were typed.
    private var cleaned: String {
        let q = query.uppercased().filter { $0.isLetter || $0.isNumber }
        if q.first?.isNumber == true && q.allSatisfy(\.isNumber) {
            let al = UserDefaults.standard.string(forKey: "wp.homeAirline").flatMap { $0.isEmpty ? nil : $0.uppercased() } ?? "DL"
            return al + q
        }
        return q
    }

    private func lookUp() {
        let f = cleaned
        guard f.count >= 3 else { return }
        Usage.track("flight:lookup")
        recentRaw = ([f] + recent.filter { $0 != f }).prefix(8).joined(separator: ",")
        path.append(FlightRef(flight: f, date: Day.iso.string(from: date)))
    }
}

/// One flight, with everything the website's flight page has: Apple Maps route with the plane, the
/// flight card (live times, gates, bags), Lock Screen tracking, shared loads, flight info, plane and
/// seats, standby estimate, where's my plane, in-flight numbers, weather and lounges.
struct FlightDetailView: View {
    let ref: FlightRef
    @EnvironmentObject private var app: AppState
    @StateObject private var live = LiveActivities.shared
    @State private var reply: FlightReply?
    @State private var legIndex = 0
    @State private var error: String?
    @State private var note: String?
    @State private var tracking = false
    @State private var onTrips = false
    @State private var depAirport: Airport?
    @State private var arrAirport: Airport?

    private var legs: [Leg] { reply?.allLegs ?? [] }
    private var leg: Leg? { legs.indices.contains(legIndex) ? legs[legIndex] : nil }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                if let error { Panel { Text(error).foregroundStyle(Theme.bad) } }
                if reply == nil && error == nil {
                    VStack(spacing: 12) {
                        ProgressView().controlSize(.large)
                        Text("Looking up \(ref.flight)…").font(.subheadline).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity).padding(.top, 120)
                }
                if let msg = reply?.message, legs.isEmpty {
                    Panel { Text(msg).foregroundStyle(.secondary) }
                }
                if let leg {
                    if legs.count > 1 {
                        WPSegmented(selection: $legIndex, items: legs.indices.map { ($0, "\(legs[$0].dep) → \(legs[$0].arr)") }, animation: nil)
                    }
                    if let d = depAirport, let a = arrAirport {
                        FlightMap(leg: leg, dep: d, arr: a)
                            .frame(height: 280)
                            .clipShape(.rect(cornerRadius: 24))
                    }
                    hero(leg)
                    ListingChip(flight: ref.flight, date: ref.date, depAbs: leg.depAbs)
                    if let n = reply?.liveNote { Text(n).font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading) }
                    if let note { Text(note).font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading) }
                    StandbyPanel(flight: leg.seat(ref))
                    SharedLoadsPanel(ref: ref, leg: leg)
                    info(leg)
                    flightTime(leg)
                    plane(leg)
                    if let i = leg.inbound { inbound(i, leg) }
                    if let p = leg.position { inFlight(p) }
                    weather(leg)
                    LoungesPanel(dep: leg.dep, arr: leg.arr)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity)
        }
        .dockFollowsScroll()
        .screen()
        .navigationTitle(ref.flight)
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load(fresh: true) }
        .task { Usage.track("flight:open"); await load(fresh: false); await checkTrips() }
        .task { await Seen.shared.refresh() }
        .onChange(of: legIndex) { _, _ in Task { await loadAirports() } }
    }

    private func load(fresh: Bool) async {
        do {
            let r = try await FlightCache.shared.reply(ref, fresh: fresh)
            reply = r
            if let l = r.allLegs.first { RecentFlights.save(flight: ref.flight, date: ref.date, leg: l, last: r.allLegs.last) }
            error = nil
            if let dep = ref.dep, let i = r.allLegs.firstIndex(where: { $0.dep == dep }) { legIndex = i }
            await loadAirports()
            tracking = live.isTracking(ref)
            if let leg { await live.update(leg, ref: ref) }
        } catch { self.error = error.localizedDescription }
    }

    private func loadAirports() async {
        guard let leg else { return }
        depAirport = await Airports.shared.get(leg.dep)
        arrAirport = await Airports.shared.get(leg.arr)
    }

    // MARK: the flight card, gates and actions

    private func hero(_ leg: Leg) -> some View {
        TimelineView(.periodic(from: .now, by: 60)) { _ in
            FlightCard(
                flight: ref.flight, airline: leg.airline.isEmpty ? String(ref.flight.prefix(2)) : leg.airline,
                dep: leg.dep, arr: leg.arr,
                depCity: depAirport?.city ?? leg.airportNames?.dep, arrCity: arrAirport?.city ?? leg.airportNames?.arr,
                depBest: leg.depBest, depSched: leg.depScheduled, depDelay: leg.times?.depDelay,
                arrBest: leg.arrBest, arrSched: leg.arrScheduled, arrDelay: leg.times?.arrDelay,
                plus: leg.plusDays, minutes: leg.duration, progress: leg.progress, status: leg.status2,
                light: arrAirport.flatMap { a in leg.arrDate.map { Sun.light(a.coordinate, at: $0) } },
                zone: leg.zoneNote(arrCity: arrAirport?.city ?? leg.airportNames?.arr ?? leg.arr)
            ) {
                VStack(alignment: .leading, spacing: 10) {
                    gateRow("Departs", airport: leg.dep, terminal: leg.gates?.depTerminal, gate: leg.gates?.depGate, bags: nil)
                    gateRow("Arrives", airport: leg.arr, terminal: leg.gates?.arrTerminal, gate: leg.gates?.arrGate, bags: leg.gates?.baggage)
                    // Why it's late and a smaller or bigger plane, until it leaves.
                    if !leg.seat(ref).left { LateWhyNote(why: leg.why, swap: leg.swap).padding(.top, leg.why == nil && leg.swap == nil ? 0 : 4) }
                    // The two main actions, side by side: check loads (filled blue) and keep this flight as a
                    // trip on Home (blue tint, a tick once it's there).
                    // Side by side while both fit, one above the other with large text.
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) { mainButtons(leg) }
                        VStack(spacing: 10) { mainButtons(leg) }
                    }
                    .padding(.top, 6)
                    FlightExtras(ref: ref, leg: leg, tracking: tracking, planned: live.plannedStart(ref),
                                 onTrack: { Task { await toggleTracking(leg) } },
                                 seatMap: seatMapAction(leg))
                }
            }
        }
    }

    /// Check loads (filled blue) and Add to trips (blue tint, a tick once it's there).
    @ViewBuilder
    private func mainButtons(_ leg: Leg) -> some View {
        // Once it has left, standby is over.
        if !leg.seat(ref).left {
            CheckLoadsButton(flight: leg.seat(ref), height: 50, big: true) {
                note = TravelSite.note(leg.seat(ref))
                TravelSite.open(leg.seat(ref))
            }
        }
        Button { Task { await addToHome(leg) } } label: {
            Label(onTrips ? "In your trips" : "Add to trips", systemImage: onTrips ? "checkmark" : "plus")
                .font(.headline).lineLimit(1).minimumScaleFactor(0.85)
                .foregroundStyle(Color.accentColor)
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity).frame(height: 50)
                .background(Color.accentColor.opacity(0.14), in: .rect(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.accentColor.opacity(0.55), lineWidth: 1.5))
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(PressStyle(scale: 0.97))
        .disabled(onTrips)
    }

    /// Opens the seat map (future flights only), with a hint that open seats on a map aren't loads.
    private func seatMapAction(_ leg: Leg) -> (() -> Void)? {
        guard leg.depDate.map({ $0 > Date() }) ?? true, let url = seatMapURL(leg) else { return nil }
        return {
            note = leg.airline == "DL"
                ? "On Delta's results, tap Seats next to \(ref.flight). Open seats on a map are not loads."
                : "Pick \(ref.flight), then view seats on the airline's site. Open seats on a map are not loads."
            UIApplication.shared.open(url)
        }
    }

    private func gateRow(_ label: String, airport: String, terminal: String?, gate: String?, bags: String?) -> some View {
        // One line while it fits; with large text the label goes above and the rest wraps, never splitting a word.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) {
                Text(label).font(.caption.weight(.bold)).foregroundStyle(.secondary).fixedSize()
                    .frame(minWidth: 60, alignment: .leading)
                gateParts(airport: airport, side: label, terminal: terminal, gate: gate, bags: bags)
                Spacer(minLength: 0)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(label).font(.caption.weight(.bold)).foregroundStyle(.secondary)
                FlowLayout(spacing: 6) { gateParts(airport: airport, side: label, terminal: terminal, gate: gate, bags: bags) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private func gateParts(airport: String, side: String, terminal: String?, gate: String?, bags: String?) -> some View {
        HStack(spacing: 6) {
            Text("Terminal").font(.subheadline).foregroundStyle(.secondary).fixedSize()
            GateChip(value: terminal)
        }
        HStack(spacing: 6) {
            Text("Gate").font(.subheadline).foregroundStyle(.secondary).fixedSize()
            GateChip(value: gate, strong: true).copyOnTap(gate).gateTick(gate)
            GateWas(was: GateMemory.was(gate, flight: ref.flight, date: ref.date, airport: airport, side: side == "Departs" ? "dep" : "arr"))
                .fixedSize()
        }
        if let bags {
            HStack(spacing: 6) {
                Text("Bags").font(.subheadline).foregroundStyle(.secondary).fixedSize()
                GateChip(value: bags, strong: true)
            }
        }
    }

    private func toggleTracking(_ leg: Leg) async {
        if tracking {
            await live.stop(ref); tracking = false; note = nil
        } else {
            do { try live.start(leg, ref: ref); tracking = true; note = "Tracking on your Lock Screen and Dynamic Island." }
            catch { note = error.localizedDescription }
        }
    }

    /// The airline's own public flight search for this route and day (same links as the website's seatMapUrl).
    private func seatMapURL(_ leg: Leg) -> URL? {
        let p = ref.date.split(separator: "-")
        if leg.airline == "DL", p.count == 3 {
            return URL(string: "https://www.delta.com/flightsearch/search?action=findFlights&datesFlexible=false&tripType=ONE_WAY&awardTravel=false&priceSchedule=price"
                + "&originCity=\(leg.dep)&destinationCity=\(leg.arr)&departureDate=\(p[1])/\(p[2])/\(p[0])&departureTime=AT&paxCount=1"
                + "&searchByCabin=true&cabinFareClass=MAIN&deltaOnlySearch=false&deltaOnly=&Go=Find+Flights")
        }
        var c = URLComponents(string: "https://www.google.com/travel/flights")
        c?.queryItems = [URLQueryItem(name: "q", value: "Flights from \(leg.dep) to \(leg.arr) on \(ref.date) one way")]
        return c?.url
    }

    // MARK: sections

    private func info(_ leg: Leg) -> some View {
        Panel(title: "Flight info") {
            HStack {
                Text(leg.duration.map { "\(fmtDuration($0)) flight time" } ?? "Flight time not listed")
                    .font(.subheadline).foregroundStyle(.secondary)
                Spacer()
                Pill(status: leg.status2, small: true)
            }
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text((leg.depBest ?? leg.depScheduled).map { Clock.show($0) } ?? "—").font(.title2.weight(.bold))
                        .foregroundStyle(timeColor(best: leg.depBest, sched: leg.depScheduled, delay: leg.times?.depDelay))
                    Text(untilText(leg.depAbs, prefix: "Departs") ?? "Departed").font(.footnote).monospacedDigit().foregroundStyle(.secondary)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text((leg.arrBest ?? leg.arrScheduled).map { Clock.show($0) } ?? "—").font(.title2.weight(.bold))
                        .foregroundStyle(timeColor(best: leg.arrBest, sched: leg.arrScheduled, delay: leg.times?.arrDelay))
                    Text(untilText(leg.arrAbs, prefix: "Arrives") ?? "Arrived").font(.footnote).monospacedDigit().foregroundStyle(.secondary)
                }
            }
            ProgressView(value: leg.progress).tint(leg.status2.color == .secondary ? Color.accentColor : leg.status2.color)
            if (leg.times?.depDelay ?? 0) > 0 || (leg.times?.arrDelay ?? 0) > 0 {
                Text(lateText(leg)).font(.footnote).foregroundStyle(Theme.warn)
            }
            Text("Times are local to each airport.\(leg.live ? "" : " Live times, gates and status appear close to departure.")")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    /// Flight time: scheduled, expected now and actual (wheels up to wheels down when a service reports
    /// runway times, else left to arrived), compared. Same data and rules as the website's Flight time card.
    @ViewBuilder
    private func flightTime(_ leg: Leg) -> some View {
        if let a = leg.airTime, a.planned != nil || a.expected != nil || a.air != nil || a.gate != nil {
            let range: (String?, String?) -> String = { x, y in
                guard let x, let y else { return "" }
                return "\(Clock.show(x)) → \(Clock.show(y))"
            }
            let actualMin = a.air ?? a.gate
            let actualIsAir = a.air != nil
            let base = (actualMin != nil && actualIsAir && a.plannedAir != nil) ? a.plannedAir : a.planned
            let diff: Double? = {
                if let m = actualMin, let b = base { return m - b }
                if let e = a.expected, let p = a.planned { return e - p }
                return nil
            }()
            let tone: Color = (diff == nil || abs(diff ?? 0) < 1) ? .primary : ((diff ?? 0) > 0 ? Theme.bad : Theme.ok)
            Panel(title: "Flight time") {
                timeRow("Scheduled", a.planned, [range(a.plannedFrom, a.plannedTo), "gate to gate"].filter { !$0.isEmpty }.joined(separator: " · "), .primary)
                if let pa = a.plannedAir { Divider(); timeRow("Planned in the air", pa, "wheels up to wheels down", .primary) }
                if !a.landed, let e = a.expected {
                    Divider()
                    timeRow("Expected now", e, a.expectedKind == "air" ? "wheels up to wheels down, latest estimate" : "from the latest times", tone)
                }
                if let m = actualMin {
                    Divider()
                    timeRow("Actual", m, [actualIsAir ? range(a.up, a.down) : range(a.out, a.into), actualIsAir ? "wheels up to wheels down" : "left to arrived"]
                        .filter { !$0.isEmpty }.joined(separator: " · "), tone)
                }
                if !a.landed, let since = a.sinceMs {
                    TimelineView(.periodic(from: .now, by: 30)) { _ in
                        let mins = max(0, (Date().timeIntervalSince1970 * 1000 - since) / 60000)
                        Text(a.sinceKind == "air" ? "In the air for \(fmtDuration(mins)) so far\(a.up.map { " (wheels up \(Clock.show($0)))" } ?? "")"
                             : "On its way for \(fmtDuration(mins)) so far\(a.out.map { " (left \(Clock.show($0)))" } ?? "")")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                if let d = diff, abs(d) >= 1 {
                    let against = (actualMin != nil && base == a.plannedAir && a.plannedAir != nil) ? "planned in the air" : "scheduled"
                    let lead = actualMin != nil ? (d > 0 ? "Took \(fmtDuration(d)) longer" : "\(fmtDuration(-d)) quicker")
                        : (d > 0 ? "Expected \(fmtDuration(d)) longer" : "Expected \(fmtDuration(-d)) quicker")
                    Text("\(lead) than \(against)").font(.subheadline.weight(.semibold)).foregroundStyle(d > 0 ? Theme.bad : Theme.ok)
                }
                if actualMin != nil, !actualIsAir, a.landed {
                    Text("No runway times for this flight, so this is from when it left to when it arrived.").font(.footnote).foregroundStyle(.secondary)
                }
                if actualMin != nil, actualIsAir, a.plannedAir == nil {
                    Text("The schedule counts taxiing too, so time in the air is usually shorter.").font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func timeRow(_ label: String, _ mins: Double?, _ sub: String, _ tone: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline) {
                Text(label).font(.subheadline).foregroundStyle(.secondary)
                Spacer()
                Text(mins.map { fmtDuration($0) } ?? "—").font(.title3.weight(.bold)).monospacedDigit().foregroundStyle(tone)
            }
            if !sub.isEmpty { Text(sub).font(.caption).foregroundStyle(.secondary) }
        }
    }

    private func plane(_ leg: Leg) -> some View {
        Panel(title: "Plane details") {
            let ac = leg.aircraft
            if let name = ac?.name ?? ac?.type {
                Text(name).font(.title3.weight(.bold))
                let facts = planeFacts(ac)
                if !facts.isEmpty { Text(facts.joined(separator: " · ")).font(.subheadline).foregroundStyle(.secondary) }
            } else {
                Text("The aircraft type isn't listed for this flight yet.").font(.subheadline).foregroundStyle(.secondary)
            }
            if let cab = leg.cabin {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(cab.classes, id: \.self) { SeatChip(count: $0.seats, label: $0.name) }
                        if let t = cab.total { SeatChip(count: t, label: "Seats", tint: .accentColor) }
                    }
                }
                Text("\(cab.checked ? "Confirmed layout for this aircraft type." : "Typical layout for this aircraft type.") The exact plane on the day can differ.\(cab.note.map { " \($0)" } ?? "")")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private func planeFacts(_ ac: Leg.Aircraft?) -> [String] {
        guard let ac else { return [] }
        var out: [String] = []
        if ac.name != nil, let t = ac.type { out.append(t) }
        if let r = ac.reg { out.append("Tail \(r)") }
        if let a = ac.age { out.append("\(Int(a)) years old") } else if let b = ac.built { out.append("Built \(b)") }
        if let e = ac.engine {
            if let n = ac.engineCount { out.append("\(Int(n)) × \(e)") } else { out.append(e) }
        }
        return out
    }

    private func inbound(_ i: Inbound, _ leg: Leg) -> some View {
        Panel(title: "Where's my plane") {
            let late = (i.likelyDelay ?? 0) > 0
            Text(inboundText(i, leg)).font(.subheadline).foregroundStyle(late ? Theme.warn : Theme.ok)
            Text("The most common cause of delays is a late incoming plane.").font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func lateText(_ leg: Leg) -> String {
        let d = leg.times?.depDelay ?? 0, a = leg.times?.arrDelay ?? 0
        var parts: [String] = []
        if d > 0 { parts.append("leaving \(Clock.span(d)) behind schedule") }
        if a > 0 { parts.append("arriving \(Clock.span(a)) late") }
        return "Running late: \(parts.joined(separator: ", "))."
    }

    private func inboundText(_ i: Inbound, _ leg: Leg) -> String {
        var s = "\(leg.aircraft?.reg ?? "The plane") is coming in as \(i.flight ?? "another flight") from \(i.from ?? "?"), "
        let expected = i.expectedArr.map { Clock.show($0) } ?? "?"
        s += "expected at \(leg.dep) at \(expected)"
        if let l = i.lateBy, l > 5 { s += " (\(Clock.span(l)) late)" }
        s += "."
        if let d = i.likelyDelay, d > 0 { s += " That likely delays this flight by about \(Clock.span(d))." }
        else { s += " That leaves enough time to turn the plane around." }
        return s
    }

    private func inFlight(_ p: Leg.Position) -> some View {
        Panel(title: "In flight") {
            KVRow(label: "Altitude", value: p.altFt.map { "\(Int($0).formatted()) ft" })
            KVRow(label: "Ground speed", value: p.speedKt.map { "\(Int($0)) kt" })
            KVRow(label: "Heading", value: p.heading.map { "\(Int($0))°" })
        }
    }

    private func weather(_ leg: Leg) -> some View {
        Panel(title: "Weather") {
            WeatherSide(code: leg.dep, side: leg.weather?.dep, when: "departure")
            Divider()
            WeatherSide(code: leg.arr, side: leg.weather?.arr, when: "arrival")
        }
    }

    // MARK: add to Home

    /// "In your trips" from the start when this flight is already one of the options on Home (one read of the synced
    /// trips, no flight lookup), not only after a tap on Add to trips.
    private func checkTrips() async {
        guard !onTrips, let plans = try? await HomeSync.plans() else { return }
        let found = plans.contains { p in
            ((p["options"] as? [[String: Any]]) ?? []).contains { o in
                let segs = (o["segments"] as? [[String: Any]]) ?? []
                return segs.count == 1 && (segs[0]["flight"] as? String) == ref.flight && (segs[0]["date"] as? String) == ref.date
            }
        }
        if found { onTrips = true }
    }

    /// Adds this flight as a new trip (or option) on Home, through the same synced list the website uses.
    private func addToHome(_ leg: Leg) async {
        do {
            var seg: [String: Any] = ["flight": ref.flight, "airline": leg.airline, "dep": leg.dep, "arr": leg.arr, "date": ref.date]
            if let t = leg.depScheduled { seg["time"] = t }
            if let t = leg.arrScheduled { seg["arrTime"] = t }
            if let v = leg.depAbs { seg["depAbs"] = v }
            if let v = leg.arrAbs { seg["arrAbs"] = v }
            if let d = leg.times?.schedArr?.date { seg["arrDate"] = d }
            if let a = leg.aircraft?.type { seg["aircraft"] = a }
            let key = "\(leg.dep)|\(leg.arr)|\(ref.date)"
            let segment = seg
            var exists = false
            try await SyncEdit.change("plans") { plans in
                exists = false
                if let i = plans.firstIndex(where: { ($0["key"] as? String) == key }) {
                    var options = plans[i]["options"] as? [[String: Any]] ?? []
                    exists = options.contains { (($0["segments"] as? [[String: Any]]) ?? []).map { $0["flight"] as? String ?? "" } == [ref.flight] }
                    if exists { return }
                    options.append(["segments": [segment]])
                    plans[i]["options"] = options
                } else {
                    plans.append(["key": key, "title": "\(leg.dep) to \(leg.arr), \(Day.pretty(ref.date))", "options": [["segments": [segment]]]])
                    plans.sort { (($0["key"] as? String) ?? "").suffix(10) < (($1["key"] as? String) ?? "").suffix(10) }
                }
            }
            withAnimation(.wpSpring) { onTrips = true }
            if exists { note = "\(ref.flight) is already in your trips on Home."; return }
            note = "Added \(ref.flight) to your trips on Home."
            Usage.track("home:add")
            Haptic.success()
        } catch { note = error.localizedDescription }
    }
}

private struct WeatherSide: View {
    let code: String
    let side: LegWeather.Side?
    let when: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(code).font(.headline)
                if let cat = side?.now?.category {
                    Text(cat).font(.caption.weight(.bold)).padding(.horizontal, 9).padding(.vertical, 2)
                        .foregroundStyle(catColor(cat)).background(catColor(cat).opacity(0.16), in: .capsule)
                }
                Spacer()
                if let t = side?.now?.tempF { Text("\(Int(t))°F").font(.title3.weight(.bold)) }
            }
            if side?.now == nil && side?.forecast == nil {
                Text("No weather report available for this airport.").font(.footnote).foregroundStyle(.secondary)
            }
            if let n = side?.now {
                KVRow(label: "Wind", value: wind(n.windDir, n.windKt, n.gustKt))
                KVRow(label: "Visibility", value: n.visibility.map { "\($0.formatted()) mi" })
                KVRow(label: "Weather", value: n.wx)
            }
            if let f = side?.forecast {
                KVRow(label: "Forecast at \(when)", value: [f.condition, f.tempF.map { "\(Int($0))°F" }].compactMap { $0 }.joined(separator: ", "))
                KVRow(label: "Chance of rain", value: f.precipChance.map { "\(Int($0))%" })
            }
        }
    }

    private func wind(_ dir: Double?, _ kt: Double?, _ gust: Double?) -> String? {
        guard let kt else { return nil }
        if kt == 0 { return "Calm" }
        return "\(dir.map { "\(Int($0))° " } ?? "")\(Int(kt)) kt\(gust.map { ", gusts \(Int($0))" } ?? "")"
    }

    private func catColor(_ c: String) -> Color {
        switch c { case "VFR": return Theme.ok; case "MVFR": return .accentColor; case "IFR": return Theme.bad; default: return .purple }
    }
}

/// Will I get on? The seat line on the flight screen (Dec 2026, like the website's Standby panel): what you saw, what
/// someone shared, or Waypoint's guess in stripes with its reasons, and "Enter what you saw".
private struct StandbyPanel: View {
    let flight: SeatFlight

    var body: some View {
        let seats = Seen.shared.numbers(flight)
        let got = Marks.get(flight) == "on"
        Panel(title: "Standby") {
            if got || !flight.left {
                SeatAnswer(flight: flight, got: got).padding(.vertical, 2)
            }
            if got {} else if flight.left {
                Text("This flight has left, so standby is over.").font(.subheadline).foregroundStyle(Theme.ink2)
            } else {
                TimelineView(.periodic(from: .now, by: 30)) { ctx in
                    Text(words(seats, ctx.date)).font(.footnote).foregroundStyle(Theme.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                Button { Seen.shared.question = flight } label: {
                    Text(seats?.mine == true ? "Change what you saw" : "Enter what you saw").frame(maxWidth: .infinity)
                }
                .buttonStyle(.wp)
            }
        }
    }

    private func words(_ seats: SeatNumbers?, _ now: Date) -> String {
        guard let n = seats else {
            let why = (flight.odds?.reasons ?? []).prefix(4).map(\.text).joined(separator: ", ")
            let first = why.isEmpty ? "" : why.prefix(1).uppercased() + why.dropFirst() + ". "
            return first + "A guess from the day, season, time and plane size, not real loads. Those are only on your employee travel site."
        }
        let old = SeatNumbers.needsLook(n, depAbs: flight.depAbs, now: now)
        if n.mine {
            return "You saw this \(Clock.ago(n.at, now: now)).\(old ? " It may have changed, so check again." : "") Only you can see it."
        }
        return "\(n.by == "you" ? "You" : n.by ?? "Someone") shared this \(Clock.ago(n.at, now: now)).\(old ? " It may have changed." : "")"
    }
}

/// Shared loads from the Requests feed, with the website's chance colours.
private struct SharedLoadsPanel: View {
    let ref: FlightRef
    let leg: Leg
    @EnvironmentObject private var app: AppState
    @State private var request: LoadRequest?
    @State private var loaded = false
    /// The list couldn't be read: "Couldn't check", never "nobody has shared loads".
    @State private var failed = false
    @State private var sharing = false

    var body: some View {
        Panel(title: "Shared loads") {
            if !loaded {
                Text("Checking for loads…").font(.subheadline).foregroundStyle(Theme.ink2)
            } else if let r = request, let a = r.answers.last {
                if let c = a.chance {
                    HStack(spacing: 6) {
                        Circle().fill(c.color).frame(width: 8, height: 8)
                        Text(c.label).font(.subheadline.weight(.bold)).foregroundStyle(c.color)
                    }
                }
                FillRow(spacing: 8) {
                    if let v = a.first { SeatChip(count: v, label: "First", fill: true) }
                    if let v = a.comfort { SeatChip(count: v, label: "Comfort+", fill: true) }
                    if let v = a.main { SeatChip(count: v, label: "Main", fill: true) }
                    if let v = a.standby { SeatChip(count: v, label: "Standby", tint: Theme.warn, fill: true) }
                }
                if let n = a.note { Text(n).font(.subheadline) }
                Text(fromText(a)).font(.footnote).foregroundStyle(Theme.ink2)
            } else if let r = request {
                Text("\(r.mine ? "You" : r.byName) asked for loads; no answers yet.").font(.subheadline).foregroundStyle(Theme.ink2)
            } else if failed {
                Text("Couldn't check for shared loads.").font(.subheadline).foregroundStyle(Theme.ink2)
            } else {
                Text("Nobody has shared loads for \(ref.flight) yet.").font(.subheadline).foregroundStyle(Theme.ink2)
            }
            HStack(spacing: 10) {
                if loaded, failed, request == nil {
                    Button { loaded = false; Task { await load(fresh: true) } } label: { Text("Try again").frame(maxWidth: .infinity) }.buttonStyle(.wp)
                } else if request == nil {
                    Button { app.tab = .requests } label: { Text("Ask others").frame(maxWidth: .infinity) }.buttonStyle(.wp)
                }
                Button { sharing = true } label: {
                    Text(request?.answers.isEmpty == false ? "Share newer loads" : "Share yours").frame(maxWidth: .infinity)
                }
                .buttonStyle(.wp)
            }
        }
        .task(id: ref) { await load(fresh: false) }
        .sheet(isPresented: $sharing) {
            ShareLoadsSheet(ref: ref, leg: leg) { Task { await load(fresh: true) } }
                .presentationDetents([.medium, .large])
                .presentationBackground(Theme.background)
        }
    }

    private func fromText(_ a: LoadAnswer) -> String {
        var s = "From " + (a.mine ? "you" : (a.byName ?? "someone"))
        if let at = a.at { s += ", " + Clock.ago(at) }
        if let c = a.chance { s += ". " + c.detail + "." }
        return s
    }

    private func load(fresh: Bool) async {
        if fresh { _ = await LoadsFeed.shared.list(fresh: true) }
        request = await LoadsFeed.shared.request(flight: ref.flight, date: ref.date, dep: leg.dep)
        failed = await LoadsFeed.shared.failed
        loaded = true
    }
}

/// "Share loads you saw": seats open per cabin and the standby list, typed from the travel site.
private struct ShareLoadsSheet: View {
    let ref: FlightRef
    let leg: Leg
    let done: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var first = ""
    @State private var comfort = ""
    @State private var main = ""
    @State private var standby = ""
    @State private var noteText = ""
    @State private var message: String?
    @State private var busy = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    field("First", $first); field("Comfort+", $comfort); field("Main", $main); field("Standby list", $standby)
                    TextField("Note (optional)", text: $noteText).submitLabel(.done)
                } footer: {
                    Text("Type what you see on your employee travel site for \(ref.flight), \(leg.dep) to \(leg.arr). Leave a box empty if it isn't shown.")
                }
                if let message { Text(message).foregroundStyle(Theme.bad) }
            }
            .wpForm()
            .scrollDismissesKeyboard(.interactively)
            .keyboardDone()
            .navigationTitle("Share loads")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }.sharedBackgroundVisibility(.hidden)
                ToolbarItem(placement: .confirmationAction) {
                    Button("Share") { Task { await send() } }.disabled(busy || [first, comfort, main].allSatisfy(\.isEmpty))
                }.sharedBackgroundVisibility(.hidden)
            }
        }
    }

    private func field(_ label: String, _ v: Binding<String>) -> some View {
        HStack {
            Text(label)
            Spacer()
            TextField("—", text: v).keyboardType(.numberPad).multilineTextAlignment(.trailing).frame(width: 80)
        }
    }

    private func send() async {
        busy = true
        var body: [String: Any] = ["flight": ref.flight, "date": ref.date, "dep": leg.dep, "arr": leg.arr, "airline": leg.airline]
        if let t = leg.depScheduled { body["time"] = t }
        for (k, v) in [("first", first), ("comfort", comfort), ("main", main), ("standby", standby)] {
            if let n = Int(v) { body[k] = n }
        }
        if !noteText.isEmpty { body["note"] = noteText }
        do {
            let _: Empty = try await API.shared.send("api/requests/loads", body: body)
            Usage.track("loads:answer")
            Haptic.success()
            done(); dismiss()
        } catch { message = error.localizedDescription }
        busy = false
    }
}

/// Priority Pass lounges at both airports (the website's built-in US list).
private struct LoungesPanel: View {
    let dep: String
    let arr: String
    @State private var lists: [String: [Lounge]] = [:]
    @State private var loaded = false

    var body: some View {
        Panel(title: "Priority Pass lounges") {
            ForEach([dep, arr], id: \.self) { code in
                VStack(alignment: .leading, spacing: 6) {
                    Text("\(code) (\(code == dep ? "departure" : "arrival"))").font(.headline)
                    let list = (lists[code] ?? []).filter { $0.type == "lounge" }
                    if loaded && list.isEmpty {
                        Text("No Priority Pass lounges listed here. The built-in list covers US airports.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    ForEach(list, id: \.self) { l in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(l.name).font(.subheadline.weight(.semibold))
                            Text([l.where, l.hours].compactMap { $0 }.joined(separator: " · ")).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .task {
            for c in [dep, arr] { lists[c] = await Lounges.shared.at(c) ?? [] }
            loaded = true
        }
    }
}

/// Apple Maps: the great-circle route, both airports, and the plane: live position, else by the clock
/// (at the departure end before take-off, the arrival end after landing, nudged off the dots).
struct FlightMap: View {
    let leg: Leg
    let dep: Airport
    let arr: Airport
    /// The dark side of the earth (Dec 2026): three soft steps (sunset, then 6° and 12° below the horizon), at the
    /// plane's moment: when it leaves before take-off, now while it flies, when it landed afterwards.
    @State private var night: [[CLLocationCoordinate2D]] = []

    var body: some View {
        Map(initialPosition: .rect(region)) {
            ForEach(Array(night.enumerated()), id: \.offset) { _, piece in
                MapPolygon(coordinates: piece).foregroundStyle(Color.black.opacity(0.13))
            }
            MapPolyline(coordinates: [dep.coordinate, arr.coordinate], contourStyle: .geodesic)
                .stroke(Color.accentColor.opacity(0.9), style: StrokeStyle(lineWidth: 3, lineCap: .round, dash: [2, 7]))
            Annotation(dep.code, coordinate: dep.coordinate) { dot }
            Annotation(arr.code, coordinate: arr.coordinate) { dot }
            Annotation("", coordinate: planeSpot, anchor: .center) {
                PlaneShape()
                    .fill(.white)
                    .frame(width: 26, height: 26)
                    .shadow(color: .black.opacity(0.5), radius: 3)
                    .rotationEffect(.degrees(heading))
            }
        }
        .mapStyle(.standard(elevation: .realistic, pointsOfInterest: .excludingAll))
        .mapControlVisibility(.hidden)
        .task(id: Int(moment.timeIntervalSince1970 / 300)) {
            let at = moment
            night = [-0.833, -6, -12].flatMap { Sun.pieces(Sun.nightRing(at: at, below: $0)) }
        }
    }

    private var moment: Date {
        let now = Date()
        if let d = leg.depDate, now < d { return d }
        if let a = leg.arrDate, now > a { return a }
        return now
    }

    private var dot: some View {
        Circle().fill(Color.accentColor).frame(width: 12, height: 12).overlay(Circle().stroke(.white, lineWidth: 2.5))
    }

    private var region: MKMapRect {
        let a = MKMapPoint(dep.coordinate), b = MKMapPoint(arr.coordinate)
        let r = MKMapRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
        let pad = max(max(r.width, r.height) * 0.3, 300_000)
        return r.insetBy(dx: -pad, dy: -pad)
    }

    private var fraction: Double {
        let f = leg.progress
        return min(0.94, max(0.06, f))
    }

    private var planeSpot: CLLocationCoordinate2D {
        if let p = leg.position { return CLLocationCoordinate2D(latitude: p.lat, longitude: p.lng) }
        return Geo.along(dep.coordinate, arr.coordinate, fraction)
    }

    private var heading: Double {
        if let h = leg.position?.heading { return h }
        return Geo.bearing(planeSpot, arr.coordinate)
    }
}

enum Geo {
    private static func rad(_ d: Double) -> Double { d * .pi / 180 }
    private static func deg(_ r: Double) -> Double { r * 180 / .pi }

    /// The point a fraction f of the way along the great circle from a to b.
    static func along(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D, _ f: Double) -> CLLocationCoordinate2D {
        let φ1 = rad(a.latitude), λ1 = rad(a.longitude), φ2 = rad(b.latitude), λ2 = rad(b.longitude)
        let d = 2 * asin(sqrt(pow(sin((φ2 - φ1) / 2), 2) + cos(φ1) * cos(φ2) * pow(sin((λ2 - λ1) / 2), 2)))
        guard d > 0 else { return a }
        let A = sin((1 - f) * d) / sin(d), B = sin(f * d) / sin(d)
        let x = A * cos(φ1) * cos(λ1) + B * cos(φ2) * cos(λ2)
        let y = A * cos(φ1) * sin(λ1) + B * cos(φ2) * sin(λ2)
        let z = A * sin(φ1) + B * sin(φ2)
        return CLLocationCoordinate2D(latitude: deg(atan2(z, sqrt(x * x + y * y))), longitude: deg(atan2(y, x)))
    }

    static func bearing(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        let φ1 = rad(a.latitude), φ2 = rad(b.latitude), Δλ = rad(b.longitude - a.longitude)
        let y = sin(Δλ) * cos(φ2)
        let x = cos(φ1) * sin(φ2) - sin(φ1) * cos(φ2) * cos(Δλ)
        return (deg(atan2(y, x)) + 360).truncatingRemainder(dividingBy: 360)
    }
}

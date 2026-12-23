import SwiftUI

/// A flight from Home in a dark sheet (Dec 2026, the user's mock-up, same as the website's FlightPeek): status, codes
/// and times, the seat line, gate, boarding and departure, with Check loads. Live status only in the live window,
/// through the same 5-minute FlightCache as Home's rows (no extra lookups).
struct FlightPeekSheet: View {
    let seg: Segment
    let onLoads: () -> Void
    @State private var leg: Leg?
    @State private var depCity = ""
    @State private var arrCity = ""
    /// The sheet is as tall as what it says (a fixed height left a gap, or cut off the buttons).
    @State private var contentHeight: CGFloat = 0
    @State private var bottomInset: CGFloat = 0

    private var ink: Color { Theme.boardInk }
    /// Read where it's drawn, so the sheet follows a change of theme.
    private var dim: Color { Theme.boardDim }

    var body: some View {
        ScrollView {
            TimelineView(.periodic(from: .now, by: 15)) { ctx in content(ctx.date) }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.bottom } action: { bottomInset = $0 }
        .task(id: seg) {
            leg = await FlightCache.shared.peek(seg.ref)
            depCity = await Airports.shared.get(seg.dep)?.city ?? ""
            arrCity = await Airports.shared.get(seg.arr)?.city ?? ""
            if seg.inLiveWindow, let l = try? await FlightCache.shared.leg(seg.ref) { leg = l }
        }
        .task { await Seen.shared.refresh() }
        .presentationDetents([.height(contentHeight > 0 ? contentHeight + bottomInset : 600)])
        .presentationDragIndicator(.visible)
        .presentationBackground(Theme.board)
        .presentationCornerRadius(28)
        // "What did you see?" opens over this sheet when you come back from Check loads.
        .seenHost(1)
    }

    private func content(_ date: Date) -> some View {
        let depAbs = leg?.depAbs ?? seg.depAbs
        let arrAbs = leg?.arrAbs ?? seg.arrAbs
        let status = leg?.status2 ?? FlightStatus.of(status: nil, depAbs: depAbs, arrAbs: arrAbs, depDelay: nil, arrDelay: nil, live: false)
        let depTime = leg?.depBest ?? leg?.depScheduled ?? seg.time
        let arrTime = leg?.arrBest ?? leg?.arrScheduled ?? seg.arrTime
        let plus = leg?.plusDays ?? seg.plusDays
        let lead = boardingLead(leg?.aircraft?.type ?? leg?.aircraft?.name ?? seg.aircraft)
        let now = date.timeIntervalSince1970 * 1000
        let boardAt = depAbs.map { $0 - Double(lead) * 60000 }
        let flying = depAbs.map { now >= $0 } ?? false && !(arrAbs.map { now >= $0 } ?? false)
        // Once the flight has left, boarding and loads are behind it: show where and when it lands (like the board on
        // Home) and make Details the main button.
        let cancelled = (leg?.status ?? "").lowercased().hasPrefix("cancel")
        let left = (depAbs.map { now >= $0 } ?? false) && !cancelled
        let landed = left && (status.label.hasPrefix("Landed") || status.label.hasPrefix("Arrived"))
        let got = Marks.get(seg) == "on"
        let flight = seg.seat(leg)
        let departs: String = cancelled ? "—" : depAbs.map { d -> String in
            d - now < 48 * 3600e3 ? untilShort(d, now: date) : Day.label(seg.date)
        } ?? "—"
        let boards: String = cancelled ? "—" : depTime.flatMap { boardsTime($0, lead) } ?? "—"
        var sub: [String] = []
        if let p = leg?.aircraft?.name ?? leg?.aircraft?.type { sub.append(p) }
        if cancelled {} else if flying, let a = arrAbs { sub.append("Lands in \(Clock.span(max(1, (a - now) / 60000)))") }
        else if let b = boardAt, b > now { sub.append("Boards in \(Clock.span(max(1, (b - now) / 60000)))") }
        else if let d = depAbs, d > now { sub.append("Boarding now") }
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                AirlineLogo(code: seg.airlineCode, size: 34)
                    .frame(width: 40, height: 40).background(.white.opacity(0.08), in: .rect(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 2) {
                    Text(seg.flight).font(.system(size: 20, weight: .semibold)).copyOnTap(seg.flight)
                    if !sub.isEmpty {
                        Text(sub.joined(separator: " · ")).font(.subheadline).monospacedDigit().foregroundStyle(dim)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 6)
                HStack(spacing: 6) {
                    Circle().frame(width: 7, height: 7)
                    Text(status.label).font(.subheadline.weight(.medium)).multilineTextAlignment(.trailing)
                }
                .foregroundStyle(boardColor(status))
            }
            HStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(seg.dep).font(.system(size: 44, weight: .semibold))
                    FlapText(depTime.map { Clock.show($0) } ?? " ").font(.subheadline).foregroundStyle(dim)
                }
                ArcLine().stroke(dim, style: StrokeStyle(lineWidth: 1.6, dash: [4, 5]))
                    .frame(height: 40).padding(.horizontal, 6).padding(.bottom, 26)
                    .overlay(alignment: .bottomLeading) { Circle().fill(SeatInk.board.ok).frame(width: 9, height: 9).padding(.bottom, 22).padding(.leading, 2) }
                    .overlay(alignment: .bottomTrailing) { Circle().fill(ink).frame(width: 9, height: 9).padding(.bottom, 22).padding(.trailing, 2) }
                VStack(alignment: .trailing, spacing: 4) {
                    Text(seg.arr).font(.system(size: 44, weight: .semibold))
                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        if let night = seg.night { Image(systemName: "moon.stars").font(.system(size: 11, weight: .semibold)).accessibilityLabel(night) }
                        FlapText(arrTime.map { Clock.show($0) } ?? " ")
                        if plus > 0 { Text("+\(plus)").font(.caption2.weight(.bold)) }
                    }
                    .font(.subheadline).foregroundStyle(dim)
                }
            }
            .padding(.top, 22)
            HStack {
                Text(depCity); Spacer(); Text(arrCity)
            }
            .font(.footnote).foregroundStyle(dim).padding(.top, 2)
            // The time difference: "Los Angeles is 3 hours behind", "Lands Wed 7:25 AM · Paris is 6 hours ahead".
            if let zone = seg.zoneNote(arrCity: arrCity.isEmpty ? seg.arr : arrCity) {
                ZoneNoteLine(parts: zone, tint: dim).padding(.top, 10)
            }
            // Will I get on? The seats seen, Waypoint's guess in stripes, or your green seat.
            if got || !(left || cancelled) {
                SeatAnswer(flight: flight, got: got, board: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 20)
            }
            Rectangle().fill(Theme.boardLine).frame(height: 1).padding(.top, 18)
            HStack(alignment: .top, spacing: 8) {
                if left {
                    cell(landed ? "Arrived" : "Arrives", leg?.gates?.arrGate.map { "Gate \($0)" } ?? "—").copyOnTap(leg?.gates?.arrGate)
                    if landed {
                        cell("Bags", leg?.gates?.baggage.map { "Belt \($0)" } ?? "—")
                        cell("Landed", arrTime.map { Clock.show($0) } ?? "—")
                    } else {
                        cell("Lands", arrTime.map { Clock.show($0) } ?? "—")
                        cell("Lands in", arrAbs.map { untilShort($0, now: date) } ?? "—")
                    }
                } else {
                    cell("Gate", leg?.gates?.depGate ?? "—",
                         was: GateMemory.was(leg?.gates?.depGate, flight: seg.flight, date: seg.date, airport: seg.dep))
                        .copyOnTap(leg?.gates?.depGate).gateTick(leg?.gates?.depGate)
                    cell("Boards", boards)
                    cell("Departs", departs)
                }
            }
            .padding(.top, 14)
            ListingChip(flight: seg.flight, date: seg.date, depAbs: depAbs, dark: true).padding(.top, 18)
            if left || cancelled {
                Button(action: onLoads) {
                    Text("Flight details").font(.headline).foregroundStyle(.white)
                        .frame(maxWidth: .infinity).frame(height: 52)
                        .background(CheckLoadsButton.boardBlue, in: .rect(cornerRadius: 12))
                }
                .buttonStyle(PressStyle(scale: 0.97))
                .padding(.top, 14)
            } else {
                HStack(spacing: 10) {
                    CheckLoadsButton(flight: flight, height: 52, board: true) { TravelSite.open(flight) }
                    Button(action: onLoads) {
                        Text("Details").font(.headline).foregroundStyle(ink)
                            .padding(.horizontal, 20).frame(height: 52)
                            .background(Color.white.opacity(0.1), in: .rect(cornerRadius: 12))
                    }
                    .buttonStyle(PressStyle(scale: 0.97))
                }
                .padding(.top, 14)
                Text("Check loads copies \(seg.flight) and opens your employee travel site.")
                    .font(.footnote).foregroundStyle(dim).fixedSize(horizontal: false, vertical: true).padding(.top, 8)
            }
        }
        .foregroundStyle(ink)
        .padding(.horizontal, 22).padding(.top, 26).padding(.bottom, 14)
    }

    private func cell(_ k: String, _ v: String, was: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(k).font(.system(size: 13, weight: .medium)).foregroundStyle(dim).lineLimit(1)
            FlapText(v).font(.system(size: 18, weight: .semibold))
            GateWas(was: was, dim: dim)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func boardColor(_ s: FlightStatus) -> Color {
        switch s.tone {
        case .ok: return SeatInk.board.ok
        case .warn: return SeatInk.board.mid
        case .bad: return SeatInk.board.bad
        case .info: return NextFlightFace.sky
        case .muted: return dim
        }
    }
}

/// "Check loads": copy the flight number and open the person's employee travel site (Settings; blank = Delta's),
/// where they search the route and day. Waypoint never reads that site.
enum TravelSite {
    @MainActor
    static func open(_ s: Segment) {
        // The live departure when there's a report, so a late flight still gets the question.
        Task { Seen.shared.willAsk(s.seat(await FlightCache.shared.peek(s.ref))) }
        go(s.flight)
    }
    @MainActor
    static func open(_ f: SeatFlight) {
        Seen.shared.willAsk(f)
        go(f.flight)
    }
    /// Said after the tap: the number is copied, the route and day are typed on that site.
    static func note(_ s: Segment) -> String { "Copied \(s.flight). Search \(s.dep) to \(s.arr), \(Day.pretty(s.date)) on your travel site." }
    static func note(_ f: SeatFlight) -> String { "Copied \(f.flight). Search \(f.dep) to \(f.arr), \(Day.pretty(f.date)) on your travel site." }

    /// The number alone (a reminder's link for a flight that isn't among the trips): there's nothing to ask about it.
    @MainActor
    static func open(flight: String) { go(flight) }

    @MainActor
    private static func go(_ flight: String) {
        Usage.track("loads:check")
        UIPasteboard.general.string = flight
        let saved = UserDefaults.standard.string(forKey: "wp.loadsUrl") ?? ""
        if let url = URL(string: saved.isEmpty ? "https://travelnet.delta.com/user" : saved) { UIApplication.shared.open(url) }
    }
    /// The flight to check: the first one in the trip that hasn't left yet, else the first choice's first.
    static func next(in plan: Plan) -> Segment? {
        let now = Date().timeIntervalSince1970 * 1000
        let firsts = plan.options.compactMap(\.segments.first)
        return firsts.first { ($0.depAbs ?? .infinity) > now } ?? firsts.first
    }
}

/// Boarding in the airport's own time: "HH:mm" minus the usual lead.
func boardsTime(_ t: String, _ lead: Int) -> String? {
    let p = t.prefix(5).split(separator: ":").compactMap { Int($0) }
    guard p.count == 2 else { return nil }
    let m = ((p[0] * 60 + p[1] - lead) % 1440 + 1440) % 1440
    return Clock.show(String(format: "%02d:%02d", m / 60, m % 60))
}

/// The dashed arc between the two airport codes.
private struct ArcLine: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX + 6, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: r.maxX - 6, y: r.maxY), control: CGPoint(x: r.midX, y: r.minY - r.height * 0.6))
        return p
    }
}

/// A later trip folded to one line (the mock-up): date tile, route in words, first flight · time · options, days to go.
struct CompactTrip: View {
    let plan: Plan
    let onOpen: () -> Void
    @State private var cities: [String: String] = [:]

    var body: some View {
        let f = plan.options.first?.segments.first
        let l = plan.options.first?.segments.last
        Button(action: onOpen) {
            HStack(spacing: 14) {
                VStack(spacing: 2) {
                    Text(month).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.ink2)
                    Text(day).font(.system(size: 26, weight: .semibold)).monospacedDigit()
                }
                .frame(minWidth: 40)
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(cities[f?.dep ?? ""] ?? f?.dep ?? "") to \(cities[l?.arr ?? ""] ?? l?.arr ?? "")")
                        .font(.system(size: 17, weight: .semibold)).lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    // "DL600 · 11:00 PM · 1 option" on one line when it fits, else the count goes under it
                    // (never cut off with "…").
                    let flight = [f?.flight, f?.time.map { Clock.show($0) }].compactMap { $0 }.joined(separator: " · ")
                    let count = "\(plan.options.count) option\(plan.options.count == 1 ? "" : "s")"
                    ViewThatFits(in: .horizontal) {
                        Text([flight, count].filter { !$0.isEmpty }.joined(separator: " · ")).lineLimit(1)
                        VStack(alignment: .leading, spacing: 1) {
                            if !flight.isEmpty { Text(flight).lineLimit(1).minimumScaleFactor(0.8) }
                            Text(count).lineLimit(1)
                        }
                    }
                    .font(.subheadline).foregroundStyle(Theme.ink2)
                }
                Spacer(minLength: 6)
                Text(until).font(.subheadline).foregroundStyle(Theme.ink2)
            }
            .padding(.horizontal, 18).padding(.vertical, 14)
            .background(Theme.card, in: .rect(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Theme.cardLine))
            .shadow(color: Theme.shadow, radius: 8, y: 3)
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle(scale: 0.98))
        .foregroundStyle(.primary)
        .task(id: plan.key) {
            for c in [f?.dep, l?.arr].compactMap({ $0 }) {
                if let a = await Airports.shared.get(c), !a.city.isEmpty { cities[c] = a.city }
            }
        }
    }

    private var date: Date? { Day.iso.date(from: plan.firstDate) }
    private var month: String { date.map { let f = DateFormatter(); f.dateFormat = "MMM"; f.timeZone = Day.iso.timeZone; return f.string(from: $0) } ?? "" }
    private var day: String { date.map { let f = DateFormatter(); f.dateFormat = "d"; f.timeZone = Day.iso.timeZone; return f.string(from: $0) } ?? "" }
    private var until: String {
        guard let d = date, let t = Day.iso.date(from: Day.today) else { return "" }
        let n = Int((d.timeIntervalSince(t) / 86400).rounded())
        if n < 0 { return n == -1 ? "Yesterday" : "\(-n) days ago" }
        return n == 0 ? "Today" : n == 1 ? "Tomorrow" : "\(n) days"
    }
}

/// Flights looked up on this iPhone today (and later dates looked up today), newest first, 8 at most; kept in
/// UserDefaults (wp.lookedUp). Filled when a flight screen loads, so the list costs no extra lookups.
enum RecentFlights {
    struct Item: Codable {
        let flight: String
        let date: String
        let dep, arr, time, gate, label, tone: String?
        let at: Double
        var key: String { "\(flight)|\(date)" }
    }
    private static let key = "wp.lookedUp"

    static func load() -> [Item] {
        guard let d = UserDefaults.standard.data(forKey: key), let list = try? JSONDecoder().decode([Item].self, from: d) else { return [] }
        let today = Day.today
        let start = Calendar.current.startOfDay(for: Date()).timeIntervalSince1970
        return list.filter { $0.date >= today || $0.at >= start }.prefix(8).map { $0 }
    }

    static func save(flight: String, date: String, leg: Leg, last: Leg?) {
        let st = leg.status2
        let tone: String
        switch st.tone { case .ok: tone = "ok"; case .warn: tone = "warn"; case .bad: tone = "bad"; case .info: tone = "info"; case .muted: tone = "muted" }
        let item = Item(flight: flight, date: date, dep: leg.dep, arr: (last ?? leg).arr, time: leg.depBest ?? leg.depScheduled,
                        gate: leg.gates?.depGate, label: st.label, tone: tone, at: Date().timeIntervalSince1970)
        let list = [item] + load().filter { $0.key != item.key }
        if let d = try? JSONEncoder().encode(Array(list.prefix(8))) { UserDefaults.standard.set(d, forKey: key) }
    }

    static func color(_ tone: String?) -> Color {
        switch tone { case "ok": return Theme.ok; case "warn": return Theme.warn; case "bad": return Theme.bad; case "info": return .accentColor; default: return Theme.ink2 }
    }
}

/// Routes searches made on this iPhone, newest first (the mock-up's "Recent" list). Kept on the phone only.
enum RecentRoutes {
    struct Item: Codable {
        var from: String
        var to: String
        var stops: Int
        var date: String
        var key: String { "\(from)-\(to)" }
    }
    private static let store = "wp.recentRoutes"

    static func load() -> [Item] {
        guard let d = UserDefaults.standard.data(forKey: store),
              let list = try? JSONDecoder().decode([Item].self, from: d) else { return [] }
        return list
    }

    static func save(from: String, to: String, stops: Int, date: String) {
        var list = load().filter { !($0.from == from && $0.to == to) }
        list.insert(Item(from: from, to: to, stops: stops, date: date), at: 0)
        if let d = try? JSONEncoder().encode(Array(list.prefix(5))) { UserDefaults.standard.set(d, forKey: store) }
    }
}

/// A flight's live report kept with the flight it belongs to (Dec 2026, round 4): a view that moves on to another
/// flight (the next one on Home, the dock's flight bar) never shows the last one's gate or times while the new
/// report is on its way.
struct KeyedLeg: Equatable {
    let id: String
    let leg: Leg
    /// The report when it belongs to this flight, else nothing.
    func of(_ s: Segment) -> Leg? { id == s.ref.id ? leg : nil }
}

extension FlightCache {
    /// The live report Home shows for a flight: in its live window the 5-minute memory, else one lookup (shared with
    /// any other view asking at the same moment); otherwise, or when the lookup fails, the last report this session.
    /// The window ends 2 hours after the timetable's landing, so a flight delayed longer keeps its last report (still
    /// in the air) instead of going back to the timetable (landed). lookup: false only reads what's already here
    /// (after a report came in for it: .wpFlightCached).
    static func live(_ s: Segment, lookup: Bool = true) async -> KeyedLeg? {
        var l: Leg?
        if lookup, s.inLiveWindow { l = try? await shared.leg(s.ref) }
        if l == nil { l = await shared.peek(s.ref) }
        return l.map { KeyedLeg(id: s.ref.id, leg: $0) }
    }
}

/// The website's flight bar above the Departure dock: from 24 h before the next first-choice flight until it lands,
/// "DL1234 · ATL → LAX", "Boards 5:20 PM · Gate B12" (or "Lands …" in the air) and a countdown ring. Tap opens the
/// flight. Times and the gate come from the same 5-minute FlightCache Home uses, only inside the live window: a delay
/// moves the countdown, and "Lands" shows only once the flight has really left (it went by the timetable).
struct DockFlightBar: View {
    let seg: Segment
    let onOpen: () -> Void
    @State private var live: KeyedLeg?

    var body: some View {
        let leg = live?.of(seg)
        TimelineView(.periodic(from: .now, by: 15)) { ctx in
            let now = ctx.date.timeIntervalSince1970 * 1000
            // Live times include a delay; the timetable's otherwise.
            let dep = leg?.depAbs ?? seg.depAbs ?? 0
            let arr = leg?.arrAbs ?? seg.arrAbs ?? dep
            let cancelled = (leg?.status ?? "").lowercased().hasPrefix("cancel")
            let flying = now >= dep && !cancelled
            let target = flying ? arr : dep
            let mins = max(0, Int((target - now) / 60000))
            // The ring drains: the time left of the last 24 hours before take-off, then of the flight itself.
            let span = flying ? max(1, arr - dep) : 24 * 3600 * 1000
            let left = cancelled ? 0 : min(1, max(0, (target - now) / span))
            let lead = boardingLead(leg?.aircraft?.type ?? leg?.aircraft?.name ?? seg.aircraft)
            // Amber from 15 minutes before boarding until take-off.
            let boardAt = dep - Double(lead) * 60000
            let soon = !flying && !cancelled && now >= boardAt - 15 * 60000
            let text = line(leg: leg, flying: flying, cancelled: cancelled, lead: lead)
            Button(action: onOpen) {
                HStack(spacing: 12) {
                    Image(systemName: "airplane").font(.system(size: 14, weight: .bold)).foregroundStyle(.white)
                        .frame(width: 32, height: 32).background(Color.accentColor, in: .circle)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(seg.flight) · \(seg.dep) → \(seg.arr)").font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.85)
                        Text(text).font(.caption).foregroundStyle(cancelled ? Theme.bad : Theme.ink2).lineLimit(1).minimumScaleFactor(0.85)
                    }
                    Spacer(minLength: 6)
                    ZStack {
                        Circle().stroke(Theme.line, lineWidth: 3)
                        Circle().trim(from: 0, to: left).stroke(soon ? Theme.warn : Color.accentColor, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                            // Each 15-second tick eases in, then the screen rests. (It used to drain over the whole 15
                            // seconds, so the dock was animating nonstop on travel day, keeping the screen at its
                            // fastest refresh rate for a movement too small to see.)
                            .animation(.easeOut(duration: 0.6), value: left)
                            .animation(.easeInOut(duration: 0.6), value: soon)
                        // "1h" over "58m" while there are hours and minutes to say, like the website's ring.
                        Text(cancelled ? "—" : mins < 60 ? "\(mins)m" : mins < 600 && mins % 60 > 0 ? "\(mins / 60)h\n\(mins % 60)m" : "\(mins / 60)h")
                            .font(.system(size: mins >= 60 && mins < 600 && mins % 60 > 0 ? 9.5 : 11, weight: .bold)).monospacedDigit()
                            .multilineTextAlignment(.center).lineSpacing(-1.5)
                            .foregroundStyle(soon ? Theme.warn : Color.primary)
                            .contentTransition(.numericText(countsDown: true))
                            .animation(.wpSpring, value: mins)
                    }
                    .frame(width: 36, height: 36)
                }
                .padding(.horizontal, 12).padding(.vertical, 9)
                .background(Theme.card, in: .rect(cornerRadius: 18))
                .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Theme.line))
                .shadow(color: .black.opacity(0.14), radius: 12, y: 5)
                .contentShape(.rect)
            }
            .buttonStyle(PressStyle(scale: 0.97))
            .accessibilityLabel("Next flight \(seg.flight), \(text)")
        }
        .frame(maxWidth: 440)
        .padding(.horizontal, 12)
        .task(id: seg) {
            let k = await FlightCache.live(seg)
            if k != live { live = k }
        }
        // A newer report for this flight (Home's rows look again every 5 minutes): follow it, no lookup here.
        .onReceive(NotificationCenter.default.publisher(for: .wpFlightCached)) { n in
            guard (n.object as? String) == "\(seg.flight)|\(seg.date)" else { return }
            Task { if let k = await FlightCache.live(seg, lookup: false), k != live { live = k } }
        }
    }

    private func line(leg: Leg?, flying: Bool, cancelled: Bool, lead: Int) -> String {
        if cancelled { return "Cancelled" }
        var parts: [String] = []
        if flying {
            if let t = leg?.arrBest ?? seg.arrTime { parts.append("Lands \(Clock.show(t))") } else { parts.append("In the air") }
        } else if let t = leg?.depBest ?? seg.time, let b = boardsTime(t, lead) {
            parts.append("Boards \(b)")
        }
        if !flying, let gate = leg?.gates?.depGate, !gate.isEmpty { parts.append("Gate \(gate)") }
        return parts.joined(separator: " · ")
    }
}

import SwiftUI
import CoreLocation
import UniformTypeIdentifiers

/// The website's extra Flights and Routes views, built natively so they open in place under the switch
/// (no separate web window): Departures / Arrivals boards, My flights, Where can I go? (Anywhere),
/// Shared loads and Cost. Same server calls and rules as the website.

// MARK: - small shared bits

private func fieldLabel(_ s: String) -> some View {
    Text(s).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
}

/// A 3-letter code box (airports) or 2-letter box (airlines), upper case, letters only.
private struct CodeBox: View {
    let title: String
    @Binding var text: String
    var placeholder = "ATL"
    var length = 3
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            fieldLabel(title)
            TextField(placeholder, text: $text)
                .textInputAutocapitalization(.characters).autocorrectionDisabled()
                .font(.title3.weight(.semibold))
                .onChange(of: text) { _, v in
                    let c = String(v.uppercased().filter { $0.isLetter || $0.isNumber }.prefix(length))
                    if c != v { text = c }
                }
                .fieldBox()
        }
    }
}

private struct PrimaryButton: View {
    let title: String
    var busy = false
    var disabled = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Group { if busy { ProgressView() } else { Text(title).font(.headline) } }
                .frame(maxWidth: .infinity).frame(height: 30)
        }
        .buttonStyle(.wpProminent)
        .disabled(busy || disabled)
    }
}

private struct Chip: View {
    let title: String
    let on: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title).font(.subheadline.weight(.semibold))
                .padding(.horizontal, 14).frame(height: 36)
                .foregroundStyle(on ? Color.white : Color.primary)
                .background(on ? Color.accentColor : Color.secondary.opacity(0.1), in: .capsule)
        }
        .buttonStyle(PressStyle(scale: 0.95))
    }
}

private func rowCard<V: View>(@ViewBuilder _ v: () -> V) -> some View {
    v().padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: .rect(cornerRadius: 20))
        .shadow(color: Theme.shadow, radius: 10, y: 4)
}

private let hhmm: DateFormatter = {
    let f = DateFormatter(); f.dateFormat = "HH:mm"; f.locale = Locale(identifier: "en_US_POSIX"); return f
}()

private func fmtMin(_ m: Double?) -> String {
    guard let m, m > 0 else { return "" }
    return Clock.span(m)
}

func milesBetween(_ a: Airport, _ b: Airport) -> Int {
    let r = { (d: Double) in d * .pi / 180 }
    let la1 = a.coordinate.latitude, la2 = b.coordinate.latitude
    let h = pow(sin(r(la2 - la1) / 2), 2) + cos(r(la1)) * cos(r(la2)) * pow(sin(r(b.coordinate.longitude - a.coordinate.longitude) / 2), 2)
    return Int((2 * 3958.8 * asin(sqrt(h))).rounded())
}

private func countryName(_ cc: String) -> String {
    Locale.current.localizedString(forRegionCode: cc) ?? cc
}

// MARK: - Departures / Arrivals board (GET /api/departures | /api/arrivals)

struct BoardLive: Decodable, Hashable {
    let status, gate, estimated, actual, baggage: String?
    let delayed: Double?
    enum CodingKeys: String, CodingKey { case status, gate, estimated, actual, baggage, delayed }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        status = c.str(.status); gate = c.str(.gate); estimated = c.str(.estimated)
        actual = c.str(.actual); baggage = c.str(.baggage); delayed = c.num(.delayed)
    }
}

struct BoardFlight: Decodable, Hashable {
    let flight, airline, dep, arr, depTime, arrTime: String
    let depDate, arrDate, aircraft, depTerminal, arrTerminal, codeshareOf: String?
    let depAbs, arrAbs, duration, arrDays, depDays: Double?
    let arrUtc: Bool
    let live: BoardLive?
    enum CodingKeys: String, CodingKey {
        case flight, airline, dep, arr, depTime, arrTime, depDate, arrDate, aircraft, depTerminal, arrTerminal, codeshareOf
        case depAbs, arrAbs, duration, arrDays, depDays, arrUtc, live
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard let f = c.str(.flight) else { throw DecodingError.dataCorruptedError(forKey: .flight, in: c, debugDescription: "flight") }
        flight = f
        airline = c.str(.airline) ?? String(f.prefix(2))
        dep = c.str(.dep) ?? ""; arr = c.str(.arr) ?? ""
        depTime = c.str(.depTime) ?? ""; arrTime = c.str(.arrTime) ?? ""
        depDate = c.str(.depDate); arrDate = c.str(.arrDate); aircraft = c.str(.aircraft)
        depTerminal = c.str(.depTerminal); arrTerminal = c.str(.arrTerminal); codeshareOf = c.str(.codeshareOf)
        depAbs = c.num(.depAbs); arrAbs = c.num(.arrAbs); duration = c.num(.duration)
        arrDays = c.num(.arrDays); depDays = c.num(.depDays)
        arrUtc = c.bool(.arrUtc)
        live = try? c.decodeIfPresent(BoardLive.self, forKey: .live)
    }
}

struct BoardReply: Decodable {
    let flights: [BoardFlight]
    let provider: String?
    let live, truncated, freeCap: Bool
    let quotaNotice: String?
    enum CodingKeys: String, CodingKey { case flights, provider, live, truncated, freeCap, quotaNotice }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        flights = ((try? c.decode([Lossy<BoardFlight>].self, forKey: .flights)) ?? []).compactMap(\.value)
        provider = c.str(.provider); quotaNotice = c.str(.quotaNotice)
        live = c.bool(.live); truncated = c.bool(.truncated); freeCap = c.bool(.freeCap)
    }
}

/// Same rules as the website's boardStatus.
private func boardStatus(_ f: BoardFlight, arriving: Bool) -> FlightStatus {
    let lv = f.live
    let s = (lv?.status ?? "").lowercased()
    let d = Int(lv?.delayed ?? 0)
    let late: FlightStatus.Tone = d >= 60 ? .bad : d >= 15 ? .warn : .ok
    if s.hasPrefix("cancel") { return .init(label: "Cancelled", tone: .bad) }
    if s == "diverted" { return .init(label: "Diverted", tone: .bad) }
    if let a = lv?.actual {
        let word = arriving ? "Landed" : "Departed"
        return d >= 15 ? .init(label: "\(word) \(Clock.show(a)) · \(Clock.span(d)) late", tone: late) : .init(label: "\(word) \(Clock.show(a))", tone: .ok)
    }
    if s == "landed" { return .init(label: "Landed", tone: .ok) }
    if s == "active" { return d >= 15 ? .init(label: "In the air · \(Clock.span(d)) late", tone: late) : .init(label: "In the air", tone: .info) }
    let sched = arriving ? f.arrTime : f.depTime
    if let e = lv?.estimated, let m1 = minutes(e), let m2 = minutes(sched) {
        var diff = m1 - m2
        if diff < -720 { diff += 1440 }
        if diff > 720 { diff -= 1440 }
        if diff >= 15 { return .init(label: "Delayed \(Clock.span(diff))", tone: diff >= 60 ? .bad : .warn) }
        if diff <= -5 { return .init(label: "\(Clock.span(-diff)) early", tone: .ok) }
    }
    if d >= 15 { return .init(label: "Delayed \(Clock.span(d))", tone: late) }
    if let abs = arriving ? f.arrAbs : f.depAbs, abs - Date().timeIntervalSince1970 * 1000 < 3 * 3600e3 {
        return .init(label: "On time", tone: .ok)
    }
    return .init(label: "Scheduled", tone: .muted)
}

struct BoardView: View {
    let arriving: Bool
    /// Opened from Flights' first page: today's board at home comes up by itself.
    var start = false
    let open: (FlightRef) -> Void
    @AppStorage("wp.homeAirport") private var homeCode = ""
    @AppStorage("wp.homeAirline") private var homeAirline = ""
    @State private var airport = ""
    @State private var airline = ""
    @State private var date = Date()
    @State private var window = 0
    @State private var useAfter = false
    @State private var after = Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: Date()) ?? Date()
    @State private var useBefore = false
    @State private var before = Calendar.current.date(bySettingHour: 18, minute: 0, second: 0, of: Date()) ?? Date()
    @State private var filter = ""
    @State private var reply: BoardReply?
    @State private var asked: (airport: String, airline: String, date: String)?
    @State private var busy = false
    @State private var error: String?
    @State private var showEarlier = false
    @State private var byDest = false

    private static let windows: [(String, String, String)] = [
        ("All day", "", ""), ("Morning", "05:00", "11:59"), ("Afternoon", "12:00", "16:59"),
        ("Evening", "17:00", "20:59"), ("Night", "21:00", "04:59"),
    ]
    private var word: String { arriving ? "arrival" : "departure" }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Panel(title: arriving ? "Arrivals" : "Departures") {
                HStack(spacing: 10) {
                    CodeBox(title: "Airport", text: $airport)
                    CodeBox(title: "Airline (blank = all)", text: $airline, placeholder: "DL", length: 2)
                }
                WPDateBox(title: "Date", date: $date)
                fieldLabel(arriving ? "Arrival time" : "Departure time")
                FlowLayout(spacing: 6) {
                    Group {
                        ForEach(Self.windows.indices, id: \.self) { i in
                            Chip(title: Self.windows[i].0, on: window == i && !useAfter && !useBefore) {
                                window = i; useAfter = false; useBefore = false
                            }
                        }
                    }
                }
                Toggle(arriving ? "Arriving after" : "Leaving after", isOn: $useAfter.animation(.wpSpring))
                if useAfter { DatePicker("Time", selection: $after, displayedComponents: .hourAndMinute) }
                Toggle(arriving ? "Arriving before" : "Leaving before", isOn: $useBefore.animation(.wpSpring))
                if useBefore { DatePicker("Time", selection: $before, displayedComponents: .hourAndMinute) }
                Text("Times are local to the airport.").font(.footnote).foregroundStyle(.secondary)
                PrimaryButton(title: arriving ? "Show arrivals" : "Show departures", busy: busy, disabled: airport.count != 3) {
                    Task { await load() }
                }
            }
            if let error { Text(error).font(.subheadline).foregroundStyle(Theme.bad).padding(.horizontal, 4) }
            if let r = reply, let q = asked { results(r, q) }
        }
        .onAppear {
            if airport.isEmpty { airport = homeCode.isEmpty ? "ATL" : homeCode }
            if airline.isEmpty && reply == nil { airline = homeAirline.isEmpty ? "DL" : homeAirline }
        }
        .task {
            guard start && reply == nil else { return }
            // Under 10 minutes old: the copy Flights' first page was showing, without asking again.
            if !arriving, let copy = await HomeBoard.shared.load(HomeBoard.key(homeCode, homeAirline)), copy.at.timeIntervalSinceNow > -600 {
                reply = copy.reply; asked = (airport, airline, Day.iso.string(from: date))
            } else { await load() }
        }
        // Follow Settings when the home airport or usual airline changes.
        .onChange(of: homeCode) { _, c in if c.count == 3 { airport = c } }
        .onChange(of: homeAirline) { _, a in if !a.isEmpty { airline = a } }
    }

    private var range: (String, String) {
        if useAfter || useBefore {
            return (useAfter ? hhmm.string(from: after) : "", useBefore ? hhmm.string(from: before) : "")
        }
        return (Self.windows[window].1, Self.windows[window].2)
    }

    private func load() async {
        hideKeyboard()
        busy = true; error = nil
        defer { busy = false }
        Usage.track(arriving ? "board:arr" : "board:dep")
        let (a, b) = range
        let iso = Day.iso.string(from: date)
        var q = ["airport": airport, "airline": airline, "date": iso]
        if !a.isEmpty { q["after"] = a }
        if !b.isEmpty { q["before"] = b }
        // Today's whole board at home: kept for Flights' first page ("Leaving Atlanta next").
        let mine = !arriving && a.isEmpty && b.isEmpty && iso == Day.today && airport == homeCode.uppercased()
            && airline == HomeBoard.airline(homeAirline)
        let key = HomeBoard.key(homeCode, homeAirline)
        do {
            let data = try await API.shared.getData(arriving ? "api/arrivals" : "api/departures", q)
            guard let r = try? JSONDecoder().decode(BoardReply.self, from: data) else {
                throw APIError(message: "Waypoint sent something the app didn't understand. Try again, or update the app.", status: 200)
            }
            withAnimation(.wpSpring) { reply = r; asked = (airport, airline, iso); showEarlier = false }
            if let n = r.quotaNotice { error = n }
            if mine && r.quotaNotice == nil { await HomeBoard.shared.save(data, r, key: key) }
        } catch {
            // No connection: today's board at home as this iPhone last saw it, saying how old it is.
            if mine, let old = await HomeBoard.shared.load(key) {
                withAnimation(.wpSpring) { reply = old.reply; asked = (airport, airline, iso) }
                self.error = "\(error.localizedDescription) This is the board as this iPhone saw it \(Clock.ago(old.at.timeIntervalSince1970 * 1000))."
            } else { self.error = error.localizedDescription }
        }
    }

    private func timeOf(_ f: BoardFlight) -> String { arriving ? f.arrTime : f.depTime }
    private func otherOf(_ f: BoardFlight) -> String { arriving ? f.dep : f.arr }
    private func dayOf(_ f: BoardFlight, _ d: String) -> String {
        let v = (arriving ? f.arrDate : f.depDate) ?? ""
        return v.isEmpty ? d : v
    }
    private func isPast(_ f: BoardFlight) -> Bool {
        guard let abs = arriving ? f.arrAbs : f.depAbs else { return false }
        let t = abs + (f.live?.delayed ?? 0) * 60000
        return t < Date().timeIntervalSince1970 * 1000 - 15 * 60e3
    }

    private func rows(_ r: BoardReply, _ day: String) -> [BoardFlight] {
        let f = filter.trimmingCharacters(in: .whitespaces).uppercased().replacingOccurrences(of: " ", with: "")
        var seen = Set<String>()
        return r.flights
            .filter { dayOf($0, day) >= day }
            .filter { seen.insert("\($0.flight)|\(dayOf($0, day))|\(timeOf($0))").inserted }
            .filter { !timeOf($0).isEmpty && (f.isEmpty || otherOf($0).contains(f) || $0.flight.contains(f)) }
            .sorted { (dayOf($0, day) + timeOf($0), $0.flight) < (dayOf($1, day) + timeOf($1), $1.flight) }
    }

    @ViewBuilder private func results(_ r: BoardReply, _ q: (airport: String, airline: String, date: String)) -> some View {
        let all = rows(r, q.date)
        let past = all.filter(isPast).count
        let hide = !showEarlier && past > 0 && past < all.count
        let shown = hide ? all.filter { !isPast($0) } : all
        VStack(alignment: .leading, spacing: 4) {
            Text("\(q.airline.isEmpty ? "All airlines" : q.airline) \(arriving ? "into" : "from") \(q.airport)").font(.title3.weight(.bold))
            Text("\(Day.label(q.date)) · \(r.flights.count) scheduled \(word)\(r.flights.count == 1 ? "" : "s")\(r.live ? ", with live status for today" : "")")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 4)
        if r.freeCap || r.truncated {
            Text("The free flight data only returned part of this airport's list, so some \(word)s are missing.")
                .font(.footnote).foregroundStyle(Theme.warn).padding(.horizontal, 4)
        }
        if !r.flights.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                fieldLabel("Filter by \(arriving ? "origin" : "destination") or flight")
                TextField("e.g. LAX or DL1234", text: $filter)
                    .textInputAutocapitalization(.characters).autocorrectionDisabled().fieldBox()
                Text("Showing \(shown.count) of \(r.flights.count).").font(.footnote).foregroundStyle(.secondary)
            }
        }
        if past > 0 && past < all.count {
            Button { withAnimation(.wpSpring) { showEarlier.toggle() } } label: {
                HStack {
                    Text(showEarlier ? "Hide the \(past) flight\(past == 1 ? "" : "s") that already \(arriving ? "landed" : "left")"
                         : "Show \(past) earlier flight\(past == 1 ? "" : "s") (already \(arriving ? "landed" : "left"))")
                    Spacer()
                    Image(systemName: showEarlier ? "chevron.up" : "chevron.down")
                }
                .font(.subheadline.weight(.semibold)).padding(.horizontal, 14).frame(height: 44)
                .background(Color.secondary.opacity(0.1), in: .capsule)
            }
            .buttonStyle(.plain)
        }
        if r.flights.isEmpty {
            Text("No \(q.airline.isEmpty ? "" : q.airline + " ")\(word)s \(arriving ? "into" : "from") \(q.airport) are scheduled \(Day.on(q.date)). Check the airport code, or leave the airline blank to see every carrier.")
                .font(.subheadline).foregroundStyle(.secondary).padding(.horizontal, 4)
        } else if shown.isEmpty {
            Text("No \(word)s match these filters.").font(.subheadline).foregroundStyle(.secondary).padding(.horizontal, 4)
        }
        if !arriving && !r.flights.isEmpty {
            ModeSwitch(items: [("time", "By time"), ("dest", "By destination")], selected: byDest ? "dest" : "time") { byDest = $0 == "dest" }
        }
        if byDest && !arriving {
            let dests = Dictionary(grouping: all) { $0.arr }
            ForEach(dests.keys.sorted { (dests[$0]?.count ?? 0, $1) > (dests[$1]?.count ?? 0, $0) }, id: \.self) { code in
                let list = (dests[code] ?? []).sorted { $0.depTime < $1.depTime }
                rowCard {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(code).font(.headline)
                            Spacer()
                            Text("\(list.count) flight\(list.count == 1 ? "" : "s")").font(.subheadline).foregroundStyle(.secondary)
                        }
                        FlowLayout(spacing: 6) {
                            Group {
                                ForEach(list, id: \.self) { f in
                                    Button { open(FlightRef(flight: f.flight, date: q.date, dep: q.airport)) } label: {
                                        VStack(spacing: 1) {
                                            Text(Clock.show(f.depTime)).font(.subheadline.weight(.bold))
                                            Text(f.flight).font(.caption2).foregroundStyle(.secondary)
                                        }
                                        .padding(.horizontal, 10).padding(.vertical, 6)
                                        .background(Color.secondary.opacity(isPast(f) ? 0.05 : 0.12), in: .rect(cornerRadius: 10))
                                        .opacity(isPast(f) ? 0.5 : 1)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }
            }
        }
        let groups = Dictionary(grouping: byDest && !arriving ? [] : shown) { "\(dayOf($0, q.date))|\(timeOf($0).prefix(2))" }
        // Flights with no time go last.
        ForEach(groups.keys.sorted { a, b in a.hasSuffix("|") != b.hasSuffix("|") ? !a.hasSuffix("|") : a < b }, id: \.self) { k in
            // "day|HH". A flight the board gives no time for has an empty hour: keep the empty parts (a plain split
            // dropped them and reading the hour crashed), and head its group "Time not given".
            let parts = k.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            let day = parts.first ?? q.date, hour = parts.count > 1 ? parts[1] : ""
            Text((day != q.date ? Day.label(day) + ", " : "") + (hour.count == 2 ? Clock.show("\(hour):00") : "Time not given"))
                .font(.caption.weight(.bold)).foregroundStyle(.secondary).padding(.leading, 4).padding(.top, 6)
            ForEach(groups[k] ?? [], id: \.self) { f in
                Button {
                    let d = arriving ? (f.depDate ?? q.date) : q.date
                    open(FlightRef(flight: f.flight, date: d, dep: arriving ? f.dep : q.airport))
                } label: { row(f, q) }
                .buttonStyle(PressStyle(scale: 0.98))
            }
        }
        if !r.flights.isEmpty {
            Text("Standby estimates are guesses from the day, time and plane size, not real loads.")
                .font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 4)
        }
    }

    private func row(_ f: BoardFlight, _ q: (airport: String, airline: String, date: String)) -> some View {
        let sched = timeOf(f)
        let best = f.live?.actual ?? f.live?.estimated
        let tone = timeColor(best: best, sched: sched, delay: f.live?.delayed)
        let gate = f.live?.gate
        let term = arriving ? f.arrTerminal : f.depTerminal
        let today = q.date == Day.today && !isPast(f) && !(f.live?.status ?? "").lowercased().hasPrefix("cancel")
        let seat = SeatFlight(flight: f.flight, date: arriving ? (f.depDate ?? q.date) : q.date, dep: arriving ? f.dep : q.airport,
                              arr: arriving ? q.airport : f.arr, time: f.depTime.isEmpty ? nil : f.depTime, aircraft: f.aircraft, depAbs: f.depAbs)
        return rowCard {
            HStack(alignment: .top, spacing: 12) {
                // "10:15 AM" only just fits 74 pt: with larger text it shrinks a little instead of putting AM/PM on a
                // line of its own.
                VStack(alignment: .leading, spacing: 2) {
                    if let best, best != sched {
                        Text(Clock.show(best)).font(.headline).foregroundStyle(tone)
                        Text(Clock.show(sched)).font(.caption).strikethrough().foregroundStyle(.secondary)
                    } else {
                        Text(Clock.show(sched)).font(.headline).foregroundStyle(best == nil ? Color.primary : tone)
                    }
                }
                .lineLimit(1).minimumScaleFactor(0.7)
                .frame(width: 74, alignment: .leading)
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        AirlineLogo(code: f.airline, size: 22)
                        if arriving { Text("from").font(.caption).foregroundStyle(.secondary) }
                        Text(otherOf(f)).font(.headline)
                    }
                    Text([f.flight, f.aircraft, f.codeshareOf.map { "operated as \($0)" }].compactMap { $0 }.joined(separator: ", "))
                        .font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                    if f.live != nil { Pill(status: boardStatus(f, arriving: arriving), small: true) }
                    // Wraps when they don't fit side by side (a small iPhone, larger text).
                    FlowLayout(spacing: 6) {
                        Group {
                            if let term { tag("Term", term) }
                            if let gate { tag("Gate", gate) } else if today { tag("Gate", "TBD") }
                            if arriving, let b = f.live?.baggage { tag("Bags", b) }
                            if !f.depTime.isEmpty { SeatTag(flight: seat, time: false).padding(.vertical, 3) }
                        }
                    }
                }
                Spacer(minLength: 0)
                VStack(alignment: .trailing, spacing: 2) {
                    if arriving {
                        Text(f.depTime.isEmpty ? "—" : "left \(Clock.show(f.depTime))").font(.subheadline)
                    } else {
                        Text(Clock.show(f.arrTime) + (f.arrUtc ? " UTC" : "") + ((f.arrDays ?? 0) > 0 ? " +\(Int(f.arrDays ?? 0))" : ""))
                            .font(.subheadline)
                    }
                    Text(fmtMin(f.duration)).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .foregroundStyle(.primary)
    }

    private func tag(_ k: String, _ v: String) -> some View {
        HStack(spacing: 3) {
            Text(k).font(.caption2).foregroundStyle(.secondary)
            Text(v).font(.caption.weight(.bold)).foregroundStyle(v == "TBD" ? Color.secondary : Color.primary)
        }
        .padding(.horizontal, 8).padding(.vertical, 3)
        .background(Color.secondary.opacity(0.12), in: .rect(cornerRadius: 7))
    }
}

// MARK: - My flights (the synced 'flown' list, same entries as the website's logbook)

/// My flights as last read, for this app run: the page is built afresh each time the switch comes back to it, and
/// it used to wait for the network every time before showing anything (Dec 2026, the user's screen recording). Now it
/// shows this at once and swaps in the fresh copy when it comes.
enum FlownMemory {
    static var list: [[String: Any]]?
    static var airports: [String: Airport] = [:]
    /// Signing out forgets it, so the next person to sign in on this iPhone never sees it.
    static func forget() { list = nil; airports = [:] }
}

struct MyFlightsView: View {
    let open: (FlightRef) -> Void
    @AppStorage("wp.homeAirline") private var homeAirline = ""
    @State private var flown: [[String: Any]] = FlownMemory.list ?? []
    @State private var loaded = FlownMemory.list != nil
    @State private var aps: [String: Airport] = FlownMemory.airports
    @State private var view = "flights"
    @State private var adding = false
    @State private var importing = false
    @State private var airline = ""
    @State private var number = ""
    @State private var date = Date()
    @State private var busy = false
    @State private var note: String?
    @State private var removing: [String: Any]?

    private func s(_ d: [String: Any], _ k: String) -> String { (d[k] as? String) ?? "" }
    private func id(_ d: [String: Any]) -> String { "\(s(d, "flight"))|\(s(d, "date"))|\(s(d, "dep"))" }
    private var sorted: [[String: Any]] { flown.sorted { s($0, "date") + s($0, "time") > s($1, "date") + s($1, "time") } }
    private func plane(_ d: [String: Any]) -> String? {
        let a = d["aircraft"] as? [String: Any]
        let n = (a?["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? (a?["type"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return n
    }
    private func miles(_ d: [String: Any]) -> Int {
        guard let a = aps[s(d, "dep")], let b = aps[s(d, "arr")] else { return 0 }
        return milesBetween(a, b)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            let countries = Set(flown.flatMap { [s($0, "dep"), s($0, "arr")] }.compactMap { aps[$0]?.country }.filter { !$0.isEmpty })
            let total = flown.reduce(0) { $0 + miles($1) }
            HStack(spacing: 10) {
                stat("\(flown.count)", "flight\(flown.count == 1 ? "" : "s")")
                stat("\(countries.count)", "countries")
                stat(total > 0 ? total.formatted() : "—", "miles flown")
            }
            if importing {
                HistoryImportPanel(flown: flown, edit: { change in
                    let ok = await edit(change)
                    if ok { await loadAirports() }
                    return ok
                }) {
                    withAnimation(.wpSpring) { importing = false }
                }
            } else if !adding {
                Button { withAnimation(.wpSpring) { importing = true } } label: {
                    Label("Import your travel history", systemImage: "square.and.arrow.down").font(.headline)
                        .frame(maxWidth: .infinity).frame(minHeight: 30)
                }
                .buttonStyle(.wp)
            }
            if adding { addPanel } else {
                Button { importing = false; adding = true } label: {
                    Label("Add a flight you took", systemImage: "plus").font(.headline)
                        .frame(maxWidth: .infinity).frame(height: 30)
                }
                .buttonStyle(.wp)
            }
            if let note { Text(note).font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 4) }
            if loaded && flown.isEmpty {
                EmptyState(icon: "airplane", title: "No flights yet",
                           text: "Import your travel history or add a flight with the buttons above, or tap \"I flew this\" on a flight screen. Your miles, places and planes add up here.")
            }
            if !flown.isEmpty {
                ModeSwitch(items: [("flights", "Flights"), ("places", "Places"), ("aircraft", "Aircraft"), ("year", "Year")], selected: view) { v in
                    view = v
                }
                VStack(alignment: .leading, spacing: 16) {
                    switch view {
                    case "places": places
                    case "aircraft": aircraft
                    case "year": yearView
                    default: ForEach(sorted.map { id($0) }, id: \.self) { k in if let d = flown.first(where: { id($0) == k }) { flightRow(d) } }
                    }
                }
                .swapIn()
                .id(view)
            }
        }
        .task { await load() }
        .wpActions(item: $removing, title: { "Remove \(s($0, "flight")) \(s($0, "dep")) → \(s($0, "arr")) on \(Day.pretty(s($0, "date"))) from My flights?" }) { r in
            [WPAction("Remove", icon: "trash", destructive: true) { Task { await remove(r) } }]
        }
        .onReceive(NotificationCenter.default.publisher(for: .wpRestored)) { n in if n.object as? String == "flown" { Task { await load() } } }
    }

    private func stat(_ v: String, _ l: String) -> some View {
        VStack(spacing: 2) {
            Text(v).font(.title2.weight(.bold)).lineLimit(1).minimumScaleFactor(0.7)
            Text(l).font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.85)
        }
        .padding(.horizontal, 12).padding(.vertical, 14)
        .frame(maxWidth: .infinity)
        .background(Theme.card, in: .rect(cornerRadius: 18))
        .shadow(color: Theme.shadow, radius: 10, y: 4)
    }

    private func flightRow(_ d: [String: Any]) -> some View {
        rowCard {
            HStack(spacing: 12) {
                AirlineLogo(code: s(d, "airline").isEmpty ? String(s(d, "flight").prefix(2)) : s(d, "airline"), size: 28)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(s(d, "flight")).font(.headline)
                        Text("\(s(d, "dep")) → \(s(d, "arr"))").font(.subheadline).foregroundStyle(.secondary)
                    }
                    Text([Day.pretty(s(d, "date")), s(d, "time").isEmpty ? nil : Clock.show(s(d, "time")), plane(d),
                          ((d["aircraft"] as? [String: Any])?["reg"] as? String).flatMap { $0.isEmpty ? nil : $0 }]
                        .compactMap { $0 }.joined(separator: " · "))
                        .font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer()
                WPMenu(s(d, "flight"), actions: {[
                    WPAction("Open flight details", icon: "airplane") { open(FlightRef(flight: s(d, "flight"), date: s(d, "date"), dep: s(d, "dep"))) },
                    WPAction("Remove", icon: "trash", destructive: true) { removing = d },
                ]}) {
                    MoreDots()
                }
            }
        }
    }

    @ViewBuilder private var places: some View {
        let byCountry = Dictionary(grouping: Set(flown.flatMap { [s($0, "dep"), s($0, "arr")] }).compactMap { aps[$0] }) { $0.country }
        ForEach(byCountry.keys.sorted { (byCountry[$0]?.count ?? 0, $1) > (byCountry[$1]?.count ?? 0, $0) }, id: \.self) { cc in
            rowCard {
                VStack(alignment: .leading, spacing: 6) {
                    Text(countryName(cc)).font(.headline)
                    Text((byCountry[cc] ?? []).map { "\($0.city) (\($0.code))" }.sorted().joined(separator: " · "))
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder private var aircraft: some View {
        let groups = Dictionary(grouping: sorted) { plane($0) ?? "Aircraft not listed" }
        ForEach(groups.keys.sorted { ((groups[$0]?.count ?? 0), $1) > ((groups[$1]?.count ?? 0), $0) }, id: \.self) { k in
            rowCard {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(k).font(.headline)
                        Spacer()
                        Text("\(groups[k]?.count ?? 0)×").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                    }
                    let tails = Set((groups[k] ?? []).compactMap { ($0["aircraft"] as? [String: Any])?["reg"] as? String }.filter { !$0.isEmpty })
                    if !tails.isEmpty {
                        Text("Tail numbers: " + tails.sorted().joined(separator: ", ")).font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    @State private var year = Calendar.current.component(.year, from: Date())

    /// The website's Year in review: miles, hours, airports, countries, longest, busiest month, favorite plane.
    @ViewBuilder private var yearView: some View {
        let years = Array(Set(flown.compactMap { Int(s($0, "date").prefix(4)) })).sorted(by: >)
        // A year with flights (the newest), like the website: on January 1 this year has none yet, and with only last
        // year's flights there was no switch to go back to them.
        let year = years.contains(self.year) ? self.year : (years.first ?? self.year)
        let list = flown.filter { s($0, "date").hasPrefix(String(year)) }
        let miles = list.reduce(0) { $0 + self.miles($1) }
        let hours = list.reduce(0.0) { $0 + ((($1["duration"] as? NSNumber)?.doubleValue) ?? Double(self.miles($1)) / 8 + 30) / 60 }
        let airports = Set(list.flatMap { [s($0, "dep"), s($0, "arr")] })
        let countries = Set(airports.compactMap { aps[$0]?.country }.filter { !$0.isEmpty })
        let longest = list.max { self.miles($0) < self.miles($1) }
        let months = Dictionary(grouping: list) { String(s($0, "date").dropFirst(5).prefix(2)) }
        let busiest = months.max { $0.value.count < $1.value.count }
        let planes = Dictionary(grouping: list.compactMap { plane($0) }) { $0 }
        let fav = planes.max { $0.value.count < $1.value.count }
        if years.count > 1 {
            WPSegmented(selection: Binding(get: { year }, set: { self.year = $0 }), items: years.map { ($0, String($0)) })
        }
        Panel(title: "\(year) in review") {
            if list.isEmpty { Text("No flights saved for \(String(year)).").foregroundStyle(.secondary) } else {
                HStack(spacing: 10) {
                    stat("\(list.count)", "flights"); stat(miles.formatted(), "miles")
                }
                HStack(spacing: 10) {
                    stat("\(Int(hours.rounded()))", "hours in the air"); stat("\(airports.count)", "airports"); stat("\(countries.count)", "countries")
                }
                if let l = longest, self.miles(l) > 0 {
                    Text("Longest: \(s(l, "flight")) \(s(l, "dep")) → \(s(l, "arr")), \(self.miles(l).formatted()) miles").font(.subheadline)
                }
                if let b = busiest, let m = Int(b.key), (1...12).contains(m) {
                    Text("Busiest month: \(Calendar.current.monthSymbols[m - 1]) (\(b.value.count) flights)").font(.subheadline)
                }
                if let f = fav { Text("Favorite plane: \(f.key) (\(f.value.count)×)").font(.subheadline) }
                ShareLink(item: "My \(String(year)) with Waypoint: \(list.count) flights, \(miles.formatted()) miles, \(airports.count) airports, \(countries.count) countries.") {
                    Label("Share", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity).frame(height: 28)
                }
                .buttonStyle(.wp)
            }
        }
    }

    @State private var manual = false
    @State private var mFrom = ""
    @State private var mTo = ""
    @State private var mPlane = ""
    @State private var mTail = ""

    private var addPanel: some View {
        Panel(title: "Add a flight you took") {
            HStack(spacing: 10) {
                CodeBox(title: "Airline", text: $airline, placeholder: "DL", length: 2).frame(width: 100)
                VStack(alignment: .leading, spacing: 4) {
                    fieldLabel("Flight number")
                    TextField("1234", text: $number).keyboardType(.numberPad).font(.title3.weight(.semibold)).fieldBox()
                }
            }
            WPDateBox(title: "Date", date: $date, range: Date(timeIntervalSince1970: 0)...Date().addingTimeInterval(86400))
            PrimaryButton(title: "Find and save", busy: busy, disabled: airline.count != 2 || number.isEmpty) { Task { await add() } }
            Button(manual ? "Hide" : "Can't find it? Add it by hand") { withAnimation(.wpSpring) { manual.toggle() } }.font(.subheadline)
            if manual {
                HStack(spacing: 8) {
                    CodeBox(title: "From", text: $mFrom)
                    CodeBox(title: "To", text: $mTo, placeholder: "LAX")
                }
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 4) { fieldLabel("Aircraft (optional)"); TextField("A321", text: $mPlane).fieldBox() }
                    VStack(alignment: .leading, spacing: 4) {
                        fieldLabel("Tail (optional)")
                        TextField("N123DN", text: $mTail).textInputAutocapitalization(.characters).autocorrectionDisabled().fieldBox()
                    }
                }
                PrimaryButton(title: "Save", disabled: mFrom.count != 3 || mTo.count != 3 || number.isEmpty) { Task { await addManual() } }
            }
            Button("Close") { adding = false }.font(.subheadline)
        }
        .onAppear { if airline.isEmpty { airline = homeAirline.isEmpty ? "DL" : homeAirline } }
    }

    private func addManual() async {
        let flight = (airline + number).uppercased()
        let iso = Day.iso.string(from: date)
        let entry: [String: Any] = ["flight": flight, "airline": airline.uppercased(), "date": iso, "dep": mFrom, "arr": mTo,
                                    "time": "", "arrTime": "", "aircraft": ["type": mPlane, "name": "", "reg": mTail.uppercased()],
                                    "added": Date().timeIntervalSince1970 * 1000]
        if flown.contains(where: { id($0) == id(entry) }) { note = "\(flight) on \(Day.pretty(iso)) is already in My flights."; return }
        guard await edit({ list in if !list.contains(where: { id($0) == id(entry) }) { list.append(entry) } }) else { return }
        await loadAirports()
        Usage.track("log:add"); Haptic.success()
        note = "Saved \(flight) \(mFrom) → \(mTo) to My flights."
        number = ""; mFrom = ""; mTo = ""; mPlane = ""; mTail = ""; manual = false; adding = false
    }

    // MARK: data

    private func load() async {
        if let raw = try? await API.shared.json("api/sync", ["have": ""]),
           let v = SyncEdit.items(raw, "flown") {
            // Only a real change: the same list again would redraw the page.
            if !NSArray(array: v).isEqual(to: flown) { flown = v }
            FlownMemory.list = v
        }
        if !loaded { loaded = true }
        await loadAirports()
    }

    private func loadAirports() async {
        var map: [String: Airport] = [:]
        for code in Set(flown.flatMap { [s($0, "dep"), s($0, "arr")] }) where !code.isEmpty {
            if let a = await Airports.shared.get(code) { map[code] = a }
        }
        if map != aps { aps = map }
        FlownMemory.airports = map
    }

    /// Changes the list on the page at once and in the account's newest copy (SyncEdit.change); when that can't be
    /// saved, the page goes back to what it was and says why.
    private func edit(_ change: @escaping (inout [[String: Any]]) -> Void) async -> Bool {
        let before = flown
        change(&flown)
        FlownMemory.list = flown
        do {
            let v = try await SyncEdit.change("flown", change)
            if !NSArray(array: v).isEqual(to: flown) { flown = v }
            FlownMemory.list = flown
            return true
        } catch {
            flown = before
            FlownMemory.list = flown
            note = error.localizedDescription
            return false
        }
    }

    private func remove(_ r: [String: Any]) async {
        let k = id(r), name = s(r, "flight")
        Haptic.removed()
        var was: [[String: Any]] = []
        guard await edit({ list in was = list; list.removeAll { id($0) == k } }) else { return }
        Toast.shared.removed("Removed \(name) from My flights.", back: "\(name) is back in My flights.", "flown", was: was, left: flown) { id($0) }
    }

    /// Same entry as the website's flownFromLeg (aircraft and tail kept).
    private func add() async {
        hideKeyboard()
        busy = true; note = nil
        defer { busy = false }
        let flight = (airline + number).uppercased()
        let iso = Day.iso.string(from: date)
        do {
            guard let e = try await FlightCache.shared.reply(FlightRef(flight: flight, date: iso)).allLegs.first else {
                note = "Couldn't find \(flight) on \(Day.pretty(iso))."; return
            }
            let ac = e.aircraft
            var entry: [String: Any] = [
                "flight": flight, "airline": e.airline.isEmpty ? String(flight.prefix(2)) : e.airline,
                "date": e.times?.schedDep?.date ?? iso, "dep": e.dep, "arr": e.arr,
                "time": e.airlineSchedule?.schedDep ?? e.times?.schedDep?.time ?? "",
                "arrTime": e.airlineSchedule?.schedArr ?? e.times?.schedArr?.time ?? "",
                "aircraft": ["type": ac?.type ?? "", "name": ac?.name ?? "", "reg": ac?.reg ?? "", "engine": ac?.engine ?? ""],
                "added": Date().timeIntervalSince1970 * 1000,
            ]
            if let d = e.duration { entry["duration"] = d }
            if flown.contains(where: { id($0) == id(entry) }) { note = "\(flight) on \(Day.pretty(iso)) is already in My flights."; return }
            let new = entry
            guard await edit({ list in if !list.contains(where: { id($0) == id(new) }) { list.append(new) } }) else { return }
            await loadAirports()
            Usage.track("log:add")
            Haptic.success()
            note = "Saved \(flight) \(e.dep) → \(e.arr) to My flights."
            number = ""; adding = false
        } catch { note = error.localizedDescription }
    }
}

// MARK: - Import travel history (My flights)

/// "Import your travel history" in My flights (the website's HistoryImport): the download from the employee travel site
/// (a web page saved as .xls), a CSV, or the travel history page printed and saved as a PDF, read on this iPhone by
/// TravelHistory (PDFs with PDFKit: TravelHistoryPDF.swift). The Files picker hands over a copy (FilePicker.swift), which
/// is deleted once read. "Whose flights?" opens the names in the file in place (tick one or more, or Everyone); each
/// flight is saved once, with only its number, date and route. The places those flights went to go on My map too (the
/// synced 'visited' list; TravelHistory.places picks them), and Undo takes them off again.
private struct HistoryImportPanel: View {
    let flown: [[String: Any]]
    /// Saves My flights and looks up any new airports (MyFlightsView's save + loadAirports).
    let edit: (@escaping (inout [[String: Any]]) -> Void) async -> Bool
    let close: () -> Void
    @AppStorage("wp.homeAirline") private var homeAirline = ""
    @AppStorage("wp.homeAirport") private var homeCode = ""
    @State private var file: TravelHistory.File?
    @State private var people: [TravelHistory.Group] = []
    @State private var picked: Set<String> = []
    @State private var listOpen = false
    @State private var reading = false
    @State private var saving = false
    @State private var problem: String?
    @State private var done: Done?
    /// The places on My map now (nil until read from the account).
    @State private var onMap: Set<String>?
    /// The file's airports, for the places' names and positions.
    @State private var airports: [String: Airport] = [:]

    private struct Done {
        let ids: Set<String>
        let count: Int
        /// The places this import put on My map.
        let places: [String]
    }
    private struct Plan {
        var fresh: [TravelHistory.Row] = []
        var already = 0
        var upcoming = 0
        /// New places for My map, from every flight taken in the file (also those already in My flights, so importing
        /// the same file again fills in the map).
        var places: [String] = []
    }

    private static func placesCount(_ n: Int) -> String { "\(n) place\(n == 1 ? "" : "s")" }

    private func placesLine(_ codes: [String]) -> String {
        TravelHistory.placesLine(codes) { airports[$0]?.city }
    }

    /// Under the new flights: "It also puts 34 places on My map: Boston, London, Paris and 31 more."
    private func alsoLine(_ codes: [String]) -> String {
        "It also puts \(Self.placesCount(codes.count)) on My map: \(placesLine(codes))."
    }

    /// When every flight is already in My flights: "34 places from them aren't on My map yet: …"
    private func notOnMapLine(_ codes: [String]) -> String {
        let n = codes.count
        let lead = n == 1 ? "One place" : "\(n) places"
        return "\(lead) from them \(n == 1 ? "isn't" : "aren't") on My map yet: \(placesLine(codes))."
    }

    private func countsLine(_ d: Done) -> String {
        if d.places.isEmpty { return "Your miles, places and planes now count them." }
        let verb = d.places.count == 1 ? "is" : "are"
        return "Your miles, places and planes now count them, and \(Self.placesCount(d.places.count)) \(verb) new on My map."
    }

    private static func key(_ d: [String: Any]) -> String {
        "\((d["flight"] as? String) ?? "")|\((d["date"] as? String) ?? "")|\((d["dep"] as? String) ?? "")"
    }

    /// What adding would do for the names ticked: new flights (each once, newest first), how many are already in
    /// My flights, how many are still to come (left out: My flights is for flights taken), and the places not yet on
    /// My map (only ones with a known position).
    private var plan: Plan {
        guard let file else { return Plan() }
        let today = Day.today
        let have = Set(flown.map(Self.key))
        var p = Plan()
        var ids = Set<String>()
        var already = Set<String>()
        var past: [TravelHistory.Row] = []
        for r in file.rows where picked.contains(r.who) {
            if r.date > today { p.upcoming += 1; continue }
            past.append(r)
            if have.contains(r.key) { already.insert(r.key) }
            else if ids.insert(r.key).inserted { p.fresh.append(r) }
        }
        p.already = already.count
        p.fresh.sort { $0.date > $1.date }
        if let onMap {
            p.places = TravelHistory.places(past, home: homeCode.uppercased())
                .filter { !onMap.contains($0) && airports[$0] != nil }
        }
        return p
    }

    var body: some View {
        let p = plan
        ScrollViewReader { proxy in
            Panel(title: "Import travel history") {
                Text("On your employee travel site, open your travel history and download it (the Excel file), or print it and save it as a PDF. Then choose that file here and pick whose flights to add.")
                    .font(.subheadline).foregroundStyle(.secondary)
                Button {
                    FilePicker.pick([.data]) { url in if let url { read(url) } }
                } label: {
                    Group {
                        if reading {
                            HStack(spacing: 8) { ProgressView(); Text("Reading the file…") }
                        } else {
                            Label(file == nil ? "Choose the file" : "Choose a different file", systemImage: "doc")
                        }
                    }
                    .font(.headline).frame(maxWidth: .infinity).frame(minHeight: 30)
                }
                .buttonStyle(.wp)
                .disabled(reading)
                if let file {
                    Text(fileLine(file)).font(.footnote).foregroundStyle(.secondary)
                }
                if let problem {
                    Text(problem).font(.footnote).foregroundStyle(Theme.bad)
                }
                if file != nil && done == nil {
                    VStack(alignment: .leading, spacing: 6) {
                        fieldLabel("Whose flights?")
                        namePicker(proxy)
                    }
                    if p.fresh.isEmpty {
                        Text(nothingLine(p)).font(.subheadline).foregroundStyle(.secondary)
                        if !p.places.isEmpty {
                            Text(notOnMapLine(p.places)).font(.subheadline).foregroundStyle(.secondary)
                            PrimaryButton(title: "Add \(Self.placesCount(p.places.count)) to My map", busy: saving) {
                                Task { await add(p) }
                            }
                        }
                    } else {
                        Text(previewLine(p)).font(.subheadline).foregroundStyle(.secondary)
                        preview(p.fresh)
                        if !p.places.isEmpty {
                            Text(alsoLine(p.places)).font(.subheadline).foregroundStyle(.secondary)
                        }
                        PrimaryButton(title: "Add \(p.fresh.count) flight\(p.fresh.count == 1 ? "" : "s") to My flights", busy: saving) {
                            Task { await add(p) }
                        }
                    }
                }
                if let done {
                    VStack(alignment: .leading, spacing: 2) {
                        if done.count > 0 {
                            Text("Added \(done.count) flight\(done.count == 1 ? "" : "s").").font(.subheadline.weight(.semibold))
                            Text(countsLine(done)).font(.subheadline).foregroundStyle(.secondary)
                        } else {
                            Text("Added \(Self.placesCount(done.places.count)) to My map.").font(.subheadline.weight(.semibold))
                        }
                    }
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) { undoButton(done); otherNamesButton }
                        VStack(spacing: 10) { undoButton(done); otherNamesButton }
                    }
                }
                Text("The file is read on this iPhone and isn't uploaded. Only each flight's number, date and route are saved: no names, pass rider or ticket numbers.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Close", action: close).font(.subheadline)
            }
        }
    }

    /// "Whose flights?": a box with the choice so far; tapping it opens the names in place (not floating over the page),
    /// each with a tick and its number of flights, plus Everyone.
    @ViewBuilder private func namePicker(_ proxy: ScrollViewProxy) -> some View {
        let chosen = people.filter { picked.contains($0.who) }
        let everyone = people.count > 1 && chosen.count == people.count
        let summary = chosen.isEmpty ? "Choose one or more names"
            : everyone ? "Everyone (\(people.count) people)"
            : chosen.count == 1 ? chosen[0].label : "\(chosen[0].label) + \(chosen.count - 1) more"
        Button {
            let opening = !listOpen
            Haptic.select()
            withAnimation(.wpSpring) { listOpen = opening }
            if opening {
                // The whole list in view: the page scrolls just enough to show the last name.
                Task {
                    try? await Task.sleep(for: .milliseconds(150))
                    withAnimation(.wpSpring) { proxy.scrollTo("whoList") }
                }
            }
        } label: {
            HStack(spacing: 10) {
                Text(summary).font(.body.weight(.semibold)).foregroundStyle(Color.primary).multilineTextAlignment(.leading)
                Spacer(minLength: 8)
                Image(systemName: "chevron.down").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                    .rotationEffect(.degrees(listOpen ? 180 : 0))
            }
            .padding(.horizontal, 14).padding(.vertical, 12)
            .frame(minHeight: 50)
            .background(Color.secondary.opacity(0.1), in: .rect(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(listOpen ? Color.accentColor : Color.clear, lineWidth: 1.5))
            .contentShape(.rect(cornerRadius: 16))
        }
        .buttonStyle(PressStyle(scale: 0.98))
        .accessibilityLabel("Whose flights: \(summary)")
        .accessibilityHint(Text(listOpen ? "Hides the names" : "Shows the names in the file"))
        if listOpen {
            let total = people.reduce(0) { $0 + $1.rows.count }
            VStack(spacing: 0) {
                if people.count > 1 {
                    nameRow("Everyone", count: total, on: everyone) {
                        picked = everyone ? [] : Set(people.map(\.who))
                    }
                    Divider().padding(.horizontal, 10)
                }
                ForEach(people) { g in
                    nameRow(g.label, count: g.rows.count, on: picked.contains(g.who)) { toggle(g.who) }
                }
            }
            .padding(6)
            .background(Color.secondary.opacity(0.06), in: .rect(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Theme.line, lineWidth: 1))
            .id("whoList")
            .transition(.opacity)
        }
    }

    /// Tick or untick one name.
    private func toggle(_ who: String) {
        if picked.remove(who) == nil { picked.insert(who) }
    }

    private func nameRow(_ title: String, count: Int, on: Bool, action: @escaping () -> Void) -> some View {
        Button {
            Haptic.select()
            action()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: on ? "checkmark.circle.fill" : "circle")
                    .font(.title3).foregroundStyle(on ? Color.accentColor : Color.secondary)
                Text(title).font(.body.weight(.semibold)).foregroundStyle(Color.primary).multilineTextAlignment(.leading)
                Spacer(minLength: 8)
                Text("\(count) flight\(count == 1 ? "" : "s")").font(.subheadline).foregroundStyle(.secondary).fixedSize()
            }
            .padding(.horizontal, 10).padding(.vertical, 11)
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle(scale: 0.98))
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    /// The first five new flights, newest first.
    private func preview(_ rows: [TravelHistory.Row]) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(rows.prefix(5).enumerated()), id: \.element.key) { i, r in
                if i > 0 { Divider() }
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(r.flight).font(.subheadline.weight(.bold)).fixedSize()
                    Text("\(r.dep) → \(r.arr)").font(.subheadline).foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Text(Self.day(r.date)).font(.footnote).foregroundStyle(.secondary).fixedSize()
                }
                .padding(.vertical, 8)
            }
            if rows.count > 5 {
                Divider()
                Text("and \(rows.count - 5) more").font(.footnote).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 8)
            }
        }
    }

    private func undoButton(_ d: Done) -> some View {
        Button { Task { await undo(d) } } label: {
            Text("Undo").font(.headline).frame(maxWidth: .infinity).frame(minHeight: 30)
        }
        .buttonStyle(.wp)
    }

    private var otherNamesButton: some View {
        Button { withAnimation(.wpSpring) { done = nil } } label: {
            Text("Other names").font(.headline).frame(maxWidth: .infinity).frame(minHeight: 30)
        }
        .buttonStyle(.wp)
    }

    /// "Nov 26, 2026": with the year, since a travel history can span several.
    private static func day(_ iso: String) -> String {
        guard let d = Day.iso.date(from: iso) else { return iso }
        return d.formatted(.dateTime.month(.abbreviated).day().year())
    }

    private func fileLine(_ f: TravelHistory.File) -> String {
        var s = "\(f.name) · \(f.rows.count) flight\(f.rows.count == 1 ? "" : "s")"
        if f.bad > 0 { s += " · \(f.bad) line\(f.bad == 1 ? "" : "s") couldn't be read" }
        return s
    }

    private func previewLine(_ p: Plan) -> String {
        var s = "\(p.fresh.count) flight\(p.fresh.count == 1 ? "" : "s")"
        if let last = p.fresh.first, let first = p.fresh.last {
            s += first.date == last.date ? ", \(Self.day(first.date))" : ", \(Self.day(first.date)) to \(Self.day(last.date))"
        }
        if p.already > 0 { s += " · \(p.already) already in My flights" }
        if p.upcoming > 0 { s += " · \(p.upcoming) upcoming left out" }
        return s
    }

    private func nothingLine(_ p: Plan) -> String {
        let why = picked.isEmpty ? "Choose at least one name."
            : p.already > 0 ? "All of these flights are already in My flights." : "Nothing to add for these names yet."
        return p.upcoming > 0 ? "\(why) \(p.upcoming) upcoming flight\(p.upcoming == 1 ? " was" : "s were") left out." : why
    }

    /// Reads the picker's copy of the file, then deletes the copy (it holds names and ticket numbers).
    private func read(_ url: URL) {
        problem = nil
        done = nil
        listOpen = false
        reading = true
        let airline = homeAirline.count == 2 ? homeAirline.uppercased() : "DL"
        Task {
            let got = await Task.detached(priority: .userInitiated) {
                defer { FilePicker.discard(url) }
                return TravelHistory.load(url, airline: airline)
            }.value
            switch got {
            case .success(let f):
                let g = TravelHistory.groups(f.rows)
                await prepare(f)
                reading = false
                file = f
                people = g
                picked = Set([TravelHistory.firstPick(g)].compactMap { $0 })
            case .failure(let why):
                reading = false
                file = nil
                people = []
                picked = []
                problem = why.message
            }
        }
    }

    /// Where each airport in the file is, and what's on My map now: the places an import would add. Without a
    /// connection My map can't be read, so no places are offered (the flights still are).
    private func prepare(_ f: TravelHistory.File) async {
        var found: [String: Airport] = [:]
        for code in Set(f.rows.flatMap { [$0.dep, $0.arr] }) {
            if let a = await Airports.shared.get(code) { found[code] = a }
        }
        airports = found
        onMap = (try? await SyncEdit.list("visited")).map { Set($0.compactMap { $0["code"] as? String }) }
    }

    private func add(_ p: Plan) async {
        let now = Date().timeIntervalSince1970 * 1000
        let list: [[String: Any]] = p.fresh.map { r -> [String: Any] in
            ["flight": r.flight, "airline": r.airline, "date": r.date, "dep": r.dep, "arr": r.arr, "time": "", "arrTime": "",
             "aircraft": ["type": "", "name": "", "reg": ""], "added": now]
        }
        // Synced lists stop at 400 KB (lib/sync.js): keep well under it so My flights keeps syncing.
        let size = list.isEmpty ? 0 : (try? JSONSerialization.data(withJSONObject: flown + list))?.count ?? 0
        if size > 380 * 1024 {
            problem = "That's more flights than My flights can keep on your account. Choose fewer names, or remove some old flights first."
            return
        }
        problem = nil
        saving = true
        // The places first (the account's copy of My map, read fresh), so the panel goes straight to "Added".
        var put: [String] = []
        if !p.places.isEmpty {
            do {
                let v = try await SyncEdit.change("visited") { v in
                    put = []
                    let there = Set(v.compactMap { $0["code"] as? String })
                    for code in p.places where !there.contains(code) {
                        guard let a = airports[code] else { continue }
                        v.append(["code": code, "city": a.city, "name": a.name, "country": a.country,
                                  "lat": a.coordinate.latitude, "lon": a.coordinate.longitude, "added": now])
                        put.append(code)
                    }
                }
                onMap = Set(v.compactMap { $0["code"] as? String })
            } catch {
                put = []
                problem = "Couldn't put the places on My map just now. Check your connection and try again."
            }
        }
        if !list.isEmpty {
            let ok = await edit { flown in
                let have = Set(flown.map(Self.key))
                flown.append(contentsOf: list.filter { !have.contains(Self.key($0)) })
            }
            if !ok {
                saving = false
                problem = "Couldn't save the flights just now. Check your connection and try again."
                return
            }
        }
        saving = false
        if list.isEmpty && put.isEmpty { return }
        listOpen = false
        withAnimation(.wpSpring) { done = Done(ids: Set(list.map(Self.key)), count: list.count, places: put) }
        if !list.isEmpty { Usage.track("log:import") }
        Haptic.success()
    }

    private func undo(_ d: Done) async {
        if !d.places.isEmpty {
            do {
                let v = try await SyncEdit.change("visited") { v in v.removeAll { d.places.contains(($0["code"] as? String) ?? "") } }
                onMap = Set(v.compactMap { $0["code"] as? String })
            } catch {
                problem = "Couldn't take the places off My map just now. Check your connection and try again."
                return
            }
        }
        problem = nil
        if d.count > 0, !(await edit { flown in flown.removeAll { d.ids.contains(Self.key($0)) } }) {
            problem = "Couldn't take the flights out just now. Check your connection and try again."
            return
        }
        Haptic.removed()
        withAnimation(.wpSpring) { done = nil }
    }
}

// MARK: - Where can I go? (GET /api/anywhere)

private struct AnywhereReply: Decodable {
    struct Best: Decodable { let flight: String?; let depTime: String?; let level: String? }
    struct Dest: Decodable, Hashable {
        let code, city, country, first, last: String
        let count: Int
        let bestFlight, bestTime, level: String?
        enum CodingKeys: String, CodingKey { case code, city, country, first, last, count, best }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            code = c.str(.code) ?? ""; city = c.str(.city) ?? code; country = c.str(.country) ?? ""
            first = c.str(.first) ?? ""; last = c.str(.last) ?? ""; count = Int(c.num(.count) ?? 1)
            let b = try? c.decodeIfPresent(Best.self, forKey: .best)
            bestFlight = b?.flight; bestTime = b?.depTime; level = b?.level
        }
    }
    struct Source: Decodable { let kind: String?; let name: String?; let until: String? }
    let from, date: String
    let total: Int
    let truncated: Bool
    let destinations: [Dest]
    let source: Source?
    enum CodingKeys: String, CodingKey { case from, date, total, truncated, destinations, source }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        from = c.str(.from) ?? ""; date = c.str(.date) ?? ""; total = Int(c.num(.total) ?? 0); truncated = c.bool(.truncated)
        destinations = ((try? c.decode([Lossy<Dest>].self, forKey: .destinations)) ?? []).compactMap(\.value)
        source = try? c.decodeIfPresent(Source.self, forKey: .source)
    }
}

struct AnywhereView: View {
    /// Tapping a destination fills Routes and searches (from, to, date).
    let pick: (String, String, Date) -> Void
    @AppStorage("wp.homeAirport") private var homeCode = ""
    @State private var from = ""
    @State private var airline = ""
    @State private var date = Date()
    @State private var reply: AnywhereReply?
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Panel(title: "Where can I go?") {
                Text("Every nonstop from your airport that day, the best standby chances first.")
                    .font(.footnote).foregroundStyle(.secondary)
                HStack(spacing: 10) {
                    CodeBox(title: "From", text: $from)
                    CodeBox(title: "Airline (blank = any)", text: $airline, placeholder: "DL", length: 2)
                }
                WPDateBox(title: "Day", date: $date, range: WPDateBox.upcoming)
                PrimaryButton(title: "Show destinations", busy: busy, disabled: from.count != 3) { Task { await load() } }
            }
            if let error { Text(error).font(.subheadline).foregroundStyle(Theme.bad).padding(.horizontal, 4) }
            if let d = reply {
                Text("\(d.total) nonstop destination\(d.total == 1 ? "" : "s") from \(d.from) \(Day.on(d.date))\(d.truncated ? " (the free flight data shows only part of a big airport)" : ""). Tap one to see its flights.")
                    .font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 4)
                if d.source?.kind == "site", let n = d.source?.name {
                    Text("From the \(n) website\(d.source?.until.map { ", which only lists flights until \($0)" } ?? "").")
                        .font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 4)
                }
                if d.source?.kind == "weekly" {
                    Text("From the weekly route list, so a flight that changed for this day may be missing or off by a few minutes.")
                        .font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 4)
                }
                ForEach(d.destinations, id: \.self) { x in
                    Button { pick(d.from, x.code, Day.iso.date(from: d.date) ?? date) } label: { row(x) }
                        .buttonStyle(PressStyle(scale: 0.98))
                }
                Text("Standby estimates are guesses from the day, time, plane size and number of flights, not real loads. Check your employee travel site before you go.")
                    .font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 4)
            }
        }
        .onAppear { if from.isEmpty { from = homeCode } }
        .onChange(of: homeCode) { _, c in if c.count == 3 { from = c } }
    }

    private func row(_ x: AnywhereReply.Dest) -> some View {
        rowCard {
            HStack(spacing: 12) {
                Text(x.code).font(.headline.monospaced()).frame(width: 52, height: 44)
                    .background(Color.accentColor.opacity(0.12), in: .rect(cornerRadius: 12)).foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 3) {
                    Text(x.city + (x.country.isEmpty || x.country == "US" ? "" : " · \(x.country)")).font(.headline)
                    Text("\(x.count) flight\(x.count == 1 ? "" : "s") · \(Clock.show(x.first))\(x.count > 1 ? "–\(Clock.show(x.last))" : "")\(x.bestFlight.map { " · best: \($0) at \(Clock.show(x.bestTime ?? ""))" } ?? "")")
                        .font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer(minLength: 0)
                if let l = x.level, !l.isEmpty { EstTag(word: l.capitalized) }
            }
        }
        .foregroundStyle(.primary)
    }

    private func load() async {
        hideKeyboard()
        busy = true; error = nil
        defer { busy = false }
        Usage.track("routes:anywhere")
        do {
            let r: AnywhereReply = try await API.shared.get("api/anywhere", ["from": from, "date": Day.iso.string(from: date), "airline": airline])
            withAnimation(.wpSpring) { reply = r }
        } catch { self.error = error.localizedDescription }
    }
}

// MARK: - Shared loads (the Requests feed: what people saw on their employee travel site)

struct SharedLoadsView: View {
    let open: (FlightRef) -> Void
    @AppStorage("wp.homeAirport") private var homeCode = ""
    @State private var from = ""
    @State private var anyDay = true
    @State private var day = Date()
    @State private var waiting = false
    @State private var list: [LoadRequest] = []
    @State private var loaded = false
    /// The last try didn't get through.
    @State private var failed = false

    private func spare(_ r: LoadRequest) -> Int? {
        guard let a = r.answers.last else { return nil }
        let seats = [a.first, a.comfort, a.main].compactMap { $0 }
        return seats.isEmpty ? nil : seats.reduce(0, +) - (a.standby ?? 0)
    }

    private var shown: [LoadRequest] {
        let iso = Day.iso.string(from: day)
        return list
            .filter { from.count != 3 || $0.dep == from }
            .filter { anyDay || $0.date == iso }
            .filter { waiting || !$0.answers.isEmpty }
            .sorted { (spare($0) ?? -999, $1.date) > (spare($1) ?? -999, $0.date) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Panel(title: "Shared loads") {
                Text("Loads people saw on their employee travel site and shared here, best chance first. They're deleted the day after the flight.")
                    .font(.footnote).foregroundStyle(.secondary)
                CodeBox(title: "From (blank = anywhere)", text: $from)
                Toggle("Any day", isOn: $anyDay.animation(.wpSpring))
                if !anyDay { WPDateBox(title: "Day", date: $day, range: WPDateBox.upcoming) }
                Toggle("Show flights still waiting for loads", isOn: $waiting)
            }
            if !loaded {
                Text("Checking for shared loads…").font(.subheadline).foregroundStyle(.secondary).padding(.horizontal, 4)
            } else if failed && list.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Couldn't check for shared loads.").font(.subheadline).foregroundStyle(.secondary).padding(.horizontal, 4)
                    Button { Task { await load(fresh: true) } } label: { Text("Try again").frame(maxWidth: .infinity) }.buttonStyle(.wp)
                }
            } else if shown.isEmpty {
                Text(list.isEmpty ? "Nobody has shared loads yet." : "No shared loads match. Try another airport or any day.")
                    .font(.subheadline).foregroundStyle(.secondary).padding(.horizontal, 4)
            }
            ForEach(shown, id: \.self) { r in
                Button { open(FlightRef(flight: r.flight, date: r.date, dep: r.dep.isEmpty ? nil : r.dep)) } label: { row(r) }
                    .buttonStyle(PressStyle(scale: 0.98))
            }
        }
        .task { await load(fresh: false) }
        .refreshable { await load(fresh: true) }
        .onAppear { if from.isEmpty { from = homeCode } }
        .onChange(of: homeCode) { _, c in if c.count == 3 { from = c } }
    }

    private func load(fresh: Bool) async {
        Usage.track("routes:loads")
        list = await LoadsFeed.shared.list(fresh: fresh)
        failed = await LoadsFeed.shared.failed
        loaded = true
    }

    private func row(_ r: LoadRequest) -> some View {
        let a = r.answers.last
        return rowCard {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    AirlineLogo(code: String(r.flight.prefix(2)), size: 26)
                    Text(r.flight).font(.headline)
                    Text("\(r.dep) · \(Day.label(r.date))").font(.subheadline).foregroundStyle(.secondary)
                    Spacer()
                    if let ch = a?.chance {
                        Text(ch.label).font(.caption.weight(.bold)).padding(.horizontal, 10).padding(.vertical, 4)
                            .background(ch.color.opacity(0.16), in: .capsule).foregroundStyle(ch.color)
                    }
                }
                if let a {
                    HStack(spacing: 6) {
                        if let v = a.first { seat("First", v) }
                        if let v = a.comfort { seat("Comfort", v) }
                        if let v = a.main { seat("Main", v) }
                        if let v = a.standby { seat("Standby", v) }
                    }
                    if let ch = a.chance { Text(ch.detail).font(.footnote).foregroundStyle(.secondary) }
                    Text("Shared by \(a.byName ?? "someone")\(a.at.map { ", " + Clock.ago($0) } ?? "")")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("Waiting for loads · asked by \(r.byName)").font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .foregroundStyle(.primary)
    }

    private func seat(_ k: String, _ v: Int) -> some View {
        VStack(spacing: 1) {
            Text("\(v)").font(.subheadline.weight(.bold))
            Text(k).font(.caption2).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10).frame(minWidth: 56).padding(.vertical, 5)
        .background(Color.secondary.opacity(0.1), in: .rect(cornerRadius: 10))
    }
}

// MARK: - Cost estimate (same rules and tables as the website's estimateCost, GET /api/cost-tables)

private func jnum(_ v: Any?) -> Double { (v as? NSNumber)?.doubleValue ?? Double((v as? String) ?? "") ?? 0 }
private func jdict(_ v: Any?) -> [String: Any] { (v as? [String: Any]) ?? [:] }
private func strs(_ v: Any?) -> [String] { (v as? [String]) ?? [] }
private func usd(_ n: Double) -> String {
    let r = (n * 100).rounded() / 100
    let s = String(format: "%.2f", r)
    return "$" + (s.hasSuffix(".00") ? String(s.dropLast(3)) : s)
}

struct CostView: View {
    struct LegIn: Identifiable { let id = UUID(); var from = ""; var to = ""; var airline = ""; var level = "" }
    struct Line {
        let from, to: String
        let mi: Int
        let zone: Int?
        let level: String?
        let fare: Double
        let items: [(String, Double, String?)]
        var taxes: Double { items.reduce(0.0) { $0 + $1.1 } }
        var total: Double { fare + taxes }
        let free: Bool
    }

    var request: [[String: String]]? = nil
    @AppStorage("wp.homeAirport") private var homeCode = ""
    @State private var t: [String: Any]?
    @State private var mode = "delta"
    @State private var trip = "round"
    @State private var cabin = "economy"
    @State private var legs: [LegIn] = [LegIn()]
    @State private var aps: [String: Airport] = [:]
    @State private var quote = ""
    @State private var quoteNote: String?
    @State private var saving = false

    private static let zoneTop: [Double] = [450, 750, 1600, 3200, 4080, 5000, 6100, 7100, .infinity]
    private static let levelName = ["L": "Low", "M": "Medium", "H": "High"]
    private static let usLike: Set<String> = ["US", "PR", "VI", "GU", "AS", "MP"]

    private var all: [LegIn] {
        trip == "round" ? legs + legs.reversed().map { LegIn(from: $0.to, to: $0.from, airline: $0.airline, level: $0.level) } : legs
    }
    private var ready: Bool { !all.isEmpty && all.allSatisfy { $0.from.count == 3 && $0.to.count == 3 && $0.from != $0.to } }
    private var codesKey: String { legs.map { "\($0.from)-\($0.to)" }.joined(separator: ",") }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Panel(title: "Non-rev cost estimate") {
                Text("What flying standby on your employee pass costs you: taxes and fees (plus the ZED fare on other airlines). It isn't the price of a paid ticket.")
                    .font(.footnote).foregroundStyle(.secondary)
                costRow("Flying on") {
                    WPSegmented(selection: $mode, items: [("delta", "Delta non-rev"), ("zed", "ZED (other airline)")])
                }
                Text(mode == "delta" ? "Delta non-rev: you pay taxes only on the flights coming back into the US." : "ZED on another airline: a pass fare for each flight plus its taxes.")
                    .font(.footnote).foregroundStyle(.secondary)
                costRow("Trip") {
                    WPSegmented(selection: $trip, items: [("oneway", "One way"), ("round", "Round trip"), ("multi", "Multi-city")])
                }
                costRow("Cabin") {
                    WPSegmented(selection: $cabin, items: [("economy", "Economy"), ("business", "Business")])
                }
                ForEach($legs) { $l in
                    let i = legs.firstIndex { $0.id == l.id } ?? 0
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            fieldLabel(trip == "multi" ? "Flight \(i + 1)" : i == 0 ? (trip == "round" ? "Going" : "Flight") : "Connection \(i)")
                            Spacer()
                            if legs.count > 1 { Button("Remove") { legs.removeAll { $0.id == l.id } }.font(.footnote) }
                        }
                        HStack(spacing: 8) {
                            CodeBox(title: "From", text: $l.from)
                            Button {
                                UISelectionFeedbackGenerator().selectionChanged()
                                withAnimation(.wpSpring) { (l.from, l.to) = (l.to, l.from) }
                            } label: {
                                Image(systemName: "arrow.left.arrow.right").font(.wp(15, weight: .semibold))
                                    .foregroundStyle(Color.accentColor)
                                    .frame(width: 40, height: 40)
                                    .background(Theme.sunken, in: .circle)
                                    .overlay(Circle().strokeBorder(Theme.line))
                            }
                            .buttonStyle(PressStyle(scale: 0.9))
                            .padding(.top, 18)
                            .accessibilityLabel("Swap From and To")
                            CodeBox(title: "To", text: $l.to, placeholder: "LHR")
                        }
                        if mode == "zed" {
                            HStack(spacing: 8) {
                                CodeBox(title: "Airline", text: $l.airline, placeholder: "EY", length: 2).frame(width: 100)
                                VStack(alignment: .leading, spacing: 4) {
                                    fieldLabel("ZED level")
                                    WPSegmented(selection: Binding(get: { level(of: l) }, set: { l.level = $0 }),
                                                items: ["L", "M", "H"].map { ($0, Self.levelName[$0] ?? $0) })
                                }
                            }
                        }
                    }
                    .padding(.top, 4)
                }
                Button("+ \(trip == "multi" ? "Add a flight" : "Add a connection")") {
                    legs.append(LegIn(from: legs.last?.to ?? ""))
                }
                .font(.subheadline.weight(.semibold))
                if trip == "round" { Text("The return is the same flights in reverse.").font(.footnote).foregroundStyle(.secondary) }
            }
            if t == nil {
                HStack(spacing: 10) { ProgressView(); Text("Loading cost tables…").foregroundStyle(.secondary) }.padding(.horizontal, 4)
            } else if ready, let t {
                result(estimate(t))
            }
        }
        .task { Usage.track("routes:cost"); await loadTables(); if legs.count == 1 && legs[0].from.isEmpty { legs[0].from = homeCode } }
        .task(id: codesKey) { await loadAirports() }
        .task(id: request?.description ?? "") {
            guard let r = request, !r.isEmpty else { return }
            legs = r.map { LegIn(from: $0["from"] ?? "", to: $0["to"] ?? "", airline: $0["airline"] ?? "") }
            trip = r.count > 1 ? "multi" : "oneway"
            mode = r.allSatisfy { ($0["airline"] ?? "DL").isEmpty || $0["airline"] == "DL" } ? "delta" : "zed"
        }
    }

    /// One labelled switch row (the same spacing for every choice on this screen).
    private func costRow<V: View>(_ label: String, @ViewBuilder _ v: () -> V) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            v()
        }
    }

    private func level(of l: LegIn) -> String {
        if !l.level.isEmpty { return l.level }
        if let t, let v = jdict(t["levels"])[l.airline] as? String { return v }
        return (jdict(t?["zed"])["defaultLevel"] as? String) ?? "L"
    }

    @ViewBuilder private func result(_ est: (lines: [Line], fares: Double, taxes: Double, total: Double)) -> some View {
        Panel {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Your non-rev cost").font(.headline)
                    Text("Taxes and fees\(mode == "zed" ? " plus ZED fares" : ""), not a ticket price").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text(usd(est.total)).font(.title.weight(.bold)).rollingNumber(est.total)
            }
            if mode == "zed" { Text("ZED fares \(usd(est.fares)) + taxes and fees \(usd(est.taxes))").font(.footnote).foregroundStyle(.secondary) }
            ForEach(est.lines.indices, id: \.self) { i in
                let l = est.lines[i]
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("\(l.from) → \(l.to)").font(.headline)
                        Text((l.mi > 0 ? "\(l.mi.formatted()) mi" : "") + (mode == "zed" && l.zone != nil ? " · Zone \(l.zone!) · ZED \(Self.levelName[l.level ?? "L"] ?? "")" : ""))
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Text(l.free ? "No charge" : usd(l.total)).font(.headline).rollingNumber(l.total)
                    }
                    if mode == "zed" { costItem("ZED fare\(cabin == "business" ? " (business)" : "")", l.fare, nil) }
                    ForEach(l.items.indices, id: \.self) { j in costItem(l.items[j].0, l.items[j].1, l.items[j].2) }
                    if l.free { Text("Delta non-rev: no taxes on this flight.").font(.footnote).foregroundStyle(.secondary) }
                }
            }
            if mode == "delta", est.lines.count == 1, !est.lines[0].items.isEmpty { realQuote(est.lines[0]) }
            if mode == "zed", (jdict(t?["zed"])["sample"] as? Bool) == true {
                Text("ZED fares are estimated from real myIDTravel prices (Low fares match well; Medium and High are rougher). Each airline charges in its own currency, so the dollar amount can differ a little.")
                    .font(.footnote).foregroundStyle(Theme.warn)
            }
            Text("A non-rev estimate in US dollars from Waypoint's cost tables (updated \((t?["updated"] as? String) ?? "")). The real amount is on your employee travel site when you list or pay. Airlines can add their own service charges. A paid ticket costs much more: for that, use Check ticket price on a flight.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func costItem(_ k: String, _ v: Double, _ note: String?) -> some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 1) {
                Text(k).font(.subheadline)
                if let note { Text(note).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
            Text(usd(v)).font(.subheadline)
        }
    }

    /// "Know the real price?": one Delta flight into the US, typed by hand from the fare quote.
    private func realQuote(_ l: Line) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            Text("Know the real non-rev cost?").font(.headline)
            Text("Type the non-rev total (taxes and fees) your employee travel site showed for \(l.from) → \(l.to). It improves this estimate for everyone.")
                .font(.footnote).foregroundStyle(.secondary)
            HStack(spacing: 8) {
                TextField("Total in $", text: $quote).keyboardType(.decimalPad).fieldBox()
                Button {
                    Task { await saveQuote(l) }
                } label: { Text(saving ? "Saving…" : "Save").font(.headline).frame(height: 30) }
                .buttonStyle(.wpProminent).disabled(saving || Double(quote) == nil)
            }
            if let quoteNote { Text(quoteNote).font(.footnote).foregroundStyle(.secondary) }
        }
    }

    private func saveQuote(_ l: Line) async {
        saving = true
        defer { saving = false }
        do {
            var req = URLRequest(url: API.shared.url("api/cost-quote"))
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: ["from": l.from, "to": l.to, "total": Double(quote) ?? 0])
            let (data, resp) = try await API.shared.session.data(for: req)
            let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            if (resp as? HTTPURLResponse)?.statusCode ?? 0 >= 300 {
                quoteNote = (obj?["error"] as? String) ?? "Couldn't save that price. Try again."; return
            }
            if let obj { t = obj }
            quote = ""
            quoteNote = "Saved. Thanks, estimates from \(l.from) now use your price."
            Haptic.success()
        } catch { quoteNote = "Couldn't reach Waypoint. Try again." }
    }

    private func loadTables() async {
        if t == nil { t = try? await API.shared.json("api/cost-tables") as? [String: Any] }
    }

    private func loadAirports() async {
        var map = aps
        for code in Set(all.flatMap { [$0.from, $0.to] }) where code.count == 3 && map[code] == nil {
            if let a = await Airports.shared.get(code) { map[code] = a }
        }
        aps = map
    }

    private func estimate(_ t: [String: Any]) -> (lines: [Line], fares: Double, taxes: Double, total: Double) {
        let prem = cabin == "business" ? 1 : 0
        let us = jdict(t["us"]), zed = jdict(t["zed"]), zoneT = jdict(t["zone"])
        let cc = { (code: String) in aps[code]?.country ?? "" }
        let isUS = { (code: String) in Self.usLike.contains(cc(code)) }
        let miles = { (a: String, b: String) -> Int in
            guard let x = aps[a], let y = aps[b] else { return 0 }
            return milesBetween(x, y)
        }
        func leaveFees(_ from: String, _ mi: Int, _ to: String) -> [(String, Double, String?)] {
            let c = cc(from)
            var items: [(String, Double, String?)] = []
            let row = (jdict(t["countries"])[c] as? [Any]) ?? (t["other"] as? [Any]) ?? []
            let v = row.count > prem ? jnum(row[prem]) : 0
            if v != 0 { items.append(("Taxes and fees for leaving \(c.isEmpty ? from : countryName(c))", v, nil)) }
            if c == "GB" {
                let band = isUS(to) ? 1 : mi <= 2000 ? 0 : mi <= 5500 ? 1 : 2
                let arr = (jdict(t["apd"])[prem == 1 ? "prem" : "econ"] as? [Any]) ?? []
                if arr.count > band { items.append(("UK Air Passenger Duty", jnum(arr[band]), nil)) }
            }
            return items
        }
        func nearBorder(_ from: String) -> Bool {
            guard !zoneT.isEmpty, !strs(zoneT["except"]).contains(from) else { return false }
            return strs(zoneT["countries"]).contains(cc(from)) || strs(zoneT["airports"]).contains(from)
        }
        func arrivalUS(_ from: String) -> [(String, Double, String?)] {
            var out: [(String, Double, String?)] = []
            if !nearBorder(from) { out.append(("US arrival tax", jnum(us["arrival"]), nil)) }
            out.append(("US customs fee", jnum(us["customs"]), nil))
            out.append(("US immigration fee", jnum(us["immigration"]), nil))
            out.append(("US agriculture (APHIS) fee", jnum(us["aphis"]), nil))
            return out
        }
        var sept11Used = 0
        let list = all
        var lines: [Line] = []
        for (i, leg) in list.enumerated() {
            let fromUS = isUS(leg.from), toUS = isUS(leg.to)
            let mi = miles(leg.from, leg.to)
            let zone: Int? = mi > 0 ? (Self.zoneTop.firstIndex { Double(mi) <= $0 } ?? 8) + 1 : nil
            var items: [(String, Double, String?)] = []
            var fare = 0.0
            var lvl: String?
            func sept11() { if sept11Used < 2 { items.append(("September 11 security fee", jnum(us["sept11"]), nil)); sept11Used += 1 } }
            if mode == "delta" {
                if !fromUS && toUS {
                    let known = jdict(t["deltaAirports"])[leg.from]
                    let researched = jdict(t["airportFees"])[leg.from] as? [Any]
                    if let known, !(known is NSNull), prem == 0 {
                        if jnum(known) != 0 { items.append(("Taxes and fees for leaving \(leg.from) (from a real quote)", jnum(known), nil)) }
                    } else if let r = researched, !r.isEmpty, prem == 0 {
                        items.append(("Taxes and fees for leaving \(leg.from) (researched estimate)", jnum(r[0]), r.count > 1 ? r[1] as? String : nil))
                    } else if (jdict(t["delta"])["leaveFees"] as? Bool) == true {
                        items += leaveFees(leg.from, mi, leg.to).map { ("\($0.0) (rough guess)", $0.1, $0.2) }
                    }
                    items += arrivalUS(leg.from)
                    if i + 1 < list.count, isUS(list[i + 1].from), isUS(list[i + 1].to) { sept11() }
                }
            } else {
                let l = level(of: leg)
                lvl = l
                if let z = zone, let zones = zed["zones"] as? [[Any]], zones.count >= z {
                    let row = zones[z - 1]
                    let k = ["L": 0, "M": 1, "H": 2][l] ?? 0
                    fare = (row.count > k ? jnum(row[k]) : 0) * (prem == 1 ? jnum(zed["businessFactor"]) : 1)
                }
                let fee = jnum(zed["fee"])
                if fee != 0 { items.append(("myIDTravel booking fee", fee, nil)) }
                let pct = jnum(us["excisePct"])
                if fromUS && toUS {
                    items += [("US ticket tax (\(pct.formatted())%)", fare * pct / 100, nil), ("US flight segment fee", jnum(us["segment"]), nil)]
                    sept11()
                } else if fromUS {
                    items.append(("US departure tax", jnum(us["departure"]), nil)); sept11()
                } else if toUS {
                    items += leaveFees(leg.from, mi, leg.to) + arrivalUS(leg.from)
                    if nearBorder(leg.from) && fare > 0 {
                        items += [("US ticket tax (\(pct.formatted())%)", fare * pct / 100, nil), ("US flight segment fee", jnum(us["segment"]), nil)]
                    }
                } else {
                    items += leaveFees(leg.from, mi, leg.to)
                }
            }
            lines.append(Line(from: leg.from, to: leg.to, mi: mi, zone: zone, level: lvl, fare: fare, items: items,
                              free: mode == "delta" && items.isEmpty))
        }
        let fares = lines.reduce(0.0) { $0 + $1.fare }, taxes = lines.reduce(0.0) { $0 + $1.taxes }
        return (lines, fares, taxes, fares + taxes)
    }
}

// MARK: - Route search settings (the website's Settings → Connections, kept on this iPhone)

enum SearchPrefs {
    private static let d = UserDefaults.standard
    static func int(_ k: String, _ def: Int) -> Int { d.object(forKey: "wp.s." + k) as? Int ?? def }
    static func bool(_ k: String, _ def: Bool) -> Bool { d.object(forKey: "wp.s." + k) as? Bool ?? def }
    static var connect: String { d.string(forKey: "wp.s.connect") ?? "any" }
    /// Sent with every /api/search, like the website's `common` parameters.
    static var params: [String: String] {
        let saver = bool("saver", false)
        return [
            "maxHours": String(int("maxHours", 48)), "minConnect": String(int("minConnect", 45)),
            "maxLayover": String(int("maxLayover", 12)), "breadth": String(int("breadth", 12)),
            "connect": connect, "hideDeparted": bool("hideDeparted", true) ? "1" : "0",
            "maxAgeDays": String(int("maxAgeDays", 60)),
            "verify": bool("verify", true) && !saver ? "1" : "0",
        ]
    }
    static var saver: Bool { bool("saver", false) }
}

struct SearchSettingsPanel: View {
    @AppStorage("wp.s.saver") private var saver = false
    @AppStorage("wp.s.minConnect") private var minConnect = 45
    @AppStorage("wp.s.maxLayover") private var maxLayover = 12
    @AppStorage("wp.s.connect") private var connect = "any"
    @AppStorage("wp.s.maxAgeDays") private var maxAgeDays = 60
    @AppStorage("wp.s.hideDeparted") private var hideDeparted = true
    @AppStorage("wp.s.verify") private var verify = true
    @AppStorage("wp.s.maxHours") private var maxHours = 48
    @AppStorage("wp.s.breadth") private var breadth = 12
    @AppStorage("wp.s.nights") private var nights = 3

    var body: some View {
        Panel(title: "Connections") {
            Text("Used by route searches.").font(.footnote).foregroundStyle(.secondary)
            Toggle("Save requests: limit searches to 1 stop and skip schedule checks", isOn: $saver)
            WPStepper("Minimum connection: \(minConnect) min", value: $minConnect, in: 15...360, step: 5)
            WPStepper("Maximum layover: \(maxLayover) h", value: $maxLayover, in: 1...36)
            VStack(alignment: .leading, spacing: 6) {
                Text("Connecting between airlines").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                WPPicker(title: "Connecting between airlines", selection: $connect,
                         items: [("airline", "Same airline only"), ("alliance", "Same alliance and partners"), ("any", "Any airlines")], compact: true)
            }
            Text("Same airline counts regional partners, like Delta Connection on Delta.").font(.caption).foregroundStyle(.secondary)
            WPStepper("Hide schedules not updated in \(maxAgeDays) days", value: $maxAgeDays, in: 0...3650, step: 10)
            Text("Schedules that haven't been refreshed recently are often flights the airline has retimed or dropped. 0 shows everything.")
                .font(.caption).foregroundStyle(.secondary)
            Toggle("Hide flights that have already left when searching today", isOn: $hideDeparted)
            Toggle("Check route results against the airline's schedule", isOn: $verify)
            WPStepper("Max total trip: \(maxHours) h", value: $maxHours, in: 1...48)
            WPStepper("Connecting airports to check: \(breadth)", value: $breadth, in: 2...40)
            Text("For 2+ stops. Higher finds more options but uses more flight-data requests.").font(.caption).foregroundStyle(.secondary)
            Divider()
            WPStepper("Hotel nights to check: \(nights)", value: $nights, in: 1...14)
        }
    }
}

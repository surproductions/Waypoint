import Foundation

// The board follows your day (Dec 2026, phase 2 of the design plan): what Home's board says at each moment of a standby
// day. One big line answers what matters now, instead of the same four facts all week: days before, the chance
// ("Moderate, for now"); on the day, when to be at the airport; at the gate, when it boards and the doors close; when it's
// late, why and what to do; after "Didn't get on" or a cancellation, the next chance; in the air, the landing.
//   tripNow   which flight of a trip counts now (plans in order; one you didn't get on or that's cancelled is passed)
//   followed  which trip the board is about
//   card      what the board says about it
// The website has the same rules with the same names (app.jsx "the board follows your day", its boardOf is `card` here):
// keep the two in step. Only Foundation here, no views, so the words can be checked against the website's on made-up days
// without a Mac. The views are in DayBoard.swift.

// MARK: - What a live report says about being late

/// Why a flight is late or probably will be, in words (server lib/why.js). Times inside are "HH:mm": show them with DayRules.times.
struct LateWhy: Decodable, Hashable {
    let late: Bool
    let text: String
    let more: String?
    /// plane | weather | airport…, and until when the airport holds flights.
    let kind: String?
    enum CodingKeys: String, CodingKey { case late, text, more, kind }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard let t = c.str(.text) else { throw DecodingError.dataCorruptedError(forKey: .text, in: c, debugDescription: "no words") }
        text = t; late = c.bool(.late); more = c.str(.more); kind = c.str(.kind)
    }
}

/// A different plane than planned, with how many seats each has (server lib/planes.js).
struct PlaneSwap: Decodable, Hashable {
    struct Plane: Decodable, Hashable {
        let name: String
        let seats: Int
        enum CodingKeys: String, CodingKey { case name, seats }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            guard let n = c.str(.name), let s = c.num(.seats) else {
                throw DecodingError.dataCorruptedError(forKey: .name, in: c, debugDescription: "no plane")
            }
            name = n; seats = Int(s)
        }
    }
    let from: Plane
    let to: Plane
    var smaller: Bool { to.seats < from.seats }

    /// "A smaller plane now: about 132 seats instead of 180 (it was a Boeing 737-900ER)."
    var line: String {
        let an = from.name.first.map { "AEIOU8".contains($0.uppercased()) } ?? false
        return "\(smaller ? "A smaller plane" : "A bigger plane") now: about \(to.seats) seats instead of \(from.seats) (it was \(an ? "an" : "a") \(from.name))."
    }
}

// MARK: - One flight as it stands

/// The parts of a live report the board needs (the website's liveFor).
struct DayLive: Hashable {
    let status: String
    let live: Bool
    let gate, terminal, est, arrEst, arrGate, arrTerminal, baggage: String?
    let delay, arrDelay, depAbs, arrAbs, schedArrAbs: Double?
    let why: LateWhy?
    let swap: PlaneSwap?

    init(_ l: Leg) {
        status = l.status ?? ""
        live = l.live
        gate = l.gates?.depGate; terminal = l.gates?.depTerminal
        est = l.times?.actDep?.time ?? l.times?.estDep?.time ?? l.airlineSchedule?.revisedDep
        arrEst = l.times?.actArr?.time ?? l.times?.estArr?.time ?? l.airlineSchedule?.revisedArr
        arrGate = l.gates?.arrGate; arrTerminal = l.gates?.arrTerminal; baggage = l.gates?.baggage
        delay = l.times?.depDelay; arrDelay = l.times?.arrDelay
        depAbs = DayRules.known(l.depAbs); arrAbs = DayRules.known(l.arrAbs); schedArrAbs = DayRules.known(l.schedArrAbs)
        why = l.why; swap = l.swap
    }

    var cancelled: Bool { status.lowercased().contains("cancel") }
    var landed: Bool { let s = status.lowercased(); return s.contains("landed") || s.contains("arrived") }
    /// Its own report says it left (not only the clock).
    var flying: Bool {
        let s = status.lowercased()
        return ["active", "en-route", "started", "landed", "arrived"].contains { s.contains($0) }
    }
}

/// A flight of a trip with its times as they are now. The server's live times already include the delay; only the
/// timetable's saved times need it added.
struct DayFlight: Hashable {
    let s: Segment
    let dep: Double?
    let arr: Double?
    let live: DayLive?
    let time: String?
    let cancelled: Bool

    init(_ s: Segment, _ leg: Leg?) {
        self.s = s
        let l = leg.map(DayLive.init)
        live = l
        let delay = l?.delay ?? 0
        let saved = DayRules.known(s.depAbs)
        time = l?.est ?? s.time
        // No clock time at all: nothing to say about when, so it counts as a flight without saved times.
        dep = time == nil ? nil : l?.depAbs ?? saved.map { $0 + delay * 60000 }
        arr = l?.arrAbs ?? saved.map { (DayRules.known(s.arrAbs) ?? $0) + (l?.arrDelay ?? delay) * 60000 }
        cancelled = l?.cancelled ?? false
    }

    /// Whether the landing time is known at all.
    var landsKnown: Bool { live?.arrAbs != nil || DayRules.known(s.arrAbs) != nil }
}

// MARK: - The trip as it stands

/// Which flight of a trip counts now, and what happened to the plans before it.
struct DayTrip {
    struct Option { let i: Int; let segs: [DayFlight] }
    struct Passed {
        enum Why { case off, cancelled }
        let i: Int
        let segs: [DayFlight]
        let x: DayFlight
        let why: Why
    }

    let plan: Plan
    /// The trip's options whose flights all have saved times.
    let opts: [Option]
    /// Plans you didn't get on, or that are cancelled, in order.
    var passed: [Passed] = []
    /// The plan that counts now (0 = Plan A), its flights, and which of them (k) is next or in the air.
    var i = 0
    var segs: [DayFlight] = []
    var k = 0
    var x: DayFlight
    /// You marked it Got on.
    var on = false
    /// It has left (by the clock) and nobody said whether you were on it.
    var ask = false
    var landed = false
    /// Nothing left of the trip.
    var over = false
    /// Over, on the way already: the airport you're at.
    var stuck: String? = nil

    var lost: Passed? { passed.last }
    /// When it leaves (or left); for a trip with nothing left, the last plan's departure.
    var when: Double { (over ? lost?.x.dep : x.dep) ?? 0 }
    var letter: String { DayRules.letter(over ? (lost?.i ?? i) : i) }
    /// Where you wait for the next chance, and where the trip ends.
    var from: String { stuck ?? segs.first?.s.dep ?? x.s.dep }
    var end: String { segs.last?.s.arr ?? x.s.arr }
}

/// One flight that could still take you there.
struct DayChance: Identifiable, Hashable {
    enum Gone { case left, off, cancelled }
    let id: String
    let flight: String
    let time: String?
    let dep: Double
    let date: String
    /// A plan of the trip: "A", "B"…
    var letter: String? = nil
    let segs: [Segment]
    var gone: Gone? = nil
    /// From tomorrow's list, not today's.
    var tomorrow = false
}

/// The day's nonstops from the airport you're at (and the next day's), looked up once and kept for hours (DayFlights).
struct DayList {
    var list: [ItinLeg] = []
    var next: [ItinLeg] = []
    var loading = false
    var failed = false
}

// MARK: - What the board says

struct DayCard {
    enum Kind: String { case early, before, go, late, gate, next, ask, air, over }
    /// plain and muted have no dot.
    enum Tone: String { case ok, warn, bad, info, muted, plain }
    /// The seat line: none, the whole one, or plain = without the answer the big line already gives.
    enum Line { case none, full, plain }
    struct Status: Hashable { let text: String; let tone: Tone }
    struct Cell: Hashable, Identifiable {
        let label: String
        let value: String
        var was: String? = nil
        var id: String { label }
    }
    struct Find: Hashable { let from, to, date: String }
    struct Add { let chance: DayChance; let letter: String }

    let kind: Kind
    /// The flight a tap opens.
    var seg: Segment
    var label: String
    var status: Status
    var big: String
    /// The part of the big line that counts down.
    var tail = ""
    var plus = 0
    var text = ""
    var cells: [Cell] = []
    var line = Line.none
    var ask = false
    var add: Add? = nil
    var find: Find? = nil
    /// In the air: how far along, 0…1.
    var track: Double? = nil
}

/// Everything the board needs to know besides the trip itself.
struct DayContext {
    /// ms since 1970
    let now: Double
    /// How long before departure you like to be at the airport, in minutes.
    var lead = 120
    /// The drive there from where you are, in minutes (LeaveBy.swift: Apple Maps, only when you asked for it). The app only.
    var drive: Int? = nil
    var seats: SeatNumbers? = nil
    /// Waypoint's guess for this flight: "Light", "Moderate" or "Heavy".
    var level = "Moderate"
    var city: (String) -> String = { _ in "" }
    /// "Clear, 64°" where the trip ends, at landing.
    var weather = ""
    var day: DayList? = nil
    var chances: [DayChance] = []
    /// "Delta", for "no more Delta nonstops".
    var airline = ""
}

enum DayRules {
    // MARK: Small helpers

    static let hour = 3_600_000.0
    /// The doors close about 15 minutes before it leaves.
    static let lastIn = 15 * 60_000.0
    static let nb = "\u{00A0}"

    /// 0 means "not known" in saved data.
    static func known(_ ms: Double?) -> Double? { ms.flatMap { $0 > 0 ? $0 : nil } }
    /// Rounds like JavaScript's Math.round (halves go up, also below zero), so both apps say the same minute.
    static func round(_ v: Double) -> Int { Int((v + 0.5).rounded(.down)) }
    static func letter(_ i: Int) -> String { i < 26 ? String(UnicodeScalar(UInt8(65 + max(0, i)))) : "\(i + 1)" }
    static func key(_ s: Segment) -> String { "\(s.flight)|\(s.date)" }
    static func key(_ segs: [Segment]) -> String { segs.map(key).joined(separator: ">") }
    static func key(_ l: ItinLeg) -> String { "\(l.flight)|\(l.depDate)" }

    /// The clock at an airport, from its minutes east of UTC: "17:05".
    static func clock(_ ms: Double, _ off: Int) -> String {
        let t = ((Int((ms / 60000).rounded(.down)) + off) % 1440 + 1440) % 1440
        return String(format: "%02d:%02d", t / 60, t % 60)
    }
    private static func utc(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = format
        return f
    }
    private static let iso = utc("yyyy-MM-dd"), week = utc("EEE"), short = utc("MMM d")
    /// The date at an airport at a moment: "2026-12-23".
    static func date(_ ms: Double, _ off: Int) -> String { iso.string(from: Date(timeIntervalSince1970: ms / 1000 + Double(off) * 60)) }
    static func weekday(_ date: String) -> String { iso.date(from: date).map { week.string(from: $0) } ?? "" }
    static func add(_ days: Int, to date: String) -> String {
        iso.date(from: date).map { iso.string(from: $0.addingTimeInterval(Double(days) * 86400)) } ?? date
    }
    /// Midnight UTC of a day, in ms.
    static func midnight(_ date: String) -> Double? { iso.date(from: date).map { $0.timeIntervalSince1970 * 1000 } }
    static func days(from a: String, to b: String) -> Int {
        guard let x = iso.date(from: a), let y = iso.date(from: b) else { return 0 }
        return Int((y.timeIntervalSince(x) / 86400).rounded())
    }

    /// "HH:mm" as this iPhone shows times; "" when it isn't one.
    static func show(_ t: String?) -> String { t.map { Clock.show($0) } ?? "" }
    /// A clock time some minutes later (or earlier), as shown; "" when it isn't a time.
    static func plus(_ t: String?, _ minutes: Int) -> String {
        let p = (t ?? "").prefix(5).split(separator: ":").compactMap { Int($0) }
        guard p.count == 2 else { return "" }
        let m = ((p[0] * 60 + p[1] + minutes) % 1440 + 1440) % 1440
        return Clock.show(String(format: "%02d:%02d", m / 60, m % 60))
    }
    /// How long, at least a minute, with spaces that don't break: "5h 49m".
    static func span(_ ms: Double) -> String { Clock.span(max(1, round(ms / 60000))).replacingOccurrences(of: " ", with: nb) }

    /// The reasons from the server say "19:05": written the way this iPhone shows times.
    static func times(_ text: String) -> String {
        text.replacing(#/\b(?:[01]\d|2[0-3]):[0-5]\d\b/#.wordBoundaryKind(.simple)) { Clock.show(String($0.output)) }
    }

    /// How long before departure you like to be at the airport (Settings, minutes; 0 = automatic): 2 hours, 3 when going abroad.
    static let leads: [(minutes: Int, label: String)] = [(45, "45 minutes before"), (60, "1 hour before"), (90, "1½ hours before"),
                                                        (120, "2 hours before"), (150, "2½ hours before"), (180, "3 hours before")]
    static func lead(_ chosen: Int, abroad: Bool) -> Int { chosen > 0 ? chosen : abroad ? 180 : 120 }

    /// When to be at the airport: from the timetable's time even when it's running late (a delay can get shorter again).
    static func thereAt(_ x: DayFlight, lead: Int) -> Double {
        let dep = x.dep ?? 0
        return min(dep, known(x.s.depAbs) ?? dep) - Double(lead) * 60000
    }
    /// When to leave for it: the drive before that, on a round five minutes.
    static func goAt(there: Double, drive: Int) -> Double { ((there - Double(drive) * 60000) / 300_000).rounded(.down) * 300_000 }
    /// The drive is still ahead of you: when to be there (up to a day ahead). nil once you've been to the airport for an earlier
    /// plan, when it's time to be there, and between two flights.
    static func driveAhead(_ r: DayTrip, lead: Int, now: Double) -> Double? {
        guard !r.over, !r.ask, r.k == 0, let dep = r.x.dep, dep > now else { return nil }
        if let lost = r.lost, lost.why == .off || (lost.x.dep ?? 0) <= now { return nil }
        let there = thereAt(r.x, lead: lead)
        return now < there && there - now < 28 * hour ? there : nil
    }

    /// "Clear, 64°" for the board's weather cell.
    static func weather(_ condition: String?, storm: Bool, tempF: Double?) -> String {
        let c = (condition ?? "").lowercased()
        func has(_ words: String...) -> Bool { words.contains { c.contains($0) } }
        let what = storm || has("thunder") ? "Storms" : has("freezing") ? "Ice" : has("snow", "sleet") ? "Snow"
            : has("rain", "drizzle", "shower") ? "Rain" : has("fog", "mist", "haze") ? "Fog" : has("overcast", "cloud") ? "Cloudy"
            : has("clear", "sun", "fair") ? "Clear" : ""
        return [what, tempF.map { "\(round($0))°" } ?? ""].filter { !$0.isEmpty }.joined(separator: ", ")
    }

    // MARK: Which flight counts now

    /// status: live reports by FlightRef.id. marks: "on" / "off" by "FLIGHT|DATE" (Got on / Didn't get on).
    static func tripNow(_ plan: Plan, _ status: [String: Leg], _ marks: [String: String], _ now: Double) -> DayTrip? {
        let opts = plan.options.enumerated().map { i, o in DayTrip.Option(i: i, segs: o.segments.map { DayFlight($0, status[$0.ref.id]) }) }
            .filter { !$0.segs.isEmpty && $0.segs.allSatisfy { $0.dep != nil } }
        func mark(_ x: DayFlight) -> String? { marks[key(x.s)] }
        enum Read { case stop(DayTrip.Passed.Why, DayFlight, Int), here(DayFlight, Int), done(DayFlight, Int) }
        func read(_ o: DayTrip.Option) -> Read {
            // Not left yet, and a flight of it (this one or a later one) is cancelled: the whole plan is off the table.
            if o.segs[0].dep! > now, mark(o.segs[0]) != "off", let dead = o.segs.first(where: \.cancelled) { return .stop(.cancelled, dead, 0) }
            for (k, x) in o.segs.enumerated() {
                if mark(x) == "off" { return .stop(.off, x, k) }
                if x.cancelled { return .stop(.cancelled, x, k) }
                if (x.arr ?? 0) > now { return .here(x, k) }
            }
            return .done(o.segs[o.segs.count - 1], o.segs.count - 1)
        }
        let got = opts.first { $0.segs.contains { mark($0) == "on" } }
        var passed: [DayTrip.Passed] = []
        for o in got.map({ [$0] }) ?? opts {
            let x: DayFlight, k: Int
            var done = false
            switch read(o) {
            case let .stop(why, at, n):
                passed.append(.init(i: o.i, segs: o.segs, x: at, why: why))
                // On the way already: the trip's other plans start at the first airport, so they're no help from here.
                if n > 0 { return DayTrip(plan: plan, opts: opts, passed: passed, i: o.i, segs: o.segs, k: n, x: at, over: true, stuck: at.s.dep) }
                continue
            case let .here(a, n): x = a; k = n
            case let .done(a, n): x = a; k = n; done = true
            }
            // Left before the one you were waiting for: you weren't on it.
            if let last = passed.last, x.dep! <= now, o.segs[0].dep! < last.segs[0].dep! { continue }
            var here = DayTrip(plan: plan, opts: opts, passed: passed, i: o.i, segs: o.segs, k: k, x: x)
            if done {
                // Down already, and nobody said whether you were on it: worth asking only while another plan is still to leave.
                let more = got == nil && opts.contains { q in
                    q.i != o.i && !passed.contains { $0.i == q.i } && !q.segs.contains(where: \.cancelled)
                        && q.segs[0].dep! > now && q.segs[0].dep! - (x.arr ?? 0) < 24 * hour
                }
                guard more else { return nil }
                here.ask = true; here.landed = true
                return here
            }
            here.on = mark(x) == "on"
            here.ask = !here.on && x.dep! <= now
            return here
        }
        guard let last = passed.last else { return nil }
        return DayTrip(plan: plan, opts: opts, passed: passed, i: last.i, segs: last.segs, x: last.x, over: true)
    }

    /// The trip Home's board (and the dock's flight bar and the widget) is about.
    static func followed(_ plans: [Plan], _ status: [String: Leg], _ marks: [String: String], _ now: Double) -> DayTrip? {
        let all = plans.compactMap { tripNow($0, status, marks, now) }
            .filter { !$0.over || now < $0.when + 12 * hour } // nothing left of that trip: only news for half a day
            .enumerated().sorted { ($0.element.when, $0.offset) < ($1.element.when, $1.offset) }.map(\.element)
        guard let first = all.first else { return nil }
        if first.over, first.when <= now { return all.first { !$0.over && $0.when - now < 18 * hour } ?? first }
        return first
    }

    /// The flight that counts now, for the dock's flight bar: none for a trip that's over or already down.
    static func nextFlight(_ r: DayTrip?) -> DayFlight? { r.flatMap { $0.over || $0.landed ? nil : $0.x } }

    /// The flight a trip's Check loads and Details are about: the one that counts now, else the first plan still to leave.
    static func next(in plan: Plan, _ r: DayTrip?, _ status: [String: Leg], _ marks: [String: String], _ now: Double) -> Segment? {
        if let r, !r.over, (r.x.dep ?? 0) > now { return r.x.s }
        let firsts = plan.options.compactMap(\.segments.first)
        let open = firsts.map { DayFlight($0, status[$0.ref.id]) }.filter { marks[key($0.s)] != "off" && !$0.cancelled }
        return open.first { ($0.dep ?? .infinity) > now }?.s ?? r.flatMap { $0.over ? nil : $0.x.s } ?? firsts.first
    }

    /// A trip's line under its cities: its day ("Today", "In the air") and where it stands ("First choice and 2 backups",
    /// "Plan B is next").
    static func heading(_ plan: Plan, _ r: DayTrip?, _ status: [String: Leg], _ now: Double) -> (day: String, plans: String) {
        let passed = r.map { !$0.passed.isEmpty } ?? false // the first choice is cancelled, or you didn't get on it
        let over = r?.over ?? false, on = r?.on ?? false
        let segs = passed && !over ? r?.segs.map(\.s) ?? [] : plan.options.first?.segments ?? []
        let n = plan.options.count - 1
        let where_ = r.map { letter($0.i) } ?? "A"
        let plans = !passed ? (n > 0 ? "First choice and \(n) backup\(n == 1 ? "" : "s")" : "First choice only")
            : over ? "No plans left" : on ? "On Plan \(where_)" : "Plan \(where_) is next"
        guard let f = segs.first, let l = segs.last else { return (Day.label(plan.firstDate), plans) }
        let last = status[l.ref.id].map(DayLive.init)
        let leaves = status[f.ref.id].map(DayLive.init)?.depAbs ?? known(f.depAbs), lands = last?.arrAbs ?? known(l.arrAbs)
        // By this iPhone's clock: a Hong Kong morning departure is still this evening in Los Angeles.
        let local = leaves.map { Day.iso.string(from: Date(timeIntervalSince1970: $0 / 1000)) } ?? f.date
        let name = local == Day.today ? "Today" : local == Day.tomorrow ? "Tomorrow" : Day.pretty(f.date)
        if passed, over || !on { return (over && now >= (leaves ?? .infinity) ? "Today" : name, plans) }
        if let leaves, let lands, now >= leaves, now < lands, !(last?.landed ?? false) { return ("In the air", plans) }
        if let lands, now >= lands || (last?.landed ?? false) { return ("Landed", plans) }
        return (name, plans)
    }

    // MARK: Every chance left

    /// The trip's own plans from this airport (A, B, C) and the airline's other nonstops that day, earliest first.
    static func chances(_ r: DayTrip, _ day: DayList?, _ marks: [String: String], _ now: Double) -> [DayChance] {
        let from = r.from
        let mine: [DayChance] = r.stuck != nil ? [] : r.opts.filter { $0.segs[0].s.dep == from }.map { o in
            let f = o.segs[0]
            let gone: DayChance.Gone? = o.segs.contains(where: \.cancelled) ? .cancelled : marks[key(f.s)] == "off" ? .off : f.dep! <= now ? .left : nil
            return DayChance(id: key(o.segs.map(\.s)), flight: o.segs.map(\.s.flight).joined(separator: " + "), time: f.time, dep: f.dep!,
                             date: f.s.date, letter: letter(o.i), segs: o.segs.map(\.s), gone: gone)
        }
        let have = Set(r.opts.flatMap { $0.segs.map { key($0.s) } })
        let rest = (day?.list ?? []).filter { $0.dep == from && !have.contains(key($0)) }.map { l in
            DayChance(id: key(l), flight: l.flight, time: l.depTime, dep: l.depAbs ?? 0, date: l.depDate, segs: [l.segment],
                      gone: (l.depAbs ?? 0) <= now ? .left : nil)
        }
        return (mine + rest).enumerated().sorted { ($0.element.dep, $0.offset) < ($1.element.dep, $1.offset) }.map(\.element)
    }

    /// The first flight after that moment that isn't in the trip: later today, else tomorrow's first.
    static func nextChance(_ chances: [DayChance], _ day: DayList?, after: Double) -> DayChance? {
        if let c = chances.first(where: { $0.letter == nil && $0.gone == nil && $0.dep > after }) { return c }
        guard let l = (day?.next ?? []).filter({ ($0.depAbs ?? 0) > after }).min(by: { ($0.depAbs ?? 0) < ($1.depAbs ?? 0) }) else { return nil }
        return DayChance(id: key(l), flight: l.flight, time: l.depTime, dep: l.depAbs ?? 0, date: l.depDate, segs: [l.segment], tomorrow: true)
    }

    struct Fallback { let letter: String; let flight: String; let x: DayFlight; let i: Int }
    /// The plan you'd fall back on: the next one of the trip after this flight, else one before it that hasn't left yet.
    static func fallback(_ r: DayTrip, _ now: Double) -> Fallback? {
        guard !r.over, r.k == 0, let from = r.segs.first?.s.dep, let dep = r.x.dep else { return nil }
        let list = r.opts.filter { o in
            o.i != r.i && !r.passed.contains { $0.i == o.i } && !o.segs.contains(where: \.cancelled) && o.segs[0].dep! > now && o.segs[0].s.dep == from
        }.enumerated().sorted { ($0.element.segs[0].dep!, $0.offset) < ($1.element.segs[0].dep!, $1.offset) }.map(\.element)
        guard let o = list.first(where: { $0.segs[0].dep! > dep }) ?? list.first else { return nil }
        return Fallback(letter: letter(o.i), flight: o.segs[0].s.flight, x: o.segs[0], i: o.i)
    }

    // MARK: The words

    /// What the board says about a trip at this moment.
    @MainActor static func card(_ r: DayTrip, _ c: DayContext) -> DayCard {
        let now = c.now, day = c.day, s = r.x.s, x = r.x, live = r.x.live, segs = r.segs, end = r.end
        let plan = "Plan\(nb)\(r.letter)"
        let off = TimeZoneNote.offset(date: s.date, time: s.time, abs: known(s.depAbs))
        func at(_ ms: Double) -> String { off.map { Clock.show(clock(ms, $0)) } ?? "" }
        func today(_ ms: Double) -> String? { off.map { date(ms, $0) } }
        func town(_ code: String) -> String { let t = c.city(code); return t.isEmpty ? code : t }
        func why(_ p: DayTrip.Passed) -> String { p.why == .cancelled ? "\(p.x.s.flight) is cancelled." : "You didn't get on \(p.x.s.flight)." }
        func card(_ kind: DayCard.Kind, _ status: DayCard.Status, _ big: String) -> DayCard {
            DayCard(kind: kind, seg: s, label: "\(s.flight), \(s.dep) to \(s.arr)", status: status, big: big)
        }

        if r.over, let lost = r.lost {
            // The next one from now. Cancelled well ahead: the one nearest after its time that day, else the last before it.
            let far = lost.why == .cancelled && r.stuck == nil && lost.x.dep! - now > 12 * hour
            let open = c.chances.filter { $0.letter == nil && $0.gone == nil }
            let n = (far ? open.first { $0.dep > lost.x.dep! } ?? open.last : nil) ?? nextChance(c.chances, day, after: now + lastIn)
            let to = town(end)
            // Where "Other flights" looks: that day, or from 7 PM on the day of the next flight (nothing much is left tonight).
            let here = today(now) ?? s.date
            let evening = here > s.date || (here == s.date && off.map { clock(now, $0) >= "19:00" } ?? false)
            let from = r.from
            let when = evening && (n.map { $0.date > s.date } ?? false) ? n!.date : here > s.date ? here : s.date
            var b = card(.over, lost.why == .cancelled ? .init(text: "Cancelled", tone: .bad)
                : .init(text: r.plan.options.count > 1 ? plan : "Not this one", tone: .muted), "No plans left")
            b.find = .init(from: from, to: end, date: when)
            guard let n else {
                b.text = "\(why(lost)) \(day?.loading == true ? "Looking for the next flight…" : "Look for another way to \(to).")"
                return b
            }
            let later = today(n.dep).map { $0 != s.date } ?? false
            let sameDay = today(now) == s.date
            b.seg = n.segs[0]
            b.label = "\(n.flight), \(from) to \(end)"
            b.status = .init(text: "Not in your trip", tone: .muted)
            b.big = "Next: \(show(n.time))\(later ? (sameDay ? " tomorrow" : ", \(weekday(n.date))") : "")"
            if later {
                b.text = why(lost) + " " + (day.map { !$0.failed && !$0.loading } ?? false
                    ? "There are no more \(c.airline.isEmpty ? "" : "\(c.airline) ")nonstops to \(to) \(sameDay ? "today" : "that day")." : "\(n.flight) is the first one after it.")
            } else {
                b.text = "\(why(lost)) \(n.flight) \(n.dep - now < 24 * hour ? "leaves in \(span(n.dep - now))" : "flies that day too"). It isn't in your trip yet."
            }
            b.add = .init(chance: n, letter: letter(r.plan.options.count))
            return b
        }

        let dep = x.dep!, arr = x.arr ?? x.dep!
        let nx: DayFlight? = segs.indices.contains(r.k + 1) ? segs[r.k + 1] : nil
        let lands = plus(live?.arrEst ?? s.arrTime, 0)
        let back = fallback(r, now)
        let later = nextChance(c.chances, day, after: dep)
        let noBackup = DayCard.Cell(label: "Backups", value: "None yet")
        func backCell(_ next: String) -> DayCard.Cell {
            if let back { return .init(label: "Plan\(nb)\(back.letter)", value: show(back.x.time)) }
            if let later { return .init(label: later.tomorrow ? "Tomorrow" : next, value: show(later.time)) }
            return noBackup
        }

        if dep <= now { // it has left
            let st = FlightStatus.of(status: live?.status, depAbs: dep, arrAbs: arr, depDelay: live?.delay, arrDelay: live?.arrDelay,
                                     live: live?.live ?? false, schedArrAbs: live?.schedArrAbs, now: now)
            let gate = live?.arrGate
            let arrives = DayCard.Cell(label: "Arrives", value: gate.map { "Gate \($0)" } ?? live?.arrTerminal.map { "Terminal \($0)" } ?? s.arr,
                                       was: GateMemory.was(gate, flight: s.flight, date: s.date, airport: s.arr, side: "arr"))
            var news = st.label
            for start in ["In the air · ", "In the air"] where news.hasPrefix(start) { news = String(news.dropFirst(start.count)); break }
            let status: DayCard.Status = news.isEmpty
                ? .init(text: live != nil ? "On time" : "In the air", tone: live != nil ? .ok : st.tone.day)
                : .init(text: news.prefix(1).uppercased() + news.dropFirst(), tone: st.tone.day)
            if r.ask {
                var b = card(.ask, status, "Did you get on?")
                b.ask = true
                b.text = r.landed ? "\(s.flight) landed\(lands.isEmpty ? "" : " at \(lands)")."
                    : "\(s.flight) \(live?.flying == true ? "left" : "was due to leave") at \(show(x.time))\(lands.isEmpty ? "" : " and lands at \(lands)")."
                if !r.landed { b.cells = [arrives, .init(label: "Lands in", value: span(arr - now)), backCell("Next flight")] }
                return b
            }
            var b = card(.air, status, lands.isEmpty ? "In the air" : "Lands \(lands)")
            b.plus = s.plusDays
            b.text = "In \(span(arr - now))\(gate.map { ", at gate \($0)" } ?? "")."
            if let nx {
                let spare = round((nx.dep! - arr) / 60000)
                if nx.cancelled { b.text += " \(nx.s.flight) is cancelled." }
                else if spare < 0 { b.text += " You'd miss \(nx.s.flight) at \(show(nx.time))." }
                else {
                    b.text += " Then \(nx.s.flight) at \(show(nx.time))\(nx.live?.gate.map { " from gate \($0)" } ?? "")"
                        + "\(spare < 40 ? ", only \(spare)\(nb)min to change planes" : "")."
                }
                if nx.cancelled || spare < 0 { b.find = .init(from: nx.s.dep, to: end, date: nx.s.date) }
            }
            b.cells = [.init(label: "Left", value: show(x.time)), arrives,
                       nx.map { .init(label: "Next flight", value: show($0.time)) } ?? .init(label: "Bags", value: live?.baggage.map { "Belt \($0)" } ?? "—")]
            b.track = min(1, max(0, (now - dep) / max(1, arr - dep)))
            return b
        }

        // Still to leave.
        let gate = live?.gate
        let gateCell: DayCard.Cell = gate == nil && live?.terminal != nil ? .init(label: "Terminal", value: live!.terminal!)
            : .init(label: "Gate", value: gate ?? "—", was: GateMemory.was(gate, flight: s.flight, date: s.date, airport: s.dep))
        let lead = boardingLead(s.aircraft)
        let boardAt = dep - Double(lead) * 60000
        let boardsAt = plus(x.time, -lead)
        let boards = DayCard.Cell(label: "Boards", value: boardsAt.isEmpty ? "—" : boardsAt)
        let thereAt = Self.thereAt(x, lead: c.lead)
        let there = DayCard.Cell(label: "Be there by", value: { let t = at(thereAt); return t.isEmpty ? plus(x.time, -c.lead) : t }())
        // With the drive known, when to leave comes first; then when to be there.
        let goAt: Double? = off == nil ? nil : c.drive.map { Self.goAt(there: thereAt, drive: $0) }
        let start = goAt.flatMap { $0 > now ? DayCard.Cell(label: "Leave by", value: at($0)) : nil } ?? there
        let lateBy = live?.delay ?? 0, late = lateBy >= 15
        let reason = live?.why.map { times($0.text) } ?? ""
        let say = c.seats?.chance
        let travelDay = dep - now <= 10 * hour || today(now) == s.date
        let spares = r.opts.filter { o in
            o.i != r.i && !r.passed.contains { $0.i == o.i } && !o.segs.contains(where: \.cancelled) && o.segs[0].dep! > now
        }.count
        let backups = DayCard.Cell(label: "Backups", value: spares > 0 ? "\(spares) saved" : "None yet")
        let moment = Date(timeIntervalSince1970: now / 1000)
        let seen = DayCard.Cell(label: "Seen", value: c.seats.map { n in
            let a = Clock.ago(n.at, now: moment)
            return a.hasPrefix("just") ? "Just" + a.dropFirst(4) : a
        } ?? "Not yet")
        let landing = plus(segs.last?.live?.arrEst ?? segs.last?.s.arrTime, 0)
        let wx: DayCard.Cell = c.weather.isEmpty ? .init(label: "Lands", value: landing.isEmpty ? "—" : landing) : .init(label: "In \(town(end))", value: c.weather)
        let dead = r.lost.flatMap { $0.why == .cancelled ? "\($0.x.s.flight) is cancelled, so \(plan) counts now. " : nil } ?? ""
        let leaves = show(x.time)

        if !travelDay {
            let n = off.map { days(from: date(now, $0), to: s.date) } ?? 0
            let status = DayCard.Status(text: n == 1 ? "Tomorrow, \(leaves)" : n < 7 ? "\(weekday(s.date)) \(leaves)"
                : "\(iso.date(from: s.date).map { short.string(from: $0) } ?? s.date), \(leaves)", tone: .plain)
            if r.on {
                var b = card(.early, status, "You're on")
                b.text = "Your seat is set for this one."
                b.line = .full; b.cells = [there, boards, wx]
                return b
            }
            if dep - now > 28 * hour {
                // The day before at about the same hour, when the first reminder comes too (9 AM to 9 PM).
                let h = min(20, max(9, off.map { Int(clock(dep, $0).prefix(2)) ?? 12 } ?? 12))
                let before = add(-1, to: s.date)
                var b = card(.early, status, "\(say?.word ?? c.level), for now")
                b.text = dead + (say != nil ? "The numbers move a lot until the day before, so look again then."
                    : "Too early for real numbers. They move a lot until the day before.")
                b.line = .plain
                let hourText = Clock.is24 ? String(format: "%02d:00", h) : "\(h % 12 == 0 ? 12 : h % 12)\(Clock.gap)\(h < 12 ? "AM" : "PM")"
                b.cells = [backups, .init(label: "Check loads", value: "\(today(now) == before ? "Today" : weekday(before)) \(hourText)"), wx]
                return b
            }
            var b = card(.before, status, say.map { "\($0.word) so far" } ?? "Check loads today")
            b.text = dead + (say != nil ? "Loads still move a lot on the day, so look again before you go."
                : "From now on the numbers mean something. Look again before you go.")
            b.line = say != nil ? .plain : .full
            b.cells = [backups, start, wx]
            return b
        }

        let planWord = r.passed.isEmpty ? "" : "\(plan), "
        // A plan for another day (tonight's are gone): "tomorrow" or "Fri".
        let onDay = off.map { date(now, $0) == s.date ? "" : date(now + 24 * hour, $0) == s.date ? "tomorrow" : weekday(s.date) } ?? ""
        let soon = live?.live == true && dep - now < 3 * hour
        let status: DayCard.Status = late ? .init(text: "\(planWord)\(Clock.span(lateBy)) late", tone: .warn)
            : .init(text: !planWord.isEmpty ? planWord + (!onDay.isEmpty ? onDay : soon ? "on time" : leaves) : "\(leaves)\(soon ? ", on time" : "")",
                    tone: soon ? .ok : .plain)
        let swap = live?.swap.flatMap { $0.smaller ? " A smaller plane now, about \($0.to.seats) seats." : nil } ?? ""

        if late, now < boardAt {
            var advice = ""
            if let nx, x.landsKnown {
                let spare = round((nx.dep! - arr) / 60000)
                if spare < 0 { advice = "You'd miss \(nx.s.flight) in \(town(nx.s.dep))\(back.map { ", so look at Plan\(nb)\($0.letter)" } ?? "")." }
                else if spare < 40 { advice = "That leaves \(spare) min to change planes in \(town(nx.s.dep))." }
            }
            if advice.isEmpty, !r.on {
                // A flight that was due after this one and now leaves before it.
                let mine = key(segs.map(\.s))
                if let first = c.chances.first(where: { $0.id != mine && $0.gone == nil && $0.dep > now + lastIn && $0.dep < dep && $0.dep >= (known(s.depAbs) ?? 0) }) {
                    advice = "\(first.letter.map { "Plan\(nb)\($0), \(first.flight)," } ?? first.flight) now leaves first, at \(show(first.time)). Check its loads."
                } else if let back, back.x.dep! > dep {
                    advice = "You leave before Plan\(nb)\(back.letter) either way, so stay with this one."
                }
            }
            var b = card(.late, status, "Now \(leaves)")
            let words = [reason, advice].filter { !$0.isEmpty }.joined(separator: " ")
            b.text = !words.isEmpty ? words : s.time != nil ? "It was due to leave at \(show(s.time))." : "It leaves later than planned."
            b.line = .full
            b.cells = [r.k == 0 && now < thereAt && !r.on ? start : gateCell, boards, backCell("Next flight")]
            return b
        }

        let names = "Standby names are called last."
        if now >= boardAt {
            let closing = now >= dep - lastIn
            var b = card(.gate, status, closing ? "Leaves in" : "Doors close in")
            b.tail = span((closing ? dep : dep - lastIn) - now)
            b.line = .full; b.ask = !r.on
            if r.on {
                var miss = ""
                if let nx {
                    if nx.cancelled { miss = " \(nx.s.flight) in \(town(nx.s.dep)) is cancelled." }
                    else if x.landsKnown, nx.dep! < arr { miss = " You'd miss \(nx.s.flight) in \(town(nx.s.dep))." }
                }
                b.text = "You're on. Boarding now\(gate.map { " at \($0)" } ?? "").\(miss)"
                b.cells = [gateCell, .init(label: "Leaves", value: leaves), wx]
            } else {
                if closing {
                    b.text = "The doors are closing."
                    if let back { b.text += " If you don't get on, Plan\(nb)\(back.letter) is \(back.flight) at \(show(back.x.time))." }
                    else if let later { b.text += " If you don't get on, the next one is \(later.flight) at \(show(later.time))\(later.tomorrow ? " tomorrow" : "")." }
                } else {
                    b.text = "Stay near \(gate ?? "the gate"). \(names)"
                }
                b.cells = [gateCell, seen, backCell("Next flight")]
            }
            return b
        }

        if let lost = r.lost, r.k == 0 {
            var b = card(.next, status, "Next: \(leaves)\(onDay == "tomorrow" ? " tomorrow" : onDay.isEmpty ? "" : ", \(onDay)")")
            b.text = "\(lost.why == .cancelled ? "\(lost.x.s.flight) is cancelled. " : "")\(s.flight) leaves in \(span(dep - now))"
                + "\(gate.map { " from gate \($0)" } ?? "").\(reason.isEmpty ? "" : " \(reason)")"
            b.line = .full
            b.cells = [now < thereAt && lost.x.dep! > now ? start : gateCell, boards, backCell("After that")]
            return b
        }
        if r.k == 0, now < thereAt {
            let on = r.on ? "You're on this one. " : "", news = reason.isEmpty ? swap : " \(reason)"
            if let goAt, let drive = c.drive {
                var b = card(.go, status, now < goAt ? "Leave by \(at(goAt))" : "Leave now")
                let way = "\(on)About \(span(Double(drive) * 60000)) by car", early = dep - now - Double(drive) * 60000
                b.text = now < goAt ? "\(way), then \(TimeZoneNote.hours(c.lead)) at the airport.\(news)"
                    : early < lastIn ? "\(way), so you'd get there too late for this one."
                    : "\(way). You'd be there at \(at(dep - early)), \(span(early)) before it leaves.\(news)"
                b.line = .full
                b.cells = [there, gateCell, boards]
                return b
            }
            var b = card(.go, status, "Be there by \(there.value)")
            b.text = "\(on)That's \(TimeZoneNote.hours(c.lead)) before it leaves.\(news)"
            b.line = .full
            b.cells = [gateCell, boards, r.on ? wx : seen]
            return b
        }
        var b = card(.gate, status, "Boards in")
        b.tail = span(boardAt - now)
        b.text = (r.k > 0 && gate != nil ? "From gate \(gate!) in \(town(s.dep))." : gate.map { "Be near \($0) by then." } ?? "The gate isn't posted yet.")
            + (r.on ? " You're on this one." : !reason.isEmpty ? " \(reason)" : " \(names)\(swap)")
        b.line = .full
        b.cells = [gateCell, boards, r.on ? wx : backCell("Next flight")]
        return b
    }
}

extension FlightStatus.Tone {
    var day: DayCard.Tone {
        switch self { case .ok: return .ok; case .warn: return .warn; case .bad: return .bad; case .info: return .info; case .muted: return .muted }
    }
}

extension ItinLeg {
    /// The flight as Home saves it.
    var segment: Segment {
        Segment(flight: flight, airline: airline ?? String(flight.prefix(2)), dep: dep, arr: arr, date: depDate, time: depTime, arrTime: arrTime,
                depAbs: depAbs, arrAbs: arrAbs, aircraft: aircraft)
    }
}

// MARK: - Every chance left today: the day on a line

/// Where the day's flights sit on the line and which of them get words. The handle is when you're at the gate: now, until
/// you drag it. Behind it the flights are gone; what's ahead is what's left. (The website's DayLine, the same steps.)
struct DayLineLayout {
    /// Half the handle's touch area: its middle travels this far from both ends.
    static let r = 22.0
    let items: [DayChance]
    let spots: [Double]
    /// The flights with their time written above them.
    let words: Set<String>
    let first: Double
    let last: Double
    let width: Double

    /// Gone flights: only your own plans, and only the last few hours of them.
    static func shown(_ chances: [DayChance], _ now: Double) -> [DayChance] {
        chances.filter { $0.gone == nil || ($0.letter != nil && $0.dep > now - 4 * DayRules.hour) }
    }

    init(_ chances: [DayChance], now: Double, width w: Double) {
        let items = Self.shown(chances, now)
        self.items = items
        width = w
        let r = Self.r
        let lo = min(now, items.map(\.dep).min() ?? now), hi = max(now + DayRules.hour, items.map(\.dep).max() ?? now)
        // Room for half a label at both ends, so the first and last flight's words fit on the card.
        let inset = min(0.2, max(0, 32 - r) / max(1, w - 2 * r))
        let wide = (hi - lo) / (1 - 2 * inset)
        first = lo - inset * wide
        last = hi + inset * wide
        let (a, b) = (first, last)
        func x(_ ms: Double) -> Double { r + (ms - a) / (b - a) * (w - 2 * r) }
        func room(_ i: Int) -> Double {
            let one = items[i].letter != nil, other = items[i - 1].letter != nil
            return one && other ? 22 : one || other ? 17 : 11
        }
        var spots = items.map { x($0.dep) }
        if items.count > 1 {
            let tight = min(1, (w - 24) / max(1, (1..<items.count).reduce(0) { $0 + room($1) })) // a very busy route
            for i in 1..<items.count { spots[i] = max(spots[i], spots[i - 1] + room(i) * tight) }
            var lim = w - 10
            for i in stride(from: items.count - 1, through: 0, by: -1) {
                spots[i] = min(spots[i], lim)
                lim = spots[i] - (i > 0 ? room(i) * tight : 0)
            }
        }
        self.spots = spots
        // Words for the flights that matter most (yours, then the last one); the rest are dots where there's no room.
        let end = items.last { $0.gone == nil }?.id
        func rank(_ c: DayChance) -> Int { c.letter != nil && c.gone == nil ? 0 : c.id == end ? 1 : c.letter != nil ? 2 : 3 }
        var placed: [Int] = []
        for i in items.indices.sorted(by: { (rank(items[$0]), items[$0].dep, $0) < (rank(items[$1]), items[$1].dep, $1) })
        where placed.allSatisfy({ abs(spots[$0] - spots[i]) >= 68 }) { placed.append(i) }
        words = Set(placed.map { items[$0].id })
    }

    func x(_ ms: Double) -> Double { Self.r + (ms - first) / (last - first) * (width - 2 * Self.r) }
    /// The moment under a finger, in 5-minute steps; back at now when it's there or before it.
    func moment(at x: Double, now: Double) -> Double? {
        let ms = first + (min(width - Self.r, max(Self.r, x)) - Self.r) / max(1, width - 2 * Self.r) * (last - first)
        let step = (ms / 300_000).rounded() * 300_000
        return step <= now + 150_000 ? nil : min(step, last)
    }

    /// The doors have closed by then (or it's gone already).
    static func gone(_ c: DayChance, at t: Double) -> Bool { c.gone != nil || c.dep - DayRules.lastIn <= t }

    struct Say: Equatable { let left: Int; let title: String; let text: String }
    /// "4 chances left today" and what happens to the last one.
    static func say(_ items: [DayChance], day: DayList, at t: Double, off: Int?, airline: String) -> Say {
        let left = items.filter { !gone($0, at: t) }
        let n = left.count
        let clock = off.map { Clock.show(DayRules.clock(t, $0)) } ?? ""
        if day.loading { return Say(left: n, title: "Your chances today", text: "Looking for the day's other flights…") }
        let morning = day.next.min { ($0.depAbs ?? 0) < ($1.depAbs ?? 0) }
        // Couldn't look up the day's other flights: only what's in the trip.
        let today = day.failed ? "in this trip" : "today"
        guard let end = left.last else {
            return Say(left: 0, title: "Nothing left today", text: morning.map {
                "The next \(airline.isEmpty ? "" : "\(airline) ")nonstop is \($0.flight) at \(Clock.show($0.depTime)) tomorrow."
            } ?? "Look at tomorrow, or at another way there.")
        }
        let last = "At the gate at \(clock). The last one is \(end.flight) at \(DayRules.show(end.time))."
        return Say(left: n, title: n > 1 ? "\(n) chances left \(today)" : "1 chance left \(today)",
                   text: n > 1 ? last : morning.map { "Miss \(end.flight) at \(DayRules.show(end.time)) and the next flight is \(Clock.show($0.depTime)) tomorrow." } ?? last)
    }
}

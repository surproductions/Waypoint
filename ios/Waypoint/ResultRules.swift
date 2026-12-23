import Foundation

// One line per result (Dec 2026, phase 2 of the design plan): what each way to get there says, which one is the best
// chance, and in which order they come. The website has the same rules (app.jsx "One line per result": chanceRank,
// ItinCard, ResultList): keep the two in step. Only Foundation here, no views, so the words can be checked against the
// website's on made-up searches without a Mac. The views are in ResultList.swift.

// MARK: - What a search answers (GET /api/search)

struct SearchReply: Decodable {
    let itineraries: [Itin]
    let warnings: [String]
    let source: String?
    let quotaNotice: String?
    let uncheckedNote: String?
    enum CodingKeys: String, CodingKey { case itineraries, warnings, source, quotaNotice, uncheckedNote }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        itineraries = ((try? c.decode([Lossy<Itin>].self, forKey: .itineraries)) ?? []).compactMap(\.value)
        warnings = (try? c.decode([String].self, forKey: .warnings)) ?? []
        source = c.str(.source)
        quotaNotice = c.str(.quotaNotice)
        uncheckedNote = c.str(.uncheckedNote)
    }
}

struct Itin: Decodable, Identifiable {
    /// Between two flights: where, and how long.
    struct Layover: Decodable, Hashable { let airport: String; let minutes: Int }
    let id: String
    let stops: Int
    let totalMin: Int
    let legs: [ItinLeg]
    let layovers: [Layover]
    /// What a ticket costs right now (Google Flights answered the search).
    let price: Double?
    var dest: String? = nil // which To airport it was searched for (nearby airports)
    func tagged(_ d: String) -> Itin { var c = self; c.dest = d; return c }
    /// When its first flight leaves, by the timetable.
    var leaves: Double { legs.first?.depAbs ?? 0 }
    enum CodingKeys: String, CodingKey { case id, stops, totalMin, legs, layovers, price }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        legs = ((try? c.decode([Lossy<ItinLeg>].self, forKey: .legs)) ?? []).compactMap(\.value)
        id = c.str(.id) ?? legs.map(\.flight).joined(separator: "-")
        stops = Int(c.num(.stops) ?? Double(max(0, legs.count - 1)))
        totalMin = Int(c.num(.totalMin) ?? 0)
        layovers = ((try? c.decode([Lossy<Layover>].self, forKey: .layovers)) ?? []).compactMap(\.value)
        price = c.num(.price)
    }
}

struct ItinLeg: Decodable {
    let flight, dep, arr, depDate, depTime, arrTime: String
    let airline, arrDate, aircraft, aircraftName, operatedBy: String?
    let depTerminal, codeshareOf, arrIcao: String?
    let alsoSoldAs: [String]
    /// "match" or "corrected" once checked against the airline's dated schedule; the weekly timetable's time before that.
    let verified, airlabsDep: String?
    /// The day the weekly timetable last changed this flight.
    let updated: String?
    /// The arrival is given in UTC (the airport's time zone isn't known).
    let arrUtc: Bool
    let depAbs, arrAbs: Double?
    enum CodingKeys: String, CodingKey {
        case flight, dep, arr, depDate, depTime, arrTime, airline, arrDate, aircraft, aircraftName, operatedBy
        case depTerminal, codeshareOf, arrIcao, alsoSoldAs, verified, airlabsDep, updated, arrUtc, depAbs, arrAbs
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard let f = c.str(.flight), let d = c.str(.dep), let a = c.str(.arr), let dd = c.str(.depDate) else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "leg"))
        }
        flight = f; dep = d; arr = a; depDate = dd
        depTime = c.str(.depTime) ?? ""; arrTime = c.str(.arrTime) ?? ""
        airline = c.str(.airline); arrDate = c.str(.arrDate); aircraft = c.str(.aircraft)
        aircraftName = c.str(.aircraftName); operatedBy = c.str(.operatedBy)
        depTerminal = c.str(.depTerminal); codeshareOf = c.str(.codeshareOf); arrIcao = c.str(.arrIcao)
        alsoSoldAs = (try? c.decode([String].self, forKey: .alsoSoldAs)) ?? []
        verified = c.str(.verified); airlabsDep = c.str(.airlabsDep); updated = c.str(.updated)
        arrUtc = c.bool(.arrUtc)
        depAbs = c.num(.depAbs); arrAbs = c.num(.arrAbs)
    }
    var airlineCode: String { airline ?? String(flight.prefix(2)) }
}

/// Recent ticket prices other people found (GET /api/fares, Aviasales): a guide, and a hint how full a flight is.
struct Fares: Decodable {
    struct Hit: Decodable { let price: Double; let stops: Int? }
    private struct Cheapest: Decodable { let price: Double }
    let roundTrip: Bool
    let cheapest: Double?
    let byFlight: [String: Hit]
    /// "DL|0" → the airline's lowest price with that many stops.
    let byAirlineStops: [String: Double]
    let byAirline: [String: Double]
    enum CodingKeys: String, CodingKey { case roundTrip, cheapest, byFlight, byAirlineStops, byAirline }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        roundTrip = c.bool(.roundTrip)
        cheapest = (try? c.decodeIfPresent(Cheapest.self, forKey: .cheapest))??.price
        byFlight = (try? c.decode([String: Hit].self, forKey: .byFlight)) ?? [:]
        byAirlineStops = (try? c.decode([String: Double].self, forKey: .byAirlineStops)) ?? [:]
        byAirline = (try? c.decode([String: Double].self, forKey: .byAirline)) ?? [:]
    }
}

// MARK: - One line

struct ResultRow: Identifiable {
    /// What a ticket costs: right now (Google answered the search), what someone paid for this flight, or where the
    /// airline's prices start.
    struct Price: Hashable {
        enum Kind { case now, exact, from }
        let amount: Int
        let kind: Kind
        let roundTrip: Bool
        var text: String {
            "\(kind == .now ? "Ticket price" : kind == .exact ? "Recent ticket price" : "Tickets from") $\(amount)\(roundTrip ? " round trip" : "")"
        }
    }

    let it: Itin
    /// Waypoint's guess for each flight, and the numbers someone saw for it.
    let odds: [Odds]
    let seats: [SeatNumbers?]
    /// Its place for "Best chance": lower is better.
    let rank: Double
    /// The flight that's hardest to get on: it answers for the whole trip.
    let hardest: Int
    let price: Price?
    /// Its first flight has left.
    let left: Bool
    /// How many leave after it for the same airport.
    let later: Int
    var best = false
    var id: String { it.id }
    var one: Bool { it.legs.count == 1 }
    /// Days between leaving and landing.
    var plusDays: Int {
        guard let a = it.legs.first?.depDate, let b = it.legs.last?.arrDate else { return 0 }
        return DayRules.days(from: a, to: b)
    }
    /// "Red-eye" or "Overnight".
    var night: String? {
        guard let l = it.legs.last, !l.arrUtc else { return nil }
        return NightFlight.kind(dep: it.legs.first?.depTime, arr: l.arrTime, plus: plusDays, minutes: Double(it.totalMin))
    }
}

enum ResultRules {
    /// As many lines as are drawn at first; the rest come with a tap.
    static let page = 40

    /// A flight's place in line for "Best chance": numbers someone saw beat Waypoint's guess, then the guess's score.
    static func rank(_ seats: SeatNumbers?, _ odds: Odds) -> Double {
        if let s = seats, let ahead = s.ahead {
            let spare = s.open - ahead - max(1, s.party)
            return spare >= 5 ? -Double(min(spare, 90)) / 100 : spare >= 0 ? 1.5 - Double(spare) / 10 : 4 + Double(min(-spare, 90)) / 100
        }
        let level: Double = odds.level == .light ? 1 : odds.level == .moderate ? 2 : 3
        return level + Double(max(0, min(200, odds.score))) / 1000
    }

    /// Every way there as a line, in the order asked for ("depart", "chance", "duration", "stops"); the best chance among
    /// the ones shown first is marked. all: the whole answer; stops and dest: what's picked from it.
    static func rows(_ all: [Itin], stops: Set<Int>, dest: String, sort: String, fares: Fares?, shown: Int, now: Double,
                     seats: (ItinLeg) -> SeatNumbers?) -> [ResultRow] {
        let list = all.filter { !$0.legs.isEmpty && stops.contains(min($0.stops, 3)) && (dest.isEmpty || $0.dest == dest) }
        // More flights on a route means more chances: how many nonstops the answer has for each of a trip's flights.
        var nonstops: [String: Set<String>] = [:]
        for it in all where it.stops == 0 { if let l = it.legs.first { nonstops["\(l.dep)>\(l.arr)", default: []].insert(l.flight) } }
        var out = list.map { it -> ResultRow in
            let price = price(it, fares)
            let ratio: Double? = price.flatMap { p in p.kind == .exact ? fares?.cheapest.map { $0 > 0 ? Double(p.amount) / $0 : 0 } : nil }
            let odds = it.legs.enumerated().map { i, l in
                Odds.estimate(date: l.depDate, time: l.depTime.isEmpty ? nil : l.depTime, aircraft: l.aircraft, freq: nonstops["\(l.dep)>\(l.arr)"]?.count,
                              fareRatio: i == 0 && ratio != 0 ? ratio : nil) ?? Odds(score: 50, level: .moderate, reasons: [])
            }
            let seen = it.legs.map(seats)
            // Numbers that are old don't decide the order any more; the line still shows them, paler.
            let fresh = zip(it.legs, seen).map { l, s in s.flatMap { $0.age(depAbs: l.depAbs, now: Date(timeIntervalSince1970: now / 1000)) < 2 ? $0 : nil } }
            let ranks = zip(seen, odds).map(rank)
            return ResultRow(it: it, odds: odds, seats: seen, rank: zip(fresh, odds).map(rank).max() ?? 0,
                             hardest: ranks.firstIndex(of: ranks.max() ?? 0) ?? 0, price: price, left: it.leaves <= now,
                             later: list.reduce(0) { $0 + ($1.dest == it.dest && $1.leaves > it.leaves ? 1 : 0) })
        }
        let order = Array(out.enumerated())
        func by(_ less: (ResultRow, ResultRow) -> Bool?) -> [ResultRow] {
            order.sorted { a, b in less(a.element, b.element) ?? (a.offset < b.offset) }.map(\.element)
        }
        func first<T: Comparable>(_ a: T, _ b: T) -> Bool? { a == b ? nil : a < b }
        switch sort {
        case "stops": out = by { first($0.it.stops, $1.it.stops) ?? first($0.it.totalMin, $1.it.totalMin) }
        case "duration": out = by { first($0.it.totalMin, $1.it.totalMin) }
        case "chance": out = by { first($0.left ? 1 : 0, $1.left ? 1 : 0) ?? first($0.rank, $1.rank) ?? first($0.it.leaves, $1.it.leaves) }
        default: out = by { first($0.it.leaves, $1.it.leaves) }
        }
        // The best of what's still to leave (a tie goes to the earlier one: more flights after it).
        let open = out.indices.prefix(shown).filter { !out[$0].left }
        if open.count > 1, let b = open.min(by: { (out[$0].rank, out[$0].it.leaves) < (out[$1].rank, out[$1].it.leaves) }) { out[b].best = true }
        return out
    }

    /// The exact price for its first flight when someone found one, otherwise where the airline's prices start for this
    /// number of stops (or any).
    static func price(_ it: Itin, _ fares: Fares?) -> ResultRow.Price? {
        if let p = it.price { return .init(amount: Int(p.rounded()), kind: .now, roundTrip: false) }
        guard let fares, let l = it.legs.first else { return nil }
        let numbers = [l.flight] + l.alsoSoldAs
        for n in numbers {
            if let hit = fares.byFlight[n], hit.stops == nil || hit.stops == it.stops {
                return .init(amount: Int(hit.price.rounded()), kind: .exact, roundTrip: fares.roundTrip)
            }
        }
        let airlines = numbers.map { String($0.prefix(2)) }
        let from = airlines.compactMap { fares.byAirlineStops["\($0)|\(it.stops)"] }.first ?? airlines.compactMap { fares.byAirline[$0] }.first
        return from.map { .init(amount: Int($0.rounded()), kind: .from, roundTrip: fares.roundTrip) }
    }

    // MARK: words

    /// "DL456, 5h 5m, big plane", "DL100 + DL200, 7h 50m, 1 stop in MSP". day: the day searched; to: the airport
    /// searched, for the ones that land at another one nearby.
    static func line(_ r: ResultRow, day: String, to: String) -> String {
        guard let first = r.it.legs.first else { return "" }
        var w: [String] = []
        if first.depDate != day { w.append(Day.label(first.depDate)) }
        w.append(r.it.legs.map(\.flight).joined(separator: " + "))
        if let d = r.it.dest, d != to { w.append("to\(DayRules.nb)\(d)") }
        w.append(whole(Clock.span(r.it.totalMin)))
        if r.one {
            switch Odds.size(first.aircraft) {
            case .wide?: w.append(whole("big plane"))
            case .regional?: w.append(whole("small plane"))
            default: break
            }
        } else {
            w.append(whole("\(r.it.stops) stop\(r.it.stops == 1 ? "" : "s") in \(r.it.legs.dropLast().map(\.arr).joined(separator: " and "))"))
        }
        return w.joined(separator: ", ")
    }
    /// With spaces that don't break.
    private static func whole(_ s: String) -> String { s.replacingOccurrences(of: " ", with: DayRules.nb) }

    /// "2 more after it", "Last one today".
    static func after(_ r: ResultRow, today: Bool) -> String {
        r.later == 0 ? (today ? "Last one today" : "Last one that day") : "\(r.later) more after it"
    }

    /// The line for VoiceOver: "Best chance, 12:30 PM to 2:35 PM, DL456, 5 hours 5 minutes, standby estimate moderate, 2 more
    /// after it".
    static func spoken(_ r: ResultRow, day: String, to: String, today: Bool, now: Date = Date()) -> String {
        guard let first = r.it.legs.first, let last = r.it.legs.last else { return "" }
        var times = "\(Clock.show(first.depTime)) to \(Clock.show(last.arrTime))"
        if r.plusDays == 1 { times += " the next day" } else if r.plusDays > 1 { times += " \(r.plusDays) days later" }
        let words = line(r, day: day, to: to).replacing(#/\b(\d+)h\b/#) { "\($0.output.1) hour\($0.output.1 == "1" ? "" : "s")" }
            .replacing(#/\b(\d+)m\b/#) { "\($0.output.1) minute\($0.output.1 == "1" ? "" : "s")" }
        var out = r.best ? ["Best chance", times, words] : [times, words]
        if r.left { out.append("already left") } else {
            out.append(r.seats[r.hardest]?.spoken(now: now) ?? "standby estimate \(r.odds[r.hardest].level.rawValue.lowercased())")
            out.append(after(r, today: today))
        }
        return out.joined(separator: ", ")
    }

    /// "Delta · Boeing 757-200 · Terminal S": what's behind one flight's line.
    static func facts(_ l: ItinLeg, airline: String?) -> [String] {
        var out: [String] = []
        if let airline { out.append(airline) }
        if let p = l.aircraftName ?? l.aircraft { out.append(p) }
        if let t = l.depTerminal { out.append("Terminal \(t)") }
        if let c = l.codeshareOf { out.append("Operated as \(c)") }
        if let o = l.operatedBy { out.append("Operated by \(o)") }
        if !l.alsoSoldAs.isEmpty { out.append("Also sold as \(l.alsoSoldAs.prefix(3).joined(separator: ", "))") }
        return out
    }

    /// Times that were put right, or that are old.
    static func note(_ l: ItinLeg, now: Double) -> String? {
        if l.verified == "corrected" {
            return "The airline's schedule says \(Clock.show(l.depTime))\(l.airlabsDep.map { " (its weekly timetable said \(Clock.show($0)))" } ?? "")."
        }
        if l.verified == nil, let u = l.updated, let d = DayRules.midnight(u), now - d > 30 * 86400e3 {
            return "These times were last updated \(Day.pretty(u))."
        }
        return nil
    }

    /// "1h 15m to change planes in MSP (tight, overnight)" after flight i, and whether to look out.
    static func change(_ it: Itin, after i: Int, weather: String = "") -> (text: String, warn: Bool)? {
        guard it.layovers.indices.contains(i), it.legs.indices.contains(i + 1) else { return nil }
        let lay = it.layovers[i], next = it.legs[i + 1]
        var warn: [String] = lay.minutes < 60 ? ["tight"] : []
        if let a = it.legs[i].arrDate, next.depDate != a { warn.append("overnight") } else if lay.minutes >= 360 { warn.append("long") }
        if !weather.isEmpty { warn.append(weather) }
        return ("\(Clock.span(lay.minutes)) to change planes in \(lay.airport)\(warn.isEmpty ? "" : " (\(warn.joined(separator: ", ")))")", !warn.isEmpty)
    }

    /// "Waypoint's guess: a quiet month, early flight." for the flight that's hardest to get on; nothing when someone saw numbers.
    static func why(_ r: ResultRow) -> String? {
        guard r.seats[r.hardest] == nil else { return nil }
        let w = r.odds[r.hardest].reasons.map(\.text).joined(separator: ", ")
        return w.isEmpty ? nil : "Waypoint's guess: \(w)."
    }
}

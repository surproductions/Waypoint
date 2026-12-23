import Foundation
import SwiftUI

// More of what /api/flight sends (the same data the website's flight page shows).

struct Cabin: Decodable, Hashable {
    struct Class: Decodable, Hashable {
        let name: String
        let seats: Int?
        enum CodingKeys: String, CodingKey { case name, seats }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            name = c.str(.name) ?? ""
            seats = c.num(.seats).map { Int($0) }
        }
    }
    let classes: [Class]
    let total: Int?
    let checked: Bool
    let note: String?
    enum CodingKeys: String, CodingKey { case classes, total, checked, note }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        classes = ((try? c.decode([Lossy<Class>].self, forKey: .classes)) ?? []).compactMap(\.value)
        total = c.num(.total).map { Int($0) }
        checked = c.bool(.checked)
        note = c.str(.note)
    }
}

struct Metar: Decodable, Hashable {
    let category, wx, name: String?
    let tempF, windDir, windKt, gustKt, visibility: Double?
    enum CodingKeys: String, CodingKey { case category, wx, name, tempF, windDir, windKt, gustKt, visibility }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        category = c.str(.category); wx = c.str(.wx); name = c.str(.name)
        tempF = c.num(.tempF); windDir = c.num(.windDir); windKt = c.num(.windKt); gustKt = c.num(.gustKt)
        visibility = c.num(.visibility)
    }
}

struct Forecast: Decodable, Hashable {
    let condition: String?
    let tempF, windKt, gustKt, precipChance: Double?
    let storm: Bool
    enum CodingKeys: String, CodingKey { case condition, tempF, windKt, gustKt, precipChance, storm }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        condition = c.str(.condition); tempF = c.num(.tempF); windKt = c.num(.windKt); gustKt = c.num(.gustKt)
        precipChance = c.num(.precipChance); storm = c.bool(.storm)
    }
}

struct LegWeather: Decodable, Hashable {
    struct Side: Decodable, Hashable { let now: Metar?; let forecast: Forecast? }
    let dep: Side?
    let arr: Side?
}

struct Inbound: Decodable, Hashable {
    let flight, from, expectedArr: String?
    let lateBy, likelyDelay: Double?
    enum CodingKeys: String, CodingKey { case flight, from, expectedArr, lateBy, likelyDelay }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        flight = c.str(.flight); from = c.str(.from); expectedArr = c.str(.expectedArr)
        lateBy = c.num(.lateBy); likelyDelay = c.num(.likelyDelay)
    }
}

struct AirlineSchedule: Decodable, Hashable {
    let schedDep, schedArr: String?
    enum CodingKeys: String, CodingKey { case schedDep, schedArr }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schedDep = c.str(.schedDep); schedArr = c.str(.schedArr)
    }
}

struct AirportNames: Decodable, Hashable { let dep: String?; let arr: String? }

// MARK: - Status pill (same rules as the website's flightStatus)

struct FlightStatus: Equatable {
    enum Tone { case ok, warn, bad, info, muted }
    let label: String
    let tone: Tone

    var color: Color {
        switch tone {
        case .ok: return Theme.ok
        case .warn: return Theme.warn
        case .bad: return Theme.bad
        case .info: return .accentColor
        case .muted: return .secondary
        }
    }

    static func of(status: String?, depAbs: Double?, arrAbs: Double?, depDelay: Double?, arrDelay: Double?, live: Bool) -> FlightStatus {
        let s = (status ?? "").lowercased()
        let now = Date().timeIntervalSince1970 * 1000
        let dd = Int(depDelay ?? 0), ad = Int(arrDelay ?? 0)
        if s.hasPrefix("cancel") { return .init(label: "Cancelled", tone: .bad) }
        if s == "diverted" { return .init(label: "Diverted", tone: .bad) }
        if s == "incident" { return .init(label: "Incident", tone: .bad) }
        if s == "landed" {
            if let a = arrAbs, now - a > 10 * 60e3 { return .init(label: "Arrived", tone: .ok) }
            return .init(label: "Landed", tone: .ok)
        }
        if s == "active" || s == "en-route" || s == "started", let a = arrAbs, now > a + 45 * 60e3 {
            // An old "in the air" report long past its landing time: it has landed by now.
            return .init(label: "Arrived", tone: .muted)
        }
        if s == "active" || s == "en-route" || s == "started" {
            if let d = depAbs, now - d < 15 * 60e3 { return .init(label: "Departed", tone: .info) }
            if ad >= 15 { return .init(label: "In the air · \(Clock.span(ad)) late", tone: .warn) }
            return .init(label: "In the air", tone: .info)
        }
        if dd >= 15, depAbs.map({ now < $0 + 60 * 60e3 }) ?? true { return .init(label: "Delayed \(Clock.span(dd))", tone: .warn) }
        if let d = depAbs, now < d {
            if live && d - now < 3 * 3600e3 { return .init(label: "On time", tone: .ok) }
            return .init(label: "Scheduled", tone: .muted)
        }
        if let a = arrAbs, now > a { return .init(label: "Arrived", tone: .muted) }
        if let d = depAbs, now > d { return .init(label: "In the air", tone: .muted) }
        return .init(label: "Scheduled", tone: .muted)
    }
}

/// Red when a live time is later than scheduled, green when on time or early, plain without a live time.
func timeColor(best: String?, sched: String?, delay: Double?) -> Color {
    guard let best else { return .primary }
    var diff: Double? = delay
    if diff == nil, let sched, let a = minutes(best), let b = minutes(sched) {
        var d = Double(a - b)
        if d < -720 { d += 1440 }
        if d > 720 { d -= 1440 }
        diff = d
    }
    guard let diff else { return .primary }
    return diff > 0 ? Theme.bad : Theme.ok
}

func minutes(_ hhmm: String) -> Int? {
    let p = hhmm.split(separator: ":")
    guard p.count >= 2, let h = Int(p[0]), let m = Int(p[1].prefix(2)) else { return nil }
    return h * 60 + m
}

/// "25 min", "1h", "1h 5m": the same as everywhere else (Clock.span).
func fmtDuration(_ mins: Double) -> String { Clock.span(mins) }

/// How long until a moment, for a cell on the board: "2h 5m", "3 days", "now".
func untilShort(_ ms: Double, now: Date = Date()) -> String {
    let mins = (ms - now.timeIntervalSince1970 * 1000) / 60000
    if mins < 1 { return "now" }
    return mins >= 2880 ? "\(Int((mins / 1440).rounded())) days" : Clock.span(mins)
}

/// "Departs in 2h 5m" / "Arrives in 40 min".
func untilText(_ ms: Double?, prefix: String) -> String? {
    guard let ms else { return nil }
    let mins = (ms - Date().timeIntervalSince1970 * 1000) / 60000
    guard mins > 0 else { return nil }
    if mins >= 2880 { return "\(prefix) in \(Int((mins / 1440).rounded())) days" }
    return "\(prefix) in \(fmtDuration(mins))"
}

// MARK: - Standby estimate (a copy of the website's legOdds: season, day, holidays, time, plane size)

struct Odds {
    enum Level: String { case light = "Light", moderate = "Moderate", heavy = "Heavy" }
    let score: Int
    let level: Level
    let reasons: [(good: Bool, text: String)]

    var color: Color {
        switch level { case .light: return Theme.ok; case .moderate: return Theme.warn; case .heavy: return Theme.bad }
    }

    private static let monthBase = [50, 35, 70, 55, 50, 75, 80, 70, 35, 50, 50, 50]
    private static let dowAdj = [12, 6, -12, -10, 4, 10, -6] // Sun..Sat
    private static let dowName = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
    private static let utc: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    private static func ymd(_ y: Int, _ m: Int, _ d: Int) -> Date {
        utc.date(from: DateComponents(year: y, month: m + 1, day: d))!
    }
    private static func shift(_ d: Date, _ n: Int) -> Date { utc.date(byAdding: .day, value: n, to: d)! }
    /// nth weekday (0 = Sunday) of month m (0-based).
    private static func nth(_ y: Int, _ m: Int, _ wd: Int, _ n: Int) -> Date {
        let first = ymd(y, m, 1)
        let w = utc.component(.weekday, from: first) - 1
        return shift(first, (wd - w + 7) % 7 + (n - 1) * 7)
    }
    private static func last(_ y: Int, _ m: Int, _ wd: Int) -> Date {
        let end = shift(ymd(y, m + 1, 1), -1)
        let w = utc.component(.weekday, from: end) - 1
        return shift(end, -((w - wd + 7) % 7))
    }
    private static func easter(_ y: Int) -> Date {
        let a = y % 19, b = y / 100, c = y % 100, d = b / 4, e = b % 4, f = (b + 8) / 25, g = (b - f + 1) / 3
        let h = (19 * a + b - d - g + 15) % 30, i = c / 4, k = c % 4, l = (32 + 2 * e + 2 * i - h - k) % 7
        let m = (a + 11 * h + 22 * l) / 451
        let month = (h + l - 7 * m + 114) / 31, day = (h + l - 7 * m + 114) % 31 + 1
        return ymd(y, month - 1, day)
    }
    private static func holidays(_ y: Int) -> [(Date, Date, String, Int)] {
        let thanks = nth(y, 10, 4, 4), mem = last(y, 4, 1), labor = nth(y, 8, 1, 1)
        let pres = nth(y, 1, 1, 3), mlk = nth(y, 0, 1, 3), eas = easter(y), jul4 = ymd(y, 6, 4)
        return [
            (ymd(y, 0, 1), ymd(y, 0, 4), "New Year return", 22),
            (shift(mlk, -3), mlk, "MLK weekend", 10),
            (shift(pres, -3), pres, "Presidents' Day weekend", 14),
            (shift(eas, -3), shift(eas, 1), "Easter weekend", 16),
            (shift(mem, -4), shift(mem, 1), "Memorial Day weekend", 20),
            (shift(jul4, -3), shift(jul4, 3), "July 4th", 18),
            (shift(labor, -4), shift(labor, 1), "Labor Day weekend", 18),
            (shift(thanks, -2), shift(thanks, -1), "Thanksgiving rush", 28),
            (thanks, thanks, "Thanksgiving Day", 0),
            (shift(thanks, 1), shift(thanks, 4), "Thanksgiving return", 26),
            (ymd(y, 11, 18), ymd(y, 11, 31), "Christmas and New Year", 24),
        ]
    }

    static func estimate(date iso: String, time: String?, aircraft: String?) -> Odds? {
        guard let d = Day.iso.date(from: iso) else { return nil }
        let comps = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .weekday], from: d)
        guard let y = comps.year, let mo = comps.month, let day = comps.day, let wd = comps.weekday else { return nil }
        let m = mo - 1, dow = wd - 1
        var score = monthBase[m]
        var reasons: [(Bool, String)] = []
        if m == 11 { score = day <= 15 ? 35 : 75 }
        if score <= 40 { reasons.append((true, m == 11 ? "early December is quiet" : "a quiet month")) }
        if score >= 70 { reasons.append((false, m == 11 ? "holiday season" : "a busy month")) }
        score += dowAdj[dow]
        if dowAdj[dow] <= -6 { reasons.append((true, "\(dowName[dow])s are lighter")) }
        if dowAdj[dow] >= 10 { reasons.append((false, "\(dowName[dow])s are busy")) }
        let utcDay = ymd(y, m, day)
        if let h = holidays(y).first(where: { utcDay >= $0.0 && utcDay <= $0.1 }) {
            score += h.3
            reasons.append(h.3 > 0 ? (false, h.2) : (true, "\(h.2) itself is quiet"))
        }
        let t = time ?? "12:00"
        let hour = Double(minutes(t) ?? 720) / 60
        if hour < 7.5 { score -= 10; reasons.append((true, "early flight")) }
        else if hour >= 15 && hour < 19 { score += 5; reasons.append((false, "evening rush")) }
        else if hour >= 21 { score -= 4 }
        if let a = aircraft {
            if a.range(of: #"^(A3[3-9]|A35|A38|B7[4-8]|B77|B78|A34|B76|IL9)"#, options: .regularExpression) != nil {
                score -= 6; reasons.append((true, "big plane"))
            } else if a.range(of: #"^(CRJ|CR[279]|E1[3-9]|E7|E75|E17|E14|E45|DH8|AT[4-7]|SF3|B19|J31|E29|BCS1)"#, options: .regularExpression) != nil {
                score += 8; reasons.append((false, "small regional jet"))
            }
        }
        let level: Level = score < 40 ? .light : score <= 65 ? .moderate : .heavy
        return Odds(score: score, level: level, reasons: reasons.map { (good: $0.0, text: $0.1) })
    }
}

// MARK: - Shared loads (the Requests feed, GET /api/requests)

struct LoadAnswer: Decodable, Hashable {
    let first, comfort, main, standby: Int?
    let note, byName: String?
    let at: Double?
    let mine: Bool
    enum CodingKeys: String, CodingKey { case first, comfort, main, standby, note, byName, at, mine }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        first = c.num(.first).map { Int($0) }; comfort = c.num(.comfort).map { Int($0) }
        main = c.num(.main).map { Int($0) }; standby = c.num(.standby).map { Int($0) }
        note = c.str(.note); byName = c.str(.byName); at = c.num(.at); mine = c.bool(.mine)
    }

    /// Green / yellow / red from open seats against the standby list (like the website).
    var chance: (label: String, detail: String, color: Color)? {
        let cabins = [first, comfort, main].compactMap { $0 }
        guard !cabins.isEmpty else { return nil }
        let seats = cabins.reduce(0, +)
        let spare = seats - (standby ?? 0)
        let detail = standby != nil
            ? (spare >= 0 ? "\(spare) more open seat\(spare == 1 ? "" : "s") than people on standby" : "\(-spare) more on standby than open seats")
            : "\(seats) open seat\(seats == 1 ? "" : "s"), standby list not given"
        if seats == 0 || spare < 0 { return ("Unlikely", detail, Theme.bad) }
        if spare >= 5 { return ("Good chance", detail, Theme.ok) }
        return ("Tight", detail, Theme.warn)
    }
}

struct LoadRequest: Decodable, Hashable {
    let flight, date, dep, byName: String
    let created: Double?
    let mine: Bool
    let answers: [LoadAnswer]
    enum CodingKeys: String, CodingKey { case flight, date, dep, byName, created, mine, answers }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        flight = c.str(.flight) ?? ""; date = c.str(.date) ?? ""; dep = c.str(.dep) ?? ""
        byName = c.str(.byName) ?? "Someone"; created = c.num(.created); mine = c.bool(.mine)
        answers = ((try? c.decode([Lossy<LoadAnswer>].self, forKey: .answers)) ?? []).compactMap(\.value)
    }
}

private struct RequestsReply: Decodable { let requests: [Lossy<LoadRequest>]? }

/// The shared feed, fetched at most once a minute. Each new list also goes to Seen, whose seat lines follow it.
actor LoadsFeed {
    static let shared = LoadsFeed()
    private var cache: (at: Date, list: [LoadRequest])?
    /// The last try didn't get through: screens say "Couldn't check" then, not "nobody has shared loads".
    private(set) var failed = false

    func list(fresh: Bool = false) async -> [LoadRequest] {
        if !fresh, let cache, Date().timeIntervalSince(cache.at) < 60 { return cache.list }
        guard let r: RequestsReply = try? await API.shared.get("api/requests") else {
            failed = true
            return cache?.list ?? []
        }
        failed = false
        let list = r.requests?.compactMap(\.value) ?? []
        cache = (Date(), list)
        await Seen.shared.take(list)
        return list
    }

    /// Signed out: the next person's list is read afresh (it says which answers are theirs).
    func forget() { cache = nil; failed = false }

    func request(flight: String, date: String, dep: String?) async -> LoadRequest? {
        await list().first { $0.flight == flight && $0.date == date && (dep == nil || $0.dep == dep) }
    }
}

// MARK: - Priority Pass lounges (the website's /lounges.json)

struct Lounge: Decodable, Hashable {
    let name: String
    let type: String?
    let `where`: String?
    let hours: String?
}

private struct LoungeFile: Decodable { let airports: [String: [Lossy<Lounge>]]? }

actor Lounges {
    static let shared = Lounges()
    private var data: [String: [Lounge]]?

    func at(_ code: String) async -> [Lounge]? {
        if data == nil {
            if let f: LoungeFile = try? await API.shared.get("lounges.json") {
                data = (f.airports ?? [:]).mapValues { $0.compactMap(\.value) }
            } else { return nil }
        }
        return data?[code]
    }
}

// MARK: - Weather where each Home flight lands (GET /api/trip-weather?at=IATA@ms,...)

struct TripWx: Decodable, Hashable {
    let tempF, precipChance: Double?
    let condition: String?
    let storm: Bool
    enum CodingKeys: String, CodingKey { case tempF, precipChance, condition, storm }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tempF = c.num(.tempF); precipChance = c.num(.precipChance); condition = c.str(.condition); storm = c.bool(.storm)
    }
}

// MARK: - The notification bell (GET /api/inbox)

struct InboxItem: Decodable, Identifiable, Hashable {
    let id: String
    let title: String
    let body: String
    let url: String
    let at: Double
    let read: Bool
    let kind: String
    enum CodingKeys: String, CodingKey { case id, title, body, url, at, read, kind }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.str(.id) ?? UUID().uuidString; title = c.str(.title) ?? ""; body = c.str(.body) ?? ""
        url = c.str(.url) ?? "/"; at = c.num(.at) ?? 0; read = c.bool(.read)
        kind = c.str(.kind) ?? "info"
    }
}

struct InboxReply: Decodable {
    let items: [Lossy<InboxItem>]?
    let unread: Int?
    /// The account's "Number on the app icon" setting (prefs badge; false = off).
    let badge: Bool?
    var list: [InboxItem] { items?.compactMap(\.value) ?? [] }
}

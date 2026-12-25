import Foundation
import SwiftUI
import WatchConnectivity

// MARK: - What the watch shows

/// One flight in a trip on Home (the synced 'plans' list).
struct WFlight: Identifiable, Hashable {
    let flight: String
    let dep: String
    let arr: String
    let date: String
    let time: String?
    let arrTime: String?
    let depAbs: Double?
    let arrAbs: Double?
    let aircraft: String?

    /// Also the key of the seats seen for it (lib/seen.js).
    var id: String { "\(flight)|\(date)|\(dep)" }
    var key: String { "\(flight)|\(date)" }

    /// Waypoint's own guess, for when nobody has seen the seats (the same rules as the phone: Shared/Odds.swift).
    func guess(_ live: WLive?) -> SeatGuess {
        SeatGuess(word: Odds.estimate(date: date, time: time, aircraft: live?.type ?? aircraft)?.level.rawValue)
    }

    init?(json: [String: Any]) {
        guard let f = wText(json["flight"]), let d = wText(json["dep"]), let a = wText(json["arr"]), let day = wText(json["date"]) else { return nil }
        flight = f; dep = d; arr = a
        date = day
        time = wStr(json["time"])
        arrTime = wStr(json["arrTime"])
        depAbs = wNum(json["depAbs"])
        arrAbs = wNum(json["arrAbs"])
        aircraft = wStr(json["aircraft"])
    }

    /// Live status is worth asking for from 6 hours before departure until 2 hours after landing.
    var inLiveWindow: Bool {
        let now = Date().timeIntervalSince1970 * 1000
        guard let d = depAbs else { return date == wToday() }
        let end = arrAbs ?? d + 6 * 3600e3
        return now > d - 6 * 3600e3 && now < end + 2 * 3600e3
    }
}

struct WOption: Identifiable, Hashable {
    let flights: [WFlight]
    var id: String { flights.map(\.id).joined(separator: ">") }
}

struct WTrip: Identifiable, Hashable {
    let id: String
    let title: String
    let options: [WOption]

    init?(json: [String: Any]) {
        let opts = wList(json["options"]).compactMap { o -> WOption? in
            let segs = wList(o["segments"]).compactMap(WFlight.init(json:))
            return segs.isEmpty ? nil : WOption(flights: segs)
        }
        // Like the phone and the website: a trip needs its key.
        guard !opts.isEmpty, let key = wText(json["key"]) else { return nil }
        options = opts
        id = key
        title = wStr(json["title"]) ?? "\(opts[0].flights[0].dep) to \(opts[0].flights[opts[0].flights.count - 1].arr)"
    }
}

/// Live details for one flight (GET /api/flight), kept 5 minutes like on the phone. The last one per flight is also
/// saved on the watch (wp.live, two days), so a long delay still counts after the watch app was closed.
struct WLive: Hashable, Codable {
    var status: String?
    var live = false
    var depBest: String?
    var arrBest: String?
    var depSched: String?
    var arrSched: String?
    var depDelay: Double?
    var arrDelay: Double?
    var depTerminal: String?
    var depGate: String?
    var arrTerminal: String?
    var arrGate: String?
    var baggage: String?
    var depAbs: Double?
    var arrAbs: Double?
    var aircraft: String?
    var type: String?
    var tail: String?
    var altFt: Double?
    var speedKt: Double?
    var percent: Double?
    var at = Date()

    init(leg: [String: Any]) {
        status = wStr(leg["status"])
        live = (leg["live"] as? Bool) ?? false
        depAbs = wNum(leg["depAbs"])
        arrAbs = wNum(leg["arrAbs"])
        let t = leg["times"] as? [String: Any] ?? [:]
        let time: (String) -> String? = { k in wStr((t[k] as? [String: Any])?["time"]) }
        depBest = time("actDep") ?? time("estDep")
        arrBest = time("actArr") ?? time("estArr")
        let sched = leg["airlineSchedule"] as? [String: Any] ?? [:]
        depSched = wStr(sched["schedDep"]) ?? time("schedDep")
        arrSched = wStr(sched["schedArr"]) ?? time("schedArr")
        depDelay = wNum(t["depDelay"])
        arrDelay = wNum(t["arrDelay"])
        let g = leg["gates"] as? [String: Any] ?? [:]
        depTerminal = wStr(g["depTerminal"]); depGate = wStr(g["depGate"])
        arrTerminal = wStr(g["arrTerminal"]); arrGate = wStr(g["arrGate"]); baggage = wStr(g["baggage"])
        let ac = leg["aircraft"] as? [String: Any] ?? [:]
        type = wStr(ac["type"])
        aircraft = wStr(ac["name"]) ?? type
        tail = wStr(ac["reg"])
        let p = leg["position"] as? [String: Any] ?? [:]
        altFt = wNum(p["altFt"]); speedKt = wNum(p["speedKt"]); percent = wNum(p["percent"])
    }
}

func wStr(_ v: Any?) -> String? {
    if let s = v as? String { return s.isEmpty ? nil : s }
    if let n = v as? NSNumber { return n.stringValue }
    return nil
}

/// The objects in a JSON list, skipping anything else: `as? [[String: Any]]` fails for the whole list when one item
/// is null or a number, and the watch then showed no trips at all and saved that over its offline copy.
func wList(_ v: Any?) -> [[String: Any]] { (v as? [Any] ?? []).compactMap { $0 as? [String: Any] } }
/// Text saved as text, not empty (the phone and the website drop a flight whose number, airports or date isn't).
func wText(_ v: Any?) -> String? { (v as? String).flatMap { $0.isEmpty ? nil : $0 } }

func wNum(_ v: Any?) -> Double? {
    if let n = v as? NSNumber { return n.doubleValue }
    if let s = v as? String { return Double(s) }
    return nil
}

private let wISO: DateFormatter = {
    let f = DateFormatter()
    f.calendar = Calendar(identifier: .gregorian)
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyy-MM-dd"
    return f
}()

/// The date some days from now, "2026-12-23", where the watch is.
func wDate(_ days: Int) -> String {
    wISO.timeZone = .current
    return wISO.string(from: Calendar.current.date(byAdding: .day, value: days, to: Date()) ?? Date())
}

func wToday() -> String { wDate(0) }

/// "Today", "Tomorrow" or "Wed, Dec 23", like the phone.
func wDay(_ iso: String) -> String {
    if iso == wToday() { return "Today" }
    if iso == wDate(1) { return "Tomorrow" }
    guard let d = wISO.date(from: iso) else { return iso }
    return d.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
}

// MARK: - Status pill (the same rules, words and colours as the phone and the website)

struct WStatus {
    let label: String
    let color: Color
    /// Beside the flight number in the list, where "In the air · 25 min late" is too long.
    var short: String? = nil

    static func of(_ f: WFlight, _ l: WLive?) -> WStatus {
        let ink = SeatInk.board
        let s = (l?.status ?? "").lowercased()
        let now = Date().timeIntervalSince1970 * 1000
        let depAbs = l?.depAbs ?? f.depAbs, arrAbs = l?.arrAbs ?? f.arrAbs
        let dd = Int(l?.depDelay ?? 0), ad = Int(l?.arrDelay ?? 0)
        if s.hasPrefix("cancel") { return WStatus(label: "Cancelled", color: ink.bad) }
        if s == "diverted" { return WStatus(label: "Diverted", color: ink.bad) }
        if s == "incident" { return WStatus(label: "Incident", color: ink.bad) }
        if s == "landed" {
            if let a = arrAbs, now - a > 10 * 60e3 { return WStatus(label: "Arrived", color: ink.ok) }
            return WStatus(label: "Landed", color: ink.ok)
        }
        if s == "active" || s == "en-route" || s == "started", let a = arrAbs, now > a + 45 * 60e3 {
            return WStatus(label: "Arrived", color: ink.dim) // an old "in the air" report long past landing
        }
        if s == "active" || s == "en-route" || s == "started" {
            if let d = depAbs, now - d < 15 * 60e3 { return WStatus(label: "Departed", color: ink.you) }
            if ad >= 15 { return WStatus(label: "In the air · \(Clock.span(ad)) late", color: ink.mid, short: "\(Clock.span(ad)) late") }
            return WStatus(label: "In the air", color: ink.you)
        }
        if dd >= 15, depAbs.map({ now < $0 + 60 * 60e3 }) ?? true { return WStatus(label: "Delayed \(Clock.span(dd))", color: ink.mid) }
        if let d = depAbs, now < d {
            if l?.live == true && d - now < 3 * 3600e3 { return WStatus(label: "On time", color: ink.ok) }
            return WStatus(label: "Scheduled", color: ink.dim)
        }
        if let a = arrAbs, now > a { return WStatus(label: "Arrived", color: ink.dim) }
        if let d = depAbs, now > d { return WStatus(label: "In the air", color: ink.dim) }
        return WStatus(label: "Scheduled", color: ink.dim)
    }
}

// MARK: - Store

/// The watch's copy of Home: who's signed in (handed over by the iPhone), the trips, and live status
/// for flights around now. Trips are kept on the watch so they show at once, even with no signal.
@MainActor
final class WatchStore: ObservableObject {
    static let shared = WatchStore()

    @Published var token: String
    @Published var name: String
    @Published var trips: [WTrip] = []
    @Published var live: [String: WLive] = [:]
    @Published var loading = false
    @Published var error: String?
    @Published var updated: Date?
    /// The seats seen for a flight, by WFlight.id: what you typed in on the phone or the website (/api/seen), and the
    /// newest loads people shared (/api/requests).
    @Published private var mine: [String: SeatNumbers] = [:]
    @Published private var shared: [String: SeatNumbers] = [:]

    private struct SavedSeats: Codable { var mine: [String: SeatNumbers]; var shared: [String: SeatNumbers] }

    private var server: String
    private let defaults = UserDefaults.standard
    private let link = PhoneLink()

    private init() {
        token = defaults.string(forKey: "wp.token") ?? ""
        name = defaults.string(forKey: "wp.name") ?? ""
        server = defaults.string(forKey: "wp.server") ?? "https://waypoint-025t.onrender.com"
        if let data = defaults.data(forKey: "wp.trips"),
           let list = try? JSONSerialization.jsonObject(with: data) {
            trips = wList(list).compactMap(WTrip.init(json:))
        }
        if let data = defaults.data(forKey: "wp.live"), let saved = try? JSONDecoder().decode([String: WLive].self, from: data) {
            let cutoff = Date().addingTimeInterval(-2 * 86400)
            live = saved.filter { $0.value.at > cutoff }
        }
        if let data = defaults.data(forKey: "wp.seats"), let saved = try? JSONDecoder().decode(SavedSeats.self, from: data) {
            // Kept no longer than on the account: until the day after the flight.
            let from = wDate(-1)
            let current = { (k: String) -> Bool in
                let p = k.split(separator: "|")
                return p.count > 1 && String(p[1]) >= from
            }
            mine = saved.mine.filter { current($0.key) }
            shared = saved.shared.filter { current($0.key) }
        }
        link.start()
    }

    /// From the iPhone: a sign-in, or an empty token when the phone signed out.
    func signIn(token t: String, server s: String, name n: String) {
        let changed = t != token
        token = t
        name = n
        if !s.isEmpty { server = s }
        defaults.set(t, forKey: "wp.token")
        defaults.set(n, forKey: "wp.name")
        defaults.set(server, forKey: "wp.server")
        if t.isEmpty {
            trips = []
            live = [:]
            mine = [:]
            shared = [:]
            for k in ["wp.trips", "wp.live", "wp.seats"] { defaults.removeObject(forKey: k) }
        } else if changed {
            Task { await refresh() }
        }
    }

    private func request(_ path: String, _ query: [String: String]) async throws -> Any {
        guard var comps = URLComponents(string: server) else { throw WError.message("Open Waypoint on your iPhone once to set up the watch.") }
        comps.path = "/" + path
        comps.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let url = comps.url else { throw WError.message("Open Waypoint on your iPhone once to set up the watch.") }
        var req = URLRequest(url: url)
        req.httpShouldHandleCookies = false
        req.timeoutInterval = 30
        req.setValue("wp_session=\(token)", forHTTPHeaderField: "Cookie")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        let data: Data
        let resp: URLResponse
        do {
            (data, resp) = try await URLSession.shared.data(for: req)
        } catch {
            throw WError.message("Couldn't reach Waypoint. Showing what was saved.")
        }
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 { throw WError.signedOut }
        let body = try? JSONSerialization.jsonObject(with: data)
        guard (200..<300).contains(code) else {
            throw WError.message(wStr((body as? [String: Any])?["error"]) ?? "Something went wrong (\(code)).")
        }
        return body ?? [String: Any]()
    }

    /// Trips from the server, then live status for flights around now. `fresh` skips the 5-minute memory.
    func refresh(fresh: Bool = false) async {
        guard !token.isEmpty, !loading else { return }
        loading = true
        defer { loading = false }
        do {
            let raw = try await request("api/sync", ["have": ""]) as? [String: Any]
            let lists = raw?["lists"] as? [String: Any]
            let plans = wList((lists?["plans"] as? [String: Any])?["v"])
            trips = plans.compactMap(WTrip.init(json:))
            if let data = try? JSONSerialization.data(withJSONObject: plans) { defaults.set(data, forKey: "wp.trips") }
            self.error = nil
            updated = Date()
        } catch WError.signedOut {
            signIn(token: "", server: server, name: "")
            return
        } catch WError.message(let m) {
            self.error = m
        } catch {
            self.error = "Couldn't update."
        }
        await loadSeats()
        var asked = Set<String>()
        let flights = trips.flatMap { $0.options.flatMap(\.flights) }.filter { wanted($0) && asked.insert($0.key).inserted }
        for f in flights.prefix(8) { await loadLive(f, fresh: fresh) }
    }

    /// The seats that count for a flight: yours, unless loads someone shared are more than an hour newer (as on the phone).
    func seats(_ f: WFlight) -> SeatNumbers? { SeatNumbers.pick(mine: mine[f.id], shared: shared[f.id]) }

    /// Reads both kinds of numbers (no flight lookups); one that can't be read keeps what the watch had.
    private func loadSeats() async {
        guard !token.isEmpty else { return }
        if let r = try? await request("api/seen", [:]) as? [String: Any], let map = r["seen"] as? [String: Any] {
            var out: [String: SeatNumbers] = [:]
            for (k, v) in map {
                guard let v = v as? [String: Any], (v["gone"] as? Bool) != true,
                      let open = wNum(v["open"]), let ahead = wNum(v["ahead"]) else { continue }
                out[k] = SeatNumbers(open: Int(open), ahead: Int(ahead), party: Int(wNum(v["party"]) ?? 1), at: wNum(v["at"]) ?? 0, mine: true)
            }
            if out != mine { mine = out }
        }
        if let r = try? await request("api/requests", [:]) as? [String: Any], let items = r["requests"] as? [Any] {
            let list = wList(items)
            var out: [String: SeatNumbers] = [:]
            for q in list {
                guard let f = wStr(q["flight"]), let date = wStr(q["date"]), let dep = wStr(q["dep"]),
                      let a = wList(q["answers"]).last else { continue }
                let cabins = [a["first"], a["comfort"], a["main"]].compactMap { wNum($0) }
                guard !cabins.isEmpty else { continue }
                out["\(f)|\(date)|\(dep)"] = SeatNumbers(open: Int(cabins.reduce(0, +)), ahead: wNum(a["standby"]).map { Int($0) }, party: 0,
                                                       at: wNum(a["at"]) ?? 0, mine: false,
                                                       by: (a["mine"] as? Bool) == true ? "you" : wStr(a["byName"]))
            }
            if out != shared { shared = out }
        }
        if let data = try? JSONEncoder().encode(SavedSeats(mine: mine, shared: shared)) { defaults.set(data, forKey: "wp.seats") }
    }

    /// Worth a live look: the timetable's window (6 hours before departure to 2 hours after landing), stretched to
    /// 2 hours after the landing the last report gave. A flight delayed past its timetable landing kept the last
    /// report it got before then (often still at the gate) and was never looked at again; the phone does the same.
    func wanted(_ f: WFlight) -> Bool {
        if f.inLiveWindow { return true }
        guard let l = live[f.key], let a = l.arrAbs, !(l.status ?? "").lowercased().hasPrefix("cancel") else { return false }
        let now = Date().timeIntervalSince1970 * 1000
        return now > (l.depAbs ?? a) - 6 * 3600e3 && now < a + 2 * 3600e3
    }

    private func saveLive() {
        let cutoff = Date().addingTimeInterval(-2 * 86400)
        if let data = try? JSONEncoder().encode(live.filter { $0.value.at > cutoff }) { defaults.set(data, forKey: "wp.live") }
    }

    /// Live status for one flight (also used when a flight is opened).
    func loadLive(_ f: WFlight, fresh: Bool = false) async {
        if !fresh, let hit = live[f.key], Date().timeIntervalSince(hit.at) < 300 { return }
        guard !token.isEmpty else { return }
        do {
            let raw = try await request("api/flight", ["flight": f.flight, "date": f.date]) as? [String: Any]
            let legs = wList(raw?["legs"])
            if let leg = legs.first(where: { wStr($0["dep"]) == f.dep }) ?? legs.first {
                live[f.key] = WLive(leg: leg)
                saveLive()
                self.error = nil
            }
        } catch WError.signedOut {
            signIn(token: "", server: server, name: "")
        } catch WError.message(let m) {
            self.error = m
        } catch {}
    }
}

enum WError: Error {
    case signedOut
    case message(String)
}

/// Listens for the iPhone app's sign-in (see ios/Waypoint/WatchLink.swift).
final class PhoneLink: NSObject, WCSessionDelegate {
    func start() {
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    private func apply(_ ctx: [String: Any]) {
        guard let token = ctx["token"] as? String else { return }
        let server = (ctx["server"] as? String) ?? ""
        let name = (ctx["name"] as? String) ?? ""
        if let c = ctx["clock"] as? String { UserDefaults.standard.set(c, forKey: "wp.clock") }
        Task { @MainActor in WatchStore.shared.signIn(token: token, server: server, name: name) }
    }

    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        if activationState == .activated { apply(session.receivedApplicationContext) }
    }

    func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        apply(applicationContext)
    }
}

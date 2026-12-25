import Foundation
import CoreLocation

// The server's JSON sometimes has numbers where text is expected (gates, terminals) or the other way
// round, so these read either.
extension KeyedDecodingContainer {
    func str(_ k: Key) -> String? {
        if let s = try? decodeIfPresent(String.self, forKey: k) { return s.isEmpty ? nil : s }
        if let i = try? decodeIfPresent(Int.self, forKey: k) { return String(i) }
        if let d = try? decodeIfPresent(Double.self, forKey: k) { return String(d) }
        return nil
    }
    func num(_ k: Key) -> Double? {
        if let d = try? decodeIfPresent(Double.self, forKey: k) { return d }
        if let s = try? decodeIfPresent(String.self, forKey: k) { return Double(s) }
        return nil
    }
    func bool(_ k: Key) -> Bool { (try? decodeIfPresent(Bool.self, forKey: k)) ?? false }
    /// Text that was saved as text and isn't empty (str(_:) also turns numbers into text).
    func text(_ k: Key) -> String? { (try? decodeIfPresent(String.self, forKey: k)).flatMap { $0.isEmpty ? nil : $0 } }
}

/// Decodes what it can and skips bad items instead of failing the whole list.
struct Lossy<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}

// MARK: - Account

struct User: Codable, Equatable {
    let id: String
    let email: String?
    let name: String?
}

struct Me: Decodable {
    let user: User?
    let admin: Bool?
    /// Which outside services this server has a key for.
    let keys: [String: Bool]?
}

/// What this server can do that needs a key of its own, from the last session check: live ticket prices (Google Flights)
/// and recent ones (Aviasales). A button that could only say "not set up" isn't shown.
enum ServerHas {
    static let livePricesKey = "wp.hasLive", faresKey = "wp.hasFares"
    static var livePrices: Bool { UserDefaults.standard.bool(forKey: livePricesKey) }
    static var fares: Bool { UserDefaults.standard.bool(forKey: faresKey) }
    static func take(_ keys: [String: Bool]?) {
        guard let keys else { return }
        let d = UserDefaults.standard
        for (k, v) in [(livePricesKey, keys["serpapi"] ?? false), (faresKey, keys["tp"] ?? false)] where d.bool(forKey: k) != v { d.set(v, forKey: k) }
    }
}

struct StartReply: Decodable {
    let sent: Bool?
    let needsName: Bool?
    let needsInvite: Bool?
}

struct VerifyReply: Decodable {
    let user: User?
    let needsPersonal: Bool?
}

// MARK: - Trips on Home (synced list 'plans')

struct Segment: Decodable, Hashable {
    let flight: String
    let airline: String?
    let dep: String
    let arr: String
    let date: String
    let time: String?
    let arrTime: String?
    let depAbs: Double?
    let arrAbs: Double?
    /// The plane it was added with, for the standby estimate until there's a live report.
    let aircraft: String?
    /// Its number, airports and date were saved as text: the website drops a flight without them (syncClean in
    /// app.jsx), so Home's list here leaves it out too (TripOption).
    let complete: Bool

    enum CodingKeys: String, CodingKey { case flight, airline, dep, arr, date, time, arrTime, depAbs, arrAbs, aircraft }
    init(flight: String, airline: String?, dep: String, arr: String, date: String, time: String?, arrTime: String?,
         depAbs: Double?, arrAbs: Double?, aircraft: String?) {
        self.flight = flight; self.airline = airline; self.dep = dep; self.arr = arr; self.date = date
        self.time = time; self.arrTime = arrTime; self.depAbs = depAbs; self.arrAbs = arrAbs; self.aircraft = aircraft
        complete = true
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        complete = [CodingKeys.flight, .dep, .arr, .date].allSatisfy { c.text($0) != nil }
        flight = c.str(.flight) ?? ""
        airline = c.str(.airline)
        dep = c.str(.dep) ?? ""
        arr = c.str(.arr) ?? ""
        date = c.str(.date) ?? ""
        time = c.str(.time)
        arrTime = c.str(.arrTime)
        depAbs = c.num(.depAbs)
        arrAbs = c.num(.arrAbs)
        aircraft = c.str(.aircraft)
    }

    var ref: FlightRef { FlightRef(flight: flight, date: date, dep: dep) }
    var airlineCode: String { airline ?? String(flight.prefix(2)) }

    /// Live status is worth asking for from 6 hours before departure until 2 hours after landing: the later of the
    /// timetable's landing and the one its last live report gave (LiveLandings), so a long delay keeps updating.
    var inLiveWindow: Bool {
        let now = Date().timeIntervalSince1970 * 1000
        guard let d = depAbs else { return date == Day.today }
        var end = arrAbs ?? d + 6 * 3600e3
        if let late = LiveLandings.shared.get(ref.id) { end = max(end, late) }
        return now > d - 6 * 3600e3 && now < end + 2 * 3600e3
    }
}

struct TripOption: Decodable, Hashable {
    let segments: [Segment]
    enum CodingKeys: String, CodingKey { case segments }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        segments = ((try? c.decode([Lossy<Segment>].self, forKey: .segments)) ?? []).compactMap(\.value).filter(\.complete)
    }
}

struct Plan: Decodable, Identifiable, Hashable {
    let key: String
    let title: String?
    let options: [TripOption]
    var id: String { key }

    enum CodingKeys: String, CodingKey { case key, title, options }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // No key, no trip (the website's rule too): a made-up key changed on every read, so the trip could never be
        // found again to move or remove it.
        guard let k = c.text(.key) else { throw DecodingError.dataCorruptedError(forKey: .key, in: c, debugDescription: "A trip without a key") }
        key = k
        title = c.str(.title)
        options = ((try? c.decode([Lossy<TripOption>].self, forKey: .options)) ?? []).compactMap(\.value)
            .filter { !$0.segments.isEmpty }
    }

    var firstDate: String { options.first?.segments.first?.date ?? "" }
    var lastDate: String { options.flatMap(\.segments).map(\.date).max() ?? firstDate }
}

struct SyncReply: Decodable {
    struct Stored: Decodable { let v: [Lossy<Plan>]?; let at: Double? }
    struct Lists: Decodable { let plans: Stored? }
    let lists: Lists?
    /// Trips with at least one plan left (the website's rule too).
    var plans: [Plan] { lists?.plans?.v?.compactMap(\.value).filter { !$0.options.isEmpty } ?? [] }
}

// MARK: - A flight (GET /api/flight)

struct FlightRef: Hashable, Identifiable {
    let flight: String
    let date: String
    var dep: String? = nil
    var id: String { "\(flight)|\(date)|\(dep ?? "")" }
}

struct LocalTime: Decodable, Hashable {
    let date: String?
    let time: String?
}

struct FlightReply: Decodable {
    let flight: String?
    let date: String?
    let legs: [Lossy<Leg>]?
    let message: String?
    let liveNote: String?
    /// The airline's dated schedule, when it was asked: found = false means the flight doesn't fly that day.
    struct Check: Decodable { let found: Bool? }
    let adbCheck: Check?
    var allLegs: [Leg] { legs?.compactMap(\.value) ?? [] }
}

struct Leg: Decodable, Hashable {
    struct Times: Decodable, Hashable {
        let schedDep, schedArr, estDep, actDep, estArr, actArr: LocalTime?
        let depDelay, arrDelay: Double?
        enum CodingKeys: String, CodingKey { case schedDep, schedArr, estDep, actDep, estArr, actArr, depDelay, arrDelay }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            schedDep = try? c.decodeIfPresent(LocalTime.self, forKey: .schedDep)
            schedArr = try? c.decodeIfPresent(LocalTime.self, forKey: .schedArr)
            estDep = try? c.decodeIfPresent(LocalTime.self, forKey: .estDep)
            actDep = try? c.decodeIfPresent(LocalTime.self, forKey: .actDep)
            estArr = try? c.decodeIfPresent(LocalTime.self, forKey: .estArr)
            actArr = try? c.decodeIfPresent(LocalTime.self, forKey: .actArr)
            depDelay = c.num(.depDelay)
            arrDelay = c.num(.arrDelay)
        }
    }
    struct Gates: Decodable, Hashable {
        let depTerminal, depGate, arrTerminal, arrGate, baggage: String?
        enum CodingKeys: String, CodingKey { case depTerminal, depGate, arrTerminal, arrGate, baggage }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            depTerminal = c.str(.depTerminal); depGate = c.str(.depGate)
            arrTerminal = c.str(.arrTerminal); arrGate = c.str(.arrGate); baggage = c.str(.baggage)
        }
    }
    struct Position: Decodable, Hashable {
        let lat: Double, lng: Double
        let altFt, speedKt, heading, percent: Double?
        enum CodingKeys: String, CodingKey { case lat, lng, altFt, speedKt, heading, percent }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            guard let la = c.num(.lat), let lo = c.num(.lng) else {
                throw DecodingError.dataCorruptedError(forKey: .lat, in: c, debugDescription: "no position")
            }
            lat = la; lng = lo
            altFt = c.num(.altFt); speedKt = c.num(.speedKt); heading = c.num(.heading); percent = c.num(.percent)
        }
    }
    struct Aircraft: Decodable, Hashable {
        let type, name, reg, built, engine: String?
        let age, engineCount: Double?
        enum CodingKeys: String, CodingKey { case type, name, reg, age, built, engine, engineCount }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            type = c.str(.type); name = c.str(.name); reg = c.str(.reg); age = c.num(.age)
            built = c.str(.built); engine = c.str(.engine); engineCount = c.num(.engineCount)
        }
    }

    /// How long the flight takes: planned, expected now and actual (the server's airTime; see the website's FlightTime).
    struct AirTime: Decodable, Hashable {
        let planned, plannedAir, air, gate, expected, sinceMs: Double?
        let plannedFrom, plannedTo, up, down, out, into, expectedKind, sinceKind: String?
        let landed: Bool
        enum CodingKeys: String, CodingKey {
            case planned, plannedAir, air, gate, expected, sinceMs, plannedFrom, plannedTo, up, down, out, expectedKind, sinceKind, landed
            case into = "in"
        }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            planned = c.num(.planned); plannedAir = c.num(.plannedAir); air = c.num(.air); gate = c.num(.gate)
            expected = c.num(.expected); sinceMs = c.num(.sinceMs)
            plannedFrom = c.str(.plannedFrom); plannedTo = c.str(.plannedTo)
            up = c.str(.up); down = c.str(.down); out = c.str(.out); into = c.str(.into)
            expectedKind = c.str(.expectedKind); sinceKind = c.str(.sinceKind)
            landed = c.bool(.landed)
        }
    }

    let airTime: AirTime?
    let airline: String
    let dep: String
    let arr: String
    let depAbs: Double?
    let arrAbs: Double?
    let duration: Double?
    let status: String?
    let live: Bool
    let times: Times?
    let gates: Gates?
    let position: Position?
    let aircraft: Aircraft?
    let cabin: Cabin?
    let weather: LegWeather?
    let inbound: Inbound?
    let airlineSchedule: AirlineSchedule?
    let airportNames: AirportNames?
    let codeshareOf: String?
    /// Each airport's offset from UTC in minutes (the server's, the one its local times use).
    let depOff: Int?
    let arrOff: Int?
    /// The timetable's landing, for "12 min early".
    let schedArrAbs: Double?
    /// Why it's late, in words, and a different plane than planned (DayRules.swift).
    let why: LateWhy?
    let swap: PlaneSwap?

    enum CodingKeys: String, CodingKey {
        case airline, dep, arr, depAbs, arrAbs, duration, status, live, times, gates, position, aircraft
        case cabin, weather, inbound, airlineSchedule, airportNames, codeshareOf, airTime, depOff, arrOff
        case schedArrAbs, why, swap
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        airline = c.str(.airline) ?? ""
        dep = c.str(.dep) ?? ""
        arr = c.str(.arr) ?? ""
        depAbs = c.num(.depAbs); arrAbs = c.num(.arrAbs); duration = c.num(.duration)
        status = c.str(.status)
        live = c.bool(.live)
        times = try? c.decodeIfPresent(Times.self, forKey: .times)
        gates = try? c.decodeIfPresent(Gates.self, forKey: .gates)
        position = try? c.decodeIfPresent(Position.self, forKey: .position)
        aircraft = try? c.decodeIfPresent(Aircraft.self, forKey: .aircraft)
        cabin = try? c.decodeIfPresent(Cabin.self, forKey: .cabin)
        weather = try? c.decodeIfPresent(LegWeather.self, forKey: .weather)
        inbound = try? c.decodeIfPresent(Inbound.self, forKey: .inbound)
        airlineSchedule = try? c.decodeIfPresent(AirlineSchedule.self, forKey: .airlineSchedule)
        airportNames = try? c.decodeIfPresent(AirportNames.self, forKey: .airportNames)
        codeshareOf = c.str(.codeshareOf)
        airTime = try? c.decodeIfPresent(AirTime.self, forKey: .airTime)
        depOff = c.num(.depOff).map { Int($0) }
        arrOff = c.num(.arrOff).map { Int($0) }
        schedArrAbs = c.num(.schedArrAbs)
        why = try? c.decodeIfPresent(LateWhy.self, forKey: .why)
        swap = try? c.decodeIfPresent(PlaneSwap.self, forKey: .swap)
    }

    /// "Lands Wed 7:25 AM · Paris is 6 hours ahead" (the time difference on the flight screen), or nil.
    func zoneNote(arrCity: String?) -> [String]? {
        guard let a = times?.schedArr ?? times?.estArr, let d = times?.schedDep?.date ?? times?.estDep?.date else { return nil }
        let days = Day.number(a.date ?? "").flatMap { ad in Day.number(d).map { ad - $0 } } ?? 0
        return TimeZoneNote.parts(depOffset: depOff, arrOffset: arrOff, days: days,
                                  arrTime: arrBest ?? arrScheduled, arrDay: arrDate, arrCity: arrCity)
    }

    // Best known local times ("HH:mm"), and the scheduled ones to strike through when they differ.
    var depShown: String { times?.actDep?.time ?? times?.estDep?.time ?? times?.schedDep?.time ?? "--:--" }
    var arrShown: String { times?.actArr?.time ?? times?.estArr?.time ?? times?.schedArr?.time ?? "--:--" }
    var depScheduled: String? { airlineSchedule?.schedDep ?? times?.schedDep?.time }
    var arrScheduled: String? { airlineSchedule?.schedArr ?? times?.schedArr?.time }
    /// Live (actual or estimated) times only; nil when there's no live report.
    var depBest: String? { times?.actDep?.time ?? times?.estDep?.time }
    var arrBest: String? { times?.actArr?.time ?? times?.estArr?.time }
    /// Days the arrival is after the departure (the "+1").
    var plusDays: Int {
        guard let a = times?.schedDep?.date, let b = times?.schedArr?.date,
              let da = Day.iso.date(from: a), let db = Day.iso.date(from: b) else { return 0 }
        return max(0, Int((db.timeIntervalSince(da) / 86400).rounded()))
    }
    var status2: FlightStatus {
        FlightStatus.of(status: status, depAbs: depAbs, arrAbs: arrAbs, depDelay: times?.depDelay, arrDelay: times?.arrDelay, live: live,
                        schedArrAbs: schedArrAbs)
    }
    var delayMin: Int { Int(max(0, times?.depDelay ?? 0)) }
    var depDate: Date? { depAbs.map { Date(timeIntervalSince1970: $0 / 1000) } }
    var arrDate: Date? { arrAbs.map { Date(timeIntervalSince1970: $0 / 1000) } }

    /// The status pill, worked out like the website's flightStatus.
    var phase: String {
        let s = (status ?? "").lowercased()
        if s == "cancelled" { return "cancelled" }
        if s == "diverted" { return "diverted" }
        if s == "landed" { return "landed" }
        if s == "active" || s == "en-route" { return "enroute" }
        let now = Date()
        if let d = depDate, let a = arrDate, !live {
            if now > a { return "landed" }
            if now > d { return "enroute" }
        }
        if delayMin >= 15 { return "delayed" }
        return "scheduled"
    }
    var statusText: String {
        switch phase {
        case "cancelled": return "Cancelled"
        case "diverted": return "Diverted"
        case "landed": return "Landed"
        case "enroute": return "In the air"
        case "delayed": return "Delayed \(Clock.span(delayMin))"
        default:
            if live, let d = depDate, d.timeIntervalSinceNow < 3 * 3600 { return "On time" }
            return "Scheduled"
        }
    }

    /// 0...1 along the route, from the live report or the clock.
    var progress: Double {
        if phase == "landed" { return 1 }
        if let p = position?.percent { return min(1, max(0, p / 100)) }
        guard let d = depDate, let a = arrDate, a > d else { return 0 }
        return min(1, max(0, Date().timeIntervalSince(d) / a.timeIntervalSince(d)))
    }

    var activityState: FlightAttributes.ContentState {
        var s = activityBase
        s.asOf = Date().timeIntervalSince1970 * 1000
        return s
    }

    private var activityBase: FlightAttributes.ContentState {
        var s = FlightAttributes.ContentState(
            phase: phase == "diverted" ? "cancelled" : phase, statusText: statusText, delayMin: delayMin,
            depTime: Clock.show(depShown), arrTime: Clock.show(arrShown), depGate: gates?.depGate, arrGate: gates?.arrGate,
            baggage: gates?.baggage, depAbs: depAbs ?? 0, arrAbs: arrAbs ?? 0)
        s.depTerminal = gates?.depTerminal
        s.arrTerminal = gates?.arrTerminal
        s.depSched = depScheduled.map { Clock.show($0) }
        s.arrSched = arrScheduled.map { Clock.show($0) }
        s.arrDelayMin = times?.arrDelay.map { Int(max(0, $0)) }
        s.aircraft = aircraft?.name ?? aircraft?.type
        s.tail = aircraft?.reg
        if phase == "enroute", let p = position {
            // Rounded, so small changes don't count as news.
            s.altFt = p.altFt.map { Int(($0 / 1000).rounded()) * 1000 }
            s.speedMph = p.speedKt.map { Int(($0 * 1.15078 / 10).rounded()) * 10 }
        }
        if let from = inbound?.from {
            let late = Int(inbound?.lateBy ?? 0)
            s.inbound = late >= 10 ? "Plane coming from \(from), \(Clock.span(late)) late" : "Plane coming from \(from)"
        }
        let temp = weather?.arr?.forecast?.tempF ?? weather?.arr?.now?.tempF
        let sky = weather?.arr?.forecast?.condition ?? weather?.arr?.now?.wx
        let wx = [temp.map { "\(Int($0.rounded()))°F" }, sky?.lowercased()].compactMap { $0 }
        if !wx.isEmpty { s.arrWeather = wx.joined(separator: ", ") }
        // Boarding: usually 30–50 minutes before departure, by plane size (an estimate).
        let lead = boardingLead(aircraft?.type ?? aircraft?.name)
        if let d = depAbs, d > 0 { s.boardAbs = d - Double(lead) * 60000 }
        if let m = minutes(depShown) {
            let b = ((m - lead) % 1440 + 1440) % 1440
            s.boardTime = Clock.show(String(format: "%02d:%02d", b / 60, b % 60))
        }
        if let date = times?.schedDep?.date, let o = Odds.estimate(date: date, time: depScheduled, aircraft: aircraft?.type) {
            s.standby = o.level.rawValue
        }
        return s
    }
}

// MARK: - Airports (GET /api/airports/list: [code, city, name, country, routes, lat, lon])

struct Airport: Hashable {
    let code: String
    let city: String
    let name: String
    let country: String
    let coordinate: CLLocationCoordinate2D

    static func == (a: Airport, b: Airport) -> Bool { a.code == b.code }
    func hash(into h: inout Hasher) { h.combine(code) }
}

private struct AirportRow: Decodable {
    let airport: Airport?
    init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        let code = (try? c.decode(String.self)) ?? ""
        let city = (try? c.decode(String.self)) ?? ""
        let name = (try? c.decode(String.self)) ?? ""
        let country = (try? c.decode(String.self)) ?? ""
        _ = try? c.decode(Double.self)
        let lat = try? c.decode(Double.self)
        let lon = try? c.decode(Double.self)
        if let lat, let lon, !code.isEmpty {
            airport = Airport(code: code, city: city, name: name, country: country,
                              coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon))
        } else { airport = nil }
    }
}
private struct AirportList: Decodable { let airports: [Lossy<AirportRow>] }

/// Every served airport, fetched once per app run (the server caches it; the phone keeps it a day).
actor Airports {
    static let shared = Airports()
    private var byCode: [String: Airport] = [:]
    private var loading: Task<Void, Never>?
    /// Time zone names by airport code (wp.tz), kept on the iPhone: an airport's zone doesn't change.
    private var zones: [String: String] = UserDefaults.standard.dictionary(forKey: "wp.tz") as? [String: String] ?? [:]
    private var asking: Set<String> = []

    func get(_ code: String) async -> Airport? {
        if byCode.isEmpty { await load() }
        return byCode[code]
    }

    private struct ZoneRow: Decodable { let tz: String? }

    /// An airport's time zone (Dec 2026, the clock on Home's board): asked once per airport from /api/airport (the
    /// server's airport file, no flight lookups), so daylight saving time comes out right on any date.
    func timeZone(_ code: String) async -> TimeZone? {
        if let id = zones[code] { return TimeZone(identifier: id) }
        guard code.count == 3, !asking.contains(code) else { return nil }
        asking.insert(code)
        defer { asking.remove(code) }
        guard let reply: [String: ZoneRow?] = try? await API.shared.get("api/airport", ["codes": code]),
              let id = reply[code]??.tz, let tz = TimeZone(identifier: id) else { return nil }
        zones[code] = id
        UserDefaults.standard.set(zones, forKey: "wp.tz")
        return tz
    }

    private func load() async {
        if let loading { await loading.value; return }
        let t = Task {
            if let list: AirportList = try? await API.shared.get("api/airports/list") {
                var map: [String: Airport] = [:]
                for row in list.airports { if let a = row.value?.airport { map[a.code] = a } }
                byCode = map
            }
        }
        loading = t
        await t.value
        loading = nil
    }
}

/// When each flight's last live report says it lands ("FLIGHT|DATE|DEP" → ms), kept on this iPhone for a day and
/// readable at once from anywhere. Segment.inLiveWindow runs to 2 hours after the later of this and the timetable's
/// landing: a flight delayed past its timetable landing was no longer looked up, so "Landed", the arrival gate and
/// the bag belt never came. (The website does the same with Home's saved reports.)
final class LiveLandings: @unchecked Sendable {
    static let shared = LiveLandings()
    private let lock = NSLock()
    private let key = "wp.liveLand"
    private var ends: [String: Double]

    private init() {
        let now = Date().timeIntervalSince1970 * 1000
        let saved = UserDefaults.standard.dictionary(forKey: key) as? [String: Double] ?? [:]
        ends = saved.filter { $0.value > now - 86400e3 }
    }

    func get(_ id: String) -> Double? {
        lock.lock(); defer { lock.unlock() }
        return ends[id]
    }

    /// A new report's landing time (nil for a cancelled flight). Written to UserDefaults only when it changed.
    func note(_ id: String, _ landing: Double?) {
        let now = Date().timeIntervalSince1970 * 1000
        lock.lock()
        let changed = ends[id] != landing
        if changed {
            ends[id] = landing
            ends = ends.filter { $0.value > now - 86400e3 }
        }
        let copy = ends
        lock.unlock()
        if changed { UserDefaults.standard.set(copy, forKey: key) }
    }

    /// Signing out.
    func clear() {
        lock.lock(); ends = [:]; lock.unlock()
        UserDefaults.standard.removeObject(forKey: key)
    }
}

/// Five-minute memory of flight lookups, like the website's apiCached (saves flight-data quota).
actor FlightCache {
    static let shared = FlightCache()
    private var store: [String: (at: Date, reply: FlightReply)] = [:]
    /// Lookups on their way. A second ask for the same flight waits for the first one instead of asking again: when
    /// Home opens, the trip row, the board, the travel-day strip and the dock's flight bar all want the next flight.
    private var pending: [String: Task<FlightReply, Error>] = [:]

    /// soft: asked by a screen that's open, not by a tap. The server answers from a report it got in the last 10 minutes
    /// when it has one (for anyone), so a page left open doesn't use up flight-data lookups or the person's daily ones.
    func reply(_ ref: FlightRef, fresh: Bool = false, soft: Bool = false) async throws -> FlightReply {
        let k = "\(ref.flight)|\(ref.date)"
        if !fresh, let hit = store[k], Date().timeIntervalSince(hit.at) < 300 { return hit.reply }
        if let p = pending[k] { return try await p.value }
        var q = ["flight": ref.flight, "date": ref.date]
        if soft && !fresh { q["bg"] = "1" }
        let t = Task { [q] () async throws -> FlightReply in
            try await API.shared.get("api/flight", q)
        }
        pending[k] = t
        do {
            let r = try await t.value
            store[k] = (Date(), r)
            pending[k] = nil
            for l in r.allLegs where l.live {
                LiveLandings.shared.note("\(ref.flight)|\(ref.date)|\(l.dep)", (l.status ?? "").lowercased().hasPrefix("cancel") ? nil : l.arrAbs)
            }
            // Home's board and the dock's flight bar re-read the cache (no lookup of their own).
            Task { @MainActor in NotificationCenter.default.post(name: .wpFlightCached, object: k) }
            return r
        } catch {
            pending[k] = nil
            throw error
        }
    }

    func leg(_ ref: FlightRef, fresh: Bool = false, soft: Bool = false) async throws -> Leg? {
        let legs = try await reply(ref, fresh: fresh, soft: soft).allLegs
        return legs.first { $0.dep == ref.dep } ?? legs.first
    }

    /// The same, but nothing when the airline's own schedule doesn't have the flight on that day (the website's
    /// "missing"): Home goes by the saved times then.
    func known(_ ref: FlightRef) -> Leg? {
        store["\(ref.flight)|\(ref.date)"]?.reply.adbCheck?.found == false ? nil : peek(ref)
    }

    /// The last lookup of a flight in this session, however old, without a new one (the widget's gate and times).
    func peek(_ ref: FlightRef) -> Leg? {
        guard let legs = store["\(ref.flight)|\(ref.date)"]?.reply.allLegs else { return nil }
        return legs.first { $0.dep == ref.dep } ?? legs.first
    }
}

enum Day {
    static let iso: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        // Follow the iPhone into a new time zone (people land in one): a formatter kept for the whole session can
        // keep the zone the app opened in, and "today" would then be tomorrow on a late evening out west.
        for name in [Notification.Name.NSSystemTimeZoneDidChange, Notification.Name("UIApplicationSignificantTimeChangeNotification")] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                NSTimeZone.resetSystemTimeZone()
                f.timeZone = .current
            }
        }
        return f
    }()
    static var today: String { iso.string(from: Date()) }
    static func pretty(_ s: String) -> String {
        guard let d = iso.date(from: s) else { return s }
        return d.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
    }
    /// The calendar's next day (24 hours on would skip a day the night the clocks change).
    static var tomorrow: String { iso.string(from: Calendar.current.date(byAdding: .day, value: 1, to: Date()) ?? Date()) }
    /// "Today", "Tomorrow" or "Wed, Dec 23", like the website's dayLabel. For what's on screen; text that's saved, copied
    /// or sent keeps the full date (`pretty`), since "today" is wrong a day later.
    static func label(_ s: String) -> String {
        s == today ? "Today" : s == tomorrow ? "Tomorrow" : pretty(s)
    }
    /// The same inside a sentence: "today", "tomorrow", "on Wed, Dec 23".
    static func on(_ s: String) -> String {
        s == today ? "today" : s == tomorrow ? "tomorrow" : "on \(pretty(s))"
    }
}

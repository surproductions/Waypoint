#if DEBUG
import Foundation
import SwiftUI

/// Simulator screenshots of the signed-in app (Dec 2026), with no account and no server: the app is launched with
/// -wpShot demo-<name> (.github/workflows/ios-shots.yml), AppState.check signs in as a made-up person, and
/// API.data(for:) answers from the made-up trips below. Nothing is sent anywhere. Debug builds only.
///   demo-home      Home: the board with a gate change ("was B12"), the travel-day strip and the trips
///   demo-details   Home with every flight as a full card (the red-eye's moon and +1)
///   demo-welcome   Home 25 minutes after a flight landed (the welcome card)
///   demo-cleared   "Got on": the boarding pass flips to CLEARED (kept open for the picture)
///   demo-missed    "Didn't get on": the next backup
///   demo-airport   At the airport: the board as one big screen (the gate, the countdown, the backup)
///   demo-flight    The flight screen, with the gate change and the time difference
///   demo-widget    The next-flight widget's faces (DemoWidgetGallery below)
///   demo-lock      The Lock Screen's flight at each moment of the day (DemoLockGallery below)
///   demo-seen      "What did you see?" with the last numbers filled in
///   demo-routes    A search with results: the form folded to a line, how full the day looks, the flights
///   demo-requests  The Requests tab
///   demo-prompt    "Turn on notifications?"
///   demo-settings  Settings, its list of rows at the top
///   demo-themes    Settings → Appearance: the theme picker
///   demo-travel    Settings → Travel: when to be at the airport, and when to leave
///   demo-go        Home hours before the flight, with the drive known: "Leave by"
///   demo-late      Home with the first choice 45 minutes late, why, and a smaller plane
///   demo-why       The same flight's own screen
///   demo-result    Routes with one result opened (demo-stop: one with a connection)
///   demo-boards1…4 Home's board at each moment of a standby day, three to a picture (DemoBoardGallery below)
///   demo-profile   The profile menu dropped down over Home
///   demo-motion    For the video: the profile menu, Ask Waypoint and the bell open and close, then the tabs
/// A theme's name, "dark", "big" (larger text) and "contrast" may follow any of them: demo-home-colorful-dark-big.
enum Demo {
    /// The screen asked for, without the theme and dark-mode words.
    static var shot: String? {
        guard let s = raw else { return nil }
        var parts = s.split(separator: "-").map(String.init)
        while parts.count > 2, let last = parts.last, Look(rawValue: last) != nil || ["dark", "big", "contrast"].contains(last) { parts.removeLast() }
        return parts.joined(separator: "-")
    }
    static var active: Bool { shot != nil }
    private static var raw: String? {
        guard let s = UserDefaults.standard.string(forKey: "wpShot"), s.hasPrefix("demo-") else { return nil }
        return s
    }
    /// The theme the picture is in (Classic unless the name says another) and whether it's in dark mode.
    static var look: Look { raw?.split(separator: "-").compactMap { Look(rawValue: String($0)) }.last ?? .classic }
    static var dark: Bool { raw?.split(separator: "-").contains("dark") ?? false }
    /// Opens the profile menu over Home, and scrolls Settings to the theme picker.
    static let openProfile = Notification.Name("wpDemoProfile")
    /// demo-motion: what to open or close ("profile", "profile-close", "ask", "bell"…).
    static let motion = Notification.Name("wpDemoMotion")
    /// Stands in for the website's chat (nothing is loaded in the demo), ready after a moment like the real one.
    static let askPage = """
        <meta name=viewport content="width=device-width"><body style="font:16px -apple-system;margin:0;padding:12px 16px;color-scheme:light dark">
        <b style="font-size:20px">Ask Waypoint</b><br><span style="font-size:13px">Answers from Waypoint's flight data and shared loads</span>
        <p style="margin-top:32px">Hi! I can find flights on a route, check a flight's status, look up shared loads, or explain how to use Waypoint.</p>
        <script>setTimeout(function(){webkit.messageHandlers.wp.postMessage({askReady:true})},700)</script>
        """
    static let openPanel = Notification.Name("wpDemoPanel")
    static let openResult = Notification.Name("wpDemoResult")
    static let openAirport = Notification.Name("wpDemoAirport")

    /// Tells the screenshot job that the picture can be taken: it waits for this file (a slow Mac needs longer).
    static func ready(after seconds: Double) async {
        try? await Task.sleep(for: .seconds(seconds))
        FileManager.default.createFile(atPath: NSTemporaryDirectory() + "shot-ready", contents: nil)
    }

    static let user = User(id: "demo", email: "sam@example.com", name: "Sam")

    // MARK: Made-up trips around the present moment

    private static let minute: Double = 60_000
    /// Now, to the last five minutes, fixed for the whole run so every answer agrees.
    private static let now: Double = (Date().timeIntervalSince1970 * 1000 / 300_000).rounded(.down) * 300_000
    /// Each airport's offset from UTC in minutes (winter time) and its city.
    private static let offsets: [String: Int] = ["ATL": -300, "LAX": -480, "BOS": -300, "MSP": -360]
    private static let cities: [String: String] = ["ATL": "Atlanta", "LAX": "Los Angeles", "BOS": "Boston", "MSP": "Minneapolis"]

    private static let utc: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()

    /// The local date and "HH:mm" at an airport for a moment in ms.
    private static func local(_ ms: Double, _ code: String) -> (date: String, time: String) {
        let s = utc.string(from: Date(timeIntervalSince1970: ms / 1000 + Double(offsets[code] ?? 0) * 60))
        let p = s.split(separator: " ").map(String.init)
        return (p.first ?? "", p.count > 1 ? p[1] : "")
    }

    fileprivate struct Flight {
        let flight: String
        let dep: String
        let arr: String
        let depAbs: Double
        let minutes: Double
        var gate: String = ""
        var arrGate: String = ""
        var belt: String = ""
        var plane: String = "Boeing 737-900"
        /// Minutes late now (its plane is still coming from Boston).
        var late: Double = 0
        var arrAbs: Double { depAbs + minutes * 60_000 }
    }

    /// Today: the first choice leaves in an hour and a half (its gate moved from B12 to B14), with two backups. Hours
    /// ahead for the drive to the airport; 45 minutes late for the reasons.
    private static let atlLax: [Flight] = {
        let late = shot == "demo-late" || shot == "demo-why", first: Double = shot == "demo-go" ? 265 : late ? 150 : 95
        return [
            Flight(flight: "DL1234", dep: "ATL", arr: "LAX", depAbs: now + first * minute, minutes: 290, gate: "B14",
                   plane: late ? "Airbus A319" : "Airbus A321neo", late: late ? 45 : 0),
            Flight(flight: "DL2310", dep: "ATL", arr: "LAX", depAbs: now + (first + 135) * minute, minutes: 285, gate: "B9"),
            Flight(flight: "DL382", dep: "ATL", arr: "LAX", depAbs: now + (first + 300) * minute, minutes: 295, gate: "A21", plane: "Boeing 757-200"),
        ]
    }()

    /// 10:20 PM in Los Angeles the night after today there: two red-eyes home.
    private static var redEye: Double {
        let day = local(now, "LAX").date
        let base = (utc.date(from: "\(day) 22:20")?.timeIntervalSince1970 ?? now / 1000) * 1000
        return base - Double(offsets["LAX"] ?? 0) * minute + 86_400_000
    }
    private static let laxAtl: [Flight] = [
        Flight(flight: "DL1450", dep: "LAX", arr: "ATL", depAbs: redEye, minutes: 270, gate: "25"),
        Flight(flight: "DL2398", dep: "LAX", arr: "ATL", depAbs: redEye + 55 * minute, minutes: 265, gate: "22"),
    ]

    /// Landed at home 25 minutes ago (the welcome card).
    private static let bosAtl = Flight(flight: "DL1188", dep: "BOS", arr: "ATL", depAbs: now - 195 * minute, minutes: 170,
                                       gate: "A12", arrGate: "A17", belt: "7", plane: "Airbus A320")

    private static var flights: [Flight] { atlLax + laxAtl + [bosAtl] }

    private static func segment(_ f: Flight) -> [String: Any] {
        let d = local(f.depAbs, f.dep)
        let a = local(f.arrAbs, f.arr)
        return ["flight": f.flight, "airline": "DL", "dep": f.dep, "arr": f.arr, "date": d.date, "time": d.time,
                "arrTime": a.time, "arrDate": a.date, "depAbs": f.depAbs, "arrAbs": f.arrAbs]
    }

    private static func plan(_ key: String, _ title: String, _ options: [[Flight]]) -> [String: Any] {
        ["key": key, "title": title, "options": options.map { o -> [String: Any] in ["segments": o.map { segment($0) }] }]
    }

    private static var plans: [[String: Any]] {
        var out = [plan("demo-atl-lax", "Atlanta to Los Angeles", atlLax.map { [$0] }),
                   plan("demo-lax-atl", "Los Angeles to Atlanta", laxAtl.map { [$0] })]
        if shot == "demo-welcome" { out.insert(plan("demo-bos-atl", "Boston to Atlanta", [[bosAtl]]), at: 0) }
        return out
    }

    /// What was seen on the employee travel site: two fewer people ahead than an hour ago on the first choice, too few
    /// seats (seen a while ago, so paler) on the second, and one flight of the made-up search.
    private static var seen: [String: Any] {
        let t = Date().timeIntervalSince1970 * 1000
        func key(_ f: Flight) -> String { "\(f.flight)|\(local(f.depAbs, f.dep).date)|\(f.dep)" }
        if let n = boardsPage {
            var out: [String: Any] = [:]
            for m in moments[n - 1] {
                if let open = m.open { out[key(m.a)] = ["open": open, "ahead": m.ahead, "party": 1, "at": (t - m.ago * minute).rounded()] as [String: Any] }
            }
            return out
        }
        return [
            key(atlLax[0]): ["open": 11, "ahead": 4, "party": 1, "at": (t - 4 * minute).rounded(),
                             "was": ["open": 11, "ahead": 6, "at": (t - 64 * minute).rounded()] as [String: Any]] as [String: Any],
            key(atlLax[1]): ["open": 5, "ahead": 6, "party": 1, "at": (t - 100 * minute).rounded()] as [String: Any],
            "DL1234|\(searchDay)|ATL": ["open": 16, "ahead": 5, "party": 1, "at": (t - 35 * minute).rounded()] as [String: Any],
        ]
    }

    /// The day the made-up search is for: one whose flights get all three estimates (an ordinary Friday).
    static let searchDay: String = {
        for n in 7..<330 {
            let d = Day.iso.string(from: Calendar.current.date(byAdding: .day, value: n, to: Date()) ?? Date())
            if Odds.estimate(date: d, time: "12:00", aircraft: "A321")?.score == 54 { return d }
        }
        return Day.tomorrow
    }()

    /// ATL to LAX over that day: flight, minutes after midnight in Atlanta, minutes on the way, plane; a stop in MSP for two.
    private static func search(_ q: [String: String]) -> [String: Any] {
        guard q["from"] == "ATL", q["to"] == "LAX", let date = q["date"],
              let midnight = utc.date(from: "\(date) 00:00") else { return ["itineraries": [] as [Any]] }
        let start = midnight.timeIntervalSince1970 * 1000 + 300 * minute
        func leg(_ f: String, _ dep: String, _ arr: String, _ at: Double, _ mins: Double, _ type: String, _ name: String) -> [String: Any] {
            let d = local(at, dep), a = local(at + mins * minute, arr)
            return ["flight": f, "airline": "DL", "dep": dep, "arr": arr, "depDate": d.date, "depTime": d.time, "arrDate": a.date,
                    "arrTime": a.time, "aircraft": type, "aircraftName": name, "depAbs": at, "arrAbs": at + mins * minute]
        }
        let day: [(String, Double, Double, String, String)] = [
            ("DL1100", 360, 300, "B763", "Boeing 767-300"), ("DL342", 435, 295, "A321", "Airbus A321"),
            ("DL1234", 500, 290, "A321", "Airbus A321neo"), ("DL456", 605, 305, "B739", "Boeing 737-900"),
            ("DL2310", 750, 300, "B763", "Boeing 767-300"), ("DL382", 1045, 295, "B739", "Boeing 737-900"),
            ("DL2101", 1295, 290, "A321", "Airbus A321"),
        ]
        var out: [[String: Any]] = day.map { f in
            ["id": f.0, "stops": 0, "totalMin": f.2, "legs": [leg(f.0, "ATL", "LAX", start + f.1 * minute, f.2, f.3, f.4)]] as [String: Any]
        }
        if q["maxStops"] != "0" {
            let one = start + 940 * minute
            out.append(["id": "DL5120-DL200", "stops": 1, "totalMin": 510, "layovers": [["airport": "MSP", "minutes": 105] as [String: Any]],
                        "legs": [leg("DL5120", "ATL", "MSP", one, 165, "E75L", "Embraer 175"),
                                 leg("DL200", "MSP", "LAX", one + 270 * minute, 240, "A320", "Airbus A320")]] as [String: Any])
        }
        return ["itineraries": out, "warnings": [] as [String]]
    }

    private static func leg(_ f: Flight) -> [String: Any] {
        let d = local(f.depAbs, f.dep)
        let a = local(f.arrAbs, f.arr)
        let dep = f.depAbs + f.late * minute, arr = f.arrAbs + f.late * minute
        let status = arr <= now ? "landed" : dep <= now ? "active" : "scheduled"
        var gates: [String: Any] = ["depTerminal": f.dep == "ATL" ? "S" : "2", "depGate": f.gate,
                                    "arrTerminal": f.arr == "ATL" ? "N" : "3"]
        if !f.arrGate.isEmpty { gates["arrGate"] = f.arrGate }
        if !f.belt.isEmpty { gates["baggage"] = f.belt }
        var times: [String: Any] = ["schedDep": ["date": d.date, "time": d.time], "schedArr": ["date": a.date, "time": a.time],
                                    "depDelay": f.late, "arrDelay": f.late]
        var out: [String: Any] = [
            "airline": "DL", "dep": f.dep, "arr": f.arr, "depAbs": dep, "arrAbs": arr, "duration": f.minutes,
            "schedArrAbs": f.arrAbs, "depOff": offsets[f.dep] ?? 0, "arrOff": offsets[f.arr] ?? 0,
            "status": status, "live": true, "gates": gates,
            "aircraft": ["type": f.plane.hasSuffix("A319") ? "A319" : f.plane.hasPrefix("Airbus") ? "A321" : "B739", "name": f.plane, "reg": "N534DT"],
            "airportNames": ["dep": cities[f.dep] ?? "", "arr": cities[f.arr] ?? ""],
        ]
        if f.late > 0 {
            let l = local(dep, f.dep), m = local(arr, f.arr)
            times["estDep"] = ["date": l.date, "time": l.time]
            times["estArr"] = ["date": m.date, "time": m.time]
            out["why"] = ["late": true, "text": "Its plane is still coming from Boston and lands at \(local(dep - 40 * minute, f.dep).time).",
                          "more": "Atlanta is holding departures until \(local(dep + 20 * minute, f.dep).time) because of low clouds.", "kind": "plane"] as [String: Any]
            out["swap"] = ["from": ["type": "B739", "name": "Boeing 737-900ER", "seats": 180] as [String: Any],
                           "to": ["type": "A319", "name": "Airbus A319", "seats": 132] as [String: Any]]
        }
        out["times"] = times
        return out
    }

    private static let weather: [String: [String: Any]] = [
        "LAX": ["tempF": 71, "condition": "Sunny", "precipChance": 0],
        "ATL": ["tempF": 54, "condition": "Partly cloudy", "precipChance": 10],
    ]

    // MARK: The made-up server

    /// The answer to one request, as the server would give it; anything else isn't in the demo.
    static func reply(_ req: URLRequest) throws -> Data {
        guard let url = req.url, let comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw APIError(message: "Not in the demo.", status: 404)
        }
        let q = Dictionary((comps.queryItems ?? []).compactMap { i in i.value.map { (i.name, $0) } }, uniquingKeysWith: { a, _ in a })
        let body: [String: Any]
        switch comps.path {
        case "/api/sync":
            body = ["lists": ["plans": ["v": plans, "at": now] as [String: Any]]]
        case "/api/flight":
            let want = (q["flight"] ?? "").uppercased()
            if let f = flights.first(where: { $0.flight == want }) {
                body = ["flight": f.flight, "date": local(f.depAbs, f.dep).date, "legs": [leg(f)] as [[String: Any]]]
            } else {
                body = ["flight": want, "date": q["date"] ?? "", "legs": [] as [Any], "message": "Not in the demo."]
            }
        case "/api/trip-weather":
            var out: [String: Any] = [:]
            for key in (q["at"] ?? "").split(separator: ",").map(String.init) {
                if let w = weather[String(key.prefix(3))] { out[key] = w }
            }
            body = out
        case "/api/airports/list":
            body = ["airports": [
                ["ATL", "Atlanta", "Hartsfield-Jackson Atlanta International", "US", 200, 33.6407, -84.4277],
                ["LAX", "Los Angeles", "Los Angeles International", "US", 180, 33.9416, -118.4085],
                ["BOS", "Boston", "Boston Logan International", "US", 120, 42.3656, -71.0096],
                ["MSP", "Minneapolis", "Minneapolis-Saint Paul International", "US", 140, 44.8848, -93.2223],
            ] as [[Any]]]
        case "/api/airport":
            // Time zones for the board's clock.
            let zones = ["ATL": "America/New_York", "BOS": "America/New_York", "LAX": "America/Los_Angeles", "MSP": "America/Chicago"]
            var out: [String: Any] = [:]
            for c in (q["codes"] ?? "").split(separator: ",").map(String.init) {
                out[c] = zones[c].map { ["code": c, "tz": $0] as [String: Any] } ?? NSNull()
            }
            body = out
        case "/api/requests":
            let f = atlLax[0]
            body = ["requests": [[
                "flight": f.flight, "date": local(f.depAbs, f.dep).date, "dep": f.dep, "byName": "Jordan",
                "created": now - 50 * minute,
                "answers": [["first": 1, "comfort": 4, "main": 11, "standby": 6, "byName": "Alex", "at": now - 18 * minute] as [String: Any]],
            ] as [String: Any]] as [[String: Any]]]
        case "/api/seen":
            body = ["seen": seen, "now": Date().timeIntervalSince1970 * 1000]
        case "/api/search":
            body = search(q)
        case "/api/quota":
            let night = (now / 86_400_000).rounded(.down) * 86_400_000 + 86_400_000
            body = ["daily": ["limit": 30, "used": 12], "resets": ["day": night, "month": night + 8 * 86_400_000]]
        case "/api/credits":
            body = ["limit": 50, "left": 41, "unlimited": false]
        case "/api/inbox":
            body = ["items": [] as [Any], "unread": 0]
        case "/api/prefs":
            body = [:]
        default:
            throw APIError(message: "Not in the demo.", status: 404)
        }
        return try JSONSerialization.data(withJSONObject: body)
    }

    // MARK: Setting the scene

    /// Before Home appears: no first-run questions, home in Atlanta, and the first choice's earlier gate remembered.
    @MainActor static func prepare() {
        let d = UserDefaults.standard
        d.set(shot != "demo-prompt", forKey: Notifications.askedKey)
        // The seats seen in the picture before this one (the server's made-up ones come back at once).
        Seen.shared.forget()
        SeatPlays.done = []
        d.set("ATL", forKey: "wp.homeAirport")
        d.set("DL", forKey: "wp.homeAirline")
        d.set("12", forKey: Clock.key)
        d.set(look.rawValue, forKey: Look.key)
        d.set(dark ? "dark" : "system", forKey: "wp.theme")
        d.set(shot == "demo-details", forKey: "wp.tripsExpanded")
        d.set(["backups"], forKey: "wp.bagTipSeen")
        d.removeObject(forKey: Welcome.hiddenKey)
        d.removeObject(forKey: "wp.landedSeen")
        GateMemory.clear()
        let f = atlLax[0]
        GateMemory.seed("B12", flight: f.flight, date: local(f.depAbs, f.dep).date, airport: f.dep)
        d.removeObject(forKey: DayBoard.leadKey)
        DayFlights.shared.forget()
        if shot == "demo-go" { LeaveBy.shared.stage(40, to: "ATL") }
    }

    /// Scrolls the page on screen down, for a picture of what's further down.
    @MainActor static func scroll(_ y: CGFloat) {
        func find(_ v: UIView) -> UIScrollView? {
            if v.isHidden || v.alpha < 0.1 { return nil }
            if let s = v as? UIScrollView, s.window != nil, s.bounds.height > 300, s.contentSize.height > s.bounds.height { return s }
            for s in v.subviews.reversed() { if let f = find(s) { return f } }
            return nil
        }
        let window = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
        guard let window, let s = find(window) else { return }
        let most = s.contentSize.height + s.adjustedContentInset.bottom - s.bounds.height
        s.setContentOffset(CGPoint(x: 0, y: min(y, max(0, most))), animated: false)
    }

    /// A few seconds after Home is up: the moment the picture is of.
    @MainActor static func stage(_ app: AppState) {
        guard let shot else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(4))
            switch shot {
            case "demo-settings":
                app.showSettings = true
            case "demo-themes":
                app.showSettings = true
                try? await Task.sleep(for: .seconds(1.2))
                NotificationCenter.default.post(name: openPanel, object: "appearance")
            case "demo-travel":
                app.showSettings = true
                try? await Task.sleep(for: .seconds(1.2))
                NotificationCenter.default.post(name: openPanel, object: "travel")
            case "demo-profile":
                NotificationCenter.default.post(name: openProfile, object: nil)
            case "demo-seen":
                if let s: Segment = decode(segment(atlLax[0])) { Seen.shared.question = s.seat() }
            case "demo-routes", "demo-result", "demo-stop":
                app.openRoute = ["from": "ATL", "to": "LAX", "date": searchDay, "stops": "1", "sort": "depart"]
                app.tab = .routes
                if shot == "demo-routes" { break }
                try? await Task.sleep(for: .seconds(4))
                NotificationCenter.default.post(name: openResult, object: shot == "demo-stop" ? "DL5120-DL200" : "DL342")
                try? await Task.sleep(for: .seconds(0.8))
                scroll(shot == "demo-stop" ? 640 : 560)
            case "demo-requests":
                app.tab = .requests
            case "demo-airport":
                NotificationCenter.default.post(name: openAirport, object: nil)
            case "demo-motion":
                let say = { (what: String) in NotificationCenter.default.post(name: motion, object: what) }
                for what in ["profile", "profile-close", "ask", "ask-close", "ask", "ask-close", "bell", "bell-close"] {
                    say(what)
                    try? await Task.sleep(for: .seconds(1.5))
                }
                // Caught halfway: closed while still opening.
                say("profile")
                try? await Task.sleep(for: .milliseconds(160))
                say("profile-close")
                try? await Task.sleep(for: .seconds(1))
                for t in [AppTab.routes, .requests, .home, .routes, .flights, .home] {
                    app.tab = t
                    try? await Task.sleep(for: .seconds(1.2))
                }
            case "demo-cleared":
                if let s: Segment = decode(segment(atlLax[0])) { HomeMoments.shared.cleared = s }
            case "demo-missed":
                if let p: Plan = decode(plans[0]), let s = p.options.first?.segments.first {
                    HomeMoments.shared.missed = .init(plan: p, index: 0, seg: s)
                }
            case "demo-flight", "demo-why":
                let f = atlLax[0]
                app.open("/?flight=\(f.flight)&date=\(local(f.depAbs, f.dep).date)")
            default:
                break
            }
            // The map of the flight screen draws last.
            await ready(after: shot == "demo-flight" || shot == "demo-why" ? 6 : 3.5)
        }
    }

    // MARK: Home's board at each moment of the day

    /// Plan A, and Plan B three hours after it, some time before or after now.
    fileprivate struct Moment {
        let name: String
        let a: Flight
        let b: Flight
        var marks = ["", ""]
        var drive: Int? = nil
        /// "When should I leave?" is offered.
        var leave = false
        /// The seats seen: open, people ahead, how many minutes ago.
        var open: Int? = nil
        var ahead = 0
        var ago = 6.0
        init(_ name: String, _ flight: String, _ leaves: Double, late: Double = 0, marks: [String] = ["", ""], drive: Int? = nil, leave: Bool = false,
             open: Int? = nil, ahead: Int = 0, ago: Double = 6) {
            self.name = name; self.marks = marks; self.drive = drive; self.leave = leave; self.open = open; self.ahead = ahead; self.ago = ago
            a = Flight(flight: flight, dep: "ATL", arr: "LAX", depAbs: now + leaves * minute, minutes: 290, gate: "B10", arrGate: "51",
                       plane: late > 0 ? "Airbus A319" : "Boeing 737-900", late: late)
            b = Flight(flight: "DL2101", dep: "ATL", arr: "LAX", depAbs: now + (leaves + 175) * minute, minutes: 290, gate: "B2", plane: "Airbus A321")
        }
    }
    fileprivate static let moments: [[Moment]] = [
        [Moment("Four days ahead", "DL789", 4 * 1440), Moment("The day before", "DL1100", 20 * 60, open: 14, ahead: 6, ago: 40),
         Moment("That morning", "DL342", 330, leave: true)],
        [Moment("With the drive", "DL456", 270, drive: 40, open: 11, ahead: 4), Moment("Late", "DL1234", 110, late: 45, open: 9, ahead: 7, ago: 35),
         Moment("Soon", "DL2310", 75, open: 9, ahead: 7)],
        [Moment("Boarding", "DL382", 33, open: 3, ahead: 5), Moment("You got on", "DL1500", 28, marks: ["on", ""]), Moment("It has left", "DL610", -6)],
        [Moment("Didn't get on", "DL1720", -12, marks: ["off", ""]), Moment("In the air", "DL905", -130, marks: ["on", ""]),
         Moment("No plans left", "DL1180", -190, marks: ["off", "off"])],
    ]
    static var boardsPage: Int? {
        guard let s = shot, s.hasPrefix("demo-boards"), let n = Int(s.dropFirst(11)), moments.indices.contains(n - 1) else { return nil }
        return n
    }

    struct Board: Identifiable {
        let id: String
        let card: DayCard
        let seat: SeatFlight
        let on: Bool
        let from, to: String
        let leave: Bool
    }
    /// The card Home would show for each of them, by the same rules (DayRules).
    @MainActor static func boards(_ page: Int) -> [Board] {
        moments[page - 1].compactMap { m in
            func flight(_ f: Flight) -> ItinLeg? {
                let d = local(f.depAbs, f.dep), a = local(f.arrAbs, f.arr)
                return decode(["flight": f.flight, "airline": "DL", "dep": f.dep, "arr": f.arr, "depDate": d.date, "depTime": d.time,
                               "arrDate": a.date, "arrTime": a.time, "aircraft": "B739", "depAbs": f.depAbs, "arrAbs": f.arrAbs])
            }
            guard let p: Plan = decode(plan("demo", "Atlanta to Los Angeles", [[m.a], [m.b]])) else { return nil }
            var status: [String: Leg] = [:], marks: [String: String] = [:]
            for (i, s) in p.options.flatMap(\.segments).enumerated() {
                if let l: Leg = decode(leg(i == 0 ? m.a : m.b)) { status[s.ref.id] = l }
                if !m.marks[i].isEmpty { marks[DayRules.key(s)] = m.marks[i] }
            }
            guard let r = DayRules.followed([p], status, marks, now) else { return nil }
            let seat = r.x.s.seat(status[r.x.s.ref.id])
            let next = Flight(flight: "DL1950", dep: "ATL", arr: "LAX", depAbs: m.b.depAbs + 620 * minute, minutes: 290)
            let day = DayList(list: [m.a, m.b].compactMap(flight), next: [next].compactMap(flight))
            let c = DayContext(now: now, lead: 120, drive: m.drive, seats: Seen.shared.numbers(seat), level: seat.guess.rawValue,
                               city: { cities[$0] ?? "" }, weather: "Clear, 64°", day: day,
                               chances: DayRules.chances(r, day, marks, now), airline: "Delta")
            return Board(id: m.name, card: DayRules.card(r, c), seat: seat, on: r.on, from: r.x.s.dep, to: r.x.s.arr, leave: m.leave)
        }
    }

    /// The next-flight widget's flights, as Home hands them over (the gallery below).
    static var widgetFlights: [NextFlight] {
        [atlLax[0], laxAtl[0]].map { f in
            let d = local(f.depAbs, f.dep), a = local(f.arrAbs, f.arr)
            return NextFlight(flight: f.flight, dep: f.dep, arr: f.arr, depCity: cities[f.dep], arrCity: cities[f.arr],
                              date: d.date, depTime: d.time, arrTime: a.time, depAbs: f.depAbs, arrAbs: f.arrAbs,
                              gate: f.gate, boardLead: 40, seats: f.flight == atlLax[0].flight ? widgetSeats : nil,
                              est: Odds.estimate(date: d.date, time: d.time, aircraft: "A321")?.level.rawValue)
        }
    }
    static var widgetSeats: SeatNumbers {
        SeatNumbers(open: 11, ahead: 4, party: 1, at: Date().timeIntervalSince1970 * 1000 - 4 * minute, mine: true)
    }

    /// The Lock Screen at each moment: waiting with the seats seen, waiting with only the guess, boarding, doors closing
    /// and late, got on, in the air, landed.
    struct Lock: Identifiable {
        let id: String
        let attrs: FlightAttributes
        let state: FlightAttributes.ContentState
    }
    static var lockScreens: [Lock] {
        let f = atlLax[0], t = Date().timeIntervalSince1970 * 1000
        func one(_ name: String, _ phase: String, _ status: String, leaves: Double, delay: Int = 0,
                 _ change: (inout FlightAttributes.ContentState) -> Void = { _ in }) -> Lock {
            let dep = t + leaves * minute, arr = dep + f.minutes * minute
            let d = local(dep, f.dep), a = local(arr, f.arr)
            var s = FlightAttributes.ContentState(phase: phase, statusText: status, delayMin: delay, depTime: Clock.show(d.time), arrTime: Clock.show(a.time),
                                                  depGate: "B14", depAbs: dep, arrAbs: arr)
            s.boardAbs = dep - 40 * minute
            s.boardTime = Clock.show(local(dep - 40 * minute, f.dep).time)
            s.depTerminal = "S"; s.arrTerminal = "3"; s.aircraft = "Airbus A321neo"; s.standby = "Moderate"
            change(&s)
            return Lock(id: name, attrs: FlightAttributes(flight: f.flight, airline: "DL", dep: f.dep, arr: f.arr, date: d.date), state: s)
        }
        return [
            one("Waiting, seats seen", "scheduled", "On time", leaves: 125) { $0.seats = widgetSeats },
            one("Waiting, only the guess", "scheduled", "On time", leaves: 125),
            one("Late, too few seats", "delayed", "Delayed 1h 5m", leaves: 30, delay: 65) {
                $0.depSched = "8:20\u{202F}PM"
                $0.seats = SeatNumbers(open: 2, ahead: 9, party: 2, at: t - 25 * minute, mine: true)
            },
            one("Doors closing, got on", "scheduled", "On time", leaves: 12) { $0.got = true; $0.seats = widgetSeats },
            one("In the air", "enroute", "In the air", leaves: -80, delay: 25) {
                $0.altFt = 34000; $0.speedMph = 520; $0.arrDelayMin = 25; $0.arrWeather = "71°F, sunny"
            },
            one("Landed", "landed", "Landed", leaves: -300) { $0.arrGate = "32"; $0.baggage = "4" },
            one("Started by itself, planned times", "scheduled", "Scheduled", leaves: 175) { $0.ahead = true },
            one("Not updated for a while", "scheduled", "On time", leaves: 95) { $0.seats = widgetSeats; $0.asOf = t - 50 * minute },
            one("In the air, not updated", "enroute", "In the air", leaves: -80, delay: 25) {
                $0.altFt = 34000; $0.speedMph = 520; $0.arrDelayMin = 25; $0.arrWeather = "71°F, sunny"; $0.asOf = t - 60 * minute
            },
        ]
    }

    private static func decode<T: Decodable>(_ v: Any) -> T? {
        guard let data = try? JSONSerialization.data(withJSONObject: v) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }
}

/// -wpShot demo-lock: the flight on the Lock Screen at each moment of the day, with how tall each one is (iPhone cuts a
/// Live Activity off at 160 points).
struct DemoLockGallery: View {
    @State private var heights: [String: CGFloat] = [:]

    var body: some View {
        let all = Demo.lockScreens
        ScrollView {
            VStack(alignment: .leading, spacing: 9) {
                ForEach(all) { it in
                    Text("\(it.id) (\(Int(heights[it.id] ?? 0)) points)").font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.7))
                    LockScreenCard(attrs: it.attrs, state: it.state, stale: it.state.asOf != nil)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { heights[it.id] = $0 }
                        .background(.black.opacity(0.7), in: .rect(cornerRadius: 24))
                }
            }
            .padding(.horizontal, 14).padding(.bottom, 30)
        }
        .background(LinearGradient(colors: [Color(red: 0.22, green: 0.27, blue: 0.42), Color(red: 0.07, green: 0.08, blue: 0.13)],
                                   startPoint: .top, endPoint: .bottom).ignoresSafeArea())
        .environment(\.colorScheme, .dark)
    }
}

/// -wpShot demo-boards1…4: Home's board at each moment of a standby day, three to a picture.
struct DemoBoardGallery: View {
    let page: Int

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Demo.boards(page)) { b in
                    Text(b.id).font(.footnote.weight(.semibold)).foregroundStyle(Theme.ink2).padding(.top, 4)
                    DayCardView(card: b.card, words: b.id, spoken: b.id, clock: BoardClock(code: "ATL", zone: TimeZone(identifier: "America/New_York"), offset: nil),
                                seat: b.seat, got: b.on, from: b.from, to: b.to, adding: false, error: nil, onOpen: {}, onGot: {}, onNot: {},
                                onAdd: { _ in }, onFind: { _ in }, leave: b.leave ? LeaveBy.shared : nil)
                }
            }
            .padding(.horizontal, 16).padding(.bottom, 30)
        }
        .background(Theme.background.ignoresSafeArea())
    }
}

/// -wpShot demo-widget: the next-flight widget's faces, since the simulator can't put a widget on a Home Screen for a
/// picture. Home Screen small and medium before boarding, small in the air, the Lock Screen ones, and the empty faces.
struct DemoWidgetGallery: View {
    var body: some View {
        let list = Demo.widgetFlights
        let state = NextFlights.State.flights(list)
        let now = Date()
        let flying = (list.first?.departs ?? now).addingTimeInterval(80 * 60)
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Next flight widget").font(.title2.weight(.bold)).padding(.top, 8)
                HStack(spacing: 16) {
                    face(.small, now: now, state: state)
                    face(.small, now: flying, state: state)
                }
                face(.medium, now: now, state: state)
                Text("Lock Screen").font(.headline).padding(.top, 4)
                VStack(alignment: .leading, spacing: 12) {
                    NextFlightFace(size: .inline, now: now, state: state, is24: false).font(.subheadline.weight(.semibold))
                    HStack(spacing: 14) {
                        NextFlightFace(size: .rectangular, now: now, state: state, is24: false).frame(width: 172, height: 72)
                        NextFlightFace(size: .circular, now: now, state: state, is24: false).frame(width: 72, height: 72)
                            .background(.white.opacity(0.16), in: .circle)
                    }
                }
                .foregroundStyle(.white)
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(LinearGradient(colors: [Color(red: 0.2, green: 0.25, blue: 0.4), Color(red: 0.05, green: 0.06, blue: 0.1)],
                                           startPoint: .top, endPoint: .bottom), in: .rect(cornerRadius: 22))
                Text("No flights, and a copy that can't share yet").font(.headline).padding(.top, 4)
                HStack(spacing: 16) {
                    face(.small, now: now, state: .flights([]))
                    face(.small, now: now, state: .cantShare)
                }
            }
            .padding(.horizontal, 20).padding(.bottom, 40)
        }
        .background(Theme.background.ignoresSafeArea())
    }

    private func face(_ size: NextFlightFace.Size, now: Date, state: NextFlights.State) -> some View {
        NextFlightFace(size: size, now: now, state: state, is24: false)
            .frame(width: size == .medium ? 356 : 170, height: 170)
            .background(NextFlightFace.board, in: .rect(cornerRadius: 22))
    }
}
#endif

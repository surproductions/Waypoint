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
///   demo-flight    The flight screen, with the gate change and the time difference
///   demo-widget    The next-flight widget's faces (DemoWidgetGallery below)
///   demo-settings  Settings, its list of rows at the top
///   demo-themes    Settings → Appearance: the theme picker
///   demo-profile   The profile menu dropped down over Home
///   demo-motion    For the video: the profile menu, Ask Waypoint and the bell open and close, then the tabs
/// A theme's name and then "dark" may follow any of them: demo-home-colorful, demo-settings-midnight-dark.
enum Demo {
    /// The screen asked for, without the theme and dark-mode words.
    static var shot: String? {
        guard let s = raw else { return nil }
        var parts = s.split(separator: "-").map(String.init)
        while parts.count > 2, let last = parts.last, Look(rawValue: last) != nil || last == "dark" { parts.removeLast() }
        return parts.joined(separator: "-")
    }
    static var active: Bool { shot != nil }
    private static var raw: String? {
        guard let s = UserDefaults.standard.string(forKey: "wpShot"), s.hasPrefix("demo-") else { return nil }
        return s
    }
    /// The theme the picture is in (Classic unless the name says another) and whether it's in dark mode.
    static var look: Look { raw?.split(separator: "-").compactMap { Look(rawValue: String($0)) }.last ?? .classic }
    static var dark: Bool { raw?.hasSuffix("-dark") ?? false }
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
    static let openThemes = Notification.Name("wpDemoThemes")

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

    private struct Flight {
        let flight: String
        let dep: String
        let arr: String
        let depAbs: Double
        let minutes: Double
        var gate: String = ""
        var arrGate: String = ""
        var belt: String = ""
        var plane: String = "Boeing 737-900"
        var arrAbs: Double { depAbs + minutes * 60_000 }
    }

    /// Today: the first choice leaves in about two hours (its gate moved from B12 to B14), with two backups.
    private static let atlLax: [Flight] = [
        Flight(flight: "DL1234", dep: "ATL", arr: "LAX", depAbs: now + 125 * minute, minutes: 290, gate: "B14", plane: "Airbus A321neo"),
        Flight(flight: "DL2310", dep: "ATL", arr: "LAX", depAbs: now + 260 * minute, minutes: 285, gate: "B9"),
        Flight(flight: "DL382", dep: "ATL", arr: "LAX", depAbs: now + 425 * minute, minutes: 295, gate: "A21", plane: "Boeing 757-200"),
    ]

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

    private static func leg(_ f: Flight) -> [String: Any] {
        let d = local(f.depAbs, f.dep)
        let a = local(f.arrAbs, f.arr)
        let status = f.arrAbs <= now ? "landed" : f.depAbs <= now ? "active" : "scheduled"
        var gates: [String: Any] = ["depTerminal": f.dep == "ATL" ? "S" : "2", "depGate": f.gate,
                                    "arrTerminal": f.arr == "ATL" ? "N" : "3"]
        if !f.arrGate.isEmpty { gates["arrGate"] = f.arrGate }
        if !f.belt.isEmpty { gates["baggage"] = f.belt }
        return [
            "airline": "DL", "dep": f.dep, "arr": f.arr, "depAbs": f.depAbs, "arrAbs": f.arrAbs, "duration": f.minutes,
            "depOff": offsets[f.dep] ?? 0, "arrOff": offsets[f.arr] ?? 0,
            "status": status, "live": true,
            "times": ["schedDep": ["date": d.date, "time": d.time], "schedArr": ["date": a.date, "time": a.time],
                      "depDelay": 0, "arrDelay": 0] as [String: Any],
            "gates": gates,
            "aircraft": ["type": f.plane.hasPrefix("Airbus") ? "A321" : "B739", "name": f.plane, "reg": "N534DT"],
            "airportNames": ["dep": cities[f.dep] ?? "", "arr": cities[f.arr] ?? ""],
        ]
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
        d.set(true, forKey: Notifications.askedKey)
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
    }

    /// A few seconds after Home is up: the moment the picture is of.
    @MainActor static func stage(_ app: AppState) {
        guard let shot else { return }
        Task { @MainActor in
            // Settings and the profile menu wait less: the picture is taken 9 seconds after the app opens.
            let quick = ["demo-settings", "demo-themes", "demo-profile"].contains(shot)
            try? await Task.sleep(for: .seconds(quick ? 2.5 : 4))
            switch shot {
            case "demo-settings":
                app.showSettings = true
            case "demo-themes":
                app.showSettings = true
                try? await Task.sleep(for: .seconds(1.2))
                NotificationCenter.default.post(name: openThemes, object: nil)
            case "demo-profile":
                NotificationCenter.default.post(name: openProfile, object: nil)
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
            case "demo-flight":
                let f = atlLax[0]
                app.open("/?flight=\(f.flight)&date=\(local(f.depAbs, f.dep).date)")
            default:
                break
            }
        }
    }

    /// The next-flight widget's flights, as Home hands them over (the gallery below).
    static var widgetFlights: [NextFlight] {
        [atlLax[0], laxAtl[0]].map { f in
            let d = local(f.depAbs, f.dep), a = local(f.arrAbs, f.arr)
            return NextFlight(flight: f.flight, dep: f.dep, arr: f.arr, depCity: cities[f.dep], arrCity: cities[f.arr],
                              date: d.date, depTime: d.time, arrTime: a.time, depAbs: f.depAbs, arrAbs: f.arrAbs,
                              gate: f.gate, boardLead: 40)
        }
    }

    private static func decode<T: Decodable>(_ v: Any) -> T? {
        guard let data = try? JSONSerialization.data(withJSONObject: v) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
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

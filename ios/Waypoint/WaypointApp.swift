import CoreSpotlight
import SwiftUI
import UIKit

@main
struct WaypointApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var app = AppState.shared

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(app)
                .environmentObject(app.tabs)
                .toggleStyle(WPToggleStyle())
                .tint(Color.accentColor)
                // The next-flight widget's tap: "app.waypoint.standby://open?flight=DL1234&date=…" opens that flight.
                .onOpenURL { url in
                    guard url.scheme == "app.waypoint.standby" else { return }
                    app.open("/?" + (url.query ?? ""))
                }
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        Notifications.shared.setUp()
        WatchLink.shared.start()
        BackgroundRefresh.register()
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        Notifications.shared.registered(deviceToken)
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        // Happens on builds without push (no Apple Developer account yet). The bell in the app still works, and the
        // reminders to check loads are set on the iPhone itself.
        Notifications.shared.notRegistered()
    }
}

enum AppTab: Hashable { case home, flights, routes, map, requests }

/// Which tab is showing. Its own small object (Dec 2026, from the user's screen recording: every tab switch froze for
/// a few frames): AppState is watched by Home, Routes, Flights, every Ask button…, so a @Published tab there redrew all
/// of them on each switch, hidden ones too. Only MainView (and the dock, through it) watch this one. Read and set the
/// tab through app.tab as before.
@MainActor
final class TabState: ObservableObject {
    @Published var tab: AppTab = .home {
        // The old page is still on screen here: PageSlide takes its picture, so the switch glides (Fluid.swift).
        willSet { if newValue != tab { PageSlide.leaving(tab, for: newValue) } }
    }
}

/// Who's signed in, which tab is showing, and what a tapped notification wants opened.
@MainActor
final class AppState: ObservableObject {
    static let shared = AppState()

    enum Phase: Equatable { case loading, signedOut, signedIn(User) }

    @Published var phase: Phase = .loading
    /// The tab on screen. Not @Published here: a change redraws only the tab view and the dock (TabState).
    let tabs = TabState()
    var tab: AppTab {
        get { tabs.tab }
        set { if tabs.tab != newValue { tabs.tab = newValue } }
    }
    /// Home's next first-choice flight, for the flight bar above the dock.
    @Published var nextSeg: Segment?
    @Published var openFlight: FlightRef?
    /// A Flights view a link asked for ("/?tab=flight&fmode=log" opens My flights): flight, dep, arr or log.
    @Published var flightMode: String?
    /// Routes to search (from Ask Waypoint's "Find flights"): from, to.
    @Published var openRoute: [String: String]?
    /// Routes → Cost filled with a trip's flights (Home's "Estimate cost"): [{from, to, airline}].
    @Published var costRequest: [[String: String]]?
    /// A trip a travel companion sent (?trip=<id>).
    @Published var tripInvite: TripInvite?
    @Published var webReload = 0
    /// Feedback, the survey or the beta welcome, shown over Home (from the BETA label or a notification's link).
    @Published var betaSheet: BetaSheet?
    /// Settings, opened from the profile menu or a notification's link.
    @Published var showSettings = false
    /// Help (articles and support conversations), from the profile menu, Settings or a link like "/?support=<id>".
    @Published var helpOpen: HelpStart?

    var user: User? { if case .signedIn(let u) = phase { return u } else { return nil } }

    func check() async {
        Task { await SignOutLater.finish() }
        #if DEBUG
        // Simulator screenshots (-wpShot <name>, .github/workflows/ios-shots.yml): the intro and sign-in signed out,
        // the signed-in app (demo-…) as a made-up person with made-up trips (Demo.swift).
        if UserDefaults.standard.string(forKey: "wpShot") != nil {
            if Demo.active {
                Demo.prepare()
                phase = .signedIn(Demo.user)
                Demo.stage(self)
            } else {
                phase = .signedOut
                // The films on the tour's pages run about 4 seconds.
                Task { await Demo.ready(after: 8) }
            }
            return
        }
        #endif
        // Open on the account last signed in at once (Dec 2026): with no signal (on a plane) or while the free server
        // wakes up, waiting for the check below put the intro and Sign in on screen instead of Home. The check still
        // runs: a session that has ended signs out then.
        if case .loading = phase, let saved = Self.remembered { signedIn(saved) }
        do {
            let me: Me = try await API.shared.get("api/auth/me")
            ServerHas.take(me.keys)
            if let u = me.user {
                if user != u { signedIn(u) }
            } else if case .signedIn = phase {
                await endLocally()
            } else {
                phase = .signedOut
            }
        } catch {
            // Offline: keep whoever was signed in rather than throwing them out.
            if case .loading = phase { phase = .signedOut }
        }
    }

    /// The account last signed in on this iPhone (id, email, name), like the website's wp.me. Gone on sign-out.
    private static let meKey = "wp.me"
    private static var remembered: User? {
        UserDefaults.standard.data(forKey: meKey).flatMap { try? JSONDecoder().decode(User.self, from: $0) }
    }
    /// Whose lists are kept here (HomeCache).
    static var uid: String? { remembered?.id }
    private static func remember(_ u: User?) {
        if let u, let data = try? JSONEncoder().encode(u) { UserDefaults.standard.set(data, forKey: meKey) }
        else { UserDefaults.standard.removeObject(forKey: meKey) }
    }

    func signedIn(_ u: User) {
        Self.remember(u)
        forgetOtherOwner(u.id)
        phase = .signedIn(u)
        webReload += 1
        // The seats this person saw, maybe typed on another device.
        Task { await Seen.shared.sync(force: true) }
        // After signing out, the intro opens on its last page with Sign in first.
        if !UserDefaults.standard.bool(forKey: "wp.hadAccount") { UserDefaults.standard.set(true, forKey: "wp.hadAccount") }
        // Already allowed: register this phone. Not asked yet: MainView shows NotificationPrompt once.
        Task { await Notifications.shared.registerIfAllowed() }
        // Time format saved on the account (set on the website or another device).
        Task {
            struct Prefs: Decodable {
                let clock: String?; let homeAirport: String?; let homeAirline: String?; let badge: Bool?; let lastCall: Bool?; let airportLead: Int?
                let alerts: Calm.Saved?
            }
            guard let p: Prefs = try? await API.shared.get("api/prefs") else { return }
            let d = UserDefaults.standard
            // What you hear about, quiet hours, the number on the app icon (set here, on the website or another iPhone).
            await AccountPrefs.take(lastCall: p.lastCall, badge: p.badge, alerts: p.alerts)
            // When you like to be at the airport (0 = 2 hours before, 3 when going abroad).
            if d.integer(forKey: DayBoard.leadKey) != p.airportLead ?? 0 { d.set(p.airportLead ?? 0, forKey: DayBoard.leadKey) }
            if let c = p.clock, ["12", "24"].contains(c), d.string(forKey: Clock.key) != c {
                d.set(c, forKey: Clock.key)
                WatchLink.shared.push(signedIn: true, name: u.name)
            }
            // Home airport and usual airline are saved on the account: take them, or save this iPhone's
            // if the account has none yet.
            var missing: [String: String] = [:]
            if let a = p.homeAirport { if d.string(forKey: "wp.homeAirport") != a { d.set(a, forKey: "wp.homeAirport") } }
            else if let a = d.string(forKey: "wp.homeAirport"), a.count == 3 { missing["homeAirport"] = a }
            if let l = p.homeAirline { if d.string(forKey: "wp.homeAirline") != l { d.set(l, forKey: "wp.homeAirline") } }
            else if let l = d.string(forKey: "wp.homeAirline"), !l.isEmpty { missing["homeAirline"] = l }
            if !missing.isEmpty { let _: Empty? = try? await API.shared.send("api/prefs", method: "PUT", body: missing) }
        }
        WatchLink.shared.push(signedIn: true, name: u.name)
    }

    /// What only this iPhone keeps about a person (which trips have alerts, Got on / Didn't get on, drafts, what was
    /// looked up). It stays when the same person signs in again; someone else must not get it. With the old alert
    /// list, a trip both have never got the second person's alerts.
    private func forgetOtherOwner(_ id: String) {
        let d = UserDefaults.standard, key = "wp.owner"
        if let was = d.string(forKey: key), was != id {
            for k in ["wp.appWatches", "wp.flightAlerts", "wp.marks", "wp.lookedUp", "wp.recentFlights", "wp.recentRoutes",
                      "wp.fbDraft", "wp.supportDraft", "wp.surveyLater", DayBoard.leadKey, Calm.key, "wp.autoLock", "wp.lockStarted", "wp.lockPlanned",
                      // The account's own home airport and usual airline come from /api/prefs; the previous person's
                      // were saved onto a new account that had none yet.
                      "wp.homeAirport", "wp.homeAirline"] { d.removeObject(forKey: k) }
            LeaveBy.shared.turnOff()
            Seen.shared.forget()
        }
        if d.string(forKey: key) != id { d.set(id, forKey: key) }
    }

    func signOut() async {
        // While still signed in: afterwards the server doesn't know whose iPhone this is, and kept sending this
        // person's notifications (and Lock Screen updates) to it.
        await Notifications.shared.forgetPhone()
        await LiveActivities.shared.endAll()
        let session = HTTPCookieStorage.shared.cookies(for: Config.server)?.first { $0.name == "wp_session" }?.value
        do {
            let _: Empty = try await API.shared.send("api/auth/signout")
        } catch let e as APIError where e.status == 0 {
            // No signal: the sign-in is gone from this iPhone, but the server would go on sending this person's
            // notifications here. Finish it the next time Waypoint opens with a connection.
            if let session { SignOutLater.keep(session: session, push: Notifications.shared.pushToken) }
        } catch {}
        for c in HTTPCookieStorage.shared.cookies(for: Config.server) ?? [] { HTTPCookieStorage.shared.deleteCookie(c) }
        await WebCookies.clear()
        await endLocally()
    }

    /// Signed out here: by the person, or because the server says the session has ended (revoked, expired).
    private func endLocally() async {
        Self.remember(nil)
        HomeCache.clear()
        WatchLink.shared.push(signedIn: false, name: nil)
        await LiveActivities.shared.endAll()
        FlownMemory.forget()
        Commutes.shared.forget()
        GateMemory.clear()
        InboxMemory.items = nil
        AskWeb.shared.forget()
        LiveLandings.shared.clear()
        DayFlights.shared.forget()
        await HomeBoard.shared.forget()
        Toast.shared.forget()
        LeaveBy.shared.forget()
        Seen.shared.forget()
        Task { await LoadsFeed.shared.forget() }
        NextFlights.clear()
        FlightSearch.clear()
        AppBadge.clear()
        LookAgain.clear()
        UserDefaults.standard.removeObject(forKey: Welcome.hiddenKey)
        // The last landing ("Get me home"): someone else signing in on this iPhone mustn't get the previous person's.
        UserDefaults.standard.removeObject(forKey: "wp.lastLanded")
        phase = .signedOut
        tab = .home
    }

    /// A notification's link: "/?flight=DL123&date=2026-10-09", "/?tab=requests", ...
    func open(_ link: String) {
        guard let comps = URLComponents(string: link.hasPrefix("http") ? link : Config.server.absoluteString + link) else { return }
        // The first of a name given twice ("?tab=a&tab=b"): uniqueKeysWithValues stopped the app on such a link, and
        // anything can open the app's own address (app.waypoint.standby://open?…).
        let q = Dictionary((comps.queryItems ?? []).compactMap { i in i.value.map { (i.name, $0) } }, uniquingKeysWith: { a, _ in a })
        if let f = q["flight"], let d = q["date"] {
            tab = .flights
            openFlight = FlightRef(flight: f, date: d)
            // "Look again: loads for DL1234": the employee travel site too, with the flight number copied. The flight as
            // it is on Home, so Waypoint can ask what you saw when you come back.
            if q["loads"] == "1" {
                let s = user.flatMap { HomeCache.segment(flight: f, date: d, for: $0.id) }
                present { _ in if let s { TravelSite.open(s) } else { TravelSite.open(flight: f) } }
            }
            // "Put my flight on the Lock Screen" (Shortcuts, Control Center).
            if q["track"] == "1" {
                let ref = FlightRef(flight: f, date: d)
                Task { @MainActor in
                    if let leg = try? await FlightCache.shared.leg(ref) { try? LiveActivities.shared.start(leg, ref: ref) }
                }
            }
        } else if let t = q["trip"], !t.isEmpty {
            tab = .home; present { $0.tripInvite = TripInvite(id: t) }
        } else if q["survey"] != nil {
            tab = .home; present { $0.betaSheet = .survey }
        } else if q["feedback"] != nil {
            tab = .home; present { $0.betaSheet = .feedback }
        } else if q["tab"] == "requests" {
            tab = .requests
        } else if q["tab"] == "routes" {
            tab = .routes
            if let t = q["to"], t.count == 3 { openRoute = ["from": q["from"] ?? "", "to": t] }
        } else if q["tab"] == "map" {
            tab = .map
        } else if q["tab"] == "flight" || q["fmode"] != nil {
            tab = .flights
            if let m = q["fmode"], ["flight", "dep", "arr", "log"].contains(m) { flightMode = m }
        } else if q["tab"] == "settings" {
            tab = .home; present { $0.showSettings = true }
        } else if q["tab"] == "help" || q["support"] != nil {
            // A support answer ("/?support=<id>"), a new message ("support=new"), or an article.
            let start: HelpStart
            if let s = q["support"] { start = s == "new" ? .compose : s == "list" ? .support : .thread(s) }
            else if let a = q["article"] { start = .article(a) }
            else { start = .home }
            tab = .home; present { $0.helpOpen = start }
        } else {
            tab = .home
        }
    }

    /// Opens a sheet a moment later, so one that's closing (the bell) is gone first.
    private func present(_ change: @escaping (AppState) -> Void) {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(650))
            change(self)
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.scenePhase) private var scenePhase
    // Settings → Appearance (website or the profile menu): system, light or dark for the whole app.
    @AppStorage("wp.theme") private var theme = "system"
    private var appearance: ColorScheme? { theme == "light" ? .light : theme == "dark" ? .dark : nil }
    /// The splash over everything while the app opens (Splash.swift); gone for good once it has faded.
    @State private var splash = true
    /// Home has its first trips, so the splash can lift onto them.
    @State private var homeReady = false

    private var splashStage: SplashCurtain.Stage {
        switch app.phase {
        case .loading: return .checking
        case .signedOut: return .ready
        case .signedIn: return homeReady ? .ready : .signedIn
        }
    }

    var body: some View {
        ZStack {
            Group {
                switch app.phase {
                case .loading:
                    // Under the splash, which stays until this is decided.
                    Theme.background.ignoresSafeArea()
                case .signedOut:
                    SignInView()
                case .signedIn:
                    // A new time format redraws only the views that show a time (ClockWatch in Clock.swift); no .id(clock)
                    // here: rebuilding the app shut the profile menu, reopened Settings and blanked Home.
                    MainView().preferredColorScheme(appearance)
                }
            }
            #if DEBUG
            if Demo.shot == "demo-widget", case .signedIn = app.phase { DemoWidgetGallery() }
            if Demo.shot == "demo-lock", case .signedIn = app.phase { DemoLockGallery() }
            if let n = Demo.boardsPage, case .signedIn = app.phase { DemoBoardGallery(page: n) }
            #endif
            if splash {
                SplashCurtain(stage: splashStage) { splash = false }
                    .ignoresSafeArea()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .wpHomeReady)) { _ in
            guard !homeReady else { return }
            homeReady = true
            // iPhone closed Waypoint while you were on the employee travel site: ask once the splash has lifted.
            Task { try? await Task.sleep(for: .seconds(1)); Seen.shared.cameBack() }
        }
        .task { await app.check() }
        // Siri, Shortcuts, Control Center: what they asked to open.
        .onReceive(NotificationCenter.default.publisher(for: IntentInbox.note)) { _ in openIntent() }
        // Asked for before the app had signed you back in (it was closed): opened once it has.
        .onChange(of: app.user?.id) { _, id in if id != nil { openIntent() } }
        .onContinueUserActivity(CSSearchableItemActionType) { a in
            if let id = a.userInfo?[CSSearchableItemActivityIdentifier] as? String, id.hasPrefix("/?") { app.open(id) }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { openIntent(); Task { await SignOutLater.finish() } }
            if phase == .active, app.user != nil {
                Task { await LiveActivities.shared.refreshAll() }
                WatchLink.shared.push(signedIn: true, name: app.user?.name)
                UsageQueue.shared.opened()
                Task { await Beta.shared.load() }
                // Back from the employee travel site: "What did you see?" (once), and numbers typed elsewhere.
                if homeReady { Seen.shared.cameBack() }
                Task { await Seen.shared.refresh() }
            }
            // Feature counts go out before iPhone pauses the app.
            if phase == .background { UsageQueue.shared.flush(); BackgroundRefresh.schedule() }
        }
    }
}

enum Theme {
    private static func dynUI(_ light: UInt32, _ dark: UInt32) -> UIColor {
        func ui(_ v: UInt32) -> UIColor { UIColor(red: CGFloat((v >> 16) & 255) / 255, green: CGFloat((v >> 8) & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1) }
        return UIColor { t in t.userInterfaceStyle == .dark ? ui(dark) : ui(light) }
    }
    private static func dyn(_ light: UInt32, _ dark: UInt32) -> Color { Color(uiColor: dynUI(light, dark)) }
    /// The chosen theme's colours (Themes.swift: Classic = the premium neutral look of Dec 2026, Colorful, Midnight,
    /// Sand). Reading one inside a view makes that view follow a change of theme, so these are read where they're
    /// drawn, never kept in a `static let` or a stored property of a long-lived object.
    private static var p: Palette { Look.current.palette }
    /// The page.
    static var background: Color { p.page }
    static var card: Color { p.card }
    static var sunken: Color { p.sunken }
    static var line: Color { p.line }
    /// The chosen segment of a switch: white on the grey track (lighter grey in dark mode).
    static var segmentUI: UIColor { p.segmentUI }
    static var segment: Color { p.segment }
    /// Cards have no outline in light mode and a thin one in dark mode.
    static var cardLine: Color { p.cardLine }
    static var ink2: Color { p.ink2 }
    /// The top of each screen is the page colour (the website's header has no blue area any more).
    static var heroA: Color { p.page }
    static var heroB: Color { p.page }
    /// Home's next-departure board, in the dock's colour.
    static var boardUI: UIColor { p.boardUI }
    static var board: Color { p.board }
    static var boardLine: Color { p.boardLine }
    static let boardInk = Color(red: 0.949, green: 0.953, blue: 0.961)
    /// Home's A/B/C plan tiles drawn as split-flap cards (Dec 2026): the top flap a touch lighter than the bottom one.
    /// A is the dark tile (light in dark mode), B and C the grey ones.
    static var tileATop: Color { p.tileATop }
    static var tileABottom: Color { p.tileABottom }
    static var tileTop: Color { p.tileTop }
    static var tileBottom: Color { p.tileBottom }
    static var boardDim: Color { p.boardDim }
    /// Cards float on a soft shadow in light mode; dark mode has none.
    static var shadow: Color { p.shadow }
    /// The status colours are the same in every theme, so they always mean the same thing.
    static let ok = dyn(0x17794D, 0x4FC48A)
    static let warn = dyn(0x9C5A00, 0xE3A64A)
    static let bad = dyn(0xBE3A1E, 0xF27A60)

    static func color(for phase: String) -> Color {
        switch phase {
        case "cancelled", "diverted": return bad
        case "delayed": return warn
        case "enroute": return .accentColor
        case "landed": return ok
        default: return .secondary
        }
    }
}

struct TripInvite: Identifiable, Equatable { let id: String }

extension RootView {
    /// Opens what Siri, Shortcuts or a Control Center button asked for: the next flight (with loads, or on the Lock Screen).
    func openIntent() {
        guard app.user != nil, let what = IntentInbox.take() else { return }
        guard let f = SiriWords.next(NextFlights.mine()) else { app.tab = .home; return }
        let link = "/?flight=\(f.flight)&date=\(f.date)"
        switch what {
        case "loads": app.open(link + "&loads=1")
        case "track": app.open(link + "&track=1")
        default: app.open(link)
        }
    }
}


/// Signing out with no signal: the old sign-in is kept here (and nowhere else) until the server has been told, so
/// it stops sending that person's notifications to this iPhone and the session ends there too. Sent with its own
/// cookie header on a session that keeps no cookies, so it never touches whoever is signed in now.
enum SignOutLater {
    private static let key = "wp.signOutLater"

    static func keep(session: String, push: String?) {
        var v: [String: String] = ["session": session]
        if let push { v["push"] = push }
        UserDefaults.standard.set(v, forKey: key)
    }

    private static let quiet: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieStorage = nil
        c.httpShouldSetCookies = false
        c.timeoutIntervalForRequest = 20
        return URLSession(configuration: c)
    }()

    @MainActor private static var running = false

    @MainActor static func finish() async {
        guard !running, let v = UserDefaults.standard.dictionary(forKey: key) as? [String: String],
              let session = v["session"], !session.isEmpty else { return }
        running = true
        defer { running = false }
        func ask(_ path: String, _ method: String) async -> Bool {
            var req = URLRequest(url: API.shared.url(path))
            req.httpMethod = method
            req.setValue("wp_session=\(session)", forHTTPHeaderField: "Cookie")
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            // Any answer counts (a session that already ended answers 401): only no connection keeps it for later.
            return (try? await quiet.data(for: req)) != nil
        }
        if let push = v["push"], !push.isEmpty, !(await ask("api/apns/register/\(push)", "DELETE")) { return }
        if await ask("api/auth/signout", "POST") { UserDefaults.standard.removeObject(forKey: key) }
    }
}

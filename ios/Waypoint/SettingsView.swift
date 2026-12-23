import SwiftUI

/// Settings, native: your account and devices, appearance and time format, home airport, usual airline and
/// employee travel site, notifications, today's lookups and Claude credits. Admin tools and the rarer settings
/// stay on the website's Settings page, one tap away. Choices made here are also handed to the website pages
/// inside the app (WebTab copies them into the site's saved settings before each page loads).
struct SettingsView: View {
    @AppStorage("wp.autoAlerts") private var autoAlerts = true
    @EnvironmentObject private var app: AppState
    @Environment(\.dismiss) private var dismiss
    @AppStorage("wp.theme") private var theme = "system"
    @AppStorage(Clock.key) private var clock = "12"
    @AppStorage("wp.homeAirport") private var homeAirport = ""
    @AppStorage("wp.homeAirline") private var homeAirline = ""
    @AppStorage("wp.loadsUrl") private var loadsUrl = ""
    @State private var name = ""
    @State private var airportDraft = ""
    @State private var airportCity: String?
    @State private var devices: [Device] = []
    @State private var usage: String?
    @State private var credits: String?
    @State private var dayReset: Date?
    @State private var monthReset: Date?
    @State private var message: String?
    @State private var showNotifications = false
    @State private var showFeedback = false
    @State private var showSurvey = false
    @State private var showHelp: HelpStart?
    @ObservedObject private var beta = Beta.shared
    @State private var confirmSignOut = false
    @State private var confirmOthers = false
    @State private var signingOut: Device?
    @State private var query = ""
    @State private var lookups: String?

    private var isAdmin: Bool { app.user?.id == "admin" }

    private func setTheme(_ t: String) { theme = t; NotificationCenter.default.post(name: .wpTheme, object: t) }
    private func setClock(_ c: String) {
        clock = c
        NotificationCenter.default.post(name: .wpClock, object: c)
        WatchLink.shared.push(signedIn: true, name: app.user?.name)
        Task { let _: Empty? = try? await API.shared.send("api/prefs", method: "PUT", body: ["clock": c]) }
    }

    /// Waypoint's own look (like the website's Settings): the blue top, then rounded cards.
    var body: some View {
        NavigationStack {
            HeroScreen {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Settings").font(.system(size: 30, weight: .semibold))
                        Text("Account and preferences").font(.subheadline).foregroundStyle(Theme.ink2)
                    }
                    Spacer()
                    Button { dismiss() } label: {
                        Text("Done").font(.headline).foregroundStyle(.primary)
                            .padding(.horizontal, 16).frame(height: 38).background(Theme.card, in: .rect(cornerRadius: 10))
                            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.line))
                    }
                }
                .padding(.top, 8)
            } content: {
                ScrollViewReader { proxy in
                VStack(alignment: .leading, spacing: 16) {
                    index(proxy)
                    if shows("account") { account.id("account") }
                    if shows("appearance") { appearance.id("appearance") }
                    if shows("travel") { travel.id("travel") }
                    if shows("commutes") { CommutesPanel().id("commutes") }
                    if shows("help") { help.id("help") }
                    if shows("notifications") {
                    Panel(title: "Notifications") {
                        CardRow(icon: "bell", title: "Notifications on this iPhone") { showNotifications = true }
                        RowDivider()
                        ToggleRow(icon: "airplane", title: "Alerts for flights on Home",
                                  detail: "Delays, gate changes and cancellations. For any other flight, open it and tap Alert me.",
                                  isOn: $autoAlerts)
                        RowDivider()
                        NavigationLink { PriceWatchesView() } label: {
                            CardRow(icon: "ticket", title: "Ticket price alerts",
                                    detail: "Tells you when a paid ticket you're watching gets cheaper") {}.allowsHitTesting(false)
                        }
                        .buttonStyle(.plain)
                    }
                    .id("notifications")
                    }
                    if shows("connections") { SearchSettingsPanel().id("connections") }
                    if (usage != nil || credits != nil) && shows("counts") { counts.id("counts") }
                    if shows("devices") { devicesPanel.id("devices") }
                    if shows("more") {
                    Panel {
                        NavigationLink { WebTab(page: "settings", title: "More settings") } label: {
                            // Face ID sign-in isn't there (passkeys can't work inside the app) and Connections is above.
                            CardRow(icon: "ellipsis.circle", title: "More settings",
                                    detail: isAdmin ? "Admin tools and the website's other settings" : "Change your sign-in email, and the website's other settings") {}
                                .allowsHitTesting(false)
                        }
                        .buttonStyle(.plain)
                    }
                    }
                    if let message { Text(message).font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 4) }
                    if query.isEmpty {
                        Button { confirmSignOut = true } label: {
                            Text("Sign out").font(.headline).foregroundStyle(Theme.bad)
                                .frame(maxWidth: .infinity).frame(height: 54)
                                .background(Theme.card, in: .rect(cornerRadius: 16))
                                .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Theme.cardLine))
                        }
                        .buttonStyle(PressStyle(scale: 0.98))
                        Text("Waypoint \(appVersion)").font(.footnote).foregroundStyle(.tertiary)
                            .frame(maxWidth: .infinity)
                    }
                }
                #if DEBUG
                .onReceive(NotificationCenter.default.publisher(for: Demo.openPanel)) { n in jump(n.object as? String ?? "", proxy) }
                #endif
                }
            }
            .keyboardDone()
            .toolbar(.hidden, for: .navigationBar)
            .task { await load() }
            .task {
                // Live counts: read again every 20 seconds while Settings is open.
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(20))
                    await loadCounts()
                }
            }
            .sheet(isPresented: $showNotifications) { NotificationSettingsView() }
            .sheet(isPresented: $showFeedback) { FeedbackSheet(page: "Settings") }
            .sheet(isPresented: $showSurvey) { SurveySheet() }
            .sheet(item: $showHelp) { start in HelpView(start: start) }
            .wpActions("Sign out of Waypoint on this iPhone?", isPresented: $confirmSignOut) {
                [WPAction("Sign out", icon: "rectangle.portrait.and.arrow.right", destructive: true) { Task { dismiss(); await app.signOut() } }]
            }
            .wpActions("Sign out all your other devices?", message: "You stay signed in here.", isPresented: $confirmOthers) {
                [WPAction("Sign out others", icon: "iphone.slash", destructive: true) { Task { await signOutDevice("others") } }]
            }
            .wpActions(item: $signingOut, title: { "Sign out \($0.name)?" }) { d in
                [WPAction("Sign out", icon: "rectangle.portrait.and.arrow.right", destructive: true) { Task { await signOutDevice(d.id) } }]
            }
        }
    }

    // MARK: grouped list (the Dec 2026 mock-up: search, profile card, grouped rows, red Sign out)

    private static let words: [String: String] = [
        "account": "account name email sign in profile",
        "appearance": "appearance theme themes colorful colourful color colour icons midnight sand classic dark light mode time format clock 12 24 hour",
        "travel": "travel home airport airline usual employee site loads leave by when to be drive time location maps",
        "commutes": "commute commuting route routes regular days",
        "help": "help feedback support survey privacy",
        "notifications": "notifications alerts phone push ticket price watches fare drop last call backup",
        "connections": "connections search stops layover saver",
        "counts": "lookups today credits counts limits",
        "devices": "devices signed in sign out iphone",
        // Not "face id": Face ID sign-in works only on the website (passkeys can't work inside the app).
        "more": "more settings sign in email change website admin",
    ]

    /// While searching, only the panels whose words match stay on screen.
    private func shows(_ key: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return true }
        let hay = key + " " + (Self.words[key] ?? "")
        return q.split(separator: " ").allSatisfy { w in hay.contains(w.hasSuffix("s") && w.count > 3 ? String(w.dropLast()) : String(w)) }
    }

    private var appVersion: String {
        let i = Bundle.main.infoDictionary
        return "\(i?["CFBundleShortVersionString"] as? String ?? "1.0") (\(i?["CFBundleVersion"] as? String ?? "1"))"
    }

    private var airlineName: String {
        let c = homeAirline.uppercased()
        return ["DL": "Delta", "AA": "American", "UA": "United", "WN": "Southwest", "AS": "Alaska", "B6": "JetBlue",
                "NK": "Spirit", "F9": "Frontier", "HA": "Hawaiian", "AC": "Air Canada", "WS": "WestJet"][c] ?? c
    }

    private var travelValue: String {
        [homeAirport.uppercased(), airlineName].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    @ViewBuilder private func index(_ proxy: ScrollViewProxy) -> some View {
        WPSearchField(prompt: "Search settings", text: $query)
        if query.isEmpty {
            Button { jump("account", proxy) } label: {
                HStack(spacing: 14) {
                    Avatar(user: app.user, size: 52)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(app.user?.name ?? "Your account").font(.system(size: 18, weight: .semibold)).foregroundStyle(.primary)
                        Text("Account, sign-in and devices").font(.subheadline).foregroundStyle(Theme.ink2)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                }
                .padding(16)
                .background(Theme.card, in: .rect(cornerRadius: 18))
                .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Theme.cardLine))
                .shadow(color: Theme.shadow, radius: 8, y: 3)
                .contentShape(.rect)
            }
            .buttonStyle(PressStyle(scale: 0.98))
            // The user's mock-up: thin grey outline icons on soft grey tiles (RowIcon), the same as every row below
            // (Colorful: a white symbol on a tile of its own colour, like iPhone's Settings).
            group([
                ("moon", "Appearance", ["light": "Light", "dark": "Dark"][theme] ?? "Automatic", { jump("appearance", proxy) }),
                ("paintpalette", "Theme", Look.current.name, { jump("appearance", proxy) }),
                ("bell", "Notifications", autoAlerts ? "On" : "Off", { jump("notifications", proxy) }),
                ("airplane", "Travel preferences", travelValue, { jump("travel", proxy) }),
                ("clock", "Time format", clock == "24" ? "24-hour" : "12-hour", { jump("appearance", proxy) }),
            ])
            group([
                ("globe", "Employee travel site", loadsUrl.isEmpty ? "Default" : "Your own", { jump("travel", proxy) }),
                ("chart.bar", "Flight lookups today", lookups ?? "", { jump("counts", proxy) }),
            ])
            group([
                ("questionmark.circle", "Help and feedback", "", { showHelp = .home }),
                ("shield", "Privacy", "", { showHelp = .article("privacy") }),
            ])
            Text("All settings").font(.caption.weight(.bold)).foregroundStyle(.secondary).padding(.top, 8).padding(.horizontal, 4)
        }
    }

    /// A grouped card of rows. 18 pt in from the card's edge, like Panel, so these rows' icons and words line up with
    /// the panels' rows below.
    private func group(_ rows: [(String, String, String, () -> Void)]) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { i, r in
                if i > 0 { RowDivider().padding(.leading, 18) }
                Button(action: r.3) {
                    HStack(spacing: 14) {
                        RowIcon(symbol: r.0)
                        Text(r.1).font(.system(size: 16.5)).foregroundStyle(.primary)
                        Spacer(minLength: 8)
                        if !r.2.isEmpty { Text(r.2).font(.system(size: 16)).foregroundStyle(Theme.ink2).lineLimit(1) }
                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 18).frame(minHeight: 54)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
        .background(Theme.card, in: .rect(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Theme.cardLine))
        .shadow(color: Theme.shadow, radius: 8, y: 3)
    }

    private func jump(_ id: String, _ proxy: ScrollViewProxy) {
        withAnimation(.wpSpring) { proxy.scrollTo(id, anchor: .top) }
    }

    private func label(_ t: String) -> some View {
        Text(t).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
    }

    private var account: some View {
        Panel(title: "Your account") {
            HStack(spacing: 12) {
                Avatar(user: app.user, size: 48)
                VStack(alignment: .leading, spacing: 2) {
                    Text(app.user?.name ?? "").font(.headline)
                    Text(isAdmin ? "Admin" : app.user?.email ?? "").font(.subheadline).foregroundStyle(.secondary)
                }
            }
            if !isAdmin {
                label("Your name")
                HStack(spacing: 8) {
                    TextField("Your name", text: $name).submitLabel(.done).onSubmit { Task { await rename() } }.fieldBox()
                    if name.trimmingCharacters(in: .whitespaces) != (app.user?.name ?? "") && !name.isEmpty {
                        Button("Save") { Task { await rename() } }.buttonStyle(.wpProminent).buttonBorderShape(.capsule)
                    }
                }
            }
        }
    }

    private var appearance: some View {
        Panel(title: "Appearance") {
            Text("System follows your iPhone's light or dark setting.").font(.subheadline).foregroundStyle(.secondary)
            ModeSwitch(items: [("system", "System"), ("light", "Light"), ("dark", "Dark")], selected: theme) { setTheme($0) }
            label("Theme")
            Text("Each theme has a light and a dark look.").font(.subheadline).foregroundStyle(.secondary)
            ThemePicker()
            label("Time format")
            ModeSwitch(items: [("12", "12-hour (1:05\u{202F}PM)"), ("24", "24-hour (13:05)")], selected: clock) { setClock($0) }
        }
    }

    private var travel: some View {
        Panel(title: "Travel") {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    label("Home airport")
                    TextField("ATL", text: $airportDraft)
                        .textInputAutocapitalization(.characters).autocorrectionDisabled()
                        .font(.title3.weight(.semibold)).fieldBox()
                        .onChange(of: airportDraft) { _, v in
                            let c = String(v.uppercased().filter(\.isLetter).prefix(3))
                            if c != v { airportDraft = c }
                            if c.count == 3 { Task { await setAirport(c) } }
                        }
                }
                VStack(alignment: .leading, spacing: 4) {
                    label("Usual airline")
                    TextField("DL", text: Binding(get: { homeAirline }, set: {
                        let v = String($0.uppercased().filter { $0.isLetter || $0.isNumber }.prefix(2))
                        homeAirline = v
                        // Saved on the account (website and other devices) once it's a full code, or cleared.
                        if v.count == 2 || v.isEmpty { Task { let _: Empty? = try? await API.shared.send("api/prefs", method: "PUT", body: ["homeAirline": v]) } }
                    }))
                        .textInputAutocapitalization(.characters).autocorrectionDisabled()
                        .font(.title3.weight(.semibold)).fieldBox()
                }
            }
            if let airportCity { Text(airportCity).font(.footnote).foregroundStyle(.secondary) }
            AirportTimeRows().padding(.vertical, 4)
            RowDivider()
            label("Employee travel site")
            TextField("Blank = Delta's", text: $loadsUrl)
                .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled().fieldBox()
            Text("Searches start from your home airport. The employee travel site is where \"Check loads\" takes you.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private var help: some View {
        Panel(title: "Help and feedback") {
            CardRow(icon: "questionmark.circle", title: "Help: how everything works") { showHelp = .home }
            RowDivider()
            CardRow(icon: "envelope", title: "Contact support") { showHelp = .compose }
            RowDivider()
            CardRow(icon: "text.bubble", title: "Send feedback") { showFeedback = true }
            if beta.surveyOpen {
                RowDivider()
                CardRow(icon: "checklist", title: beta.answered ? "Change your survey answers" : "Take the survey") { showSurvey = true }
            }
            if isAdmin {
                RowDivider()
                NavigationLink { WebTab(page: "settings", title: "Support messages", query: ["support": "all"]) } label: {
                    CardRow(icon: "tray.full", title: "Support messages (admin)") {}.allowsHitTesting(false)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var counts: some View {
        Panel(title: "Live counts") {
            if let usage {
                HStack { Text("Flight lookups today"); Spacer(); Text(usage).foregroundStyle(.secondary) }
                if let dayReset { renews(dayReset) }
            }
            if let credits {
                if usage != nil { Divider() }
                HStack { Text("Trip planner credits"); Spacer(); Text(credits).foregroundStyle(.secondary) }
                if let monthReset, credits != "No limit" { renews(monthReset) }
            }
            Text("These update by themselves while this screen is open. Checking them never uses a lookup.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private var devicesPanel: some View {
        Panel(title: "Your devices") {
            ForEach(devices) { d in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(d.name)
                        Text(d.current ? "This iPhone" : d.since).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if !d.current {
                        Button("Sign out") { signingOut = d }.font(.subheadline.weight(.semibold)).foregroundStyle(Theme.bad)
                    }
                }
                .padding(.vertical, 4)
            }
            if devices.contains(where: { !$0.current }) {
                Button("Sign out all other devices") { confirmOthers = true }
                    .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.bad)
            }
        }
    }

    // MARK: data

    private func load() async {
        name = app.user?.name ?? ""
        airportDraft = homeAirport
        if !homeAirport.isEmpty { airportCity = await Airports.shared.get(homeAirport).map { "\($0.city) · \($0.name)" } }
        if let r: DevicesReply = try? await API.shared.get("api/auth/devices") { devices = r.devices }
        await loadCounts()
    }

    /// Lookups left today and Claude credits left, with when each renews (the server's own counters).
    private func loadCounts() async {
        struct Quota: Decodable {
            struct Daily: Decodable { let limit: Int; let used: Int }
            struct Resets: Decodable { let month: Double?; let day: Double? }
            let daily: Daily?; let resets: Resets?
        }
        if let q: Quota = try? await API.shared.get("api/quota") {
            if let d = q.daily {
                usage = "\(max(0, d.limit - d.used)) of \(d.limit) left"
                lookups = d.limit > 0 ? "\(d.used) of \(d.limit)" : "No limit"
            }
            dayReset = q.resets?.day.map { Date(timeIntervalSince1970: $0 / 1000) }
            monthReset = q.resets?.month.map { Date(timeIntervalSince1970: $0 / 1000) }
        }
        struct Credits: Decodable { let limit: Int?; let left: Int?; let unlimited: Bool? }
        if let c: Credits = try? await API.shared.get("api/credits") {
            credits = c.unlimited == true ? "No limit" : c.left.map { l in "\(l) of \(c.limit ?? l) left" }
        }
    }

    /// "Renews in 5h 12m (4:00 PM)", counting down by itself (the website's renewsText).
    private func renews(_ at: Date) -> some View {
        TimelineView(.everyMinute) { ctx in
            HStack(spacing: 6) {
                Circle().fill(Theme.ok).frame(width: 6, height: 6)
                Text(Self.renewsText(at, now: ctx.date)).monospacedDigit()
            }
            .font(.caption).foregroundStyle(.secondary)
        }
    }

    private static func renewsText(_ at: Date, now: Date) -> String {
        let left = max(0, at.timeIntervalSince(now) / 60).rounded(.up)
        let clock = Clock.at(at.timeIntervalSince1970 * 1000)
        let when = left < 20 * 60 ? clock : "\(at.formatted(.dateTime.month(.abbreviated).day())), \(clock)"
        return "Renews in \(left >= 2880 ? "\(Int((left / 1440).rounded())) days" : Clock.span(left)) (\(when))"
    }

    private func rename() async {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return }
        do {
            let _: Empty = try await API.shared.send("api/auth/name", body: ["name": n])
            message = "Name saved."
            Haptic.success()
            await app.check()
        } catch { message = error.localizedDescription }
    }

    private func setAirport(_ c: String) async {
        guard let a = await Airports.shared.get(c) else { airportCity = "Couldn't find \(c). Check the code."; return }
        homeAirport = c
        airportCity = "\(a.city) · \(a.name)"
        let _: Empty? = try? await API.shared.send("api/prefs", method: "PUT", body: ["homeAirport": c])
    }

    private func signOutDevice(_ id: String) async {
        do {
            let r: DevicesReply = try await API.shared.send("api/auth/devices/\(id)", method: "DELETE")
            devices = r.devices
            Haptic.removed()
        } catch { message = error.localizedDescription }
    }
}

private struct DevicesReply: Decodable {
    let devices: [Device]
    enum CodingKeys: String, CodingKey { case devices }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        devices = ((try? c.decode([Lossy<Device>].self, forKey: .devices)) ?? []).compactMap(\.value)
    }
}

struct Device: Decodable, Identifiable {
    let id, name: String
    let at: Double?
    let current: Bool
    enum CodingKeys: String, CodingKey { case id, name, at, current }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.str(.id) ?? UUID().uuidString; name = c.str(.name) ?? "Device"; at = c.num(.at); current = c.bool(.current)
    }
    var since: String {
        guard let at else { return "Signed in" }
        return "Signed in " + Date(timeIntervalSince1970: at / 1000).formatted(date: .abbreviated, time: .omitted)
    }
}

/// The profile picture's sheet on Home (like the website's profile menu): who you are, appearance, theme, time
/// format, and the way into notifications, help, feedback, all settings and signing out.
struct ProfileSheet: View {
    let onNotifications: () -> Void
    let onSignOut: () -> Void
    /// Set when shown as the drop-down menu (not a sheet).
    var onClose: (() -> Void)? = nil
    /// Told where the profile picture goes, when it travels there from Home's header (ProfileDrop draws it).
    var placeAvatar: ((CGRect) -> Void)? = nil
    /// The room the drop-down has: it starts just under the clock, closer together on a short screen.
    var room: DropRoom? = nil
    /// The menu's own coordinates (its top left is the screen's).
    static let space = "wp.profilemenu"
    @EnvironmentObject private var app: AppState
    @Environment(\.dismiss) private var dismiss
    @AppStorage("wp.theme") private var theme = "system"
    @AppStorage(Clock.key) private var clock = "12"

    var body: some View {
        if onClose != nil {
            // The drop-down: no scrolling, it's sized to its rows.
            VStack(spacing: 0) { menu }
        } else {
            ScrollView { menu }
                .scrollBounceBehavior(.basedOnSize)
                .background(Theme.background)
        }
    }

    private var compact: Bool { room?.compact ?? false }

    /// A label right above its switch.
    private func choice<S: View>(_ label: String, @ViewBuilder _ control: () -> S) -> some View {
        VStack(alignment: .leading, spacing: compact ? 6 : 8) {
            Text(label).font(.subheadline.weight(.medium)).foregroundStyle(Theme.ink2)
            control()
        }
    }

    @ViewBuilder private var menu: some View {
            VStack(alignment: .leading, spacing: compact ? 10 : 18) {
                HStack(spacing: 12) {
                    Avatar(user: app.user, size: 52)
                        .opacity(placeAvatar == nil ? 1 : 0)
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { placeAvatar?($0) }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(app.user?.name ?? "").font(.headline)
                        Text(app.user?.id == "admin" ? "Admin" : app.user?.email ?? "").font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                choice("Appearance") {
                    ModeSwitch(items: [("system", "System"), ("light", "Light"), ("dark", "Dark")], selected: theme) { t in
                        theme = t; NotificationCenter.default.post(name: .wpTheme, object: t)
                    }
                }
                choice("Theme") {
                    ModeSwitch(items: Look.allCases.map { (id: $0.rawValue, label: $0.name) }, selected: Look.current.rawValue) { id in
                        guard let look = Look(rawValue: id) else { return }
                        Look.set(look)
                        Usage.track("theme:\(look.rawValue)")
                    }
                }
                choice("Time format") {
                    ModeSwitch(items: [("12", "12-hour"), ("24", "24-hour")], selected: clock) { c in
                        clock = c
                        NotificationCenter.default.post(name: .wpClock, object: c)
                        WatchLink.shared.push(signedIn: true, name: app.user?.name)
                        Task { let _: Empty? = try? await API.shared.send("api/prefs", method: "PUT", body: ["clock": c]) }
                    }
                }
                // The same rows as Settings (RowIcon tiles, lines from the words): only Sign out is coloured, except in
                // Colorful, where every icon has its own colour.
                Panel {
                    VStack(spacing: compact ? 4 : 12) {
                        CardRow(icon: "bell", title: "Notifications", action: onNotifications)
                        RowDivider()
                        CardRow(icon: "slider.horizontal.3", title: "All settings") { later { app.showSettings = true } }
                        RowDivider()
                        CardRow(icon: "questionmark.circle", title: "Help & support") { later { app.helpOpen = .home } }
                        RowDivider()
                        CardRow(icon: "text.bubble", title: "Send feedback") { later { app.betaSheet = .feedback } }
                        RowDivider()
                        CardRow(icon: "rectangle.portrait.and.arrow.right", title: "Sign out", danger: true, chevron: false, action: onSignOut)
                    }
                    .padding(.vertical, compact ? -6 : 0)
                }
            }
            .padding(20)
            // The drop-down starts just under the clock, however tall it is on this iPhone (62 points beside the Dynamic
            // Island, 20 on an iPhone SE, where a fixed 50 made the menu taller than the screen and pushed the profile
            // picture up behind the clock).
            .padding(.top, room.map { max(0, $0.top - 10) } ?? 0)
            .padding(.bottom, compact ? -8 : 0)
            if onClose != nil {
                Capsule().fill(Color.secondary.opacity(0.4)).frame(width: 40, height: 5).frame(maxWidth: .infinity).padding(.bottom, 10)
            }
    }

    /// Close this first, then open the next one: as a sheet it has to be gone (two can't open at the same moment); the
    /// drop-down isn't one, so the next page rises while it rolls up.
    private func later(_ open: @escaping () -> Void) {
        let wait = onClose == nil ? 600 : 180
        if let onClose { onClose() } else { dismiss() }
        Task { try? await Task.sleep(for: .milliseconds(wait)); open() }
    }
}


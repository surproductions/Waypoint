import SwiftUI

/// Settings, native: your account and devices, appearance and time format, home airport, usual airline and
/// employee travel site, notifications, today's lookups and Claude credits. Admin tools and the rarer settings
/// stay on the website's Settings page, one tap away. Choices made here are also handed to the website pages
/// inside the app (WebTab copies them into the site's saved settings before each page loads).
struct SettingsView: View {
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

    var body: some View {
        NavigationStack {
            Form {
                Section("Your account") {
                    HStack {
                        TextField("Your name", text: $name).submitLabel(.done).onSubmit { Task { await rename() } }
                        if name.trimmingCharacters(in: .whitespaces) != (app.user?.name ?? "") && !name.isEmpty {
                            Button("Save") { Task { await rename() } }.buttonStyle(.borderless)
                        }
                    }
                    if let e = app.user?.email { LabeledContent("Email", value: e) }
                }

                Section("Appearance") {
                    Picker("Look", selection: Binding(get: { theme }, set: { t in
                        theme = t
                        NotificationCenter.default.post(name: .wpTheme, object: t)
                    })) {
                        Text("System").tag("system"); Text("Light").tag("light"); Text("Dark").tag("dark")
                    }
                    Picker("Time format", selection: Binding(get: { clock }, set: { c in
                        clock = c
                        NotificationCenter.default.post(name: .wpClock, object: c)
                        WatchLink.shared.push(signedIn: true, name: app.user?.name)
                        Task { let _: Empty? = try? await API.shared.send("api/prefs", method: "PUT", body: ["clock": c]) }
                    })) {
                        Text("12-hour (1:05 PM)").tag("12"); Text("24-hour (13:05)").tag("24")
                    }
                }

                Section {
                    HStack {
                        Text("Home airport")
                        Spacer()
                        TextField("ATL", text: $airportDraft)
                            .textInputAutocapitalization(.characters).autocorrectionDisabled()
                            .multilineTextAlignment(.trailing).frame(width: 80)
                            .onChange(of: airportDraft) { _, v in
                                let c = String(v.uppercased().filter(\.isLetter).prefix(3))
                                if c != v { airportDraft = c }
                                if c.count == 3 { Task { await setAirport(c) } }
                            }
                    }
                    if let airportCity { Text(airportCity).font(.footnote).foregroundStyle(.secondary) }
                    HStack {
                        Text("Usual airline")
                        Spacer()
                        TextField("DL", text: Binding(get: { homeAirline }, set: { homeAirline = String($0.uppercased().filter { $0.isLetter || $0.isNumber }.prefix(2)) }))
                            .textInputAutocapitalization(.characters).autocorrectionDisabled()
                            .multilineTextAlignment(.trailing).frame(width: 80)
                    }
                    TextField("Employee travel site (blank = Delta's)", text: $loadsUrl)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                } header: { Text("Travel") } footer: {
                    Text("Searches start from your home airport. The employee travel site is where \"Check loads\" takes you.")
                }

                Section("Notifications") {
                    Button { showNotifications = true } label: { Label("Notifications on this iPhone", systemImage: "bell.badge") }
                }

                Section {
                    Button { showHelp = .home } label: { Label("Help: how everything works", systemImage: "questionmark.circle") }
                    Button { showHelp = .compose } label: { Label("Contact support", systemImage: "envelope") }
                    if app.user?.id == "admin" {
                        NavigationLink { WebTab(page: "settings", title: "Support messages", query: ["support": "all"]) } label: {
                            Label("Support messages (admin)", systemImage: "tray.full")
                        }
                    }
                    Button { showFeedback = true } label: { Label("Send feedback", systemImage: "text.bubble") }
                    if beta.surveyOpen {
                        Button { showSurvey = true } label: {
                            Label(beta.answered ? "Change your survey answers" : "Take the survey", systemImage: "checklist")
                        }
                    }
                } header: { Text("Help and feedback") } footer: {
                    Text("Search how anything in Waypoint works. Can't find it? Contact support, and the admin answers in the app.")
                }

                if usage != nil || credits != nil {
                    Section {
                        if let usage {
                            VStack(alignment: .leading, spacing: 3) {
                                LabeledContent("Flight lookups today", value: usage)
                                if let dayReset { renews(dayReset) }
                            }
                        }
                        if let credits {
                            VStack(alignment: .leading, spacing: 3) {
                                LabeledContent("Claude trip planner credits", value: credits)
                                if let monthReset, credits != "No limit" { renews(monthReset) }
                            }
                        }
                    } header: { Text("Live counts") } footer: {
                        Text("These update by themselves while this screen is open. Checking them never uses a lookup.")
                    }
                }

                Section {
                    ForEach(devices) { d in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(d.name).font(.body)
                                Text(d.current ? "This iPhone" : d.since).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if !d.current {
                                Button("Sign out") { signingOut = d }.buttonStyle(.borderless).foregroundStyle(Theme.bad)
                            }
                        }
                    }
                    if devices.contains(where: { !$0.current }) {
                        Button("Sign out all other devices", role: .destructive) { confirmOthers = true }
                    }
                } header: { Text("Your devices") }

                Section {
                    NavigationLink { WebTab(page: "settings", title: "More settings") } label: {
                        Label("More settings (Face ID, cost tables, admin)", systemImage: "slider.horizontal.3")
                    }
                    Button("Sign out", role: .destructive) { confirmSignOut = true }
                }

                if let message { Section { Text(message).font(.footnote).foregroundStyle(.secondary) } }
            }
            .keyboardDone()
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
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
            .confirmationDialog("Sign out of Waypoint on this iPhone?", isPresented: $confirmSignOut, titleVisibility: .visible) {
                Button("Sign out", role: .destructive) { Task { dismiss(); await app.signOut() } }
                Button("Cancel", role: .cancel) {}
            }
            .confirmationDialog("Sign out all your other devices? You stay signed in here.", isPresented: $confirmOthers, titleVisibility: .visible) {
                Button("Sign out others", role: .destructive) { Task { await signOutDevice("others") } }
                Button("Cancel", role: .cancel) {}
            }
            .confirmationDialog(signingOut.map { "Sign out \($0.name)?" } ?? "", isPresented: Binding(get: { signingOut != nil }, set: { if !$0 { signingOut = nil } }),
                                titleVisibility: .visible, presenting: signingOut) { d in
                Button("Sign out", role: .destructive) { Task { await signOutDevice(d.id) } }
                Button("Cancel", role: .cancel) {}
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
            if let d = q.daily { usage = "\(max(0, d.limit - d.used)) of \(d.limit) left" }
            dayReset = q.resets?.day.map { Date(timeIntervalSince1970: $0 / 1000) }
            monthReset = q.resets?.month.map { Date(timeIntervalSince1970: $0 / 1000) }
        }
        struct Credits: Decodable { let limit: Int?; let left: Int?; let unlimited: Bool? }
        if let c: Credits = try? await API.shared.get("api/credits") {
            credits = c.unlimited == true ? "No limit" : c.left.map { l in "\(l) of \(c.limit ?? l) left" }
        }
    }

    /// "Renews in 5 hr, 12 min · 4:00 PM", counting down by itself.
    private func renews(_ at: Date) -> some View {
        HStack(spacing: 6) {
            Circle().fill(Theme.ok).frame(width: 6, height: 6)
            Text("Renews in \(at, style: .relative) · \(at.timeIntervalSinceNow < 20 * 3600 ? at.formatted(date: .omitted, time: .shortened) : at.formatted(date: .abbreviated, time: .omitted))")
        }
        .font(.caption).foregroundStyle(.secondary)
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

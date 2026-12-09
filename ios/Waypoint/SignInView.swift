import SwiftUI

/// Same sign-in and look as the website: the Waypoint mark, a split-flap departures board where rows go
/// STANDBY → BOARDING → CLEARED, "Your seat is out there.", then a sheet: personal email → (invite code
/// for new people) → 6-digit code. Tap the mark 7 times for the admin password.
struct SignInView: View {
    @EnvironmentObject private var app: AppState

    enum Step { case email, invite, code, admin }
    @State private var step: Step = .email
    @AppStorage("wp.email") private var email = ""
    @State private var invite = ""
    @State private var code = ""
    @State private var name = ""
    @State private var needsName = false
    @State private var password = ""
    @State private var busy = false
    @State private var message: String?
    @State private var taps: [Date] = []
    @State private var showAbout = false
    @State private var showHelp = false
    @FocusState private var focused: Bool

    var body: some View {
        ZStack {
            RadialGradient(colors: [Color(red: 0.10, green: 0.11, blue: 0.14), Color(red: 0.067, green: 0.075, blue: 0.094),
                                    Color(red: 0.043, green: 0.047, blue: 0.059)],
                           center: UnitPoint(x: 0.5, y: 0.18), startRadius: 10, endRadius: 700)
                .ignoresSafeArea()
            GeometryReader { geo in
                ScrollView {
                    VStack(spacing: 0) {
                        hero.padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 22)
                        sheet
                    }
                    .frame(minHeight: geo.size.height, alignment: .bottom)
                }
                .scrollDismissesKeyboard(.interactively)
                .scrollBounceBehavior(.basedOnSize)
            }
            .ignoresSafeArea(.container, edges: .bottom)
        }
        .preferredColorScheme(.dark)
        .animation(.easeInOut(duration: 0.25), value: focused)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { focused = false }
            }
        }
    }

    private var hero: some View {
        VStack(spacing: 0) {
            Button { secretTap() } label: {
                HStack(spacing: 6) {
                    WaypointMark(size: 34)
                    Text("WAYPOINT").font(.system(size: 22, weight: .bold)).kerning(4.8).foregroundStyle(.white)
                }
            }
            .buttonStyle(.plain)
            if !focused {
                DepartureBoard().padding(.top, 16).transition(.opacity.combined(with: .move(edge: .top)))
            }
            Text("Your seat is out there")
                .font(.system(size: 26, weight: .bold)).foregroundStyle(.white).padding(.top, 18)
            Text("Plan trips, track flights, share loads with crew.")
                .font(.subheadline).foregroundStyle(Color(red: 0.58, green: 0.64, blue: 0.76)).padding(.top, 6)
        }
        .multilineTextAlignment(.center)
    }

    private var sheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch step {
            case .email:
                header("Welcome", "Use your personal email (like Gmail or iCloud). We'll send a 6-digit code.")
                input("you@gmail.com", text: $email, keyboard: .emailAddress).textContentType(.emailAddress)
                primary(busy ? "Sending…" : "Continue", disabled: email.trimmingCharacters(in: .whitespaces).isEmpty) { await start() }
            case .invite:
                header("Enter your invite code", "Waypoint is invite-only. Enter the code the admin gave you (like ABCD-EFGH). You only need it once.")
                input("ABCD-EFGH", text: $invite, keyboard: .asciiCapable, caps: true)
                    .font(.system(size: 24, weight: .semibold, design: .monospaced)).multilineTextAlignment(.center)
                primary(busy ? "Sending…" : "Continue", disabled: invite.filter { $0.isLetter || $0.isNumber }.count < 8) { await start() }
                link("Use a different email") { step = .email }
            case .code:
                header("Check your email", nil)
                Text("We sent a code to **\(email)**. It works for 15 minutes. Check junk if you don't see it.")
                    .font(.subheadline).foregroundStyle(.secondary)
                input("••••••", text: $code, keyboard: .numberPad)
                    .textContentType(.oneTimeCode)
                    .font(.system(size: 28, weight: .semibold, design: .monospaced)).kerning(10).multilineTextAlignment(.center)
                if needsName { input("Your name (shown on requests)", text: $name, keyboard: .default, caps: true) }
                primary(busy ? "Checking…" : "Sign in", disabled: code.count != 6 || (needsName && name.trimmingCharacters(in: .whitespaces).isEmpty)) { await verify() }
                link("Use a different email") { step = .email }
            case .admin:
                header("Admin", "Enter the admin password.")
                SecureField("Password", text: $password)
                    .focused($focused)
                    .font(.system(size: 18)).padding(.horizontal, 16).frame(height: 56)
                    .background(Color.white.opacity(0.07), in: .rect(cornerRadius: 16))
                primary(busy ? "Checking…" : "Sign in", disabled: password.isEmpty) { await adminIn() }
                link("Back") { step = .email; password = "" }
            }
            if let message {
                Text(message).font(.subheadline).foregroundStyle(Theme.warn)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.warn.opacity(0.14), in: .rect(cornerRadius: 12))
            }
            if step == .email {
                Text("For airline employees and their families. New here? You'll need an invite code from the admin.")
                    .font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity).multilineTextAlignment(.center)
                    .padding(.top, 6)
            }
            if step == .email {
                Button("What is Waypoint?") { showAbout = true }
                    .font(.footnote.weight(.semibold)).frame(maxWidth: .infinity)
                    .sheet(isPresented: $showAbout) { AboutWaypoint() }
            }
            // Help and a message to support (answered by email), on every step.
            Button("Need help signing in?") { showHelp = true }
                .font(.footnote.weight(.semibold)).frame(maxWidth: .infinity)
                .sheet(isPresented: $showHelp) {
                    NavigationStack {
                        ScrollView { PublicHelpSection().padding(20) }
                            .navigationTitle("Help")
                            .navigationBarTitleDisplayMode(.inline)
                            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showHelp = false } }.sharedBackgroundVisibility(.hidden) }
                    }
                }
        }
        .padding(.horizontal, 24).padding(.top, 24).padding(.bottom, 34)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: UnevenRoundedRectangle(topLeadingRadius: 28, topTrailingRadius: 28))
        .onChange(of: code) { _, v in
            let digits = String(v.filter(\.isNumber).prefix(6))
            if digits != v { code = digits }
        }
    }

    private func header(_ t: String, _ sub: String?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(t).font(.system(size: 28, weight: .bold))
            if let sub { Text(sub).font(.subheadline).foregroundStyle(.secondary) }
        }
        .padding(.bottom, 6)
    }

    private func input(_ placeholder: String, text: Binding<String>, keyboard: UIKeyboardType, caps: Bool = false) -> some View {
        TextField(placeholder, text: text)
            .focused($focused)
            .keyboardType(keyboard)
            .textInputAutocapitalization(caps ? .characters : .never)
            .autocorrectionDisabled()
            .font(.system(size: 18))
            .padding(.horizontal, 16).frame(height: 56)
            .background(Color.white.opacity(0.07), in: .rect(cornerRadius: 16))
    }

    private func primary(_ label: String, disabled: Bool, action: @escaping () async -> Void) -> some View {
        Button {
            Task { busy = true; message = nil; await action(); busy = false }
        } label: {
            Text(label).font(.system(size: 17, weight: .semibold)).frame(maxWidth: .infinity).frame(height: 36)
        }
        .buttonStyle(.wpProminent)
        .disabled(disabled || busy)
        .padding(.top, 4)
    }

    private func link(_ label: String, action: @escaping () -> Void) -> some View {
        Button(label) { message = nil; action() }
            .font(.subheadline.weight(.medium)).frame(maxWidth: .infinity)
    }

    private func secretTap() {
        let now = Date()
        taps = taps.filter { now.timeIntervalSince($0) < 4 } + [now]
        if taps.count >= 7 { taps = []; message = nil; step = .admin }
    }

    private func start() async {
        do {
            var body: [String: Any] = ["email": email.trimmingCharacters(in: .whitespaces).lowercased()]
            if step == .invite || !invite.isEmpty { body["invite"] = invite }
            let r: StartReply = try await API.shared.send("api/auth/start", body: body)
            if r.needsInvite == true { step = .invite; return }
            needsName = r.needsName ?? false
            code = ""
            step = .code
        } catch { message = error.localizedDescription }
    }

    private func verify() async {
        do {
            let r: VerifyReply = try await API.shared.send("api/auth/verify", body: [
                "email": email.trimmingCharacters(in: .whitespaces).lowercased(), "code": code, "name": name, "invite": invite,
            ])
            if r.needsPersonal == true {
                message = "This account still uses a work email. Open Waypoint in Safari once to switch it to your personal email, then sign in here."
                return
            }
            if let u = r.user { app.signedIn(u) } else { await app.check() }
        } catch { message = error.localizedDescription }
    }

    private func adminIn() async {
        do {
            let _: Me = try await API.shared.send("api/auth/admin", body: ["password": password])
            password = ""
            await app.check()
        } catch { message = error.localizedDescription }
    }
}

// MARK: - The split-flap departures board (a copy of the website's DepartureBoard)

private let boardCities = ["LONDON", "PARIS", "TOKYO", "ROME", "ATHENS", "LISBON", "SEOUL", "HONOLULU", "CANCUN", "SYDNEY",
                           "AMSTERDAM", "BARCELONA", "DUBLIN", "REYKJAVIK", "NAPLES", "NICE", "CAPE TOWN", "LIMA", "SAN JUAN", "MADRID",
                           "MUNICH", "ZURICH", "OSLO", "SANTIAGO", "ARUBA", "NASSAU", "BOGOTA", "COPENHAGN", "ISTANBUL", "VENICE"]
private let boardTimes = ["07:15", "09:40", "12:05", "15:30", "18:50"]
private let flapChars = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")

private struct BoardRow: Equatable {
    var time: String
    var city: String
    var flight: String
    var status: String // STANDBY, BOARDING, CLEARED
    var seat: String
}

struct DepartureBoard: View {
    @State private var rows: [BoardRow] = DepartureBoard.firstRows()
    @State private var step = 0
    @Environment(\.accessibilityReduceMotion) private var still
    private let gold = Color(red: 1, green: 0.79, blue: 0.30)

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Label("DEPARTURES", systemImage: "airplane.departure")
                    .font(.system(size: 12, weight: .semibold)).kerning(2).foregroundStyle(gold)
                Spacer()
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    let c = Calendar.current.dateComponents([.hour, .minute, .second], from: ctx.date)
                    HStack(spacing: 0) {
                        Text(String(format: "%02d", c.hour ?? 0))
                        Text(":").opacity((c.second ?? 0) % 2 == 0 ? 1 : 0.25)
                        Text(String(format: "%02d", c.minute ?? 0))
                    }
                    .font(.system(size: 15, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Color(red: 0.91, green: 0.93, blue: 0.98))
                }
            }
            .padding(.horizontal, 4).padding(.bottom, 10)
            HStack {
                Text("TIME").frame(width: 82, alignment: .leading)
                Text("DESTINATION")
                Spacer()
                Text("STATUS")
            }
            .font(.system(size: 10, weight: .semibold)).kerning(1.4)
            .foregroundStyle(Color(red: 0.44, green: 0.50, blue: 0.63))
            .padding(.horizontal, 4).padding(.bottom, 6)
            ForEach(rows.indices, id: \.self) { i in
                let r = rows[i]
                HStack(spacing: 10) {
                    HStack(spacing: 2) {
                        FlapWord(text: String(r.time.prefix(2)), length: 2)
                        Text(":").font(.system(size: 15, weight: .bold)).foregroundStyle(Color(red: 0.56, green: 0.60, blue: 0.70))
                        FlapWord(text: String(r.time.suffix(2)), length: 2)
                    }
                    .frame(width: 82, alignment: .leading)
                    VStack(alignment: .leading, spacing: 3) {
                        FlapWord(text: r.city, length: 9)
                        Text(r.flight).font(.system(size: 10, weight: .medium)).kerning(0.8)
                            .foregroundStyle(Color(red: 0.49, green: 0.55, blue: 0.67))
                    }
                    Spacer(minLength: 0)
                    statusBadge(r)
                }
                .padding(.vertical, 6).padding(.horizontal, 4)
                .overlay(alignment: .top) { Rectangle().fill(Color(red: 0.47, green: 0.63, blue: 0.9).opacity(0.09)).frame(height: 1) }
            }
        }
        .padding(.horizontal, 10).padding(.top, 12).padding(.bottom, 6)
        .frame(maxWidth: 400)
        .background(LinearGradient(colors: [Color(red: 0.090, green: 0.098, blue: 0.118), Color(red: 0.067, green: 0.075, blue: 0.094)],
                                   startPoint: .top, endPoint: .bottom), in: .rect(cornerRadius: 22))
        .overlay(RoundedRectangle(cornerRadius: 22).stroke(Color.white.opacity(0.08), lineWidth: 1))
        .shadow(color: .black.opacity(0.45), radius: 30, y: 24)
        .accessibilityHidden(true)
        .task {
            guard !still else { return }
            // Every 1.6 s move one row along: STANDBY → BOARDING → CLEARED → a new flight.
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(1600))
                let i = step % rows.count
                step += 1
                var r = rows[i]
                switch r.status {
                case "STANDBY": r.status = "BOARDING"
                case "BOARDING": r.status = "CLEARED"; r.seat = DepartureBoard.seat()
                default:
                    r.city = DepartureBoard.city(avoiding: rows.map(\.city))
                    r.flight = DepartureBoard.flight()
                    r.status = "STANDBY"
                }
                withAnimation(.easeInOut(duration: 0.35)) { rows[i] = r }
            }
        }
    }

    private func statusBadge(_ r: BoardRow) -> some View {
        let color: Color = r.status == "CLEARED" ? Color(red: 0.44, green: 0.83, blue: 0.60)
            : r.status == "BOARDING" ? Color(red: 0.44, green: 0.71, blue: 1) : gold
        return VStack(alignment: .trailing, spacing: 2) {
            Text(r.status == "CLEARED" ? "CLEARED" : r.status == "BOARDING" ? "BOARDING" : "STANDBY")
                .font(.system(size: 11, weight: .bold)).kerning(1.1)
                .padding(.horizontal, 8).padding(.vertical, 4)
                .foregroundStyle(color)
                .background(color.opacity(0.13), in: .capsule)
            if r.status == "CLEARED" {
                Text("Seat \(r.seat)").font(.system(size: 10, weight: .semibold)).foregroundStyle(color)
            }
        }
        .frame(minWidth: 82, alignment: .trailing)
    }

    fileprivate static func firstRows() -> [BoardRow] {
        var used: [String] = []
        return boardTimes.enumerated().map { i, t in
            let c = city(avoiding: used); used.append(c)
            return BoardRow(time: t, city: c, flight: flight(), status: ["CLEARED", "BOARDING", "STANDBY", "STANDBY", "STANDBY"][i], seat: seat())
        }
    }
    static func city(avoiding used: [String]) -> String { boardCities.filter { !used.contains($0) }.randomElement() ?? "LONDON" }
    static func flight() -> String { "DL\(Int.random(in: 100...2899))" }
    static func seat() -> String { "\(Int.random(in: 8...37))\("ABCDEF".randomElement()!)" }
}

/// A word on the board: one tile per letter.
private struct FlapWord: View {
    let text: String
    let length: Int
    var body: some View {
        let chars = Array(text.padding(toLength: length, withPad: " ", startingAt: 0).prefix(length))
        HStack(spacing: 2) {
            ForEach(0..<length, id: \.self) { i in FlapTile(ch: chars[i], delay: Double(i) * 0.035) }
        }
    }
}

/// One tile. When its letter changes it riffles through a few others first, like a real board.
private struct FlapTile: View {
    let ch: Character
    let delay: Double
    @State private var shown: Character = " "
    @State private var flips = 0
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                Color(red: 0.10, green: 0.137, blue: 0.26)
                Color(red: 0.078, green: 0.11, blue: 0.21)
            }
            Text(String(shown))
                .font(.system(size: 15, weight: .bold, design: .monospaced))
                .foregroundStyle(Color(red: 0.96, green: 0.97, blue: 0.99))
                .id(flips)
                .transition(.asymmetric(insertion: .modifier(active: FlipIn(angle: 80), identity: FlipIn(angle: 0)), removal: .identity))
            Rectangle().fill(.black.opacity(0.55)).frame(height: 1)
        }
        .frame(width: 16, height: 23)
        .clipShape(.rect(cornerRadius: 3))
        .onAppear { shown = ch }
        .onChange(of: ch) { _, new in
            guard !still else { shown = new; return }
            Task {
                try? await Task.sleep(for: .seconds(delay))
                let steps = Int.random(in: 3...6)
                for k in 0..<steps {
                    withAnimation(.easeOut(duration: 0.12)) {
                        shown = k == steps - 1 ? new : flapChars.randomElement()!
                        flips += 1
                    }
                    try? await Task.sleep(for: .milliseconds(70))
                }
            }
        }
    }
}

private struct FlipIn: ViewModifier {
    let angle: Double
    func body(content: Content) -> some View {
        content.rotation3DEffect(.degrees(angle), axis: (x: 1, y: 0, z: 0)).opacity(angle > 0 ? 0.4 : 1)
    }
}

/// "What is Waypoint?": the website's landing page, in short, for someone who hasn't signed in yet.
struct AboutWaypoint: View {
    @Environment(\.dismiss) private var dismiss
    private let features: [(String, String, String)] = [
        ("list.number", "Plan A, B and C", "Search any route and line up backups for the same day. Each flight gets a standby estimate from the day, season, time and plane size."),
        ("bell", "Live, gate to gate", "Delays, gate changes, wheels up, the real landing time and your bag belt, with alerts on your iPhone and the Lock Screen."),
        ("bubble.left.and.bubble.right", "Shared loads", "Ask, and another member shares the open seats and standby list they see. Deleted the day after the flight."),
        ("person.3", "Family link", "One link shows your flights and live times, with no sign-in for them."),
        ("bed.double", "Hotel and car", "Search with your dates filled in and keep what you booked on the trip, then save it all as a PDF."),
        ("airplane.circle", "My flights", "A logbook of where you've been: miles, aircraft and a map."),
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    VStack(spacing: 12) {
                        WaypointMark(size: 64)
                        Text("Your seat is out there").font(.system(size: 30, weight: .heavy)).multilineTextAlignment(.center)
                        Text("Waypoint plans your standby day: the flight you want, the backups behind it, and live updates from the gate to the belt.")
                            .font(.callout).multilineTextAlignment(.center).opacity(0.85)
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 30).padding(.horizontal, 20)
                    .background(LinearGradient(colors: [Theme.heroA, Theme.heroB], startPoint: .top, endPoint: .bottom), in: .rect(cornerRadius: 26))

                    ForEach(features, id: \.1) { f in
                        HStack(alignment: .top, spacing: 14) {
                            Image(systemName: f.0).font(.title3).foregroundStyle(Color.accentColor).frame(width: 30)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(f.1).font(.headline)
                                Text(f.2).font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Label("Invitation only: new accounts need an invite code.", systemImage: "envelope")
                        Label("No passwords: a 6-digit code to your personal email.", systemImage: "key")
                        Label("Waypoint never logs in to your employee travel site. It only links to it.", systemImage: "hand.raised")
                    }
                    .font(.subheadline)

                    PublicHelpSection()
                        .padding(.top, 6)

                    Text("Standby estimates are estimates, not load data. Waypoint is an independent tool and isn't affiliated with any airline.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                .padding(20)
            }
            .navigationTitle("What is Waypoint?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }.sharedBackgroundVisibility(.hidden) }
        }
    }
}
